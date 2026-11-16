// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {Compass} from "../src/libraries/Compass.sol";

/// STEER A, the rule: from the first swap of a block the range follows Chainlink, inside the bounds,
/// and a swap is never refused because of it (02 section 4).
contract MandateSteerRuleTest is Fixture {
    using PoolIdLibrary for PoolKey;

    uint256 constant SHARES = 1e18;
    address swapper = makeAddr("swapper");

    function setUp() public virtual override {
        super.setUp();
        _open(); // range -600..600, width 1200, offset limit 120
        _fund(alice);
        _fundSwapper(swapper);
        _join(alice, SHARES);
    }

    function _range() internal view returns (int24 lower, int24 upper) {
        Store.Book memory b = hook.bookOf(id);
        return (b.lower, b.upper);
    }

    /// Chainlink moves to `tick`, the market follows, a new block starts.
    function _marketMovesTo(int24 tick) internal {
        _chainlinkAt(tick);
        _arbitrage(swapper);
        vm.roll(block.number + 1);
    }

    // ---- DOES ----

    function test_rule_whenChainlinkMovesPastTheOffsetLimit_theFirstSwapOfTheBlockRecentres() public {
        _marketMovesTo(300);
        vm.expectEmit(address(hook));
        emit IMandate.Moved(id, -300, 900, false);
        _swap(swapper, true, 1e12);
        (int24 lower, int24 upper) = _range();
        assertEq(lower, -300);
        assertEq(upper, 900);
        assertGt(_rangeLiquidity(), 0); // the money went back into the range at its new place
    }

    function test_rule_keepsTheSharesAndTheSupply_andTheHoldersCanStillLeave() public {
        _marketMovesTo(300);
        _swap(swapper, true, 1e12);
        assertEq(_supply(), SHARES);
        (uint256 out0, uint256 out1) = _exit(alice, SHARES - 1000);
        assertGt(out0, 0);
        assertGt(out1, 0);
    }

    function test_rule_whatDoesNotFitTheNewRangeStaysIdle_andIsCoveredByClaims() public {
        _marketMovesTo(300);
        _swap(swapper, true, 1e12);
        Store.Book memory b = hook.bookOf(id);
        assertGt(b.idle0 + b.idle1, 0);
        assertGe(manager.balanceOf(address(hook), key.currency0.toId()), b.idle0);
        assertGe(manager.balanceOf(address(hook), key.currency1.toId()), b.idle1);
        assertEq(token0.balanceOf(address(hook)), 0);
    }

    /// A move changes where the money works, not what the shares are worth: the ratio does not fall
    /// (it rises by the fees the move collected, and by no more than those). Both directions.
    function test_rule_aMoveDoesNotChangeWhatTheSharesAreWorth() public {
        int24[2] memory ticks = [int24(300), int24(-300)];
        for (uint256 i; i < 2; ++i) {
            uint256 snap = vm.snapshotState();
            _marketMovesTo(ticks[i]);
            uint256 before = _ratio();
            _swap(swapper, true, 1e12);
            (int24 lower,) = _range();
            assertEq(lower, ticks[i] - 600);
            uint256 afterMove = _ratio();
            assertGe(afterMove + 1e9, before); // a billionth of rounding
            assertLe(afterMove, before + before / 100);
            vm.revertToState(snap);
        }
    }

    /// Only the FIRST swap of a block asks the rule. A later swap of the same block never moves the range.
    function test_rule_onlyTheFirstSwapOfABlockAsks() public {
        vm.roll(block.number + 1);
        _swap(swapper, true, 1e12); // first swap: Chainlink has not moved, nothing to do
        _chainlinkAt(300);
        _arbitrage(swapper); // the market follows inside the same block
        _swap(swapper, true, 1e12);
        (int24 lower,) = _range();
        assertEq(lower, -600);
        vm.roll(block.number + 1);
        _swap(swapper, true, 1e12);
        (lower,) = _range();
        assertEq(lower, -300);
    }

    function test_rule_aRangeStillInsideTheBounds_isLeftAlone() public {
        _marketMovesTo(120); // exactly the offset limit: still inside
        _swap(swapper, true, 1e12);
        (int24 lower, int24 upper) = _range();
        assertEq(lower, -600);
        assertEq(upper, 600);
    }

    function test_rule_movesAtMostOncePerBlock_andOnlyFromTheFirstSwap() public {
        _marketMovesTo(300);
        _swap(swapper, true, 1e12); // first swap of the block: moves
        _chainlinkAt(900);
        _arbitrage(swapper); // later swaps of the same block: no second move
        (int24 lower,) = _range();
        assertEq(lower, -300);
        vm.roll(block.number + 1);
        _swap(swapper, true, 1e12);
        (lower,) = _range();
        assertEq(lower, 300);
    }

    // ---- a swap is never refused ----

    function test_rule_withAStalePrice_theSwapGoesOnWithTheOldRange_andSaysWhy() public {
        _marketMovesTo(300);
        vm.warp(block.timestamp + 3601);
        vm.expectEmit(address(hook));
        emit IMandate.RecentreSkipped(id, IMandate.NoPrice.selector);
        _swap(swapper, true, 1e12);
        (int24 lower,) = _range();
        assertEq(lower, -600);
    }

    /// The move would be sandwiched if it happened while the pool's price is pushed away from Chainlink's.
    function test_rule_whileThePoolsPriceIsFarFromChainlinks_theRangeDoesNotMove() public {
        _chainlinkAt(300); // Chainlink moved; nobody traded the pool there yet
        vm.roll(block.number + 1);
        vm.expectEmit(address(hook));
        emit IMandate.RecentreSkipped(id, IMandate.PoolPriceOff.selector);
        _swap(swapper, true, 1e12);
        (int24 lower,) = _range();
        assertEq(lower, -600);
    }

    /// A swapper cannot use up the block's one attempt by sending too little gas for the move.
    function test_rule_aSwapWithTooLittleGasDoesNotUseUpTheBlocksAttempt() public {
        _marketMovesTo(300);
        for (uint256 gasLimit = 150_000; gasLimit <= 700_000; gasLimit += 25_000) {
            uint256 snap = vm.snapshotState();
            vm.prank(swapper);
            (bool ok,) = address(router).call{gas: gasLimit}(
                abi.encodeCall(
                    router.swap,
                    (key, _params(true, 1e12), _plain(), "")
                )
            );
            if (ok) {
                // whatever this swap did, the rule still moves the range in this block
                _swap(swapper, true, 1e12);
                (int24 lower,) = _range();
                assertEq(lower, -300, "the block's attempt was used up without a move");
            }
            vm.revertToState(snap);
        }
    }

    // ---- NEVER ----

    /// "Only Chainlink moves the centre": swaps of any size and direction leave the range where it is.
    function testFuzz_rule_swapsAloneNeverMoveTheRange(uint256 amountIn, bool zeroForOne, uint8 blocks) public {
        amountIn = bound(amountIn, 1e9, 1e30);
        for (uint256 i; i < bound(blocks, 1, 3); ++i) {
            vm.roll(block.number + 1);
            (, int24 tick) = _poolPrice();
            if (zeroForOne ? tick > TickMath.MIN_TICK + 1 : tick < TickMath.MAX_TICK - 1) {
                _swap(swapper, zeroForOne, amountIn);
            }
            zeroForOne = !zeroForOne;
        }
        (int24 lower, int24 upper) = _range();
        assertEq(lower, -600);
        assertEq(upper, 600);
    }

    /// "The range stays inside the bounds": wherever Chainlink goes, after the rule ran the range is
    /// either inside the bounds around Chainlink's tick, or it did not move at all.
    function testFuzz_rule_theRangeIsInsideTheBoundsOrUnmoved(int24 tick, uint256 amountIn) public {
        tick = int24(bound(tick, -20_000, 20_000));
        amountIn = bound(amountIn, 1e9, 1e15);
        _marketMovesTo(tick);
        _swap(swapper, tick < 0, amountIn);
        (int24 lower, int24 upper) = _range();
        Compass.Bounds memory bounds = Compass.Bounds(600, 6000, 120);
        bool inside = Compass.inside(bounds, lower, upper, tick, SPACING);
        assertTrue(inside || (lower == -600 && upper == 600));
        assertEq(upper - lower, 1200); // the rule keeps the width
        if (tick > 121 || tick < -121) assertTrue(inside, "the market moved and was followed, so the range must follow");
    }
}
