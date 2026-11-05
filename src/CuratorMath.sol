// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

/// @title CuratorMath
/// @notice The pure maths of Access0x1V4Hook: where a range sits, whether a range is inside a pool's bounds, what a
///         basket is worth, and how large a performance fee is. No storage, no calls, so every rule can be fuzzed alone.
library CuratorMath {
    /// @dev 1e18 = a ratio of 1.0 (the pool is worth exactly what holding would be).
    uint256 internal constant ONE = 1e18;
    uint256 internal constant BPS = 10_000;

    /// @notice What: the lowest and highest ticks a range may use for this tick spacing.
    function usableTicks(int24 spacing) internal pure returns (int24 lo, int24 hi) {
        // Dividing first is the point: it rounds each bound towards zero onto the grid.
        // forge-lint: disable-next-item(divide-before-multiply)
        lo = (TickMath.MIN_TICK / spacing) * spacing;
        // forge-lint: disable-next-item(divide-before-multiply)
        hi = (TickMath.MAX_TICK / spacing) * spacing;
    }

    /// @notice What: `tick` rounded down to a multiple of `spacing` (towards minus infinity, also for negative ticks).
    function floorTo(int24 tick, int24 spacing) internal pure returns (int24) {
        int24 r = tick % spacing;
        return r < 0 ? tick - r - spacing : tick - r;
    }

    /// @notice What: the range a rule places: half-width `width` either side of `centre + offset`, on the tick grid.
    /// @dev Why: the caller has already clamped width to [wMin, wMax] and |offset| to oMax, with oMax < wMin, so the
    ///      range always contains `centre` (testFuzz_RuleRangeInBounds proves it).
    ///      How: a = floor(centre + offset); lower = a - w, upper = a + w + spacing, with w = width rounded down to
    ///      the grid; then pulled inside the usable ticks.
    function place(int24 centre, uint24 width, int24 offset, int24 spacing)
        internal
        pure
        returns (int24 lower, int24 upper)
    {
        // width is clamped to wMax, which openPool holds to at most MAX_TICK, so it fits int24.
        // forge-lint: disable-next-item(unsafe-typecast)
        int24 w = int24(width) - int24(width) % spacing;
        int24 a = floorTo(centre + offset, spacing);
        (int24 lo, int24 hi) = usableTicks(spacing);
        lower = a - w < lo ? lo : a - w;
        upper = a + w + spacing > hi ? hi : a + w + spacing;
    }

    /// @notice What: whether [lower, upper) is a range the pool's bounds allow around `centre`.
    /// @dev Why: a curator's signed intent is held to exactly what the rule could have placed, so a rogue curator cannot
    ///      move liquidity anywhere the rule could not.
    ///      How: on the grid; contains the centre; full width in [2 wMin, 2 wMax + spacing]; its middle within
    ///      oMax + spacing of the centre.
    function inBounds(int24 centre, int24 lower, int24 upper, int24 spacing, uint24 wMin, uint24 wMax, uint24 oMax)
        internal
        pure
        returns (bool)
    {
        if (lower % spacing != 0 || upper % spacing != 0) return false;
        (int24 lo, int24 hi) = usableTicks(spacing);
        if (lower < lo || upper > hi || lower > centre || upper <= centre) return false;
        int256 full = int256(upper) - lower;
        if (full < 2 * int256(uint256(wMin)) || full > 2 * int256(uint256(wMax)) + spacing) return false;
        int256 mid = (int256(lower) + upper) / 2;
        int256 off = mid > centre ? mid - centre : centre - mid;
        return off <= int256(uint256(oMax)) + spacing;
    }

    /// @notice What: the token amounts `liquidity` holds between two prices when the price is `sqrtP`, rounded down.
    function amountsFor(uint160 sqrtP, uint160 sqrtA, uint160 sqrtB, uint128 liquidity)
        internal
        pure
        returns (uint256 a0, uint256 a1)
    {
        if (liquidity == 0) return (0, 0);
        if (sqrtP <= sqrtA) {
            a0 = SqrtPriceMath.getAmount0Delta(sqrtA, sqrtB, liquidity, false);
        } else if (sqrtP >= sqrtB) {
            a1 = SqrtPriceMath.getAmount1Delta(sqrtA, sqrtB, liquidity, false);
        } else {
            a0 = SqrtPriceMath.getAmount0Delta(sqrtP, sqrtB, liquidity, false);
            a1 = SqrtPriceMath.getAmount1Delta(sqrtA, sqrtP, liquidity, false);
        }
    }

    /// @notice What: a basket's value in token1 at price `sqrtP` (token1 per token0 = sqrtP^2 / 2^192).
    /// @dev How: a0 * (sqrtP^2 / 2^96) / 2^96 + a1; the inner product fits in 256 bits for any valid sqrtP.
    function value(uint256 a0, uint256 a1, uint160 sqrtP) internal pure returns (uint256) {
        uint256 priceX96 = FullMath.mulDiv(sqrtP, sqrtP, 1 << 96);
        return FullMath.mulDiv(a0, priceX96, 1 << 96) + a1;
    }

    /// @notice What: the performance fee in new shares, for a pool whose value ratio rose from `hwm` to `ratio`.
    /// @dev Why: the curator is paid only on value above the previous peak, and never more than `feeBps` of that gain.
    ///      How: supply * feeBps * (ratio - hwm) / (BPS * ratio). Minting dilutes, so the fee's value is
    ///      feeShares / (supply + feeShares) of the pool, which is at most feeBps of the gain (testFuzz_FeeNeverAboveCap).
    function feeShares(uint256 supply, uint256 ratio, uint256 hwm, uint16 feeBps) internal pure returns (uint256) {
        if (ratio <= hwm || feeBps == 0) return 0;
        return FullMath.mulDiv(supply, uint256(feeBps) * (ratio - hwm), BPS * ratio);
    }

    /// @notice What: how much of the unvested fee to burn when the ratio falls back from `level` towards `base`.
    /// @dev Why: a fee paid on a gain that has since disappeared goes back to the LPs (clawback).
    ///      How: unvested * (level - ratio) / (level - base), all of it at or below `base`, none at or above `level`.
    function clawback(uint256 unvested, uint256 ratio, uint256 base, uint256 level) internal pure returns (uint256) {
        if (unvested == 0 || ratio >= level) return 0;
        if (ratio <= base || level <= base) return unvested;
        return FullMath.mulDiv(unvested, level - ratio, level - base);
    }

    /// @notice What: `x` clamped to [lo, hi].
    function clamp(uint24 x, uint24 lo, uint24 hi) internal pure returns (uint24) {
        return x < lo ? lo : (x > hi ? hi : x);
    }

    /// @notice What: `x` clamped to [-m, m].
    function clampSigned(int24 x, uint24 m) internal pure returns (int24) {
        // m is oMax, below wMin, which openPool holds to at most MAX_TICK, so it fits int24.
        // forge-lint: disable-next-line(unsafe-typecast)
        int24 s = int24(m);
        return x < -s ? -s : (x > s ? s : x);
    }

    /// @notice What: |a - b| as an unsigned number.
    function gap(int24 a, int24 b) internal pure returns (uint256) {
        // Each branch subtracts the smaller from the larger, so the difference is never negative.
        // forge-lint: disable-next-item(unsafe-typecast)
        return a > b ? uint256(int256(a) - b) : uint256(int256(b) - a);
    }
}
