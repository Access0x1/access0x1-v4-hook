// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {V4Quoter} from "@uniswap/v4-periphery/src/lens/V4Quoter.sol";
import {IV4Quoter} from "@uniswap/v4-periphery/src/interfaces/IV4Quoter.sol";
import {Store} from "../src/libraries/Store.sol";

/// A router finds a pool by quoting it with Uniswap's own V4Quoter, then sends the swap. If the quote and the swap
/// ever differ, the route is wrong and the pool is dropped from routing. So, for every path a swap can take through
/// Mandate (a plain swap, the first swap of a block that re-centres the range, a swap filled first from waits, a
/// changing-fee pool, a swap that fills limit orders, exact output), the quote must equal what the same swap pays,
/// to the unit, in the same state. Each case also proves its path was really taken, so a pass cannot come from a
/// path that was skipped.
contract MandateQuoterTest is Fixture {
    using PoolIdLibrary for PoolKey;

    V4Quoter quoter;
    address swapper = makeAddr("swapper");

    function setUp() public override {
        super.setUp();
        quoter = new V4Quoter(manager);
        _fund(alice);
        _fund(bob);
        _fundSwapper(swapper);
    }

    // ---------------------------------------------------------------- the check

    function _quoteIn(bool zeroForOne, uint128 amountIn) internal returns (uint256 amountOut, uint256 gas) {
        return quoter.quoteExactInputSingle(
            IV4Quoter.QuoteExactSingleParams({poolKey: key, zeroForOne: zeroForOne, exactAmount: amountIn, hookData: ""})
        );
    }

    function _quoteOut(bool zeroForOne, uint128 amountOut) internal returns (uint256 amountIn, uint256 gas) {
        return quoter.quoteExactOutputSingle(
            IV4Quoter.QuoteExactSingleParams({poolKey: key, zeroForOne: zeroForOne, exactAmount: amountOut, hookData: ""})
        );
    }

    /// Quote an exact-input swap, send it, and require the quote to be what the swapper received, to the unit.
    function _quoteIsTheSwap_in(bool zeroForOne, uint128 amountIn) internal returns (uint256 out, uint256 gas) {
        (out, gas) = _quoteIn(zeroForOne, amountIn);
        BalanceDelta d = _swap(swapper, zeroForOne, amountIn);
        (int128 paid, int128 got) = zeroForOne ? (d.amount0(), d.amount1()) : (d.amount1(), d.amount0());
        assertEq(paid, -int128(amountIn), "the whole input was spent");
        assertEq(uint256(uint128(got)), out, "quote == what the swap paid out");
    }

    /// Quote an exact-output swap, send it, and require the quote to be what the swapper paid in, to the unit.
    function _quoteIsTheSwap_out(bool zeroForOne, uint128 amountOut) internal returns (uint256 amountIn) {
        (amountIn,) = _quoteOut(zeroForOne, amountOut);
        vm.prank(swapper);
        BalanceDelta d = router.swap(
            key,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: int256(uint256(amountOut)),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            _plain(),
            ""
        );
        (int128 paid, int128 got) = zeroForOne ? (d.amount0(), d.amount1()) : (d.amount1(), d.amount0());
        assertEq(uint256(uint128(got)), amountOut, "the exact output was received");
        assertEq(uint256(uint128(-paid)), amountIn, "quote == what the swap took in");
    }

    // ---------------------------------------------------------------- the paths

    function test_quote_isTheSwap_onAPlainPool_bothDirections() public {
        _open();
        _join(alice, 1e18);
        (, uint256 gas) = _quoteIsTheSwap_in(true, 1e15);
        _quoteIsTheSwap_in(false, 1e15);
        _quoteIsTheSwap_in(true, 1e16);
        emit log_named_uint("quoter gas estimate, a plain swap (first of its block, no move)", gas);
    }

    function test_quote_isTheSwap_exactOutput_bothDirections() public {
        _open();
        _join(alice, 1e18);
        _quoteIsTheSwap_out(true, 1e15);
        _quoteIsTheSwap_out(false, 1e15);
    }

    /// The first swap of a block moves the range inside beforeSwap when the market has left it (plan 16, D2: here the
    /// market follows Chainlink 900 ticks, out of the range; the case used 300 before D2, which no longer moves).
    /// The quote runs that move too, so it prices the swap against the moved range, as the swap itself is.
    function test_quote_isTheSwap_whenTheSwapReCentresTheRange() public {
        _open();
        _join(alice, 1e18);
        _chainlinkAt(900);
        _arbitrage(swapper); // the market follows Chainlink, out of the range
        vm.roll(block.number + 1); // a new block: its first swap asks the rule
        int24 lowerBefore = hook.bookOf(id).lower;

        (uint256 out, uint256 gas) = _quoteIsTheSwap_in(true, 1e15);

        assertTrue(hook.bookOf(id).lower != lowerBefore, "control: this swap re-centred the range");
        assertGt(out, 0);
        emit log_named_uint("quoter gas estimate, a swap that re-centres", gas);
    }

    /// A swap filled first from waits gets its tokens through the hook's returned delta. The quote carries the same
    /// delta, so it pays the same: whole fills and partial fills.
    function test_quote_isTheSwap_whenWaitsFillTheSwap_wholeAndPart() public {
        _open();
        _join(alice, 1e18);
        vm.prank(bob);
        hook.park(key, false, 1e15, 0, 0);
        (uint160 before,) = _poolPrice();

        _quoteIsTheSwap_in(true, 4e14); // inside the wait
        (uint160 mid,) = _poolPrice();
        assertEq(mid, before, "control: the wait filled it all, the pool's price did not move");

        _quoteIsTheSwap_in(true, 1e15); // the rest of the wait, then the pool
        (uint160 afterPart,) = _poolPrice();
        assertLt(afterPart, before, "control: the remainder traded in the pool");
    }

    /// In a changing-fee pool the hook sets each swap's fee in beforeSwap from the gap to Chainlink's price.
    function test_quote_isTheSwap_onAChangingFeePool_withAGap() public {
        key = _keyWith(LPFeeLibrary.DYNAMIC_FEE_FLAG, SPACING);
        id = key.toId();
        Store.Settings memory s = _settings();
        (s.feeBase, s.feeCap, s.gapSlope, s.moveSlope) = (500, 10_000, 10, 5);
        _openPool(key, s, 1200);
        _join(alice, 1e18);
        _chainlinkAt(80); // a gap of 80 ticks: the gap term is live

        (uint256 outWithGap,) = _quoteIsTheSwap_in(true, 1e15);
        (uint256 outBack,) = _quoteIsTheSwap_in(false, 1e15);
        assertGt(outWithGap, 0);
        assertGt(outBack, 0);
    }

    /// A swap that carries the price across a limit order: the order is filled in afterSwap, which returns no delta,
    /// so the swapper's amounts are the pool's and the quote matches.
    function test_quote_isTheSwap_whenTheSwapFillsALimitOrder() public {
        _open();
        _join(alice, 1e18);
        vm.prank(bob);
        hook.place(key, 120, true, 1e18); // sells token0 between ticks 120 and 180
        _quoteIsTheSwap_in(false, 2e16);
        (, int24 tick) = _poolPrice();
        assertGt(tick, 180, "control: the swap crossed the order");
    }

    /// A swap larger than the range can fill: the swap stops where the liquidity ends and spends less than asked, and
    /// the quoter refuses to quote it (NotEnoughLiquidity, Uniswap's own check for every v4 pool, hooked or not). A
    /// router therefore never sends a size the pool cannot fill in full. Found by the fuzz below on 2026-11-21: a
    /// 49,999,999,999,018,865 swap against a range holding 29,553,010,879,137,170 of each token.
    function test_quote_refusesASwapLargerThanTheRange_asForAnyV4Pool() public {
        _open();
        _join(alice, 1e18);
        uint128 tooBig = 5e16;
        vm.expectRevert();
        _quoteIn(false, tooBig);
        BalanceDelta d = _swap(swapper, false, tooBig);
        assertGt(d.amount1(), -int128(tooBig), "control: the swap really did run out of range");
    }

    /// Any amount the range can fill, either direction, Chainlink anywhere the rule still acts, with or without a
    /// wait the other way, in the same block or a new one.
    function testFuzz_quote_isTheSwap(uint128 amountIn, bool zeroForOne, int24 chainlinkTick, bool waiting, bool newBlock)
        public
    {
        _open();
        _join(alice, 1e18); // 29,553,010,879,137,170 of each token in the range -600..600
        amountIn = uint128(bound(amountIn, 1e6, 1e16));
        chainlinkTick = int24(bound(chainlinkTick, -110, 110));
        _chainlinkAt(chainlinkTick);
        if (waiting) {
            vm.prank(bob);
            hook.park(key, !zeroForOne, 5e15, 0, 0);
        }
        if (newBlock) vm.roll(block.number + 1);
        _quoteIsTheSwap_in(zeroForOne, amountIn);
        _quoteIsTheSwap_in(!zeroForOne, amountIn / 2 + 1); // a second swap in the same block, the other way
    }
}
