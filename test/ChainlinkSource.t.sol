// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ChainlinkSource, IAggregator} from "../src/price/ChainlinkSource.sol";
import {Price} from "../src/libraries/Price.sol";

contract MockAggregator {
    uint8 public decimals = 8;
    int256 public answer;
    uint256 public updatedAt;

    function set(int256 answer_, uint256 updatedAt_) external {
        answer = answer_;
        updatedAt = updatedAt_;
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (1, answer, updatedAt, updatedAt, 1);
    }
}

/// The one guard that matters for money: the price the hook gets is the feeds' price, and a stale or
/// not-yet-active feed is no price.
contract ChainlinkSourceTest is Fixture {
    ChainlinkSource chainlink;
    MockAggregator feed0 = new MockAggregator();
    MockAggregator feed1 = new MockAggregator();
    Currency c0;
    Currency c1;
    /// Each feed's own age limit in these tests: a day, longer than any age they use, so the pool's maxAge decides here
    /// (test/ChainlinkSource.review.t.sol holds the limits themselves).
    uint32 constant LIMIT = 1 days;

    function setUp() public override {
        super.setUp();
        chainlink = new ChainlinkSource(address(this), 10 minutes, IAggregator(address(0)));
        (c0, c1) = (key.currency0, key.currency1);
        feed0.set(2000e8, NOW);
        feed1.set(1e8, NOW);
        chainlink.addCoin(c0, IAggregator(address(feed0)), LIMIT);
        chainlink.addCoin(c1, IAggregator(address(feed1)), LIMIT);
    }

    /// Static analysis 11-19 (forge lint unsafe-typecast): a coin's start time is kept as a uint64, so a wait too
    /// large for it would wrap the start back into the past and the coin would count at once. However the source
    /// is built, a coin added now never counts now: such a wait is refused, or it really waits.
    function test_aWaitTooLargeForTheClock_neverMakesACoinCountAtOnce() public {
        // before the fix this source was built, its start time wrapped to 1 and both coins counted at once
        uint256 wait = uint256(type(uint64).max) - block.timestamp + 2; // block.timestamp + wait = 2^64 + 1
        // through an outside call: forge 1.8 turns `new` in a test into vm.deployCode, whose revert would end the
        // test as a pass under expectRevert and skip every line below
        vm.expectRevert(ChainlinkSource.BadWait.selector);
        this.build(wait);
        // the longest wait it takes (2^32 - 1 seconds, 136 years) really waits
        ChainlinkSource src = new ChainlinkSource(address(this), type(uint32).max, IAggregator(address(0)));
        src.addCoin(c0, IAggregator(address(feed0)), LIMIT);
        src.addCoin(c1, IAggregator(address(feed1)), LIMIT);
        (bool live,) = Price.read(address(src), c0, c1, 3600);
        assertFalse(live, "a coin added now counted now");
    }

    function build(uint256 wait) external returns (ChainlinkSource) {
        return new ChainlinkSource(address(this), wait, IAggregator(address(0)));
    }

    /// A source nobody owns could never add a coin: refused at deployment.
    function test_aSourceWithNoOwner_isRefused() public {
        vm.expectRevert(ChainlinkSource.NotOwner.selector);
        new ChainlinkSource(address(0), 10 minutes, IAggregator(address(0)));
    }

    function test_price_isTheFeedsPriceInRawUnits_afterTheWait_andStaleIsNoPrice() public {
        (bool live,) = Price.read(address(chainlink), c0, c1, 3600);
        assertFalse(live, "a coin counts only after the public wait");
        vm.warp(NOW + 10 minutes);
        (bool ok, uint160 sqrtP) = Price.read(address(chainlink), c0, c1, 3600);
        assertTrue(ok);
        // 2000 USD over 1 USD, scaled by the tokens' decimals: price = 2000 x 10^d1 / 10^d0
        uint256 d0 = token0.decimals();
        uint256 d1 = token1.decimals();
        uint256 price = uint256(sqrtP) * sqrtP / 2 ** 96 * 10 ** d0 / 10 ** d1; // x 2^96
        assertApproxEqRel(price, 2000 * 2 ** 96, 1e12);
        // the OLDER feed decides: one fresh feed does not make a stale pair live
        vm.warp(NOW + 3601);
        feed0.set(2000e8, block.timestamp);
        (ok,) = Price.read(address(chainlink), c0, c1, 3600);
        assertFalse(ok);
    }

    function test_addCoin_isOwnerOnlyAndAddOnly() public {
        vm.prank(stranger);
        vm.expectRevert(ChainlinkSource.NotOwner.selector);
        chainlink.addCoin(Currency.wrap(address(1)), IAggregator(address(feed0)), LIMIT);
        vm.expectRevert(ChainlinkSource.AlreadyAdded.selector);
        chainlink.addCoin(c0, IAggregator(address(feed1)), LIMIT);
    }
}
