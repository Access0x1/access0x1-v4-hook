// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Store} from "../src/libraries/Store.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Review3Base} from "./Mandate.review3.t.sol";

/// Fix round S15 (plan 16, part J): the fourth cold read's unheld line. With `Curation._traceNow` handing the measure
/// the POOL's sqrt price instead of Chainlink's, the 42 tests of the review2 and review3 files still passed. `_traceNow`
/// is the rule's own question "is this pool one coin, and is its range where that coin's placement puts it?"
/// (`_sideDue`, asked before any move). These tests drive the hook only from the outside, at a pushed floating price
/// where the two prices give the question different answers, and go red when the question is asked at the pool's price.
contract MandateReview4WiringTest is Review3Base {
    using PoolIdLibrary for PoolKey;

    /// The reviewer's pool (a join of 1e18, two round trips of 1e15: a trace of token0 beside the token1), Chainlink
    /// 2,000 ticks up, the market following, and a stranger's free push of the empty price on to `pushTo`; then the
    /// next block's first swap places the range on token1's side of both prices: just under Chainlink's 2,000 (at 1,980).
    function _placedUnderAPush(int24 pushTo) internal {
        _pushed(1, 1e15, pushTo, false);
        vm.recordLogs();
        _nudgeDown();
        assertEq(_countMoved(vm.getRecordedLogs()), 1, "control: the rule placed the pushed pool");
        assertEq(hook.bookOf(id).upper, _floor(2000, key.tickSpacing), "control: the range is just under Chainlink's price");
        assertGt(hook.bookOf(id).idle0, 0, "control: a trace of token0 is idle");
    }

    /// Pushed far (150,000 against Chainlink's 2,000): valued at the pool's price the trace of token0 is the larger
    /// coin, so the question asked there finds the range "away" from token0's side on every block and moves it again,
    /// to the same place, each block (a move every block costs every first swap the move's gas). At Chainlink's price
    /// the pool is token1 and its range is already in its place: no block moves it.
    function test_S15_aOneCoinRangeInItsPlace_isNotMovedAgain_whileTheStrangersPushHolds() public {
        _placedUnderAPush(150_000);
        Store.Book memory placed = hook.bookOf(id);
        for (uint256 i; i < 5; ++i) {
            vm.recordLogs();
            _nudgeDown();
            Vm.Log[] memory logs = vm.getRecordedLogs();
            // MUST NEVER HAPPEN: a range already where its coin puts it is moved again because of a stranger's push
            assertEq(_countMoved(logs), 0, "a one-coin range in its place was moved again (measured at the pool's price)");
            assertFalse(_skippedWith(logs, IMandate.PoolPriceOff.selector), "a block was skipped");
        }
        assertEq(hook.bookOf(id).lower, placed.lower, "the range moved");
        _assertHeld("pushed 150000, 5 blocks on");
    }

    /// In the band (100,000 against Chainlink's 2,000): valued at the pool's price the trace of token0 is worth more
    /// than a grid step, so the question asked there counts two coins and falls to the two-coin test, which looks at
    /// Chainlink's tick of a floating pool and finds it inside the old range: "not due". Chainlink then falls to 1,500,
    /// into the range: a range of token1 reaching above Chainlink's price sells token1 under Chainlink's to whoever
    /// brings the pool's price down. At Chainlink's price the pool is token1 and the next block puts it just under 1,500.
    function test_S15_chainlinkFallsIntoAPushedOneCoinRange_theNextBlockPutsItUnderChainlinksPrice() public {
        _placedUnderAPush(100_000);
        _chainlinkAt(1500);
        vm.recordLogs();
        _nudgeDown();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        Store.Book memory b = hook.bookOf(id);
        (, int24 tick) = _poolPrice();
        // MUST NEVER HAPPEN: a one-coin range of token1 is left reaching above Chainlink's price
        assertEq(_countMoved(logs), 1, "the rule left the range where Chainlink's price fell into it");
        assertLe(b.upper, 1500, "the range of token1 straddles Chainlink's price");
        assertEq(b.upper, _floor(_min(tick, 1500), key.tickSpacing), "not next to the nearer price");
        _assertHeld("Chainlink fell to 1500");
    }
}
