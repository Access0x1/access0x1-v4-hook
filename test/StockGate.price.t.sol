// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {StockDoor} from "../src/helpers/StockDoor.sol";
import {StockGate, IChainlinkFeed} from "../src/helpers/StockGate.sol";
import {ChainlinkSource, IAggregator} from "../src/price/ChainlinkSource.sol";
import {MockFeed, MockStock, CheapFeed} from "./mocks/StockMocks.sol";

/// THE STOCK PRICE KIND (plan 08 part P), from the outside: the same price as ChainlinkSource whenever nothing guards it,
/// and NO PRICE for each guard: a paused oracle, a multiplier change near (before or after), a feed older than a change
/// that applied, and a jump from the round before. A token read that reverts counts as clear; a starved call never
/// answers with a price that a guard would have held back.
contract StockGatePriceTest is Fixture {
    StockGate gate;
    ChainlinkSource plain;
    address safe = makeAddr("safe");

    MockStock tsla;
    MockStock nvda;
    MockERC20 usdg;
    MockFeed fTsla;
    MockFeed fNvda;
    MockFeed fUsdg;

    uint256 constant WINDOW = 3600;
    uint256 constant JUMP = 2500;
    uint256 constant BAND = 200;

    function setUp() public override {
        super.setUp();
        StockDoor door = new StockDoor(hook);
        gate = new StockGate(safe, 0, door, WINDOW, JUMP, BAND);
        plain = new ChainlinkSource(safe, 0, IAggregator(address(0)));

        tsla = new MockStock("Tesla", "TSLA");
        nvda = new MockStock("NVIDIA", "NVDA");
        usdg = new MockERC20("Global Dollar", "USDG", 6);
        fTsla = new MockFeed();
        fNvda = new MockFeed();
        fUsdg = new MockFeed();
        fTsla.set(400e8, NOW);
        fNvda.set(180e8, NOW);
        fUsdg.set(1e8, NOW);
        _add(c(tsla), fTsla);
        _add(c(nvda), fNvda);
        _add(c(usdg), fUsdg);
    }

    function c(MockERC20 t) internal pure returns (Currency) {
        return Currency.wrap(address(t));
    }

    function _add(Currency coin, MockFeed feed) internal {
        vm.startPrank(safe);
        gate.addCoin(coin, IChainlinkFeed(address(feed)));
        plain.addCoin(coin, IAggregator(address(feed)));
        vm.stopPrank();
    }

    function _priced(Currency a, Currency b) internal view returns (bool) {
        (uint160 p,) = gate.price(a, b);
        return p != 0;
    }

    function _sameAsPlain(Currency a, Currency b) internal view {
        (uint160 p, uint256 atP) = gate.price(a, b);
        (uint160 q, uint256 bt) = plain.price(a, b);
        assertGt(p, 0);
        assertEq(p, q);
        assertEq(atP, bt);
    }

    // ---- the tables ----

    function test_addCoin_marksATokenThatAnswersBothReadsAsAStock_andNoOtherCoin() public view {
        (,,, bool stockT,) = gate.coins(c(tsla));
        (,,, bool stockU,) = gate.coins(c(usdg));
        assertTrue(stockT);
        assertFalse(stockU);
    }

    function test_addCoin_isTheOwnersOnly_addOnly_andRefusesABadFeed() public {
        MockERC20 other = new MockERC20("Other", "OTH", 18);
        MockFeed f = new MockFeed();
        f.set(1e8, NOW);
        vm.expectRevert(StockGate.NotOwner.selector);
        gate.addCoin(c(other), IChainlinkFeed(address(f)));

        vm.startPrank(safe);
        vm.expectRevert(StockGate.AlreadyAdded.selector);
        gate.addCoin(c(tsla), IChainlinkFeed(address(f)));

        MockFeed zero = new MockFeed();
        zero.set(0, NOW);
        vm.expectRevert(StockGate.BadFeed.selector);
        gate.addCoin(c(other), IChainlinkFeed(address(zero)));

        MockFeed future = new MockFeed();
        future.set(1e8, NOW + 1);
        vm.expectRevert(StockGate.BadFeed.selector);
        gate.addCoin(c(other), IChainlinkFeed(address(future)));

        MockFeed wide = new MockFeed();
        wide.set(1e8, NOW);
        wide.setDecimals(19);
        vm.expectRevert(StockGate.BadFeed.selector);
        gate.addCoin(c(other), IChainlinkFeed(address(wide)));
        vm.stopPrank();
    }

    function test_aCoin_countsOnlyAfterThePublicWait() public {
        StockGate slow = new StockGate(safe, 1 days, new StockDoor(hook), WINDOW, JUMP, BAND);
        vm.startPrank(safe);
        slow.addCoin(c(tsla), IChainlinkFeed(address(fTsla)));
        slow.addCoin(c(usdg), IChainlinkFeed(address(fUsdg)));
        vm.stopPrank();
        (uint160 p,) = slow.price(c(tsla), c(usdg));
        assertEq(p, 0);
        vm.warp(NOW + 1 days);
        fTsla.set(400e8, NOW + 1 days);
        fUsdg.set(1e8, NOW + 1 days);
        (p,) = slow.price(c(tsla), c(usdg));
        assertGt(p, 0);
    }

    function test_constructor_refusesSettingsOutOfBounds() public {
        StockDoor door = new StockDoor(hook);
        vm.expectRevert(StockGate.NotOwner.selector);
        new StockGate(address(0), 0, door, WINDOW, JUMP, BAND);
        vm.expectRevert(StockGate.BadSetting.selector);
        new StockGate(safe, 0, door, 1 days + 1, JUMP, BAND);
        vm.expectRevert(StockGate.BadSetting.selector);
        new StockGate(safe, 0, door, WINDOW, 0, BAND);
        vm.expectRevert(StockGate.BadSetting.selector);
        new StockGate(safe, 0, door, WINDOW, JUMP, 1001);
        vm.expectRevert(StockGate.BadSetting.selector);
        new StockGate(safe, uint256(type(uint32).max) + 1, door, WINDOW, JUMP, BAND);
    }

    function test_isApproved_onlyItself() public view {
        assertTrue(gate.isApproved(address(gate)));
        assertFalse(gate.isApproved(address(plain)));
    }

    // ---- the price ----

    function test_price_isChainlinkSourcesPrice_whenNothingGuardsIt() public view {
        _sameAsPlain(c(tsla), c(usdg));
        _sameAsPlain(c(usdg), c(nvda));
        _sameAsPlain(c(tsla), c(nvda));
    }

    function testFuzz_price_isChainlinkSourcesPrice(int256 a, int256 b) public {
        a = int256(bound(a, 1, 1e15));
        b = int256(bound(b, 1, 1e15));
        fTsla.set(a, NOW);
        fUsdg.set(b, NOW);
        // a move this large is a jump: compare without the guard by writing each value twice
        fTsla.set(a, NOW);
        fUsdg.set(b, NOW);
        (uint160 p, uint256 atP) = gate.price(c(tsla), c(usdg));
        (uint160 q, uint256 bt) = plain.price(c(tsla), c(usdg));
        assertEq(p, q);
        assertEq(atP, bt);
    }

    function test_price_whileTheOracleIsPaused_isNoPrice() public {
        tsla.setPaused(true);
        assertFalse(_priced(c(tsla), c(usdg)));
        assertFalse(_priced(c(usdg), c(tsla)));
        tsla.setPaused(false);
        _sameAsPlain(c(tsla), c(usdg));
    }

    function test_price_withinTheWindowBeforeAChange_isNoPrice() public {
        tsla.setEffectiveAt(NOW + WINDOW);
        assertFalse(_priced(c(tsla), c(usdg)));
        tsla.setEffectiveAt(NOW + WINDOW + 1);
        _sameAsPlain(c(tsla), c(usdg));
    }

    function test_price_withinTheWindowAfterAChange_isNoPrice_evenIfTheFeedPublished() public {
        vm.warp(NOW + 10 days);
        fTsla.set(400e8, NOW + 10 days);
        fUsdg.set(1e8, NOW + 10 days);
        tsla.setEffectiveAt(NOW + 10 days - WINDOW);
        assertFalse(_priced(c(tsla), c(usdg)));
        tsla.setEffectiveAt(NOW + 10 days - WINDOW - 1);
        _sameAsPlain(c(tsla), c(usdg));
    }

    /// The change applied two hours ago; the feed's last answer is from before it, so it still carries the old
    /// multiplier. No window limits this: no price until the feed publishes again.
    function test_price_aFeedOlderThanAChangeThatApplied_isNoPrice_untilItPublishes() public {
        vm.warp(NOW + 2 hours);
        tsla.setEffectiveAt(NOW + 1);
        assertFalse(_priced(c(tsla), c(usdg)));
        fTsla.set(400e8, NOW + 2 hours);
        _sameAsPlain(c(tsla), c(usdg));
    }

    function test_price_aJumpFromTheRoundBefore_isNoPrice_andTheNextSmallMovePrices() public {
        fTsla.set(520e8, NOW); // +30%
        assertFalse(_priced(c(tsla), c(usdg)));
        fTsla.set(530e8, NOW); // +1.9% from the round before
        _sameAsPlain(c(tsla), c(usdg));
        fUsdg.set(0.7e8, NOW); // -30% on the dollar leg
        assertFalse(_priced(c(tsla), c(usdg)));
        fUsdg.set(0.76e8, NOW); // +8.6% from the round before
        _sameAsPlain(c(tsla), c(usdg));
    }

    function test_price_aJumpOfExactlyTheLimit_stillPrices() public {
        fTsla.set(500e8, NOW); // +25.00%
        _sameAsPlain(c(tsla), c(usdg));
    }

    function test_price_aTokenReadThatReverts_countsAsClear() public {
        tsla.setPaused(true);
        tsla.setMode(1);
        _sameAsPlain(c(tsla), c(usdg));
    }

    function test_price_zeroOrFutureAnswers_areNoPrice() public {
        fTsla.set(0, NOW);
        assertFalse(_priced(c(tsla), c(usdg)));
        fTsla.set(400e8, NOW + 1);
        assertFalse(_priced(c(tsla), c(usdg)));
    }

    function test_price_ofAnUnknownCoin_isNoPrice() public view {
        assertFalse(_priced(Currency.wrap(address(0xBEEF)), c(usdg)));
    }

    /// The guard cannot be skipped by giving the call too little gas: with the oracle paused, no gas limit makes the
    /// price answer a price. (A read is made only when its full gas is there; otherwise the answer is "no price".)
    function test_price_aStarvedCall_neverAnswersWithAPriceTheGuardHeldBack() public {
        tsla.setPaused(true);
        nvda.setPaused(true);
        for (uint256 g = 5_000; g <= 400_000; g += 1_000) {
            (bool ok, bytes memory out) =
                address(gate).staticcall{gas: g}(abi.encodeCall(gate.price, (c(tsla), c(nvda))));
            if (ok) {
                (uint160 p,) = abi.decode(out, (uint160, uint256));
                assertEq(p, 0, "a starved call priced a paused stock");
            }
        }
    }

    /// A stock whose read burns every bit of gas it is given is a read that failed: it counts as clear, the price
    /// still answers, and the read cannot eat the hook's whole budget (it is capped).
    /// A paused stock whose read reverts (cheaply, handing the gas back) when it is given less than it needs, priced
    /// with the cheapest feeds there can be, so almost nothing is left to do after the read: a caller who picks the gas
    /// so that the read gets too little must still get no price. StockGate makes a read only when it can give the full
    /// TOKEN_READ_GAS, so the token always sees the same budget whatever gas the caller chose.
    function test_price_aReadThatNeedsMoreGasThanTheCallerLeft_neverPricesAPausedStock() public {
        StockGate g = new StockGate(safe, 0, new StockDoor(hook), WINDOW, JUMP, BAND);
        MockStock odd = new MockStock("Odd", "ODD");
        vm.startPrank(safe);
        g.addCoin(c(odd), IChainlinkFeed(address(new CheapFeed(400e8, NOW))));
        g.addCoin(c(usdg), IChainlinkFeed(address(new CheapFeed(1e8, NOW))));
        vm.stopPrank();
        (uint160 open,) = g.price(c(odd), c(usdg));
        assertGt(open, 0, "priced before the pause");
        odd.setPaused(true);
        odd.setMode(3);
        odd.setNeed(36_000); // under TOKEN_READ_GAS: with the full budget the read answers "paused"
        for (uint256 gas = 20_000; gas <= 120_000; gas += 50) {
            (bool ok, bytes memory out) = address(g).staticcall{gas: gas}(abi.encodeCall(g.price, (c(odd), c(usdg))));
            if (ok) {
                (uint160 p,) = abi.decode(out, (uint160, uint256));
                assertEq(p, 0, "the caller's gas chose the answer");
            }
        }
        // and with plenty of gas the read answers, so the guard holds the price back
        (uint160 held,) = g.price(c(odd), c(usdg));
        assertEq(held, 0);
    }

    function test_price_aGreedyTokenRead_isCapped_andTheHooksBudgetIsEnough() public {
        tsla.setMode(2);
        uint256 before = gasleft();
        (uint160 p,) = gate.price{gas: 150_000}(c(tsla), c(usdg));
        uint256 used = before - gasleft();
        assertGt(p, 0);
        assertLt(used, 150_000);
    }

    // ---- the Chainlink minimum ----

    function test_minOut_isTheFeedPriceLessTheBand_inTheOutTokensUnits() public view {
        // 1 TSLA at $400 is 400 USDG (6 decimals), less 2%
        assertEq(gate.minOut(c(tsla), c(usdg), 1e18, 3600), 392e6);
        // 400 USDG is 1 TSLA at $400, less 2%
        assertEq(gate.minOut(c(usdg), c(tsla), 400e6, 3600), 0.98e18);
        // 1 TSLA is 400/180 NVDA, less 2%
        assertEq(gate.minOut(c(tsla), c(nvda), 1e18, 3600), uint256(1e18) * 400 / 180 * 98 / 100);
    }

    function test_minOut_refusesAStaleOrGuardedPrice() public {
        vm.warp(NOW + 3601);
        vm.expectRevert(StockGate.NoPrice.selector);
        gate.minOut(c(tsla), c(usdg), 1e18, 3600);
        vm.warp(NOW);
        tsla.setPaused(true);
        vm.expectRevert(StockGate.NoPrice.selector);
        gate.minOut(c(tsla), c(usdg), 1e18, 3600);
        tsla.setPaused(false);
        vm.expectRevert(StockGate.NoPrice.selector);
        gate.minOut(c(tsla), c(usdg), 1e18, 0);
    }
}
