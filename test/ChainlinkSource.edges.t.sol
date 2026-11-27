// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ChainlinkSource, IAggregator} from "../src/price/ChainlinkSource.sol";

/// A feed whose every field can be set: the round, the answer, both times and the decimals.
contract FullFeed {
    uint8 public decimals = 8;
    uint80 public round = 1;
    int256 public answer = 1e8;
    uint256 public startedAt;
    uint256 public updatedAt;

    function set(uint80 round_, int256 answer_, uint256 startedAt_, uint256 updatedAt_) external {
        (round, answer, startedAt, updatedAt) = (round_, answer_, startedAt_, updatedAt_);
    }

    function setDecimals(uint8 d) external {
        decimals = d;
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (round, answer, startedAt, updatedAt, round);
    }
}

/// The edges of the default price source, from the outside: what a feed must look like to be added, what is no
/// price, and the L2 sequencer-uptime check (a sequencer that is down, not ready, or back for less than the grace
/// hour is no price). Each case is one an attacker or an outage could produce; none may come back as a price.
contract ChainlinkSourceEdgesTest is Test {
    uint256 constant NOW = 1_800_000_000;
    MockERC20 a;
    MockERC20 b;
    Currency c0;
    Currency c1;
    FullFeed f0;
    FullFeed f1;
    /// Each feed's own age limit in these tests: a day (test/ChainlinkSource.review.t.sol holds the limits themselves).
    uint32 constant LIMIT = 1 days;

    function setUp() public {
        vm.warp(NOW);
        a = new MockERC20("A", "A", 18);
        b = new MockERC20("B", "B", 6);
        (c0, c1) = (Currency.wrap(address(a)), Currency.wrap(address(b)));
        f0 = new FullFeed();
        f1 = new FullFeed();
        f0.set(1, 2000e8, NOW, NOW);
        f1.set(1, 1e8, NOW, NOW);
    }

    function _source(IAggregator sequencer) internal returns (ChainlinkSource s) {
        s = new ChainlinkSource(address(this), 0, sequencer);
        s.addCoin(c0, IAggregator(address(f0)), LIMIT);
        s.addCoin(c1, IAggregator(address(f1)), LIMIT);
    }

    function _isPrice(ChainlinkSource s) internal view returns (bool) {
        (uint160 sqrtP,) = s.price(c0, c1);
        return sqrtP != 0;
    }

    /// A feed is added only if it answers now: a round, a positive price, a time that is not zero or in the future,
    /// sane feed decimals; and a coin with more than 36 decimals is refused.
    function test_addCoin_refusesEveryFeedThatDoesNotAnswerNow() public {
        ChainlinkSource s = new ChainlinkSource(address(this), 0, IAggregator(address(0)));
        FullFeed bad = new FullFeed();
        bad.set(0, 1e8, NOW, NOW); // no round
        _refused(s, bad);
        bad.set(1, 0, NOW, NOW); // zero price
        _refused(s, bad);
        bad.set(1, -1, NOW, NOW); // negative price
        _refused(s, bad);
        bad.set(1, 1e8, NOW, 0); // never updated
        _refused(s, bad);
        bad.set(1, 1e8, NOW, NOW + 1); // updated in the future
        _refused(s, bad);
        bad.set(1, 1e8, NOW, NOW);
        bad.setDecimals(19); // more decimals than a price can carry
        _refused(s, bad);
        bad.setDecimals(8);
        MockERC20 wide = new MockERC20("W", "W", 37);
        vm.expectRevert(ChainlinkSource.BadFeed.selector);
        s.addCoin(Currency.wrap(address(wide)), IAggregator(address(bad)), LIMIT);
        // the same feed, fixed, is taken
        s.addCoin(c0, IAggregator(address(bad)), LIMIT);
    }

    function _refused(ChainlinkSource s, FullFeed bad) internal {
        vm.expectRevert(ChainlinkSource.BadFeed.selector);
        s.addCoin(c0, IAggregator(address(bad)), LIMIT);
    }

    /// The source vouches for itself and for nothing else.
    function test_isApproved_onlyItself() public {
        ChainlinkSource s = _source(IAggregator(address(0)));
        assertTrue(s.isApproved(address(s)));
        assertFalse(s.isApproved(address(this)));
        assertFalse(s.isApproved(address(0)));
    }

    /// A coin never added has no price against anything, in either order.
    function test_aCoinNeverAdded_isNoPrice() public {
        ChainlinkSource s = _source(IAggregator(address(0)));
        Currency other = Currency.wrap(address(new MockERC20("C", "C", 18)));
        (uint160 p,) = s.price(c0, other);
        assertEq(p, 0);
        (p,) = s.price(other, c1);
        assertEq(p, 0);
        assertTrue(_isPrice(s), "the added pair has a price");
    }

    /// A feed that later answers with no round, or a zero or negative price, makes the pair no price.
    function test_aFeedThatStopsAnswering_isNoPrice() public {
        ChainlinkSource s = _source(IAggregator(address(0)));
        assertTrue(_isPrice(s));
        f1.set(0, 1e8, NOW, NOW);
        assertFalse(_isPrice(s), "no round");
        f1.set(1, 0, NOW, NOW);
        assertFalse(_isPrice(s), "zero");
        f1.set(1, 1e8, NOW, NOW);
        f0.set(1, -5, NOW, NOW);
        assertFalse(_isPrice(s), "negative");
    }

    /// Two coins whose prices are too far apart for a pool's price (2^63 raw units of one per raw unit of the
    /// other) are no price, never a wrapped one.
    function test_aPairTooFarApart_isNoPrice() public {
        ChainlinkSource s = _source(IAggregator(address(0)));
        // raw token1 per raw token0 = usd0 / usd1 x 10^6 / 10^18: 2^63 needs usd0 / usd1 above about 7.7e30
        f0.set(1, type(int256).max / 1e30, NOW, NOW);
        f1.set(1, 1, NOW, NOW);
        assertFalse(_isPrice(s));
        // just inside the line is still a price
        f0.set(1, 2000e8, NOW, NOW);
        f1.set(1, 1e8, NOW, NOW);
        assertTrue(_isPrice(s));
    }

    /// On an L2 the sequencer feed decides: down, not ready, or back for less than an hour is no price; back for
    /// longer than the grace hour is the feeds' price.
    function test_sequencer_downOrNotReadyOrInGrace_isNoPrice() public {
        FullFeed seq = new FullFeed();
        ChainlinkSource s = _source(IAggregator(address(seq)));
        uint256 grace = s.SEQUENCER_GRACE();

        seq.set(1, 1, NOW - 2 * grace, NOW); // answer 1 = down
        assertFalse(_isPrice(s), "down");
        seq.set(1, 0, 0, NOW); // status never set
        assertFalse(_isPrice(s), "not ready");
        seq.set(1, 0, NOW + 1, NOW); // status changes in the future
        assertFalse(_isPrice(s), "future");
        seq.set(1, 0, NOW - grace, NOW); // back for exactly the grace hour
        assertFalse(_isPrice(s), "grace");
        seq.set(1, 0, NOW - grace - 1, NOW); // back for one second more
        assertTrue(_isPrice(s), "up past the grace hour");
    }
}
