// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {Fixture} from "./utils/Fixture.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {Store} from "../src/libraries/Store.sol";
import {HumanRebate} from "../src/helpers/HumanRebate.sol";
import {IHuman} from "../src/interfaces/IHuman.sol";
import {SetHuman, RevertingHuman, GasHogHuman, WrongShapeHuman, TwoHuman} from "./mocks/HumanMocks.sol";

/// R2, the pot, from the outside. A verified human who swaps through it gets back the pool's lowest fee x the rate
/// (a tenth at most), held to the day's cap and to what the pot holds; nobody else gets anything, and nothing about
/// the rebate can stop a swap. The pot fills only from the pool's own payout lists, and the Safe can never take a coin.
abstract contract HumanRebateBase is Fixture {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for *;

    uint16 constant POT_BPS = 1_000; // the pot's place on both lists (plan part R)
    uint16 constant SLICE = 3_000; // the swap-fee share, the most the hook allows
    uint256 constant BIG = type(uint112).max;

    HumanRebate pot;
    SetHuman human;
    address safe = makeAddr("safe");
    address owner = makeAddr("owner"); // stands for the owner's wallets on the lists
    address swapper = makeAddr("swapper");
    address person = makeAddr("person");
    address bot = makeAddr("bot");

    function setUp() public virtual override {
        super.setUp();
        pot = new HumanRebate(hook, safe);
        human = new SetHuman();
        human.set(person, true);
        vm.prank(safe);
        pot.setHuman(human);
    }

    // ---- helpers ----

    function _lists() internal view returns (Store.Lists memory) {
        address[] memory to = new address[](2);
        uint16[] memory bps = new uint16[](2);
        (to[0], to[1], bps[0], bps[1]) = (owner, address(pot), 10_000 - POT_BPS, POT_BPS);
        return Store.Lists(to, bps, to, bps);
    }

    function _openWithPot(PoolKey memory k, Store.Settings memory s) internal {
        s.shareBps = SLICE;
        vm.prank(curator);
        hook.openWith(k, s, 1200, _lists());
    }

    /// Opens the fixture's fixed-fee pool with the pot on both lists, a provider, and fees collected into the pot.
    function _ready(uint256 size, uint256 rounds) internal {
        _openWithPot(key, _settings());
        _fund(alice);
        _join(alice, 1e18);
        _fill(size, rounds);
    }

    function _fill(uint256 size, uint256 rounds) internal {
        _fundSwapper(swapper);
        _churn(swapper, size, rounds);
        hook.settle(key);
        pot.collect(key);
    }

    function _terms(uint16 rate, uint256 cap0, uint256 cap1) internal {
        vm.prank(safe);
        pot.setTerms(key, rate, uint112(cap0), uint112(cap1));
    }

    function _give(address who, uint256 amount0, uint256 amount1) internal {
        token0.mint(who, amount0);
        token1.mint(who, amount1);
        vm.startPrank(who);
        token0.approve(address(pot), type(uint256).max);
        token1.approve(address(pot), type(uint256).max);
        vm.stopPrank();
    }

    function _potSwap(address who, bool zeroForOne, uint256 amountIn) internal returns (uint256 out, uint256 rebate) {
        vm.prank(who);
        return pot.swap(key, zeroForOne, amountIn, 0, block.timestamp);
    }

    function _held() internal view returns (uint256 h0, uint256 h1) {
        (uint128 a0, uint128 a1) = pot.potOf(id);
        return (a0, a1);
    }

    /// The pot holds exactly what its books say for the pool, of each coin, and no native ETH beyond them: a swap
    /// through it leaves nothing behind, and nothing it pays out is still counted. (The pot is a holder by design, so
    /// its zero is "nothing off the books", not an empty balance.)
    function _booksMatch() internal view {
        (uint256 h0, uint256 h1) = _held();
        assertEq(_coinHeld(key.currency0), h0, "the pot's coin0 is off its books");
        assertEq(_coinHeld(key.currency1), h1, "the pot's coin1 is off its books");
        if (!key.currency0.isAddressZero()) assertEq(address(pot).balance, 0, "ETH in the pot, off its books");
    }

    function _coinHeld(Currency c) internal view returns (uint256) {
        return c.isAddressZero() ? address(pot).balance : MockERC20(Currency.unwrap(c)).balanceOf(address(pot));
    }

    function _formula(uint256 amountIn, uint256 fee, uint256 rate) internal pure returns (uint256) {
        return amountIn * fee * rate / 1e10;
    }

    function _min(uint256 a, uint256 b) internal pure returns (uint256) {
        return a < b ? a : b;
    }

}

/// The pot on the fixture's token pool.
contract HumanRebateTest is HumanRebateBase {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for *;

    // ---- the rebate ----

    function test_aVerifiedHuman_getsTheLowestFeeTimesTheRate_inTheCoinSpent() public {
        _ready(1e16, 20);
        _terms(1_000, BIG, BIG);
        _give(person, 1e16, 0);
        (uint256 h0,) = _held();
        uint256 expected = _formula(1e16, FEE, 1_000); // 1e16 x 3,000 pips x a tenth = 3e12
        assertEq(expected, 3e12);
        assertGe(h0, expected, "the pot holds enough for the whole rebate");

        (uint256 out, uint256 rebate) = _potSwap(person, true, 1e16);
        assertEq(rebate, expected);
        assertEq(token0.balanceOf(person), expected, "paid back in the coin spent");
        assertEq(token1.balanceOf(person), out, "the output went to the person");
        (uint256 after0,) = _held();
        assertEq(after0, h0 - expected);
        (uint256 used0, uint256 used1) = pot.usedToday(person, id);
        assertEq(used0, expected);
        assertEq(used1, 0);
        _booksMatch();
    }

    function testFuzz_rebate_isTheFormula_heldToTheCapLeft_andThePot(
        uint256 amountIn,
        uint16 rate,
        uint256 cap,
        bool zeroForOne
    ) public {
        amountIn = bound(amountIn, 1e6, 1e16);
        rate = uint16(bound(rate, 0, 1_000));
        cap = bound(cap, 0, 1e13);
        _ready(1e16, 20);
        _terms(rate, cap, cap);
        _give(person, 1e18, 1e18);
        (uint256 h0, uint256 h1) = _held();
        uint256 expected = _min(_min(_formula(amountIn, FEE, rate), cap), zeroForOne ? h0 : h1);
        assertEq(pot.rebateOf(key, zeroForOne, amountIn, person), expected, "the view says what the swap pays");
        (, uint256 rebate) = _potSwap(person, zeroForOne, amountIn);
        assertEq(rebate, expected);
        // never more than a tenth of the least fee this swap pays (half of it if a waiting swap filled it: a fifth)
        assertLe(rebate * 10 * 1e6, amountIn * FEE);
        _booksMatch();
    }

    function test_theDayCap_holdsAcrossSwaps_andANewDayStartsAgain() public {
        _ready(1e16, 20);
        _terms(1_000, 25e11, 0); // 2.5e12 of token0 a day, nothing in token1
        _give(person, 1e18, 1e18);
        (, uint256 r1) = _potSwap(person, true, 5e15); // 1.5e12
        (, uint256 r2) = _potSwap(person, true, 5e15); // 1.5e12 asked, 1e12 left
        (, uint256 r3) = _potSwap(person, true, 5e15); // nothing left today
        (, uint256 r4) = _potSwap(person, false, 15e15); // token1 has no cap: nothing (and the price comes back)
        assertEq(r1, 15e11);
        assertEq(r2, 1e12);
        assertEq(r3, 0);
        assertEq(r4, 0);
        vm.warp(block.timestamp + 1 days);
        source.set(PRICE_ONE, block.timestamp);
        (, uint256 r5) = _potSwap(person, true, 5e15);
        assertEq(r5, 15e11, "a new day, a new cap");
        _booksMatch();
    }

    function test_aChangingFeePool_paysBackOnItsBaseFee_evenWhenTheSwapPaysMore() public {
        key = _keyWith(LPFeeLibrary.DYNAMIC_FEE_FLAG, SPACING);
        id = key.toId();
        Store.Settings memory s = _settings();
        (s.feeBase, s.feeCap, s.gapSlope, s.moveSlope) = (500, 10_000, 10, 5);
        _openWithPot(key, s);
        _fund(alice);
        _join(alice, 1e18);
        _fill(1e16, 20);
        assertEq(pot.lowestFee(key), 500);
        _terms(1_000, BIG, BIG);
        _give(person, 1e18, 0);
        _chainlinkAt(100); // the swap now pays base + gap + move, well above the base
        vm.recordLogs();
        (, uint256 rebate) = _potSwap(person, true, 1e16);
        uint24 paid = _swapFee(vm.getRecordedLogs());
        assertGt(paid, 500, "this swap paid more than the base");
        assertEq(rebate, _formula(1e16, 500, 1_000), "the rebate is on the base, never on what this swap paid");
        _booksMatch();
    }

    function _swapFee(Vm.Log[] memory logs) internal pure returns (uint24 fee) {
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].topics[0] == keccak256("Swap(bytes32,address,int128,int128,uint160,uint128,int24,uint24)")) {
                (,,,,, fee) = abi.decode(logs[i].data, (int128, int128, uint160, uint128, int24, uint24));
            }
        }
    }

    /// G-R2: a verified human who swaps there and back, taking every rebate at the highest rate, always ends with
    /// less than they started with, valued at the pool's own price afterwards.
    function testFuzz_aRoundTrip_byAVerifiedHuman_alwaysEndsBelowTheStart(uint256 amountIn) public {
        amountIn = bound(amountIn, 1e9, 1e16);
        _ready(1e16, 20);
        _terms(uint16(pot.MAX_RATE_BPS()), BIG, BIG);
        _give(person, amountIn, 0);
        (uint256 out1, uint256 r0) = _potSwap(person, true, amountIn);
        (, uint256 r1) = _potSwap(person, false, out1);
        assertGt(r0 + r1, 0, "the rebates were paid");
        (uint160 sqrtP,,,) = manager.getSlot0(id);
        uint256 t1in0 = FullMath.mulDiv(FullMath.mulDiv(token1.balanceOf(person), 1 << 96, sqrtP), 1 << 96, sqrtP);
        assertLt(token0.balanceOf(person) + t1in0, amountIn, "a round trip never pays");
        _booksMatch();
    }

    // ---- who is paid nothing, and the swap still goes through ----

    function test_notAVerifiedHuman_swapsWithNoRebate() public {
        _ready(1e16, 20);
        _terms(1_000, BIG, BIG);
        _give(bot, 1e16, 0);
        (uint256 h0,) = _held();
        (uint256 out, uint256 rebate) = _potSwap(bot, true, 1e16);
        assertGt(out, 0);
        assertEq(rebate, 0);
        assertEq(token0.balanceOf(bot), 0);
        (uint256 after0,) = _held();
        assertEq(after0, h0, "the pot paid nothing");
        _booksMatch();
    }

    function test_aCheckThatReverts_burnsItsGas_answersInAnotherShape_orSaysTwo_isNo_andTheSwapGoesThrough() public {
        address[4] memory checks =
            [address(new RevertingHuman()), address(new GasHogHuman()), address(new WrongShapeHuman()), address(new TwoHuman())];
        uint256 cap = pot.HUMAN_GAS();
        for (uint256 i; i < checks.length; ++i) {
            uint256 snap = vm.snapshotState();
            HumanRebate p = new HumanRebate(hook, safe);
            vm.prank(safe);
            p.setHuman(IHuman(checks[i]));
            uint256 before = gasleft();
            bool yes = p.isHuman(person);
            uint256 used = before - gasleft();
            assertFalse(yes);
            assertLt(used, cap + 20_000, "a check uses at most its gas cap");
            vm.revertToState(snap);
        }
        // and inside a swap that would be paid back: the pot's own check turns into the gas hog
        _ready(1e16, 20);
        _terms(1_000, BIG, BIG);
        assertGt(pot.rebateOf(key, true, 1e16, person), 0, "a human is paid back before the check breaks");
        vm.etch(address(human), checks[1].code);
        _give(person, 1e17, 0);
        uint256 start = gasleft();
        (uint256 out, uint256 rebate) = _potSwap(person, true, 1e16);
        uint256 spent = start - gasleft();
        assertGt(spent, cap, "the hog was asked and burned its whole cap");
        assertLt(spent, 1_000_000, "the check burned at most its gas cap, not the swap's gas");
        assertGt(out, 0);
        assertEq(rebate, 0);
        _booksMatch();
    }

    function test_noCheckNamed_noTerms_orAnEmptyPot_paysNothing_andTheSwapGoesThrough() public {
        _ready(1e16, 20);
        _give(person, 1e18, 0);
        // no terms yet
        (uint256 out, uint256 rebate) = _potSwap(person, true, 1e16);
        assertGt(out, 0);
        assertEq(rebate, 0);
        // no check named
        HumanRebate fresh = new HumanRebate(hook, safe);
        assertFalse(fresh.isHuman(person));
        // an empty pot: the terms are set, the pot is drained by retire
        _terms(1_000, BIG, BIG);
        vm.prank(safe);
        pot.retire(key);
        (out, rebate) = _potSwap(person, true, 1e16);
        assertGt(out, 0);
        assertEq(rebate, 0);
        _booksMatch();
    }

    // ---- filling the pot ----

    function test_collect_movesExactlyWhatTheShareOwesThePot_andAnyoneMayCall() public {
        _openWithPot(key, _settings());
        _fund(alice);
        _join(alice, 1e18);
        _fundSwapper(swapper);
        _churn(swapper, 1e16, 20);
        hook.settle(key);
        (uint256 o0, uint256 o1) = hook.owedOf(id, address(pot));
        assertGt(o0 + o1, 0);
        vm.prank(stranger);
        (uint256 a0, uint256 a1) = pot.collect(key);
        assertEq(a0, o0);
        assertEq(a1, o1);
        (uint256 h0, uint256 h1) = _held();
        assertEq(h0, o0);
        assertEq(h1, o1);
        assertEq(token0.balanceOf(address(pot)), o0);
        assertEq(token1.balanceOf(address(pot)), o1);
        (o0, o1) = hook.owedOf(id, address(pot));
        assertEq(o0 + o1, 0, "nothing left owed");
        _booksMatch();
    }

    function test_cashOut_turnsTheSplitsShares_intoCoinsInThePot_onlyByTheSafe() public {
        _ready(1e16, 20);
        vm.warp(block.timestamp + 30 days);
        source.set(PRICE_ONE, block.timestamp);
        hook.settle(key); // the curator fee has vested: the split paid the pot its shares
        uint256 shares = hook.balanceOf(address(pot), uint256(PoolId.unwrap(id)));
        assertGt(shares, 0, "the split paid the pot shares");

        vm.prank(stranger);
        vm.expectRevert(HumanRebate.NotSafe.selector);
        pot.cashOut(key, shares, 0, 0, block.timestamp);

        (uint256 h0, uint256 h1) = _held();
        vm.prank(safe);
        (uint256 a0, uint256 a1) = pot.cashOut(key, shares, 0, 0, block.timestamp);
        assertGt(a0 + a1, 0);
        (uint256 n0, uint256 n1) = _held();
        assertEq(n0, h0 + a0);
        assertEq(n1, h1 + a1);
        assertEq(hook.balanceOf(address(pot), uint256(PoolId.unwrap(id))), 0);
        assertEq(token0.balanceOf(safe) + token1.balanceOf(safe), 0, "the Safe received nothing");
        _booksMatch();
    }

    function test_retire_givesThePotToTheProviders_andTheSafeNothing() public {
        _ready(1e16, 20);
        (uint256 h0, uint256 h1) = _held();
        assertGt(h0, 0);
        assertGt(h1, 0);

        uint256 snap = vm.snapshotState();
        (uint256 plain0, uint256 plain1) = _exit(alice, _shares(alice));
        vm.revertToState(snap);

        vm.prank(stranger);
        vm.expectRevert(HumanRebate.NotSafe.selector);
        pot.retire(key);

        vm.prank(safe);
        (uint256 r0, uint256 r1) = pot.retire(key);
        assertEq(r0, h0);
        assertEq(r1, h1);
        (uint256 n0, uint256 n1) = _held();
        assertEq(n0 + n1, 0);
        assertEq(token0.balanceOf(address(pot)), 0);
        assertEq(token1.balanceOf(address(pot)), 0);
        assertEq(token0.balanceOf(safe) + token1.balanceOf(safe), 0, "the Safe received nothing");
        (uint256 more0, uint256 more1) = _exit(alice, _shares(alice));
        assertGt(more0, plain0, "the provider leaves with more of token0");
        assertGt(more1, plain1, "the provider leaves with more of token1");

        vm.prank(safe);
        vm.expectRevert(HumanRebate.NothingHeld.selector);
        pot.retire(key);
        _booksMatch();
    }

    // ---- the Safe's limits ----

    function test_setTerms_onlyTheSafe_andNeverAboveATenth() public {
        _openWithPot(key, _settings());
        vm.prank(stranger);
        vm.expectRevert(HumanRebate.NotSafe.selector);
        pot.setTerms(key, 1_000, 1, 1);
        vm.prank(safe);
        vm.expectRevert(HumanRebate.BadRate.selector);
        pot.setTerms(key, 1_001, 1, 1);
        vm.prank(safe);
        pot.setTerms(key, 1_000, 7, 9);
        (uint16 rate, uint112 c0, uint112 c1) = pot.termsOf(id);
        assertEq(rate, 1_000);
        assertEq(c0, 7);
        assertEq(c1, 9);
    }

    function test_setHuman_onlyTheSafe_onlyOnce_andOnlyACheckWithCode() public {
        HumanRebate p = new HumanRebate(hook, safe);
        vm.prank(stranger);
        vm.expectRevert(HumanRebate.NotSafe.selector);
        p.setHuman(human);
        vm.prank(safe);
        vm.expectRevert(HumanRebate.NoCode.selector);
        p.setHuman(IHuman(makeAddr("nothing here")));
        vm.prank(safe);
        p.setHuman(human);
        SetHuman another = new SetHuman();
        vm.prank(safe);
        vm.expectRevert(HumanRebate.HumanAlreadySet.selector);
        p.setHuman(another);
    }

    function test_constructor_needsAHookWithCode_andASafe() public {
        vm.expectRevert(HumanRebate.NoCode.selector);
        new HumanRebate(hook, address(0));
        assertEq(address(pot.poolManager()), address(manager));
        assertEq(address(pot.hook()), address(hook));
        assertEq(pot.safe(), safe);
    }

    // ---- the swap's own guards ----

    function test_swap_refusesAnotherHooksPool_lateDeadline_lowOutput_andEthOnATokenSwap() public {
        _ready(1e16, 20);
        _give(person, 1e18, 0);
        PoolKey memory other = key;
        other.hooks = IHooks(address(0));
        vm.prank(person);
        vm.expectRevert(HumanRebate.NotMandate.selector);
        pot.swap(other, true, 1e16, 0, block.timestamp);
        vm.prank(person);
        vm.expectRevert(HumanRebate.Expired.selector);
        pot.swap(key, true, 1e16, 0, block.timestamp - 1);
        vm.prank(person);
        vm.expectRevert(HumanRebate.Slippage.selector);
        pot.swap(key, true, 1e16, 1e18, block.timestamp);
        vm.deal(person, 1);
        vm.prank(person);
        vm.expectRevert(HumanRebate.BadValue.selector);
        pot.swap{value: 1}(key, true, 1e16, 0, block.timestamp);
    }

    function test_unlockCallback_andReceive_onlyFromThePoolManager() public {
        vm.prank(stranger);
        vm.expectRevert(HumanRebate.NotManager.selector);
        pot.unlockCallback(abi.encode(uint8(1), bytes("")));
        vm.deal(stranger, 1 ether);
        vm.prank(stranger);
        (bool ok,) = address(pot).call{value: 1 ether}("");
        assertFalse(ok, "stray ETH is refused");
    }
}

/// A caller that swaps ETH through the pot but refuses ETH coming back.
contract RefusesEth {
    function swap(HumanRebate pot, PoolKey calldata key, uint256 amountIn) external payable returns (uint256, uint256) {
        return pot.swap{value: msg.value}(key, true, amountIn, 0, block.timestamp);
    }
}

/// The pot on a pool of native ETH and a token: the rebate in ETH, and a caller who refuses it.
contract HumanRebateNativeTest is HumanRebateBase {
    using PoolIdLibrary for PoolKey;

    function setUp() public override {
        super.setUp();
        key.currency0 = Currency.wrap(address(0));
        id = key.toId();
        _openWithPot(key, _settings());
        _fund(alice);
        vm.deal(alice, 1e30);
        vm.prank(alice);
        hook.join{value: 1e30}(key, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);
        _fundSwapper(swapper);
        vm.deal(swapper, 1e30);
        for (uint256 i; i < 3; ++i) {
            vm.prank(swapper);
            router.swap{value: 1e15}(key, _params(true, 1e15), _plain(), "");
            vm.prank(swapper);
            router.swap(key, _params(false, 1e15), _plain(), "");
        }
        hook.settle(key);
        pot.collect(key);
        _terms(1_000, BIG, BIG);
    }

    function test_aVerifiedHuman_isPaidBackInEth() public {
        (uint256 h0,) = _held();
        assertGt(h0, 0, "the pot holds ETH");
        assertEq(address(pot).balance, h0);
        vm.deal(person, 1e15);
        vm.prank(person);
        (uint256 out, uint256 rebate) = pot.swap{value: 1e15}(key, true, 1e15, 0, block.timestamp);
        assertGt(out, 0);
        assertEq(rebate, _min(_formula(1e15, FEE, 1_000), h0));
        assertEq(person.balance, rebate, "the rebate came back in ETH");
        assertEq(address(pot).balance, h0 - rebate);
        _booksMatch();
    }

    function test_aCallerWhoRefusesTheEth_swapsAnyway_andThePotKeepsItsBooks() public {
        RefusesEth caller = new RefusesEth();
        human.set(address(caller), true);
        (uint256 h0,) = _held();
        vm.deal(address(this), 1e15);
        vm.recordLogs();
        (uint256 out, uint256 rebate) = caller.swap{value: 1e15}(pot, key, 1e15);
        assertGt(out, 0, "the swap went through");
        assertEq(rebate, 0);
        assertEq(token1.balanceOf(address(caller)), out);
        (uint256 after0,) = _held();
        assertEq(after0, h0, "the pot's books are as they were");
        (uint256 used0,) = pot.usedToday(address(caller), id);
        assertEq(used0, 0, "and so is the caller's day");
        bool told;
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].topics[0] == HumanRebate.RebateRefused.selector) told = true;
        }
        assertTrue(told, "the refusal is logged");
        _booksMatch();
    }

    function test_ethIn_mustBeTheCallsValueExactly() public {
        vm.deal(person, 1e15);
        vm.prank(person);
        vm.expectRevert(HumanRebate.BadValue.selector);
        pot.swap{value: 1e15 - 1}(key, true, 1e15, 0, block.timestamp);
    }

    /// Any amount, either way, on the native-ETH pool: the rebate is the formula held to what the pot holds, paid in the
    /// coin spent (ETH for ETH in, the token for the token in), the output reaches the person, and the pot keeps its books.
    function testFuzz_rebate_inAnEthPool_isTheFormula_inTheCoinSpent_andThePotKeepsItsBooks(
        uint256 amountIn,
        uint16 rate,
        uint256 cap,
        bool zeroForOne
    ) public {
        amountIn = bound(amountIn, 1e6, 1e15);
        rate = uint16(bound(rate, 0, pot.MAX_RATE_BPS()));
        cap = bound(cap, 0, 1e12);
        _terms(rate, cap, cap);
        (uint256 h0, uint256 h1) = _held();
        uint256 expected = _min(_min(_formula(amountIn, FEE, rate), cap), zeroForOne ? h0 : h1);
        assertEq(pot.rebateOf(key, zeroForOne, amountIn, person), expected, "the view says what the swap pays");
        uint256 out;
        uint256 rebate;
        if (zeroForOne) {
            vm.deal(person, amountIn);
            vm.prank(person);
            (out, rebate) = pot.swap{value: amountIn}(key, true, amountIn, 0, block.timestamp);
            assertEq(person.balance, rebate, "the rebate came back in ETH");
            assertEq(token1.balanceOf(person), out, "the output went to the person");
        } else {
            _give(person, 0, amountIn);
            vm.prank(person);
            (out, rebate) = pot.swap(key, false, amountIn, 0, block.timestamp);
            assertEq(person.balance, out, "the output went to the person, in ETH");
            assertEq(token1.balanceOf(person), rebate, "the rebate came back in the token");
        }
        assertEq(rebate, expected);
        (uint256 n0, uint256 n1) = _held();
        assertEq(n0, zeroForOne ? h0 - rebate : h0);
        assertEq(n1, zeroForOne ? h1 : h1 - rebate);
        (uint256 used0, uint256 used1) = pot.usedToday(person, id);
        assertEq(used0, zeroForOne ? rebate : 0, "the day's ETH use is not the rebate paid");
        assertEq(used1, zeroForOne ? 0 : rebate, "the day's token use is not the rebate paid");
        _booksMatch();
    }

    /// The pot short: a swap whose formula is twice what the pot holds in ETH is paid exactly what it holds, the pot's
    /// ETH books go to zero, and the person's day counts what was paid, not what the formula asked.
    function test_thePotShort_inEth_paysWhatItHolds_andTheDayCountsThat() public {
        (uint256 h0,) = _held();
        assertGt(h0, 0);
        uint256 amountIn = h0 * 1e10 / (FEE * 1_000) * 2 + 1;
        assertGt(_formula(amountIn, FEE, 1_000), h0, "the case is not short");
        vm.deal(person, amountIn);
        vm.prank(person);
        (uint256 out, uint256 rebate) = pot.swap{value: amountIn}(key, true, amountIn, 0, block.timestamp);
        assertGt(out, 0);
        assertEq(rebate, h0, "the min did not take what the pot holds");
        assertEq(person.balance, h0, "the rebate came back in ETH");
        (uint256 n0,) = _held();
        assertEq(n0, 0);
        (uint256 used0, uint256 used1) = pot.usedToday(person, id);
        assertEq(used0, h0, "the day counted other than what was paid");
        assertEq(used1, 0);
        _booksMatch();
    }
}
