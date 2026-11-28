// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {Vm} from "forge-std/Vm.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";

/// STEER A, the rule (plan 16, D2): from the first swap of a block, when the price has left the range by a grid step or
/// more, the range is placed next to the price with everything the pool holds; a swap is never refused because of it.
contract MandateSteerRuleTest is Fixture {
    using PoolIdLibrary for PoolKey;

    uint256 constant SHARES = 1e18;
    address swapper = makeAddr("swapper");

    function setUp() public virtual override {
        super.setUp();
        _open(); // range -600..600, width 1200, offset limit 120
        _fund(alice);
        _fund(bob);
        _fundSwapper(swapper);
        _join(alice, SHARES);
    }

    function _range() internal view returns (int24 lower, int24 upper) {
        Store.Book memory b = hook.bookOf(id);
        return (b.lower, b.upper);
    }

    function _floor(int24 tick) internal pure returns (int24) {
        int24 q = tick / SPACING;
        if (tick % SPACING < 0) q -= 1;
        return q * SPACING;
    }

    /// next to `tick`: ending at its grid tick at the lowest, starting one spacing above it at the highest
    function _nextTo(int24 tick) internal view returns (bool) {
        (int24 lower, int24 upper) = _range();
        return upper >= _floor(tick) && lower <= _floor(tick) + SPACING;
    }

    /// A swap of one unit, its limit one step past the pool's price: it asks the rule and moves (almost) nothing.
    function _nudge() internal {
        (uint160 p,) = _poolPrice();
        vm.prank(swapper);
        router.swap(key, SwapParams({zeroForOne: true, amountSpecified: -1, sqrtPriceLimitX96: p - 1}), _plain(), "");
    }

    /// Chainlink moves to `tick`, the market follows, a new block starts.
    function _marketMovesTo(int24 tick) internal {
        _chainlinkAt(tick);
        _arbitrage(swapper);
        vm.roll(block.number + 1);
    }

    // ---- DOES ----

    function test_rule_whenTheMarketLeavesTheRange_theFirstSwapOfTheBlockPutsItBackNextToThePrice() public {
        _marketMovesTo(900);
        vm.recordLogs();
        _swap(swapper, true, 1e12);
        (int24 lower, int24 upper) = _range();
        assertTrue(_nextTo(900), "the range is not next to the price");
        assertEq(upper - lower, 1200); // the rule keeps the width
        assertGt(_rangeLiquidity(), 0); // the money went back into the range at its new place
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bool said;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(hook) && logs[i].topics[0] == IMandate.Moved.selector) {
                (int24 l, int24 u, bool bySignature) = abi.decode(logs[i].data, (int24, int24, bool));
                assertEq(l, lower);
                assertEq(u, upper);
                assertFalse(bySignature);
                said = true;
            }
        }
        assertTrue(said, "no Moved log");
    }

    function test_rule_keepsTheSharesAndTheSupply_andTheHoldersCanStillLeave() public {
        _marketMovesTo(900);
        _swap(swapper, true, 1e12);
        assertEq(_supply(), SHARES);
        (uint256 out0, uint256 out1) = _exit(alice, SHARES - 1000);
        assertGt(out0 + out1, 0);
    }

    function test_rule_whatDoesNotFitTheNewRangeStaysIdle_andIsCoveredByClaims() public {
        _marketMovesTo(900);
        _swap(swapper, true, 1e12);
        Store.Book memory b = hook.bookOf(id);
        assertGe(manager.balanceOf(address(hook), key.currency0.toId()), b.idle0);
        assertGe(manager.balanceOf(address(hook), key.currency1.toId()), b.idle1);
        assertEq(token0.balanceOf(address(hook)), 0);
    }

    /// A move changes where the money works, not what the shares are worth: the ratio does not fall
    /// (it rises by the fees the move collected, and by no more than those). Both directions.
    function test_rule_aMoveDoesNotChangeWhatTheSharesAreWorth() public {
        int24[2] memory ticks = [int24(900), int24(-900)];
        for (uint256 i; i < 2; ++i) {
            uint256 snap = vm.snapshotState();
            _marketMovesTo(ticks[i]);
            uint256 before = _ratio();
            _swap(swapper, ticks[i] > 0, 1e12);
            assertTrue(_nextTo(ticks[i]), "the range did not move next to the price");
            uint256 afterMove = _ratio();
            assertGe(afterMove + 1e9, before); // a billionth of rounding
            assertLe(afterMove, before + before / 100);
            vm.revertToState(snap);
        }
    }

    /// Only the FIRST swap of a block asks the rule. A later swap of the same block never moves the range.
    function test_rule_onlyTheFirstSwapOfABlockAsks() public {
        vm.roll(block.number + 1);
        _swap(swapper, true, 1e12); // first swap: the price is inside the range, nothing to do
        _chainlinkAt(900);
        _arbitrage(swapper); // the market leaves the range inside the same block
        _nudge();
        (int24 lower,) = _range();
        assertEq(lower, -600);
        vm.roll(block.number + 1);
        _nudge();
        // the pool holds token1 and a trace of token0 (the first swap's fee, under a grid step's worth): a one-coin
        // range (fix rounds D11, D11a), ending at the grid tick under the pool's price (899 after the first nudge)
        (int24 movedLower, int24 movedUpper) = _range();
        assertTrue(movedLower != -600, "the next block's first swap did not move the range");
        assertEq(movedUpper, 840);
    }

    /// The price inside the range: the range already holds everything and is left alone, however far Chainlink is.
    function test_rule_aPriceInsideTheRange_isLeftAlone() public {
        _marketMovesTo(300);
        _swap(swapper, true, 1e12);
        (int24 lower, int24 upper) = _range();
        assertEq(lower, -600);
        assertEq(upper, 600);
        _chainlinkAt(5000); // nobody trades the pool there: its price is still inside, and the market's
        vm.roll(block.number + 1);
        _swap(swapper, true, 1e12);
        (lower, upper) = _range();
        assertEq(lower, -600);
        assertEq(upper, 600);
    }

    function test_rule_movesAtMostOncePerBlock_andOnlyFromTheFirstSwap() public {
        _marketMovesTo(900);
        _swap(swapper, true, 1e12); // first swap of the block: moves
        (int24 moved,) = _range();
        _chainlinkAt(3000);
        _arbitrage(swapper); // later swaps of the same block: no second move
        (int24 lower,) = _range();
        assertEq(lower, moved);
        vm.roll(block.number + 1);
        _swap(swapper, true, 1e12);
        assertTrue(_nextTo(3000));
    }

    // ---- a swap is never refused ----

    function test_rule_withAStalePrice_theSwapGoesOnWithTheOldRange_andSaysWhy() public {
        _marketMovesTo(900);
        vm.warp(block.timestamp + 3601);
        vm.expectEmit(address(hook));
        emit IMandate.RecentreSkipped(id, IMandate.NoPrice.selector);
        _swap(swapper, true, 1e12);
        (int24 lower,) = _range();
        assertEq(lower, -600);
    }

    /// The move would be sandwiched if it happened while the pool's price is pushed away from Chainlink's. Here the
    /// price stands outside the range on someone else's liquidity (a limit order), so it is the market's and the pool
    /// does not float: the rule looks at the pool's own price, finds it far from Chainlink's, and does not move.
    function test_rule_whileThePoolsPriceIsFarFromChainlinks_theRangeDoesNotMove() public {
        // fees in both coins, a third of the pool's size: the pool holds both in earnest once the price leaves the
        // range (a pool whose other coin is worth under a grid step is placed with no gap check, fix rounds D11, D11a)
        _churn(swapper, 1e15, 2);
        _feesInBothCoins(1e16);
        vm.prank(bob);
        hook.place(key, 900, true, 1e18); // sells token0 one spacing wide at 900..960
        vm.roll(block.number + 1);
        vm.prank(swapper); // pushes the price through the range and into the order
        router.swap(
            key,
            SwapParams({zeroForOne: false, amountSpecified: -1e30, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(930)}),
            _plain(),
            ""
        );
        assertGt(StateLibrary.getLiquidity(manager, id), 0, "control: the order is liquidity at the price");
        vm.roll(block.number + 1);
        vm.expectEmit(address(hook));
        emit IMandate.RecentreSkipped(id, IMandate.PoolPriceOff.selector);
        _swap(swapper, true, 1e9);
        (int24 lower,) = _range();
        assertEq(lower, -600);
    }

    /// A swapper cannot use up the block's one attempt by sending too little gas for the move.
    function test_rule_aSwapWithTooLittleGasDoesNotUseUpTheBlocksAttempt() public {
        _marketMovesTo(900);
        for (uint256 gasLimit = 150_000; gasLimit <= 800_000; gasLimit += 25_000) {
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
                assertTrue(_nextTo(900), "the block's attempt was used up without a move");
            }
            vm.revertToState(snap);
        }
    }

    // ---- NEVER ----

    /// "Only Chainlink moves the centre": swaps of any size and direction, Chainlink still, leave the range where it
    /// is. A swap that runs the price out of the range leaves it floating, and the rule then looks at Chainlink's
    /// price, which the range is still next to.
    /// Swaps alone, with Chainlink still at tick 0: the range stays where it is, or, once a swap has taken the pool
    /// through all of it (one coin left), it is placed on that coin's side of Chainlink's price, next to it (fix round
    /// D11). Never across Chainlink's price, always of the same width.
    function testFuzz_rule_swapsAloneNeverPutTheRangeAcrossChainlinksPrice(uint256 amountIn, bool zeroForOne, uint8 blocks)
        public
    {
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
        assertEq(upper - lower, 1200);
        // MUST NEVER HAPPEN: swaps alone move the range anywhere but where it was or next to Chainlink's price, on one side
        assertTrue((lower == -600 && upper == 600) || upper == 0 || lower == SPACING, "the range moved across Chainlink's price");
    }

    /// Wherever Chainlink goes and the market follows: after the rule ran, the range is unmoved (the price stayed
    /// inside it) or it is next to the price, always of the same width. "Inside" is the POOL's tick, as the plan's
    /// words define in range (lower <= tick < upper, plan 16 "D2 AND D1 IN DETAIL"), not Chainlink's: a market that
    /// falls to exactly the range's lower edge leaves v4's tick one under it (-601 for -600), outside the range.
    function testFuzz_rule_theRangeIsNextToThePriceOrUnmoved(int24 tick, uint256 amountIn) public {
        tick = int24(bound(tick, -20_000, 20_000));
        amountIn = bound(amountIn, 1e9, 1e12);
        _marketMovesTo(tick);
        (, int24 poolTick) = _poolPrice();
        _swap(swapper, tick > 0, amountIn);
        (int24 lower, int24 upper) = _range();
        assertEq(upper - lower, 1200); // the rule keeps the width
        if (poolTick >= -600 && poolTick < 600) {
            assertEq(lower, -600, "the price stayed inside, yet the range moved");
        } else {
            assertTrue(_nextTo(tick), "the market left the range, so the range must follow");
        }
    }

    /// The fuzz's edge, pinned (seed 0x3105...9a35, tick -600): the market falls to EXACTLY the range's lower edge.
    /// v4 leaves the pool's tick at -601, outside the range (lower <= tick < upper), and the range no longer holds the
    /// price (the PoolManager holds no liquidity there): the pool holds token0 and at most a trace of token1, so the rule
    /// places it on token0's side of both prices (D11, D11a): lower = floor(max(-601, -600)) + 60 = -540.
    function test_rule_theMarketExactlyOnTheLowerEdge_isOutside_andTheToken0RangeStepsAboveIt() public {
        _marketMovesTo(-600);
        (, int24 poolTick) = _poolPrice();
        assertEq(poolTick, -601, "control: v4 puts an exact lower-edge price one tick under the range");
        assertEq(StateLibrary.getLiquidity(manager, id), 0, "control: the range does not hold the price");
        _swap(swapper, false, 1e9);
        (int24 lower, int24 upper) = _range();
        assertEq(lower, -540);
        assertEq(upper, 660);
        // MUST NEVER HAPPEN: a token0 range starts at or under either price
        assertGt(lower, poolTick);
        assertGt(lower, int24(-600));
    }

    /// The mirror edge: the market rises to EXACTLY the range's upper edge. v4's tick is 600, outside the range; the
    /// pool holds token1, and token1's side of both prices ends at floor(min(600, 600)) = 600: the range is already
    /// there, so the rule leaves it (not due).
    function test_rule_theMarketExactlyOnTheUpperEdge_isOutside_andTheToken1RangeIsAlreadyInPlace() public {
        _marketMovesTo(600);
        (, int24 poolTick) = _poolPrice();
        assertEq(poolTick, 600, "control: an exact upper-edge price is the upper tick itself");
        vm.recordLogs();
        _swap(swapper, true, 1e9);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            assertTrue(logs[i].emitter != address(hook) || logs[i].topics[0] != IMandate.Moved.selector, "moved");
        }
        (int24 lower, int24 upper) = _range();
        assertEq(lower, -600);
        assertEq(upper, 600);
    }
}
