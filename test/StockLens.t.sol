// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Store} from "../src/libraries/Store.sol";
import {StockDoor} from "../src/helpers/StockDoor.sol";
import {StockGate, IChainlinkFeed} from "../src/helpers/StockGate.sol";
import {StockLens} from "../src/helpers/StockLens.sol";
import {MockFeed, MockStock, PausingStock} from "./mocks/StockMocks.sol";

/// THE LENS, from the outside: it must show what the token and the gate say, show a position as what an exit pays,
/// never count a dollar as shares of a stock, and never revert because a token's read does.
contract StockLensTest is Fixture {
    StockGate gate;
    StockLens lens;
    address safe = makeAddr("safe");
    PausingStock nvda;
    MockERC20 usdg;
    MockFeed fNvda;
    MockFeed fUsdg;
    PoolKey pkey;
    uint256 shareId;
    bool stockIs0;

    function setUp() public override {
        super.setUp();
        gate = new StockGate(safe, 0, new StockDoor(hook), 3600, 2500, 200);
        sources.approve(address(gate));
        lens = new StockLens(gate);
        nvda = new PausingStock("NVIDIA", "NVDA");
        usdg = new MockERC20("Global Dollar", "USDG", 6);
        fNvda = new MockFeed();
        fUsdg = new MockFeed();
        fNvda.set(180e8, NOW);
        fUsdg.set(1e8, NOW - 100);
        vm.startPrank(safe);
        gate.addCoin(c(nvda), IChainlinkFeed(address(fNvda)), 4 hours);
        gate.addCoin(c(usdg), IChainlinkFeed(address(fUsdg)), 0);
        vm.stopPrank();

        stockIs0 = address(nvda) < address(usdg);
        pkey = stockIs0
            ? PoolKey(c(nvda), c(usdg), FEE, SPACING, IHooks(address(hook)))
            : PoolKey(c(usdg), c(nvda), FEE, SPACING, IHooks(address(hook)));
        shareId = uint256(PoolId.unwrap(pkey.toId()));
        Store.Settings memory s = _settings();
        s.source = address(gate);
        _openPool(pkey, s, 1200);
        address[2] memory people = [alice, bob];
        for (uint256 i; i < 2; ++i) {
            nvda.mint(people[i], 1e30);
            usdg.mint(people[i], 1e30);
            vm.startPrank(people[i]);
            nvda.approve(address(hook), type(uint256).max);
            usdg.approve(address(hook), type(uint256).max);
            vm.stopPrank();
        }
        vm.prank(alice);
        hook.join(pkey, 3e15, type(uint256).max, type(uint256).max, alice, block.timestamp);
        vm.prank(bob);
        hook.join(pkey, 1e15, type(uint256).max, type(uint256).max, bob, block.timestamp);
    }

    function c(MockERC20 t) internal pure returns (Currency) {
        return Currency.wrap(address(t));
    }

    function _stockSide(StockLens.Position memory p)
        internal
        view
        returns (uint256 amount, uint256 underlying, uint256 dollarUnderlying)
    {
        return stockIs0 ? (p.amount0, p.underlying0, p.underlying1) : (p.amount1, p.underlying1, p.underlying0);
    }

    /// What the lens says a holder's shares pay is what the hook's exit pays, to the unit, for each of two holders.
    function test_position_isWhatAnExitPays_forEachHolder() public {
        address[2] memory people = [bob, alice];
        for (uint256 i; i < 2; ++i) {
            StockLens.Position memory p = lens.position(pkey, people[i]);
            assertEq(p.shares, hook.balanceOf(people[i], shareId));
            assertGt(p.amount0, 0);
            assertGt(p.amount1, 0);
            vm.prank(people[i]);
            (uint256 out0, uint256 out1) = hook.exit(pkey, p.shares, 0, 0, people[i], block.timestamp);
            assertEq(p.amount0, out0, "the lens and the exit disagree on currency0");
            assertEq(p.amount1, out1, "the lens and the exit disagree on currency1");
        }
    }

    function testFuzz_position_isWhatAnExitPays(uint256 shares) public {
        shares = bound(shares, 1e9, 1e24);
        address dave = makeAddr("dave");
        nvda.mint(dave, 1e36);
        usdg.mint(dave, 1e36);
        vm.startPrank(dave);
        nvda.approve(address(hook), type(uint256).max);
        usdg.approve(address(hook), type(uint256).max);
        hook.join(pkey, shares, type(uint256).max, type(uint256).max, dave, block.timestamp);
        StockLens.Position memory p = lens.position(pkey, dave);
        (uint256 out0, uint256 out1) = hook.exit(pkey, shares, 0, 0, dave, block.timestamp);
        vm.stopPrank();
        assertEq(p.amount0, out0);
        assertEq(p.amount1, out1);
    }

    /// One NVDA token stands for 1.000775159164630595 shares (the multiplier read on the real token on 2026-11-20): the
    /// position's stock amount in underlying shares is the amount times that, and the dollar is never counted in shares.
    function test_position_showsTheStockInUnderlyingShares_andNeverTheDollar() public {
        nvda.setMultipliers(1000775159164630595, 1000775159164630595);
        StockLens.Position memory p = lens.position(pkey, alice);
        (uint256 amount, uint256 underlying, uint256 dollarUnderlying) = _stockSide(p);
        assertEq(underlying, amount * 1000775159164630595 / 1e18);
        assertGt(underlying, amount);
        assertEq(dollarUnderlying, 0, "a dollar was counted as shares of a stock");
        assertTrue(p.priced);
        nvda.setMultipliers(2e18, 2e18); // after a two-for-one split
        (amount, underlying,) = _stockSide(lens.position(pkey, alice));
        assertEq(underlying, amount * 2);
    }

    /// The same with the stock on the other side of its pool: a stock as currency1 is shown in underlying shares too.
    function test_position_showsTheStockInUnderlyingShares_onEitherSideOfThePool() public {
        // a second stock, placed so that it sits on the other side of the dollar from NVDA
        address at = stockIs0 ? address(uint160(type(uint160).max - 99)) : address(uint160(0x10000));
        deployCodeTo("StockMocks.sol:PausingStock", abi.encode("Other", "OTH"), at);
        PausingStock other = PausingStock(at);
        MockFeed fOther = new MockFeed();
        fOther.set(90e8, NOW);
        vm.prank(safe);
        gate.addCoin(c(other), IChainlinkFeed(address(fOther)), 4 hours);
        PoolKey memory k = stockIs0
            ? PoolKey(c(usdg), c(other), FEE, SPACING, IHooks(address(hook)))
            : PoolKey(c(other), c(usdg), FEE, SPACING, IHooks(address(hook)));
        Store.Settings memory s = _settings();
        s.source = address(gate);
        _openPool(k, s, 1200);
        other.mint(alice, 1e30);
        vm.startPrank(alice);
        other.approve(address(hook), type(uint256).max);
        hook.join(k, 1e15, type(uint256).max, type(uint256).max, alice, block.timestamp);
        vm.stopPrank();
        other.setMultipliers(2e18, 2e18);
        StockLens.Position memory p = lens.position(k, alice);
        (uint256 amount, uint256 underlying, uint256 dollarUnderlying) =
            stockIs0 ? (p.amount1, p.underlying1, p.underlying0) : (p.amount0, p.underlying0, p.underlying1);
        assertGt(amount, 0);
        assertEq(underlying, amount * 2);
        assertEq(dollarUnderlying, 0, "a dollar was counted as shares of a stock");
    }

    function test_coin_showsAScheduledMultiplierChangeAndItsDate_untilItApplies() public {
        nvda.setMultipliers(1e18, 2e18);
        nvda.setEffectiveAt(NOW + 3 days);
        StockLens.CoinView memory v = lens.coin(c(nvda));
        assertEq(v.multiplier, 1e18);
        assertEq(v.newMultiplier, 2e18);
        assertEq(v.effectiveAt, NOW + 3 days);
        assertTrue(v.changePending);
        vm.warp(NOW + 3 days - 1);
        assertTrue(lens.coin(c(nvda)).changePending);
        vm.warp(NOW + 3 days);
        assertFalse(lens.coin(c(nvda)).changePending, "a change that has applied still shows as pending");
        assertEq(lens.coin(c(nvda)).effectiveAt, NOW + 3 days);
    }

    /// The issuer's two pauses are two different things and are shown apart: the oracle pause (no price) and the
    /// token pause (transfers stop, so an exit that pays the token waits).
    function test_coin_showsTheOraclePauseAndTheTokenPause_apart() public {
        StockLens.CoinView memory v = lens.coin(c(nvda));
        assertFalse(v.oraclePaused);
        assertFalse(v.tokenPaused);
        nvda.setPaused(true);
        v = lens.coin(c(nvda));
        assertTrue(v.oraclePaused);
        assertFalse(v.tokenPaused);
        assertFalse(lens.position(pkey, alice).priced, "an oracle pause still shows a price");
        nvda.setPaused(false);
        nvda.setTransfersPaused(true);
        v = lens.coin(c(nvda));
        assertFalse(v.oraclePaused);
        assertTrue(v.tokenPaused);
        assertTrue(lens.position(pkey, alice).priced);
    }

    function test_coin_showsTheFeedItsAnswerItsAgeAndThePrintLimit() public {
        StockLens.CoinView memory v = lens.coin(c(nvda));
        assertTrue(v.listed);
        assertTrue(v.stock);
        assertEq(v.feed, address(fNvda));
        assertEq(v.feedDecimals, 8);
        assertEq(v.usd, 180e8);
        assertEq(v.printAge, 0);
        assertEq(v.maxPrint, 4 hours);
        vm.warp(NOW + 4 hours + 1);
        assertEq(lens.coin(c(nvda)).printAge, 4 hours + 1);
        assertFalse(lens.position(pkey, alice).priced, "a print past its limit shows as priced");

        v = lens.coin(c(usdg));
        assertTrue(v.listed);
        assertFalse(v.stock);
        assertEq(v.usd, 1e8);
        assertEq(v.printAge, 4 hours + 101);
        assertEq(v.maxPrint, 0);
        assertEq(v.multiplier, 0);
        assertFalse(v.changePending);

        v = lens.coin(Currency.wrap(address(0xBEEF)));
        assertFalse(v.listed);
        assertEq(v.usd, 0);
        v = lens.coin(Currency.wrap(address(0)));
        assertFalse(v.listed);
    }

    /// A token whose reads revert, or burn all the gas they are given, shows as zeros: the view never reverts and
    /// never spends more than its cap on a read.
    function test_coin_aTokenWhoseReadsFailOrBurnGas_showsZeros_andTheViewAnswers() public {
        MockStock odd = new MockStock("Odd", "ODD");
        odd.setPaused(true);
        odd.setEffectiveAt(NOW + 1 days);
        odd.setMode(1);
        StockLens.CoinView memory v = lens.coin(c(odd));
        assertFalse(v.oraclePaused);
        assertEq(v.effectiveAt, 0);
        assertEq(v.multiplier, 0);
        odd.setMode(2);
        uint256 before = gasleft();
        v = lens.coin{gas: 400_000}(c(odd));
        assertLt(before - gasleft(), 400_000);
        assertFalse(v.oraclePaused);
        odd.setMode(0);
        v = lens.coin(c(odd));
        assertTrue(v.oraclePaused);
        assertEq(v.effectiveAt, NOW + 1 days);
        assertTrue(v.changePending);
    }

    /// A token whose reads succeed but answer less than a word (no bytes, or 31) shows as zeros: none of its bytes is
    /// shown as the pause flag or a change's date.
    function test_coin_aTokenWhoseReadsAnswerShort_showsZeros() public {
        MockStock odd = new MockStock("Odd", "ODD");
        odd.setPaused(true);
        odd.setEffectiveAt(NOW + 1 days);
        for (uint8 mode = 4; mode <= 5; ++mode) {
            odd.setMode(mode);
            StockLens.CoinView memory v = lens.coin(c(odd));
            assertFalse(v.oraclePaused);
            assertEq(v.effectiveAt, 0);
            assertFalse(v.changePending);
        }
    }

    function test_position_ofSomeoneWithNoShares_isZero_withTheCoinsStillShown() public view {
        StockLens.Position memory p = lens.position(pkey, stranger);
        assertEq(p.shares, 0);
        assertEq(p.amount0 + p.amount1 + p.underlying0 + p.underlying1, 0);
        assertGt(p.supply, 0);
        assertTrue(p.coin0.listed && p.coin1.listed);
    }
}
