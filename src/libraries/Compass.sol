// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

/// @title Compass
/// @notice Where a pool's range may be. The bounds are chosen when the pool opens and never change;
///         nothing a strategy or a curator answers can put the range outside them.
/// @dev All numbers are ticks. A range's centre is `lower + width / 2`. The reference tick is Chainlink's.
library Compass {
    /// @param widthMin the narrowest the range may be
    /// @param widthMax the widest the range may be
    /// @param offsetMax how far the range's centre may be from the reference tick
    struct Bounds {
        int24 widthMin;
        int24 widthMax;
        int24 offsetMax;
    }

    error BadBounds();

    /// @notice The lowest and highest ticks a pool of this spacing can use.
    function usable(int24 spacing) internal pure returns (int24 low, int24 high) {
        low = TickMath.minUsableTick(spacing);
        high = TickMath.maxUsableTick(spacing);
    }

    /// @notice Refuses bounds that make no sense: widths are multiples of the spacing with
    ///         0 < widthMin <= widthMax; the offset is at least one spacing (so a centred range always
    ///         fits after rounding to the spacing) and below half the narrowest width (so the reference
    ///         price is always inside the range).
    function validate(Bounds memory b, int24 spacing) internal pure {
        (int24 low, int24 high) = usable(spacing);
        if (
            b.widthMin <= 0 || b.widthMin > b.widthMax || b.widthMin % spacing != 0 || b.widthMax % spacing != 0
                || b.widthMax > high - low || b.offsetMax < spacing || 2 * b.offsetMax >= b.widthMin
        ) revert BadBounds();
    }

    /// @notice The range of `width` ticks centred on the reference tick, on the pool's tick grid.
    function centre(int24 refTick, int24 width, int24 spacing) internal pure returns (int24 lower, int24 upper) {
        lower = _floor(int256(refTick) - width / 2, spacing);
        upper = lower + width;
    }

    /// @notice True when a range is on the grid, usable, and inside the bounds around the reference tick.
    function inside(Bounds memory b, int24 lower, int24 upper, int24 refTick, int24 spacing)
        internal
        pure
        returns (bool)
    {
        (int24 low, int24 high) = usable(spacing);
        if (lower >= upper || lower < low || upper > high) return false;
        if (lower % spacing != 0 || upper % spacing != 0) return false;
        int256 width = int256(upper) - lower;
        if (width < b.widthMin || width > b.widthMax) return false;
        int256 offset = int256(lower) + width / 2 - refTick;
        if (offset < 0) offset = -offset;
        return offset <= b.offsetMax;
    }

    /// @notice Squeezes ANY answer (a strategy's, a curator's) into the bounds: the width is clamped
    ///         between widthMin and widthMax, the centre is clamped to within offsetMax of the reference.
    /// @dev The result is `inside` whenever the reference tick is far enough from the ends of the tick range.
    function squeeze(Bounds memory b, int24 lower, int24 upper, int24 refTick, int24 spacing)
        internal
        pure
        returns (int24 newLower, int24 newUpper)
    {
        int256 width = int256(upper) - lower;
        int256 mid = int256(lower) + width / 2;
        width = (width / spacing) * spacing;
        if (width < b.widthMin) width = b.widthMin;
        if (width > b.widthMax) width = b.widthMax;
        // rounding down to the grid moves the centre down by less than one spacing: leave room for it
        int256 lowest = int256(refTick) - b.offsetMax + spacing - 1;
        int256 highest = int256(refTick) + b.offsetMax;
        if (mid < lowest) mid = lowest;
        if (mid > highest) mid = highest;
        newLower = _floor(mid - width / 2, spacing);
        newUpper = newLower + int24(width);
    }

    /// @dev Rounds down to the tick grid (towards minus infinity, also for negative ticks).
    function _floor(int256 tick, int24 spacing) private pure returns (int24) {
        int256 q = tick / spacing;
        if (tick % spacing < 0) q -= 1;
        return int24(q * spacing);
    }
}
