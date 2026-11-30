// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {MirrorFeed} from "../script/utils/MirrorFeed.sol";

/// The testnet mirror of a Chainlink 4663 feed (script/utils/MirrorFeed.sol): only its keeper pushes; a round carries the source
/// round's updatedAt, never later than this chain's clock; a copy of a round already copied, or an older one, is refused, so a price
/// never looks fresher than Chainlink's own; every round stays readable; it refuses to exist on any chain but 46630 and anvil.
contract MirrorFeedTest is Test {
    address constant KEEPER = address(0x99e86cEE28dbDB448BbE82a5aCFD2a7BE54B497d);
    address constant SOURCE = address(0x4A1166a659A55625345e9515b32adECea5547C38);
    MirrorFeed feed;

    function setUp() public {
        vm.chainId(46630);
        vm.warp(1_800_000_000);
        feed = new MirrorFeed(KEEPER, SOURCE, 8, "TESTNET MIRROR of Chainlink 4663 Robinhood TSLA / USD", 41254000000, 1_799_999_000);
    }

    function test_firstRoundIsTheSourceRound() public view {
        (uint80 id, int256 a, uint256 started, uint256 updated, uint80 answered) = feed.latestRoundData();
        assertEq(id, 1);
        assertEq(a, 41254000000);
        assertEq(updated, 1_799_999_000);
        assertEq(started, updated);
        assertEq(answered, id);
        assertEq(feed.keeper(), KEEPER);
        assertEq(feed.source(), SOURCE);
        assertEq(feed.decimals(), 8);
    }

    function test_onlyTheKeeperPushes() public {
        vm.expectRevert(MirrorFeed.NotKeeper.selector);
        feed.push(1, 1_799_999_500);
        vm.prank(KEEPER);
        feed.push(41300000000, 1_799_999_500);
        (, int256 a,, uint256 t,) = feed.latestRoundData();
        assertEq(a, 41300000000);
        assertEq(t, 1_799_999_500);
    }

    function test_aRoundAlreadyCopiedOrOlderIsRefused() public {
        vm.startPrank(KEEPER);
        vm.expectRevert(MirrorFeed.NotNewer.selector);
        feed.push(41254000000, 1_799_999_000);
        vm.expectRevert(MirrorFeed.NotNewer.selector);
        feed.push(41254000000, 1_799_998_999);
        vm.stopPrank();
    }

    function test_aTimeAheadOfThisChainIsTheChainsClock() public {
        vm.prank(KEEPER);
        feed.push(41300000000, 1_800_000_030);
        (,,, uint256 t,) = feed.latestRoundData();
        assertEq(t, block.timestamp);
        // and the same source round again is then refused: it cannot be stamped later a second time
        vm.warp(block.timestamp + 60);
        vm.prank(KEEPER);
        vm.expectRevert(MirrorFeed.NotNewer.selector);
        feed.push(41300000000, 1_800_000_000);
    }

    function test_badAnswersAreRefused() public {
        vm.startPrank(KEEPER);
        vm.expectRevert(MirrorFeed.BadAnswer.selector);
        feed.push(0, 1_799_999_500);
        vm.expectRevert(MirrorFeed.BadAnswer.selector);
        feed.push(-1, 1_799_999_500);
        vm.stopPrank();
    }

    function test_everyRoundStaysReadable() public {
        vm.prank(KEEPER);
        feed.push(41300000000, 1_799_999_500);
        (uint80 id, int256 a,, uint256 t,) = feed.getRoundData(1);
        assertEq(id, 1);
        assertEq(a, 41254000000);
        assertEq(t, 1_799_999_000);
        vm.expectRevert(MirrorFeed.NoRound.selector);
        feed.getRoundData(3);
    }

    function test_refusesAnyOtherChain() public {
        vm.chainId(4663);
        vm.expectRevert(MirrorFeed.TestnetOnly.selector);
        new MirrorFeed(KEEPER, SOURCE, 8, "x", 1, 1);
        vm.chainId(1);
        vm.expectRevert(MirrorFeed.TestnetOnly.selector);
        new MirrorFeed(KEEPER, SOURCE, 8, "x", 1, 1);
    }

    function testFuzz_timeNeverAheadAndAlwaysRising(uint256 t1, uint256 t2) public {
        t1 = bound(t1, 1_799_999_001, 1_900_000_000);
        t2 = bound(t2, 0, 1_900_000_000);
        vm.prank(KEEPER);
        feed.push(5, t1);
        (,,, uint256 got1,) = feed.latestRoundData();
        assertLe(got1, block.timestamp);
        uint256 want2 = t2 > block.timestamp ? block.timestamp : t2;
        vm.prank(KEEPER);
        if (want2 <= got1) {
            vm.expectRevert(MirrorFeed.NotNewer.selector);
            feed.push(6, t2);
        } else {
            feed.push(6, t2);
            (,,, uint256 got2,) = feed.latestRoundData();
            assertEq(got2, want2);
        }
    }
}
