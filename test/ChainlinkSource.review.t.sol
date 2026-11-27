// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ChainlinkSource, IAggregator} from "../src/price/ChainlinkSource.sol";
import {Price} from "../src/libraries/Price.sol";
import {FullFeed} from "./ChainlinkSource.edges.t.sol";

/// THE COLD REVIEW OF 2026-11-27, FINDING 8: one maxAge covered both feeds. A pair's two feeds beat at different rhythms (on
/// Ethereum ETH / USD about hourly, USDC / USD about daily), and a pool's maxAge has to fit the slow one, so an ETH / USD answer a
/// day old still counted as live for joins, waiting orders, the fee and the value ratio. Now each feed carries its own age limit,
/// fixed when it is added (under the owner and the public wait, like the feed itself), and a pair whose feed is older than its own
/// limit has no price, whatever age the pool allows. From the outside: the source's answer and Price.read, which the hook uses.
contract ChainlinkSourceReviewTest is Test {
    uint256 constant NOW = 1_800_000_000;
    uint256 constant WAIT = 1 days;
    /// ETH / USD on Ethereum: a heartbeat of an hour, plus a tenth.
    uint32 constant ETH_LIMIT = 3600 + 360;
    /// USDC / USD on Ethereum: a heartbeat of a day, plus a tenth.
    uint32 constant USDC_LIMIT = 86_400 + 8640;
    /// The live pool's maxAge.
    uint256 constant POOL_MAX_AGE = 90_000;

    event CoinAdded(Currency indexed coin, address aggregator, uint256 ageLimit, uint256 activeAt);

    Currency eth = Currency.wrap(address(0));
    Currency usdc;
    FullFeed ethUsd;
    FullFeed usdcUsd;
    ChainlinkSource source;
    /// The same feeds with both limits at the pool's age: what one maxAge for both feeds amounted to.
    ChainlinkSource loose;
    address safe = makeAddr("safe");

    function setUp() public {
        vm.warp(NOW);
        usdc = Currency.wrap(address(new MockERC20("USD Coin", "USDC", 6)));
        ethUsd = new FullFeed();
        usdcUsd = new FullFeed();
        ethUsd.set(1, 3000e8, NOW, NOW);
        usdcUsd.set(1, 1e8, NOW, NOW);
        source = _built(ETH_LIMIT, USDC_LIMIT);
        loose = _built(uint32(POOL_MAX_AGE), uint32(POOL_MAX_AGE));
        vm.warp(NOW + WAIT);
    }

    function _built(uint32 ethLimit, uint32 usdcLimit) internal returns (ChainlinkSource s) {
        s = new ChainlinkSource(safe, WAIT, IAggregator(address(0)));
        vm.startPrank(safe);
        _add(s, eth, ethUsd, ethLimit);
        _add(s, usdc, usdcUsd, usdcLimit);
        vm.stopPrank();
    }

    function _add(ChainlinkSource s, Currency coin, FullFeed feed, uint32 limit) internal {
        s.addCoin(coin, IAggregator(address(feed)), limit);
    }

    /// Sets each feed's last answer to `age0` and `age1` seconds ago.
    function _ages(uint256 age0, uint256 age1) internal {
        ethUsd.set(1, 3000e8, block.timestamp - age0, block.timestamp - age0);
        usdcUsd.set(1, 1e8, block.timestamp - age1, block.timestamp - age1);
    }

    function _live(ChainlinkSource s, uint256 maxAge) internal view returns (bool live) {
        (live,) = Price.read(address(s), eth, usdc, maxAge);
    }

    /// The finding itself: ETH / USD two hours old against its limit of 1 hour 6 minutes, USDC / USD fresh. A pool's maxAge of
    /// 90,000 s alone takes that pair (a source whose limits are both the pool's age shows it); the feed's own limit does not.
    function test_ethUsdTwoHoursOld_isNotLive_thoughThePoolsMaxAgeAloneWouldTakeIt() public {
        _ages(2 hours, 0);
        assertTrue(_live(loose, POOL_MAX_AGE), "the pool's maxAge alone takes a two-hour-old ETH / USD answer");
        (uint160 sqrtP, uint256 time) = source.price(eth, usdc);
        assertEq(time, 0, "a feed older than its own limit is answered with time 0");
        assertEq(sqrtP, 0);
        // must never happen: an ETH / USD answer older than its own limit prices the pool
        assertFalse(_live(source, POOL_MAX_AGE), "a two-hour-old ETH / USD answer was live");
    }

    /// Both feeds inside their limits: live, and the time answered is the OLDER of the two.
    function test_bothInsideTheirLimits_isLive_withTheOlderTime() public {
        _ages(1 hours, 20 hours);
        (uint160 sqrtP, uint256 time) = source.price(eth, usdc);
        assertGt(sqrtP, 0);
        assertEq(time, block.timestamp - 20 hours, "the older feed's time");
        _ages(1 hours, 10 minutes);
        (, time) = source.price(eth, usdc);
        assertEq(time, block.timestamp - 1 hours, "the older feed's time, the other way round");
        // must never happen: a pair with both feeds inside their limits and inside the pool's age has no price
        assertTrue(_live(source, POOL_MAX_AGE), "both feeds inside their limits, and no price");
    }

    /// Exactly at its limit a feed still counts; one second over it does not. Each feed on its own, the other one fresh. The
    /// pool's age here is Price's longest (3 days), so only the feeds' limits decide.
    function test_exactlyAtALimit_isLive_oneSecondOver_isNot() public {
        uint256 outer = Price.MAX_PRICE_AGE;
        _ages(ETH_LIMIT, 0);
        assertTrue(_live(source, outer), "ETH / USD exactly at its limit");
        _ages(uint256(ETH_LIMIT) + 1, 0);
        assertFalse(_live(source, outer), "ETH / USD one second over its limit");
        _ages(0, USDC_LIMIT);
        assertTrue(_live(source, outer), "USDC / USD exactly at its limit");
        _ages(0, uint256(USDC_LIMIT) + 1);
        // must never happen: a feed one second past its own limit prices the pool
        assertFalse(_live(source, outer), "USDC / USD one second over its limit");
    }

    /// Over every two ages and two limits: live exactly when each feed is within its own limit and the older one within the
    /// pool's age; when live, the time answered is the older feed's.
    function testFuzz_eachFeedAgainstItsOwnLimit(uint256 age0, uint256 age1, uint32 limit0, uint32 limit1, uint256 maxAge)
        public
    {
        limit0 = uint32(bound(limit0, 1, 4 days));
        limit1 = uint32(bound(limit1, 1, 4 days));
        maxAge = bound(maxAge, 0, Price.MAX_PRICE_AGE);
        ChainlinkSource s = _built(limit0, limit1);
        vm.warp(block.timestamp + WAIT);
        age0 = bound(age0, 0, 5 days);
        age1 = bound(age1, 0, 5 days);
        _ages(age0, age1);
        bool fits = age0 <= limit0 && age1 <= limit1;
        uint256 older = age0 > age1 ? age0 : age1;
        (uint160 sqrtP, uint256 time) = s.price(eth, usdc);
        if (fits) {
            assertGt(sqrtP, 0);
            assertEq(time, block.timestamp - older, "the older feed's time");
        } else {
            assertEq(time, 0);
        }
        assertEq(_live(s, maxAge), fits && older <= maxAge, "live is each feed within its limit and the pool's age");
        // must never happen: a feed past its own limit, and the pair live
        assertFalse(_live(s, Price.MAX_PRICE_AGE) && (age0 > limit0 || age1 > limit1), "a feed past its limit was live");
    }

    /// One feed stamped after this block, the other fresh. The pair reports the OLDER of the two times, so the future stamp
    /// would hide behind the honest feed and the pair would count as live. A feed's own stamp is judged by itself.
    function test_aFeedStampedInTheFuture_isNoPrice_thoughTheOtherFeedIsFresh() public {
        ethUsd.set(1, 3000e8, block.timestamp + 1, block.timestamp + 1);
        usdcUsd.set(1, 1e8, block.timestamp, block.timestamp);
        (uint160 sqrtP, uint256 time) = source.price(eth, usdc);
        assertEq(time, 0, "a feed stamped in the future is answered with time 0");
        assertEq(sqrtP, 0);
        // must never happen: a feed whose answer is stamped after this block prices the pool
        assertFalse(_live(source, POOL_MAX_AGE), "a future-stamped feed was live");
        // and the other way round
        ethUsd.set(1, 3000e8, block.timestamp, block.timestamp);
        usdcUsd.set(1, 1e8, block.timestamp + 1, block.timestamp + 1);
        assertFalse(_live(source, POOL_MAX_AGE), "a future-stamped feed was live");
    }

    /// A feed added with a limit of 0 could never count, or would mean "no limit" to a careless reader: refused.
    function test_aZeroLimit_isRefused() public {
        ChainlinkSource s = new ChainlinkSource(safe, WAIT, IAggregator(address(0)));
        vm.prank(safe);
        vm.expectRevert(ChainlinkSource.BadAgeLimit.selector);
        _add(s, eth, ethUsd, 0);
        // must never happen: the coin is on the list after a refused add
        vm.prank(safe);
        _add(s, usdc, usdcUsd, 1);
        vm.warp(block.timestamp + WAIT);
        (uint160 sqrtP,) = s.price(eth, usdc);
        assertEq(sqrtP, 0, "a coin refused with a zero limit has a price");
    }

    /// The event that announces a feed carries its limit, so the public wait shows the limit as well as the feed.
    function test_theEventAnnouncingAFeed_carriesItsLimit() public {
        ChainlinkSource s = new ChainlinkSource(safe, WAIT, IAggregator(address(0)));
        vm.expectEmit(true, false, false, true, address(s));
        emit CoinAdded(eth, address(ethUsd), ETH_LIMIT, block.timestamp + WAIT);
        vm.prank(safe);
        _add(s, eth, ethUsd, ETH_LIMIT);
    }

    /// The wait before a new feed counts covers its limit too: a feed's limit is set with the feed and counts only when the feed
    /// does, and a listed coin's limit can never be loosened (the list is add-only), not by the owner and not by anyone else.
    function test_aLimit_countsOnlyAfterTheWait_andCanNeverBeLoosened() public {
        ChainlinkSource s = new ChainlinkSource(safe, WAIT, IAggregator(address(0)));
        vm.startPrank(safe);
        _add(s, eth, ethUsd, ETH_LIMIT);
        _add(s, usdc, usdcUsd, USDC_LIMIT);
        vm.stopPrank();
        _ages(0, 0);
        assertFalse(_live(s, POOL_MAX_AGE), "a feed and its limit counted before the wait");
        vm.warp(block.timestamp + WAIT - 1);
        _ages(0, 0);
        assertFalse(_live(s, POOL_MAX_AGE), "a second before the wait");
        vm.warp(block.timestamp + 1);
        _ages(0, 0);
        assertTrue(_live(s, POOL_MAX_AGE), "after the wait");
        // the owner tries to loosen ETH / USD's limit to the pool's age; a stranger tries too
        vm.prank(safe);
        vm.expectRevert(ChainlinkSource.AlreadyAdded.selector);
        _add(s, eth, ethUsd, uint32(POOL_MAX_AGE));
        vm.prank(makeAddr("stranger"));
        vm.expectRevert(ChainlinkSource.NotOwner.selector);
        _add(s, eth, ethUsd, uint32(POOL_MAX_AGE));
        (,,,, uint32 kept) = s.feeds(eth);
        assertEq(kept, ETH_LIMIT, "the listed limit");
        // must never happen: after those tries a two-hour-old ETH / USD answer prices the pool
        _ages(2 hours, 0);
        assertFalse(_live(s, POOL_MAX_AGE), "a limit was loosened");
    }
}
