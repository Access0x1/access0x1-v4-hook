// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {Pool} from "@uniswap/v4-core/src/libraries/Pool.sol";
import {Access0x1Deposits} from "src/Access0x1Deposits.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {StrangerDepositsGapsBase, StrangerDepositsGapsLegHook} from "./utils/StrangerDepositsGaps.sol";

/// @title StrangerDepositsGapsLegsTest
/// @notice depositAny swaps on two pools the caller names. A stranger who names hostile pools (a hook that attacks from
///         inside the swap, a hook that charges the swapper more than the swap costs, a pool that does not exist, a pool
///         that cannot deliver) can hurt only himself: no one else's tokens, Permit2 allowance or approval move, nothing
///         stays in the contract, and no approval is left standing. Alice always has everything standing; Mallory is the
///         caller.
contract StrangerDepositsGapsLegsTest is StrangerDepositsGapsBase {
    using PoolIdLibrary for PoolKey;

    Currency internal tIn;
    StrangerDepositsGapsLegHook internal h; // the hostile hook of both legs below
    PoolKey internal hl0; // tIn with currency0, on the hostile hook
    PoolKey internal hl1; // tIn with currency1, on the hostile hook
    uint256 internal constant SHARES = 1e20;
    uint256 internal constant BUDGET = 5e22;

    function setUp() public {
        _depositsSetUp();
        tIn = Currency.wrap(address(t));
        _seedPool(key);
        _aliceLeavesEverythingStanding();
        t.mint(mallory, 1e24);
        vm.prank(mallory);
        t.approve(address(deposits), type(uint256).max);
        h = _legHook(alice);
        hl0 = _poolWithHook(tIn, currency0, address(h), 5e23, FEE);
        hl1 = _poolWithHook(tIn, currency1, address(h), 5e23, FEE);
        h.route(key, hl0, hl1, tIn);
    }

    struct Snap {
        uint256 a0;
        uint256 a1;
        uint256 aT;
        uint160 allowance;
        uint256 m;
        uint256 mShares;
    }

    function _snap() internal view returns (Snap memory s) {
        (s.a0, s.a1, s.aT) = _aliceBalances();
        s.allowance = _permit2Amount(alice);
        s.m = t.balanceOf(mallory);
        s.mShares = hook.balanceOf(mallory, _sid(key));
    }

    function _aliceWhole(Snap memory s) internal view {
        (uint256 b0, uint256 b1, uint256 bt) = _aliceBalances();
        assertEq(b0, s.a0, "Alice lost token0");
        assertEq(b1, s.a1, "Alice lost token1");
        assertEq(bt, s.aT, "Alice lost the input token");
        assertEq(_permit2Amount(alice), s.allowance, "Alice's Permit2 allowance moved");
        assertEq(t.allowance(alice, address(deposits)), type(uint256).max, "Alice's approval moved");
        assertEq(t.allowance(alice, address(permit2)), type(uint256).max, "Alice's Permit2 approval moved");
    }

    function _theftBalances() internal view {
        assertEq(_token(currency0).balanceOf(thief), 0, "the thief holds token0");
        assertEq(_token(currency1).balanceOf(thief), 0, "the thief holds token1");
        assertEq(t.balanceOf(thief), 0, "the thief holds the input token");
    }

    function _call(address who, PoolKey memory l0, PoolKey memory l1, uint256 maxIn)
        internal
        returns (bool ok, bytes memory ret)
    {
        vm.prank(who);
        (ok, ret) = address(deposits)
            .call(
                abi.encodeCall(Access0x1Deposits.depositAny, (hook, key, SHARES, tIn, maxIn, l0, l1, who, _approval()))
            );
    }

    // ── a leg hook that attacks from inside the swap (S1, S5, S6) ────────────────────────────

    /// @notice While the contract is mid-call (it holds Mallory's pulled budget, and the pool manager is unlocked), a
    ///         hook on a leg runs every route to Alice's tokens and to the contract's own, and calls every entry point of
    ///         the contract again. Nothing of Alice's moves; each nested call is refused with its exact error.
    function test_stranger_S6_aLegHookCannotReachAlicesFundsOrReenterTheContract() public {
        h.set(true, 0, 0);
        Snap memory s = _snap();
        (bool ok,) = _call(mallory, hl0, hl1, BUDGET);
        assertTrue(ok, "the deposit through the hostile legs failed");
        assertEq(h.swaps(), 2, "the hook did not see both legs (the test proves nothing)");
        assertEq(h.lastSender(), address(deposits), "the hook did not see the contract as the swapper");
        assertEq(h.hits(), 0, "a route to a bystander's or the contract's tokens went through");
        bytes memory guard = abi.encodeWithSignature("ReentrancyGuardReentrantCall()");
        for (uint256 i; i < 3; i++) {
            assertFalse(h.succeeded(i), "a nested entry point ran");
            assertEq(h.reasons(i), guard, "a nested entry point was refused for another reason");
        }
        assertFalse(h.succeeded(3), "the callback ran for the hook");
        assertEq(h.reasons(3), abi.encodeWithSelector(Access0x1Deposits.NotPoolManager.selector));
        assertEq(hook.balanceOf(mallory, _sid(key)) - s.mShares, SHARES, "the caller did not get exactly the shares");
        _aliceWhole(s);
        _theftBalances();
        _nothingStays();
        _noApprovalRemainsAny();
    }

    // ── a leg hook that charges more than the swap costs (S1, S7, S2) ─────────────────────────

    function _cost() internal returns (uint256 c0, uint256 c1) {
        hook.checkpoint(key);
        (c0, c1) = lens.cost(hook, key.toId(), SHARES);
    }

    /// @notice A hook on both legs takes `surcharge` more of the input on each swap, for itself. The caller pays it, up to
    ///         the budget the caller named and not a wei more; the shares are exactly the shares asked for; nobody else
    ///         pays anything and nothing stays at rest.
    function test_stranger_S1_aLegThatChargesMoreOnlyCostsTheCaller() public {
        uint256 surcharge = 1e21;
        h.set(false, surcharge, 0);
        (uint256 c0, uint256 c1) = _cost();
        Snap memory s = _snap();
        (bool ok,) = _call(mallory, hl0, hl1, BUDGET);
        assertTrue(ok, "the deposit failed");
        assertEq(h.swaps(), 2, "the hook did not see both legs (the test proves nothing)");
        assertEq(
            t.balanceOf(address(h)), 2 * surcharge, "the hook did not collect the surcharge (the test proves nothing)"
        );
        uint256 paid = s.m - t.balanceOf(mallory);
        assertGe(paid, c0 + c1 + 2 * surcharge, "the caller was not charged the surcharge");
        assertLe(paid, BUDGET, "the caller paid more than the budget");
        assertEq(hook.balanceOf(mallory, _sid(key)) - s.mShares, SHARES, "not exactly the shares asked for");
        _aliceWhole(s);
        _theftBalances();
        _nothingStays();
        _noApprovalRemainsAny();
    }

    /// @notice A surcharge larger than the whole budget cannot be paid: the contract holds only what the caller pulled
    ///         in, so the deposit reverts and everything is back where it was. The error is the input token refusing
    ///         to move more than the contract holds.
    function test_stranger_S1_aSurchargeAboveTheBudgetRevertsAndNothingMoves() public {
        h.set(false, 2 * BUDGET, 0);
        Snap memory s = _snap();
        (bool ok, bytes memory ret) = _call(mallory, hl0, hl1, BUDGET);
        assertFalse(ok, "the deposit went through");
        // The settle is a plain ERC-20 transfer from this contract's own balance: the token's arithmetic refuses it.
        assertEq(ret, abi.encodeWithSignature("Panic(uint256)", 0x11), "refused for another reason");
        assertEq(t.balanceOf(mallory), s.m, "the caller lost tokens in a refused call");
        assertEq(t.balanceOf(address(h)), 0, "the hook kept a surcharge from a refused call");
        assertEq(hook.balanceOf(mallory, _sid(key)), s.mShares, "shares came from a refused call");
        _aliceWhole(s);
        _nothingStays();
    }

    /// @notice Over every surcharge up to far beyond the budget: either the deposit reverts and nothing moved, or it
    ///         goes through and the caller paid the surcharge twice plus the cost and no more than the budget. In both
    ///         cases Alice is untouched, the thief holds nothing, nothing stays, and no approval is left.
    function testFuzz_stranger_S1_aHostileLegNeverCostsMoreThanTheCallersBudget(uint256 surcharge) public {
        surcharge = bound(surcharge, 0, 3e22);
        h.set(false, surcharge, 0);
        (uint256 c0, uint256 c1) = _cost();
        Snap memory s = _snap();
        (bool ok,) = _call(mallory, hl0, hl1, BUDGET);
        uint256 paid = s.m - t.balanceOf(mallory);
        if (ok) {
            assertGe(paid, c0 + c1 + 2 * surcharge, "the surcharge was not charged to the caller");
            assertLe(paid, BUDGET, "the caller paid more than the budget");
            assertEq(t.balanceOf(address(h)), 2 * surcharge, "the surcharge went elsewhere");
            assertEq(hook.balanceOf(mallory, _sid(key)) - s.mShares, SHARES, "not exactly the shares asked for");
        } else {
            assertEq(paid, 0, "the caller lost tokens in a refused call");
            assertEq(t.balanceOf(address(h)), 0, "the hook kept a surcharge from a refused call");
            assertEq(hook.balanceOf(mallory, _sid(key)), s.mShares, "shares came from a refused call");
        }
        _aliceWhole(s);
        _theftBalances();
        _nothingStays();
        _noApprovalRemainsAny();
    }

    // ── legs that do not exist, cannot deliver, or deliver the wrong thing (S2, S7) ───────────

    function _sorted(Currency a, Currency b, uint24 fee) internal pure returns (PoolKey memory k) {
        (Currency c0, Currency c1) = Currency.unwrap(a) < Currency.unwrap(b) ? (a, b) : (b, a);
        k = PoolKey(c0, c1, fee, 60, IHooks(address(0)));
    }

    function _refused(PoolKey memory l0, PoolKey memory l1, bytes memory err) internal {
        Snap memory s = _snap();
        (bool ok, bytes memory ret) = _call(mallory, l0, l1, BUDGET);
        assertFalse(ok, "the deposit went through");
        assertEq(ret, err, "refused for another reason");
        assertEq(t.balanceOf(mallory), s.m, "the caller lost tokens in a refused call");
        assertEq(hook.balanceOf(mallory, _sid(key)), s.mShares, "shares came from a refused call");
        _aliceWhole(s);
        _theftBalances();
        _nothingStays();
        _noApprovalRemainsAny();
    }

    /// @notice A leg that names a pool that was never created, in either place, is refused by the pool manager before
    ///         anything is bought; an all-zero leg is refused as not holding the input token. Mallory keeps everything.
    function test_stranger_S2_aLegThatNamesNoPoolIsRefused() public {
        PoolKey memory ghost = _sorted(tIn, currency0, 500);
        bytes memory noPool = abi.encodeWithSelector(Pool.PoolNotInitialized.selector);
        _refused(ghost, hl1, noPool); // the first leg
        PoolKey memory ghost1 = _sorted(tIn, currency1, 500);
        _refused(hl0, ghost1, noPool); // the second leg, after the first was bought
        PoolKey memory empty;
        _refused(empty, hl1, abi.encodeWithSelector(Access0x1Deposits.NotALeg.selector, tIn));
    }

    /// @notice A leg whose pool has no liquidity delivers nothing, and one with too little delivers part: both are
    ///         refused with what arrived and what was needed, and nothing moves.
    function test_stranger_S2_aLegThatCannotDeliverIsRefusedWithWhatItDelivered() public {
        (uint256 c0,) = _cost();
        PoolKey memory dry = _poolWithHook(tIn, currency0, address(0), 0, 500);
        _refused(dry, hl1, abi.encodeWithSelector(Access0x1Deposits.ShortOutput.selector, currency0, uint256(0), c0));
        PoolKey memory thin = _poolWithHook(tIn, currency0, address(0), 1e18, 600);
        Snap memory s = _snap();
        (bool ok, bytes memory ret) = _call(mallory, thin, hl1, BUDGET);
        assertFalse(ok, "the deposit went through");
        assertEq(bytes4(ret), Access0x1Deposits.ShortOutput.selector, "refused for another reason");
        (Currency token, uint256 got, uint256 needed) = abi.decode(_tail(ret), (Currency, uint256, uint256));
        assertEq(Currency.unwrap(token), Currency.unwrap(currency0), "wrong token named");
        assertEq(needed, c0, "wrong need named");
        assertTrue(got > 0 && got < needed, "the leg did not deliver part of it");
        assertEq(t.balanceOf(mallory), s.m, "the caller lost tokens in a refused call");
        _aliceWhole(s);
        _nothingStays();
    }

    function _tail(bytes memory data) internal pure returns (bytes memory out) {
        out = new bytes(data.length - 4);
        for (uint256 i; i < out.length; i++) {
            out[i] = data[i + 4];
        }
    }

    /// @notice A leg that delivers a token that is not the pool's currency does not buy the shares: the contract has none
    ///         of the currency the hook asks for, and the deposit reverts with nothing moved and nothing left behind.
    function test_stranger_S2_aLegThatDeliversTheWrongTokenBuysNothing() public {
        MockERC20 other = new MockERC20("Other", "OTH", 18);
        PoolKey memory wrong = _poolWithHook(tIn, Currency.wrap(address(other)), address(0), 1e24, 700);
        Snap memory s = _snap();
        // The revert must come after both legs were bought, at the hook's pull: the hook is reached.
        vm.expectCall(address(hook), abi.encodeWithSelector(Access0x1V4Hook.deposit.selector), 1);
        (bool ok, bytes memory ret) = _call(mallory, wrong, hl1, BUDGET);
        assertFalse(ok, "the deposit went through");
        assertEq(ret, abi.encodeWithSignature("Panic(uint256)", 0x11), "refused for another reason");
        assertEq(other.balanceOf(address(deposits)), 0, "the wrong token stayed in the contract");
        assertEq(t.balanceOf(mallory), s.m, "the caller lost tokens in a refused call");
        _aliceWhole(s);
        _nothingStays();
    }

    // ── the real hook's own pool as a leg, native input, and a leg that pays part of the input ─

    /// @notice A leg may name a pool of the real hook itself (here the very pool being bought into). The swap moves that
    ///         pool's price, so the shares then cost more than the cost fixed before the swap; the contract approves the
    ///         hook for that fixed cost and no more, so the hook's pull fails and the whole deposit reverts. The caller is
    ///         whole, Alice is untouched, nothing stays and nothing is approved.
    function test_stranger_S2_aLegOnTheHooksOwnPoolCannotRaiseWhatTheSharesCost() public {
        _token(currency0).mint(mallory, 1e24);
        vm.prank(mallory);
        _token(currency0).approve(address(deposits), type(uint256).max);
        _cost();
        Snap memory s = _snap();
        uint256 before = _token(currency0).balanceOf(mallory);
        // Both the swap on the hook's own pool and the hook's pull happen: the refusal is the pull exceeding the approval.
        vm.expectCall(address(manager), abi.encodeWithSelector(manager.swap.selector), 1);
        vm.expectCall(address(hook), abi.encodeWithSelector(Access0x1V4Hook.deposit.selector), 1);
        vm.prank(mallory);
        (bool ok, bytes memory ret) = address(deposits)
            .call(
                abi.encodeCall(
                    Access0x1Deposits.depositAny, (hook, key, SHARES, currency0, BUDGET, hl0, key, mallory, _approval())
                )
            );
        assertFalse(ok, "the shares were bought through the hook's own pool at a cost above the approval");
        assertEq(ret, abi.encodeWithSignature("Panic(uint256)", 0x11), "refused for another reason");
        assertEq(_token(currency0).balanceOf(mallory), before, "the caller lost tokens in a refused call");
        assertEq(hook.balanceOf(mallory, _sid(key)), s.mShares, "shares came from a refused call");
        _aliceWhole(s);
        _theftBalances();
        _nothingStays();
        _noApprovalRemainsAny();
    }

    /// @notice The same with native ETH as the input: a leg on the ETH pool whose hook takes a surcharge in ETH. The
    ///         caller's loss is within the ETH he sent; Alice's ETH and tokens are untouched; no ETH stays.
    function test_stranger_S7_nativeInputThroughAHostileLegCostsOnlyTheCaller() public {
        _seedNativePool();
        PoolKey memory hn = _poolWithHook(Currency.wrap(address(0)), currency1, address(h), 5e23, FEE);
        h.route(keyN, hn, hn, Currency.wrap(address(0)));
        h.set(false, 1e21, 0);
        vm.deal(mallory, 1e24);
        vm.deal(alice, 1000 ether);
        hook.checkpoint(keyN);
        (uint256 n0, uint256 n1) = lens.cost(hook, keyN.toId(), SHARES);
        uint256 aliceEth = alice.balance;
        uint256 had = mallory.balance;
        uint256 shares = hook.balanceOf(mallory, _sid(keyN));
        vm.prank(mallory);
        deposits.depositAny{value: 1e22}(
            hook, keyN, SHARES, Currency.wrap(address(0)), 1e22, hn, hn, mallory, _approval()
        );
        assertEq(h.swaps(), 1, "the hook did not see the leg (the test proves nothing)");
        assertEq(address(h).balance, 1e21, "the hook did not collect the surcharge (the test proves nothing)");
        uint256 paid = had - mallory.balance;
        assertGe(paid, n0 + n1 + 1e21, "the caller was not charged the surcharge");
        assertLe(paid, 1e22, "the caller paid more than he sent");
        assertEq(hook.balanceOf(mallory, _sid(keyN)) - shares, SHARES, "not exactly the shares asked for");
        assertEq(alice.balance, aliceEth, "Alice lost ETH");
        _nothingStays();
        _noApprovalRemainsAny();
    }

    /// @notice A leg whose hook pays part of the input for the swapper: the caller is refunded the difference, the
    ///         contract keeps nothing, and the shares are exactly the shares asked for.
    function test_stranger_S7_aLegThatPaysPartOfTheInputLeavesNothingAtRest() public {
        t.mint(address(h), 1e22);
        uint256 subsidy = 1e18; // below what each swap needs, so the swapper still owes the rest
        h.set(false, 0, subsidy);
        (uint256 c0, uint256 c1) = _cost();
        Snap memory s = _snap();
        (bool ok,) = _call(mallory, hl0, hl1, BUDGET);
        assertTrue(ok, "the deposit failed");
        assertEq(t.balanceOf(address(h)), 1e22 - 2 * subsidy, "the hook did not pay (the test proves nothing)");
        uint256 paid = s.m - t.balanceOf(mallory);
        assertGe(paid + 2 * subsidy, c0 + c1, "the shares were bought for less than they cost");
        assertLt(paid, c0 + c1, "the caller paid for what the hook paid");
        assertEq(hook.balanceOf(mallory, _sid(key)) - s.mShares, SHARES, "not exactly the shares asked for");
        _aliceWhole(s);
        _theftBalances();
        _nothingStays();
        _noApprovalRemainsAny();
    }
}
