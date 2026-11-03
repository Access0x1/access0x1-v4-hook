// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {ChainlinkReferencePrice, IChainlinkFeed} from "src/ChainlinkReferencePrice.sol";

/// @notice A Chainlink feed whose decimals, answer and times the test sets.
contract FakeFeed {
    uint8 public decimals;
    int256 internal answer;
    uint256 internal startedAt;
    uint256 internal updatedAt;

    constructor(uint8 d) {
        decimals = d;
    }

    function set(int256 a, uint256 started, uint256 updated) external {
        answer = a;
        startedAt = started;
        updatedAt = updated;
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (1, answer, startedAt, updatedAt, 1);
    }
}

/// @notice What must hold for the Chainlink adapter, whatever the feeds answer.
contract ChainlinkReferencePriceTest is Test {
    ChainlinkReferencePrice internal price;
    FakeFeed internal usdc; // USDC/USD, 8 decimals
    FakeFeed internal eth; // ETH/USD, 8 decimals
    Currency internal c0 = Currency.wrap(address(0x1000)); // a 6-decimal dollar token
    Currency internal c1 = Currency.wrap(address(0x2000)); // an 18-decimal ETH token
    address internal owner = makeAddr("owner");

    function setUp() public {
        vm.warp(1_800_000_000);
        price = new ChainlinkReferencePrice(owner, IChainlinkFeed(address(0)));
        usdc = new FakeFeed(8);
        eth = new FakeFeed(8);
        usdc.set(1e8, block.timestamp, block.timestamp);
        eth.set(3000e8, block.timestamp, block.timestamp);
        vm.prank(owner);
        price.addPair(c0, c1, IChainlinkFeed(address(usdc)), IChainlinkFeed(address(eth)), 6, 18);
    }

    /// @dev sqrtP^2 / 2^192 * 1e18: the price, raw token1 per raw token0, with 18 decimals of its own.
    function _price18(uint160 sqrtP) internal pure returns (uint256) {
        return FullMath.mulDiv(FullMath.mulDiv(sqrtP, sqrtP, 1 << 96), 1e18, 1 << 96);
    }

    /// @notice $1 of a 6-decimal token buys 1/3000 of an 18-decimal ETH token: raw price 1e12 / 3000.
    function test_priceIsWhatTheFeedsSay() public view {
        (uint160 sqrtP, uint256 at) = price.referencePrice(c0, c1);
        assertApproxEqRel(_price18(sqrtP), uint256(1e12) * 1e18 / 3000, 1e9, "wrong price"); // within 1e-9
        assertEq(at, block.timestamp);
    }

    /// @notice The other way round: 1 ETH token (18) is 3000 dollar tokens (6) = raw 3000e6 / 1e18.
    function test_priceTheOtherWayRound() public {
        Currency a = Currency.wrap(address(0x3000));
        Currency b = Currency.wrap(address(0x4000));
        vm.prank(owner);
        price.addPair(a, b, IChainlinkFeed(address(eth)), IChainlinkFeed(address(usdc)), 18, 6);
        (uint160 sqrtP,) = price.referencePrice(a, b);
        assertApproxEqRel(_price18(sqrtP), 3000e6, 1e9, "wrong price"); // 3000e6 / 1e18 * 1e18
    }

    /// @notice The time reported is the OLDER of the two feeds': a pair is only as fresh as its stalest feed.
    function test_timeIsTheOlderFeed() public {
        eth.set(3000e8, block.timestamp - 500, block.timestamp - 500);
        (, uint256 at) = price.referencePrice(c0, c1);
        assertEq(at, block.timestamp - 500);
    }

    /// @notice An unknown pair, a zero or negative answer: no price, never a revert.
    function test_noPriceCases() public {
        (uint160 p, uint256 at) = price.referencePrice(c1, c0);
        assertEq(p, 0, "an unknown pair has a price");
        assertEq(at, 0);
        eth.set(0, block.timestamp, block.timestamp);
        (p,) = price.referencePrice(c0, c1);
        assertEq(p, 0, "a zero answer is a price");
        eth.set(-1, block.timestamp, block.timestamp);
        (p,) = price.referencePrice(c0, c1);
        assertEq(p, 0, "a negative answer is a price");
    }

    /// @notice Only the owner adds pairs; a pair's feeds can never be replaced; the order must be the pool's.
    function test_pairsAreAddOnly() public {
        FakeFeed other = new FakeFeed(8);
        vm.expectRevert(ChainlinkReferencePrice.NotOwner.selector);
        price.addPair(c0, c1, IChainlinkFeed(address(other)), IChainlinkFeed(address(eth)), 6, 18);
        vm.startPrank(owner);
        vm.expectRevert(ChainlinkReferencePrice.PairExists.selector);
        price.addPair(c0, c1, IChainlinkFeed(address(other)), IChainlinkFeed(address(eth)), 6, 18);
        vm.expectRevert(ChainlinkReferencePrice.BadPair.selector);
        price.addPair(c1, c0, IChainlinkFeed(address(other)), IChainlinkFeed(address(eth)), 6, 18);
        vm.expectRevert(ChainlinkReferencePrice.BadPair.selector);
        price.addPair(
            Currency.wrap(address(0x5000)),
            Currency.wrap(address(0x6000)),
            IChainlinkFeed(address(0)),
            IChainlinkFeed(address(eth)),
            6,
            18
        );
        vm.expectRevert(ChainlinkReferencePrice.BadPair.selector);
        price.addPair(
            Currency.wrap(address(0x5000)),
            Currency.wrap(address(0x6000)),
            IChainlinkFeed(address(other)),
            IChainlinkFeed(address(eth)),
            19,
            18
        );
        vm.stopPrank();
        vm.expectRevert(ChainlinkReferencePrice.NotOwner.selector);
        new ChainlinkReferencePrice(address(0), IChainlinkFeed(address(0)));
    }

    /// @notice On a rollup: no price while the sequencer is down, nor for an hour after it comes back.
    function test_sequencerDownOrJustBackIsNoPrice() public {
        FakeFeed seq = new FakeFeed(0);
        ChainlinkReferencePrice l2 = new ChainlinkReferencePrice(owner, IChainlinkFeed(address(seq)));
        vm.prank(owner);
        l2.addPair(c0, c1, IChainlinkFeed(address(usdc)), IChainlinkFeed(address(eth)), 6, 18);

        seq.set(1, block.timestamp - 1 days, block.timestamp - 1 days); // down for a day
        (uint160 p,) = l2.referencePrice(c0, c1);
        assertEq(p, 0, "a price while the sequencer is down");

        seq.set(0, block.timestamp - 3600, block.timestamp - 3600); // back exactly an hour ago
        (p,) = l2.referencePrice(c0, c1);
        assertEq(p, 0, "a price inside the grace period");

        seq.set(0, block.timestamp - 3601, block.timestamp - 3601);
        (p,) = l2.referencePrice(c0, c1);
        assertGt(p, 0, "no price long after the sequencer came back");
    }

    /// @notice Whatever two feeds answer, and whatever their decimals, the adapter never reverts, and any price it gives
    ///         is a valid pool price.
    function testFuzz_neverRevertsAlwaysValid(int256 a0, int256 a1, uint8 f0, uint8 f1, uint8 d0, uint8 d1) public {
        f0 = uint8(bound(f0, 0, 18));
        f1 = uint8(bound(f1, 0, 18));
        d0 = uint8(bound(d0, 0, 18));
        d1 = uint8(bound(d1, 0, 18));
        FakeFeed x = new FakeFeed(f0);
        FakeFeed y = new FakeFeed(f1);
        x.set(a0, block.timestamp, block.timestamp);
        y.set(a1, block.timestamp, block.timestamp);
        Currency a = Currency.wrap(address(0x7000));
        Currency b = Currency.wrap(address(0x8000));
        vm.prank(owner);
        price.addPair(a, b, IChainlinkFeed(address(x)), IChainlinkFeed(address(y)), d0, d1);
        (uint160 p,) = price.referencePrice(a, b);
        if (p != 0) {
            assertGe(p, TickMath.MIN_SQRT_PRICE, "below the pool's range");
            assertLt(p, TickMath.MAX_SQRT_PRICE, "above the pool's range");
        }
    }

    /// @notice Whatever a sequencer uptime feed answers (any status, any time, even in the future), the adapter never
    ///         reverts, and it gives a price only when the sequencer has been up for longer than the grace period.
    function testFuzz_anySequencerAnswer(int256 status, uint256 since) public {
        FakeFeed seq = new FakeFeed(0);
        ChainlinkReferencePrice l2 = new ChainlinkReferencePrice(owner, IChainlinkFeed(address(seq)));
        vm.prank(owner);
        l2.addPair(c0, c1, IChainlinkFeed(address(usdc)), IChainlinkFeed(address(eth)), 6, 18);
        seq.set(status, since, since);
        (uint160 p,) = l2.referencePrice(c0, c1);
        bool up = status == 0 && since != 0 && since < block.timestamp && block.timestamp - since > 3600;
        assertEq(p != 0, up, "a price while the sequencer is not known to be up");
    }

    /// @notice A higher price for currency0 never gives a lower pool price.
    function testFuzz_monotonic(uint256 a, uint256 b) public {
        a = bound(a, 1, 1e20);
        b = bound(b, a, 1e20);
        usdc.set(int256(a), block.timestamp, block.timestamp);
        (uint160 pa,) = price.referencePrice(c0, c1);
        usdc.set(int256(b), block.timestamp, block.timestamp);
        (uint160 pb,) = price.referencePrice(c0, c1);
        if (pa != 0 && pb != 0) assertGe(pb, pa, "price fell when currency0 rose");
    }
}
