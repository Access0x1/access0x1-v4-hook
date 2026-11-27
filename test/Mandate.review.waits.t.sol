// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {Store} from "../src/libraries/Store.sol";

/// The fix round of 2026-11-27, findings 4 and 5 (plan 16, D4 and D5), from the outside:
/// a swap of dust moves no one in the line, and a wait never fills a swap worse than the pool would.
contract MandateReviewWaitsTest is Fixture {
    using PoolIdLibrary for PoolKey;

    address swapper = makeAddr("swapper");

    function setUp() public override {
        super.setUp();
        _fund(alice);
        _fund(bob);
        _fund(stranger);
        _fundSwapper(swapper);
    }

    function _start() internal {
        _open();
        _join(alice, 1e18);
    }

    function _back(address who, uint256 number) internal returns (uint256 got0, uint256 got1) {
        uint256 b0 = token0.balanceOf(who);
        uint256 b1 = token1.balanceOf(who);
        vm.prank(who);
        hook.takeBack(key, number);
        return (token0.balanceOf(who) - b0, token1.balanceOf(who) - b1);
    }

    function _swapTo(bool zeroForOne, uint256 amountIn, uint160 limit) internal returns (BalanceDelta) {
        vm.prank(swapper);
        return router.swap(
            key,
            SwapParams({zeroForOne: zeroForOne, amountSpecified: -int256(amountIn), sqrtPriceLimitX96: limit}),
            _plain(),
            ""
        );
    }

    function _out(BalanceDelta d, bool zeroForOne) internal pure returns (uint256) {
        return uint256(uint128(zeroForOne ? d.amount1() : d.amount0()));
    }

    /// The swap's output with nobody waiting, and with `parked` of the output token waiting in front, from the same
    /// state; the wait is left in place for the caller to take back.
    function _bothWays(bool zeroForOne, uint256 amountIn, uint128 parked, uint160 limit)
        internal
        returns (uint256 alone, uint256 withWait, uint256 number)
    {
        uint256 snap = vm.snapshotState();
        alone = _out(_swapTo(zeroForOne, amountIn, limit), zeroForOne);
        vm.revertToState(snap);
        vm.prank(bob);
        number = hook.park(key, !zeroForOne, parked, 0, 0);
        withWait = _out(_swapTo(zeroForOne, amountIn, limit), zeroForOne);
    }

    function _farLimit(bool zeroForOne) internal pure returns (uint160) {
        return zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1;
    }

    // ---- D5: a dust swap moves no one (from T1) ----

    /// Two waits of 1e15. A swap of ONE unit the other way converts to nothing at Chainlink's price; it must not take
    /// either wait out of the line. The real swap after it is filled from the FIRST wait, and the second keeps its place.
    function test_review_aDustSwap_movesNoOneInTheLine_theFirstWaitTakesTheNextFill() public {
        _start();
        _chainlinkAt(-10); // one unit of token0 buys a little under one unit of token1, within the pool's fee
        vm.prank(bob);
        uint256 bobs = hook.park(key, false, 1e15, 0, 0);
        vm.prank(alice);
        uint256 hers = hook.park(key, false, 1e15, 0, 0);

        (uint160 p0,) = _poolPrice();
        _swap(swapper, true, 1); // the dust swap, by anyone
        vm.prank(stranger);
        uint256 late = hook.park(key, false, 1e15, 0, 0);

        (p0,) = _poolPrice();
        _swap(swapper, true, 1e14);
        (uint160 p1,) = _poolPrice();
        assertEq(p1, p0, "the real swap was not filled from a wait");

        (uint256 got0, uint256 left1) = _back(bob, bobs);
        assertEq(got0, 1e14, "bob, first in line, lost his place to a swap of dust");
        assertLt(left1, 1e15);
        (got0, left1) = _back(alice, hers);
        assertEq(got0, 0, "alice was filled ahead of bob");
        assertEq(left1, 1e15);
        (got0, left1) = _back(stranger, late);
        assertEq(got0, 0, "the late wait jumped the line");
        assertEq(left1, 1e15);
    }

    /// A wait whose WHOLE room converts to nothing is still done, as before: it never holds up the line behind it.
    function test_review_aWaitOfDust_isStillPassedOver() public {
        _start();
        _chainlinkAt(-10);
        vm.prank(bob);
        uint256 dust = hook.park(key, false, 1, 0, 0);
        vm.prank(alice);
        uint256 hers = hook.park(key, false, 1e15, 0, 0);
        _swap(swapper, true, 1e14);
        (uint256 got0,) = _back(alice, hers);
        assertEq(got0, 1e14, "a wait of dust held up the wait behind it");
        (uint256 dustGot0, uint256 dustLeft1) = _back(bob, dust);
        assertEq(dustGot0, 0, "the dust wait was paid for nothing");
        assertEq(dustLeft1, 1);
    }

    // ---- D4: a wait never fills a swap worse than the pool (from T3) ----

    /// Chainlink is 100 ticks worse for the swapper than the pool: selling token0, Chainlink is under the pool.
    function test_review_chainlinkWorseThanThePool_sellingToken0_theWaitNeverPaysLessThanThePool() public {
        _start();
        _chainlinkAt(-100);
        (uint256 alone, uint256 withWait, uint256 number) = _bothWays(true, 1e14, 1e15, _farLimit(true));
        assertGe(withWait, alone, "the swapper got less with a wait in front than the pool alone pays");
        (uint256 got0, uint256 left1) = _back(bob, number);
        assertEq(got0, 0, "the wait filled the swap below the pool's price");
        assertEq(left1, 1e15);
    }

    /// The mirror image: selling token1, Chainlink is over the pool.
    function test_review_chainlinkWorseThanThePool_sellingToken1_theWaitNeverPaysLessThanThePool() public {
        _start();
        _chainlinkAt(100);
        (uint256 alone, uint256 withWait, uint256 number) = _bothWays(false, 1e14, 1e15, _farLimit(false));
        assertGe(withWait, alone, "the swapper got less with a wait in front than the pool alone pays");
        (uint256 left0, uint256 got1) = _back(bob, number);
        assertEq(got1, 0, "the wait filled the swap above the pool's price");
        assertEq(left0, 1e15);
    }

    /// A swap names its worst price. Chainlink's price is within the pool's margin but past that limit: the wait
    /// does not fill it, and the pool stops at the limit. With the limit on the other side of Chainlink, it fills.
    function test_review_aSwapIsNeverFilledPastItsOwnPriceLimit() public {
        _start();
        _chainlinkAt(-5);
        vm.prank(bob);
        uint256 number = hook.park(key, false, 1e15, 0, 0);
        uint160 limit = TickMath.getSqrtPriceAtTick(-1); // over Chainlink's price: no token0 sold under it
        _swapTo(true, 1e14, limit);
        (uint160 p,) = _poolPrice();
        assertGe(p, limit, "the pool traded past the limit");
        (uint256 got0, uint256 left1) = _back(bob, number);
        assertEq(got0, 0, "the wait filled the swap past its own price limit");
        assertEq(left1, 1e15);

        // control: a limit under Chainlink's price is met, and the wait fills the swap
        vm.prank(bob);
        number = hook.park(key, false, 1e15, 0, 0);
        (uint160 before,) = _poolPrice();
        _swapTo(true, 1e14, TickMath.getSqrtPriceAtTick(-10));
        (p,) = _poolPrice();
        assertEq(p, before, "control: a limit that is met did not fill from the wait");
        (got0,) = _back(bob, number);
        assertEq(got0, 1e14);
    }

    /// The mirror image, selling token1: a ceiling under Chainlink's price.
    function test_review_aSwapSellingToken1_isNeverFilledPastItsOwnPriceLimit() public {
        _start();
        _chainlinkAt(5);
        vm.prank(bob);
        uint256 number = hook.park(key, true, 1e15, 0, 0);
        uint160 limit = TickMath.getSqrtPriceAtTick(1);
        _swapTo(false, 1e14, limit);
        (uint160 p,) = _poolPrice();
        assertLe(p, limit, "the pool traded past the limit");
        (uint256 left0, uint256 got1) = _back(bob, number);
        assertEq(got1, 0, "the wait filled the swap past its own price limit");
        assertEq(left0, 1e15);
    }

    /// Chainlink is better for the swapper than the pool: the wait fills at Chainlink's price for half the fee.
    function test_review_chainlinkBetterThanThePool_theWaitStillFills_atChainlinksPrice_forHalfTheFee() public {
        _start();
        _chainlinkAt(100);
        uint160 ref = TickMath.getSqrtPriceAtTick(100);
        uint256 gross = FullMath.mulDiv(FullMath.mulDiv(1e14, ref, 2 ** 96), ref, 2 ** 96);
        uint256 expected = gross - FullMath.mulDivRoundingUp(gross, FEE, 2_000_000);
        (uint256 alone, uint256 withWait, uint256 number) = _bothWays(true, 1e14, 1e15, _farLimit(true));
        assertEq(withWait, expected, "not filled at Chainlink's price less half the fee");
        assertGe(withWait, alone);
        (uint256 got0,) = _back(bob, number);
        assertEq(got0, 1e14);
    }

    /// Any gap between Chainlink and the pool (150 ticks either way), any fee of a changing-fee pool from its base to
    /// its cap, any amounts: the swapper's output with a wait in front is never under the pool-alone output. The rule is
    /// on price; amounts round. The fill rounds its output down and its half fee up (under 2 units against the swapper,
    /// as it always has), and the pool rounds the remainder apart from the whole (under 2 more): under 4 units per
    /// wait matched, and one wait here, so 3 is the most a correct hook can be under the pool alone.
    function testFuzz_review_aWaitInFront_neverPaysTheSwapperLessThanThePoolAlone(
        int256 gapTicks,
        uint256 feeSeed,
        uint256 amountIn,
        uint256 parked,
        bool zeroForOne
    ) public {
        gapTicks = bound(gapTicks, -150, 150);
        uint24 fee = uint24(bound(feeSeed, 500, 10_000));
        amountIn = bound(amountIn, 1, 1e16);
        parked = bound(parked, 1, 1e18);
        key = _keyWith(LPFeeLibrary.DYNAMIC_FEE_FLAG, SPACING);
        id = key.toId();
        Store.Settings memory s = _settings();
        (s.feeBase, s.feeCap) = (fee, 10_000); // no slopes: every swap pays the base, anywhere from 0.05% to the cap
        _openPool(key, s, 1200);
        _join(alice, 1e18);
        _chainlinkAt(int24(gapTicks));
        (uint256 alone, uint256 withWait,) = _bothWays(zeroForOne, amountIn, uint128(parked), _farLimit(zeroForOne));
        assertGe(withWait + 3, alone, "a wait in front paid the swapper less than the pool alone");
    }
}
