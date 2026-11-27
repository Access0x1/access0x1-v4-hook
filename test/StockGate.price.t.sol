// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {StockDoor} from "../src/helpers/StockDoor.sol";
import {StockGate, IChainlinkFeed} from "../src/helpers/StockGate.sol";
import {ChainlinkSource, IAggregator} from "../src/price/ChainlinkSource.sol";
import {MockFeed, MockStock, CheapFeed} from "./mocks/StockMocks.sol";

/// THE STOCK PRICE KIND, from the outside: the same price as ChainlinkSource whenever nothing guards it,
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
    /// A stock's print limit in these tests: four hours.
    uint256 constant PRINT = 4 hours;
    /// The plain source's own age limit for every feed: the longest it takes, so it is the plain price with nothing guarding it.
    uint32 constant NO_FEED_LIMIT = type(uint32).max;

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
        gate.addCoin(coin, IChainlinkFeed(address(feed)), _limit(coin));
        plain.addCoin(coin, IAggregator(address(feed)), NO_FEED_LIMIT);
        vm.stopPrank();
    }

    /// The print limit a coin is added with: PRINT for the stocks, none for the dollar.
    function _limit(Currency coin) internal view returns (uint256) {
        return Currency.unwrap(coin) == address(usdg) ? 0 : PRINT;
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
        (,,, bool stockT,,) = gate.coins(c(tsla));
        (,,, bool stockU,,) = gate.coins(c(usdg));
        assertTrue(stockT);
        assertFalse(stockU);
    }

    /// A token whose two reads succeed but answer less than a word (no bytes, or 31) does not answer them: it is
    /// added as a plain coin, not a stock.
    function test_addCoin_aTokenWhoseReadsAnswerShort_isNoStock() public {
        MockFeed f = new MockFeed();
        f.set(1e8, NOW);
        for (uint8 mode = 4; mode <= 5; ++mode) {
            MockStock odd = new MockStock("Odd", "ODD");
            odd.setMode(mode);
            vm.prank(safe);
            gate.addCoin(c(odd), IChainlinkFeed(address(f)), PRINT);
            (,,, bool stock,,) = gate.coins(c(odd));
            assertFalse(stock);
        }
    }

    function test_addCoin_isTheOwnersOnly_addOnly_andRefusesABadFeed() public {
        MockERC20 other = new MockERC20("Other", "OTH", 18);
        MockFeed f = new MockFeed();
        f.set(1e8, NOW);
        vm.expectRevert(StockGate.NotOwner.selector);
        gate.addCoin(c(other), IChainlinkFeed(address(f)), 0);

        vm.startPrank(safe);
        vm.expectRevert(StockGate.AlreadyAdded.selector);
        gate.addCoin(c(tsla), IChainlinkFeed(address(f)), PRINT);

        MockFeed zero = new MockFeed();
        zero.set(0, NOW);
        vm.expectRevert(StockGate.BadFeed.selector);
        gate.addCoin(c(other), IChainlinkFeed(address(zero)), 0);

        MockFeed future = new MockFeed();
        future.set(1e8, NOW + 1);
        vm.expectRevert(StockGate.BadFeed.selector);
        gate.addCoin(c(other), IChainlinkFeed(address(future)), 0);

        MockFeed wide = new MockFeed();
        wide.set(1e8, NOW);
        wide.setDecimals(19);
        vm.expectRevert(StockGate.BadFeed.selector);
        gate.addCoin(c(other), IChainlinkFeed(address(wide)), 0);
        vm.stopPrank();
    }

    function test_aCoin_countsOnlyAfterThePublicWait() public {
        StockGate slow = new StockGate(safe, 1 days, new StockDoor(hook), WINDOW, JUMP, BAND);
        vm.startPrank(safe);
        slow.addCoin(c(tsla), IChainlinkFeed(address(fTsla)), PRINT);
        slow.addCoin(c(usdg), IChainlinkFeed(address(fUsdg)), 0);
        vm.stopPrank();
        (uint160 p,) = slow.price(c(tsla), c(usdg));
        assertEq(p, 0);
        vm.warp(NOW + 1 days);
        fTsla.set(400e8, NOW + 1 days);
        fUsdg.set(1e8, NOW + 1 days);
        (p,) = slow.price(c(tsla), c(usdg));
        assertGt(p, 0);
    }

    // ---- replacing a coin's feed: only through the wait ----

    function _other(int256 answer) internal returns (MockFeed f, ChainlinkSource plain2) {
        f = new MockFeed();
        f.set(answer, NOW);
        plain2 = new ChainlinkSource(safe, 0, IAggregator(address(0)));
        vm.startPrank(safe);
        plain2.addCoin(c(tsla), IAggregator(address(f)), NO_FEED_LIMIT);
        plain2.addCoin(c(usdg), IAggregator(address(fUsdg)), NO_FEED_LIMIT);
        vm.stopPrank();
    }

    /// The gate here was built with a wait of zero, and a replacement still waits a day: the feed in place prices
    /// until the day has passed and someone applies the queued one.
    function test_replaceCoin_theFeedInPlaceServes_untilTheWaitHasPassedAndSomeoneApplies() public {
        (MockFeed f, ChainlinkSource plain2) = _other(800e8);
        vm.prank(safe);
        gate.replaceCoin(c(tsla), IChainlinkFeed(address(f)), PRINT);
        _sameAsPlain(c(tsla), c(usdg)); // still the feed in place
        vm.expectRevert(StockGate.TooEarly.selector);
        gate.applyCoin(c(tsla));
        vm.warp(NOW + 1 days - 1);
        vm.expectRevert(StockGate.TooEarly.selector);
        gate.applyCoin(c(tsla));
        fTsla.set(400e8, block.timestamp); // both feeds keep printing
        f.set(800e8, block.timestamp);
        (uint160 before,) = gate.price(c(tsla), c(usdg));
        (uint160 old,) = plain.price(c(tsla), c(usdg));
        assertGt(old, 0);
        assertEq(before, old, "the queued feed priced before it was applied");
        vm.warp(NOW + 1 days);
        fTsla.set(400e8, block.timestamp);
        f.set(800e8, block.timestamp);
        (before,) = gate.price(c(tsla), c(usdg));
        assertEq(before, old, "the queued feed priced without being applied");
        vm.prank(stranger);
        gate.applyCoin(c(tsla)); // anyone
        (uint160 p,) = gate.price(c(tsla), c(usdg));
        (uint160 q,) = plain2.price(c(tsla), c(usdg));
        assertEq(p, q);
        assertGt(p, old);
        (IChainlinkFeed queued,,,,,) = gate.queuedCoins(c(tsla));
        assertEq(address(queued), address(0));
        vm.expectRevert(StockGate.NothingQueued.selector);
        gate.applyCoin(c(tsla));
    }

    function test_replaceCoin_isTheOwnersOnly_ofAListedCoinOnly_andChecksTheFeed() public {
        (MockFeed f,) = _other(800e8);
        vm.expectRevert(StockGate.NotOwner.selector);
        gate.replaceCoin(c(tsla), IChainlinkFeed(address(f)), PRINT);
        vm.startPrank(safe);
        MockERC20 other = new MockERC20("Other", "OTH", 18);
        vm.expectRevert(StockGate.NotAdded.selector);
        gate.replaceCoin(c(other), IChainlinkFeed(address(f)), 0);
        MockFeed zero = new MockFeed();
        zero.set(0, NOW);
        vm.expectRevert(StockGate.BadFeed.selector);
        gate.replaceCoin(c(tsla), IChainlinkFeed(address(zero)), PRINT);
        vm.stopPrank();
        vm.expectRevert(StockGate.NothingQueued.selector);
        gate.applyCoin(c(tsla));
    }

    /// Queuing again starts the wait again: the first queued feed can never be applied on the second one's clock.
    function test_replaceCoin_queuedAgain_startsTheWaitAgain() public {
        (MockFeed f,) = _other(800e8);
        (MockFeed g, ChainlinkSource plain3) = _other(200e8);
        vm.prank(safe);
        gate.replaceCoin(c(tsla), IChainlinkFeed(address(f)), PRINT);
        vm.warp(NOW + 1 days - 1);
        vm.prank(safe);
        gate.replaceCoin(c(tsla), IChainlinkFeed(address(g)), PRINT);
        vm.warp(NOW + 1 days);
        vm.expectRevert(StockGate.TooEarly.selector);
        gate.applyCoin(c(tsla));
        vm.warp(NOW + 2 days - 1);
        g.set(200e8, block.timestamp);
        gate.applyCoin(c(tsla));
        (uint160 p,) = gate.price(c(tsla), c(usdg));
        (uint160 q,) = plain3.price(c(tsla), c(usdg));
        assertEq(p, q);
    }

    /// Whatever wait the gate was built with and however long has passed short of the replacement wait, the owner
    /// cannot make a new feed price: the wait is the gate's own, and never under a day.
    function testFuzz_replaceCoin_neverCountsBeforeTheReplacementWait(uint256 wait_, uint256 passed) public {
        wait_ = bound(wait_, 0, 30 days);
        StockGate g = new StockGate(safe, wait_, new StockDoor(hook), WINDOW, JUMP, BAND);
        uint256 need = wait_ < 1 days ? 1 days : wait_;
        assertEq(g.replaceWait(), need);
        passed = bound(passed, 0, need - 1);
        vm.startPrank(safe);
        g.addCoin(c(tsla), IChainlinkFeed(address(fTsla)), PRINT);
        g.addCoin(c(usdg), IChainlinkFeed(address(fUsdg)), 0);
        vm.stopPrank();
        vm.warp(NOW + wait_);
        fTsla.set(400e8, block.timestamp);
        (uint160 old,) = g.price(c(tsla), c(usdg));
        assertGt(old, 0);
        (MockFeed f,) = _other(800e8);
        f.set(800e8, NOW + wait_);
        vm.prank(safe);
        g.replaceCoin(c(tsla), IChainlinkFeed(address(f)), PRINT);
        vm.warp(NOW + wait_ + passed);
        vm.expectRevert(StockGate.TooEarly.selector);
        g.applyCoin(c(tsla));
        vm.prank(safe);
        vm.expectRevert(StockGate.TooEarly.selector);
        g.applyCoin(c(tsla));
        fTsla.set(400e8, block.timestamp);
        (uint160 p,) = g.price(c(tsla), c(usdg));
        assertEq(p, old, "a queued feed priced before its wait");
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
        // a move this large is a jump: compare without the guard by writing each value three times
        for (uint256 i; i < 2; ++i) {
            fTsla.set(a, NOW);
            fUsdg.set(b, NOW);
        }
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

    /// A jump is no price, and stays no price until the new level has been printed twice more: the answer is compared
    /// with each of the two rounds before it, not only the last one.
    function test_price_aJumpFromEitherOfTheTwoRoundsBefore_isNoPrice_untilTheNewLevelHasHeld() public {
        fTsla.set(520e8, NOW); // +30%
        assertFalse(_priced(c(tsla), c(usdg)));
        fTsla.set(530e8, NOW); // +1.9% from the round before, +32.5% from two rounds before
        assertFalse(_priced(c(tsla), c(usdg)));
        fTsla.set(530e8, NOW); // the two rounds before are both at the new level
        _sameAsPlain(c(tsla), c(usdg));
        fUsdg.set(0.7e8, NOW); // -30% on the dollar leg
        assertFalse(_priced(c(tsla), c(usdg)));
        fUsdg.set(0.72e8, NOW); // +2.9% from the round before, -28% from two rounds before
        assertFalse(_priced(c(tsla), c(usdg)));
        fUsdg.set(0.72e8, NOW);
        _sameAsPlain(c(tsla), c(usdg));
    }

    /// Finding 5c: an odd value printed twice in a row is not a price. With one round of memory the second print
    /// would be compared with the first odd one and accepted, and waiting swaps would fill at it.
    function test_price_anOddValuePrintedTwice_isStillNoPrice() public {
        fTsla.set(200e8, NOW); // half the real price
        assertFalse(_priced(c(tsla), c(usdg)));
        fTsla.set(200e8, NOW); // printed twice
        assertFalse(_priced(c(tsla), c(usdg)), "an odd value printed twice was accepted");
        assertFalse(_priced(c(usdg), c(tsla)), "an odd value printed twice was accepted");
    }

    /// The bound, stated: the guard remembers two rounds, so a value printed three times in a row is taken as the
    /// new level. (A real 25% move must be able to become the price again.)
    function test_price_aValuePrintedThreeTimes_isTheNewLevel() public {
        fTsla.set(200e8, NOW);
        fTsla.set(200e8, NOW);
        fTsla.set(200e8, NOW);
        _sameAsPlain(c(tsla), c(usdg));
    }

    /// One odd print, then the real price again: no price until the odd round is more than two rounds back.
    function test_price_oneOddPrint_holdsThePriceBackForTwoRoundsOnly() public {
        fTsla.set(1e8, NOW);
        fTsla.set(400e8, NOW);
        assertFalse(_priced(c(tsla), c(usdg)));
        fTsla.set(401e8, NOW);
        assertFalse(_priced(c(tsla), c(usdg)));
        fTsla.set(402e8, NOW);
        _sameAsPlain(c(tsla), c(usdg));
    }

    /// A round before that answers zero (or not at all) is no comparison, and the round behind it still is.
    function test_price_aZeroRoundBefore_isNoComparison_butTheRoundBehindItIs() public {
        fTsla.set(0, NOW);
        fTsla.set(404e8, NOW); // rounds before: 0 (skipped), 400 (+1%)
        _sameAsPlain(c(tsla), c(usdg));
        fTsla.set(0, NOW);
        fTsla.set(600e8, NOW); // rounds before: 0 (skipped), 404 (+48.5%)
        assertFalse(_priced(c(tsla), c(usdg)));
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

    /// A read that succeeds but answers less than a word (no bytes, or 31) is no answer: it counts as clear, as a
    /// read that reverts does, and none of its bytes is taken for the paused flag or a change's date.
    function test_price_aTokenReadThatAnswersShort_countsAsClear() public {
        tsla.setPaused(true);
        tsla.setMode(4);
        _sameAsPlain(c(tsla), c(usdg));
        tsla.setMode(5);
        _sameAsPlain(c(tsla), c(usdg));
    }

    // ---- the print limit: a closed market's last print stops pricing ----

    /// The stock's last print ages past its limit: no price, in either order of the pair, however old a price the
    /// pool would allow. The dollar has no limit of the gate's own, so its old print alone stops nothing.
    function test_price_aStockPrintOlderThanItsLimit_isNoPrice_andADollarsOldPrintIsNot() public {
        vm.warp(NOW + PRINT);
        _sameAsPlain(c(tsla), c(usdg)); // exactly at the limit still prices
        _sameAsPlain(c(usdg), c(tsla));
        vm.warp(NOW + PRINT + 1);
        assertFalse(_priced(c(tsla), c(usdg)));
        assertFalse(_priced(c(usdg), c(tsla)));
        assertFalse(_priced(c(tsla), c(nvda)));
        fTsla.set(400e8, block.timestamp); // the market opens: the stock prints again, the dollar's print is still old
        _sameAsPlain(c(tsla), c(usdg));
        _sameAsPlain(c(usdg), c(tsla));
        assertFalse(_priced(c(tsla), c(nvda)), "the other stock's old print priced");
        assertFalse(_priced(c(nvda), c(tsla)), "the other stock's old print priced");
    }

    function testFuzz_price_aStockPrintIsServedOnlyWithinItsLimit(uint256 limit, uint256 age) public {
        limit = bound(limit, 1, 12 hours);
        age = bound(age, 0, 3 days);
        StockGate g = new StockGate(safe, 0, new StockDoor(hook), WINDOW, JUMP, BAND);
        vm.startPrank(safe);
        g.addCoin(c(tsla), IChainlinkFeed(address(fTsla)), limit);
        g.addCoin(c(usdg), IChainlinkFeed(address(fUsdg)), 0);
        vm.stopPrank();
        vm.warp(NOW + age);
        (uint160 p,) = g.price(c(tsla), c(usdg));
        assertEq(p != 0, age <= limit);
    }

    /// A stock must name a print limit, and one of at most twelve hours; a dollar may have none.
    function test_addCoin_aStockMustNameAPrintLimitWithinTheBound() public {
        StockGate g = new StockGate(safe, 0, new StockDoor(hook), WINDOW, JUMP, BAND);
        vm.startPrank(safe);
        vm.expectRevert(StockGate.BadSetting.selector);
        g.addCoin(c(tsla), IChainlinkFeed(address(fTsla)), 0);
        vm.expectRevert(StockGate.BadSetting.selector);
        g.addCoin(c(tsla), IChainlinkFeed(address(fTsla)), 12 hours + 1);
        g.addCoin(c(tsla), IChainlinkFeed(address(fTsla)), 12 hours);
        g.addCoin(c(usdg), IChainlinkFeed(address(fUsdg)), 0);
        vm.expectRevert(StockGate.BadSetting.selector);
        g.replaceCoin(c(tsla), IChainlinkFeed(address(fTsla)), 0);
        vm.expectRevert(StockGate.BadSetting.selector);
        g.replaceCoin(c(tsla), IChainlinkFeed(address(fTsla)), 12 hours + 1);
        vm.stopPrank();
        (,,,,, uint32 maxPrint) = g.coins(c(tsla));
        assertEq(maxPrint, 12 hours);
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
        g.addCoin(c(odd), IChainlinkFeed(address(new CheapFeed(400e8, NOW))), PRINT);
        g.addCoin(c(usdg), IChainlinkFeed(address(new CheapFeed(1e8, NOW))), 0);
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
    // ---- edges ----

    /// A pair whose price is too far apart to write as a v4 price is no price, one way round; the other way round it
    /// prices. A coin of 0 decimals at ten billion dollars against one of 18 decimals at a hundred-millionth of one.
    function test_price_aPairTooFarApart_isNoPrice() public {
        MockERC20 big = new MockERC20("Big", "BIG", 0);
        MockERC20 tiny = new MockERC20("Tiny", "TNY", 18);
        MockFeed fBig = new MockFeed();
        MockFeed fTiny = new MockFeed();
        fBig.set(1e18, NOW);
        fTiny.set(1, NOW);
        vm.startPrank(safe);
        gate.addCoin(c(big), IChainlinkFeed(address(fBig)), 0);
        gate.addCoin(c(tiny), IChainlinkFeed(address(fTiny)), 0);
        vm.stopPrank();
        (uint160 p, uint256 at) = gate.price(c(big), c(tiny));
        assertEq(p, 0);
        assertEq(at, 0);
        assertTrue(_priced(c(tiny), c(big)));
    }

    /// A stock whose multiplier change is due (inside the window): no gas limit the caller picks makes the price answer,
    /// not even one that leaves enough for the first read and too little for the second (the guard fails closed).
    function test_price_aStarvedSecondRead_neverPricesAStockWhoseChangeIsDue() public {
        StockGate g = new StockGate(safe, 0, new StockDoor(hook), WINDOW, JUMP, BAND);
        MockStock due = new MockStock("Due", "DUE");
        vm.startPrank(safe);
        g.addCoin(c(due), IChainlinkFeed(address(new CheapFeed(400e8, NOW))), PRINT);
        g.addCoin(c(usdg), IChainlinkFeed(address(new CheapFeed(1e8, NOW))), 0);
        vm.stopPrank();
        (uint160 open,) = g.price(c(due), c(usdg));
        assertGt(open, 0, "priced before the change was scheduled");
        due.setEffectiveAt(NOW + 10 minutes);
        (uint160 held,) = g.price(c(due), c(usdg));
        assertEq(held, 0, "the change is due: no price with plenty of gas");
        uint256 answered;
        for (uint256 gas = 20_000; gas <= 120_000; gas += 25) {
            (bool ok, bytes memory out) = address(g).staticcall{gas: gas}(abi.encodeCall(g.price, (c(due), c(usdg))));
            if (ok) {
                ++answered;
                (uint160 p,) = abi.decode(out, (uint160, uint256));
                assertEq(p, 0, "the caller's gas chose the answer");
            }
        }
        assertGt(answered, 0);
    }
}
