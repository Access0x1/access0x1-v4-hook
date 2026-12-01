// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {RateFeed} from "../src/helpers/RateFeed.sol";
import {IChainlinkFeed} from "../src/helpers/StockGate.sol";

contract SetFeed is IChainlinkFeed {
    uint8 public override decimals;
    mapping(uint80 => int256) public answerOf;
    mapping(uint80 => uint256) public atOf;
    uint80 public last;

    constructor(uint8 d) {
        decimals = d;
    }

    function set(uint80 round, int256 answer, uint256 at) external {
        answerOf[round] = answer;
        atOf[round] = at;
        if (round > last) last = round;
    }

    function latestRoundData() external view override returns (uint80, int256, uint256, uint256, uint80) {
        return (last, answerOf[last], atOf[last], atOf[last], last);
    }

    function getRoundData(uint80 r) external view override returns (uint80, int256, uint256, uint256, uint80) {
        return (r, answerOf[r], atOf[r], atOf[r], r);
    }
}

/// RateFeed: the dollar price of a yield coin is the rate times the dollar price, and its time is the older of the two.
contract RateFeedTest is Test {
    SetFeed rate;
    SetFeed dollar;
    RateFeed feed;

    function setUp() public {
        vm.warp(1_000_000);
        rate = new SetFeed(18);
        dollar = new SetFeed(8);
        rate.set(7, 1.0209e18, 999_000);
        rate.set(6, 1.0208e18, 913_000);
        dollar.set(3, 0.9998e8, 999_500);
        feed = new RateFeed(rate, dollar, "syrupUSDG / USD");
    }

    function test_answer_isRateTimesDollar_inTheDollarDecimals() public view {
        (uint80 round, int256 answer,, uint256 at,) = feed.latestRoundData();
        assertEq(round, 7);
        assertEq(answer, int256(uint256(1.0209e18) * 0.9998e8 / 1e18));
        assertEq(feed.decimals(), 8);
        assertEq(at, 999_000, "the older of the two times");
    }

    function test_time_isTheOlder_eitherWay() public {
        dollar.set(4, 0.9998e8, 990_000);
        (,,, uint256 at,) = feed.latestRoundData();
        assertEq(at, 990_000, "a stale dollar price reads stale");
    }

    function test_pastRound_isThatRate_timesTheDollarNow() public view {
        (uint80 round, int256 answer,, uint256 at,) = feed.getRoundData(6);
        assertEq(round, 6);
        assertEq(answer, int256(uint256(1.0208e18) * 0.9998e8 / 1e18));
        assertEq(at, 913_000);
    }

    function test_noPositiveAnswer_isNoPrice() public {
        rate.set(8, 0, 999_900);
        (, int256 answer,, uint256 at,) = feed.latestRoundData();
        assertEq(answer, 0);
        assertEq(at, 0);
        rate.set(9, 1.02e18, 999_950);
        dollar.set(5, -1, 999_950);
        (, answer,, at,) = feed.latestRoundData();
        assertEq(answer, 0);
        assertEq(at, 0);
    }

    /// @notice A product too large for int256 is no price, never a wrapped negative or a wrong positive answer.
    function test_anAnswerTooLargeForInt256_isNoPrice() public {
        SetFeed r0 = new SetFeed(0);
        SetFeed d0 = new SetFeed(0);
        r0.set(1, int256(2 ** 127), 999_000);
        d0.set(1, int256(2 ** 128), 999_000); // 2**255: one past int256's top
        RateFeed big = new RateFeed(r0, d0, "too big");
        (, int256 answer,, uint256 at,) = big.latestRoundData();
        assertEq(answer, 0);
        assertEq(at, 0);
        d0.set(2, int256(2 ** 128 - 1), 999_100); // just under the top: the answer stands
        (, answer,, at,) = big.latestRoundData();
        assertEq(uint256(answer), uint256(2 ** 127) * (2 ** 128 - 1));
        assertEq(at, 999_000);
    }

    function test_constructor_refusesAFeedWithoutCode() public {
        vm.expectRevert(RateFeed.BadFeed.selector);
        new RateFeed(IChainlinkFeed(address(0xBEEF)), dollar, "x");
        vm.expectRevert(RateFeed.BadFeed.selector);
        new RateFeed(rate, IChainlinkFeed(address(0xBEEF)), "x");
    }

    function testFuzz_answer_neverAboveEitherScale(uint64 r, uint64 d) public {
        r = uint64(bound(r, 1, 10e18));
        d = uint64(bound(d, 1, 10e8));
        rate.set(10, int256(uint256(r)), 999_990);
        dollar.set(6, int256(uint256(d)), 999_990);
        (, int256 answer,,,) = feed.latestRoundData();
        assertEq(uint256(answer), uint256(r) * d / 1e18);
    }

    /// Past 36 decimals the scale could overflow: refused on either side; 36 itself is taken, and so is 0.
    function test_constructor_refusesMoreThan36Decimals_eitherSide() public {
        SetFeed d37 = new SetFeed(37);
        SetFeed d36 = new SetFeed(36);
        vm.expectRevert(RateFeed.BadFeed.selector);
        new RateFeed(d37, dollar, "x");
        vm.expectRevert(RateFeed.BadFeed.selector);
        new RateFeed(rate, d37, "x");
        RateFeed edge = new RateFeed(d36, d36, "edge");
        assertEq(edge.rateDecimals(), 36);
        assertEq(edge.decimals(), 36);
        assertEq(address(edge.rate()), address(d36));
        assertEq(address(edge.dollar()), address(d36));
        assertEq(edge.description(), "edge");
    }
}
