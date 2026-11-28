// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {FixedPoint96} from "@uniswap/v4-core/src/libraries/FixedPoint96.sol";
import {IMandate} from "../interfaces/IMandate.sol";
import {PoolMath} from "./PoolMath.sol";
import {Range} from "./Range.sol";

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

    /// @notice A width the curator may sign: on the grid, between the pool's narrowest and widest (plan 16, D2).
    function widthAllowed(Bounds memory b, int24 width, int24 spacing) internal pure returns (bool) {
        return width >= b.widthMin && width <= b.widthMax && width % spacing == 0;
    }

    /// @notice Where a range of `width` ticks goes when the pool holds ONE coin (fix round D11): on that coin's side of
    ///         BOTH prices, next to the nearer one. All token1: it ends at the grid tick of the lower of the pool's tick
    ///         and Chainlink's; all token0: it starts one spacing above the grid tick of the higher. It is traded only when
    ///         the price comes to it, at prices no better for the trader than Chainlink's, so it needs no price set and
    ///         no price check.
    /// @dev Reverts OutOfBounds when it would leave the ticks v4 allows: the range is then left where it is.
    function side(int24 spotTick, int24 refTick, int24 width, int24 spacing, bool token1)
        internal
        pure
        returns (int24 lower, int24 upper)
    {
        bool fits;
        (fits, lower) = _side(spotTick, refTick, width, spacing, token1);
        if (!fits) revert IMandate.OutOfBounds();
        upper = lower + width;
    }

    /// @dev Where `side` puts the range's lower tick, and whether the range fits inside the usable ticks.
    function _side(int24 spotTick, int24 refTick, int24 width, int24 spacing, bool token1)
        private
        pure
        returns (bool fits, int24 lower)
    {
        int256 start = token1
            ? int256(_floor(spotTick < refTick ? spotTick : refTick, spacing)) - width
            : int256(_floor(spotTick > refTick ? spotTick : refTick, spacing)) + spacing;
        (int24 low, int24 high) = usable(spacing);
        fits = start >= low && start + width <= high;
        if (fits) lower = int24(start);
    }

    /// @notice Whether a pool holds ONE coin (fix round D11a), and which: 1 when token1 is the larger coin and
    ///         token0's value is under one grid step's worth, 2 the other way round, 0 when it holds both coins in
    ///         earnest. Both the worth of each coin (which is larger) and the grid step's worth are taken at
    ///         CHAINLINK's price (fix round D15), never the pool's: a stranger moves a floating pool's price for gas,
    ///         and at a pushed price a trace of one coin would count as the larger coin, or as more than a step. One
    ///         grid step's worth is the invariant's measure of what a move may leave idle: L x (sqrtP - sqrtP x
    ///         1.0001^(-spacing/2)) / 2^96 at Chainlink's sqrt price, where L is the liquidity the larger coin makes in
    ///         the range `side` places. Such a pool is placed by `side`; the trace of the smaller coin stays idle,
    ///         within that bound. A range that would leave the usable ticks counts as both coins, unless the smaller
    ///         coin is worth exactly zero (`side` then refuses it, as before).
    ///         What the measure still takes from the pool (fourth cold read, L1): its PRICES are Chainlink's, but L is
    ///         built in the range `side` places from both ticks, the pool's included, so the pool's tick fixes where
    ///         that range sits. A free push of a floating pool toward the larger coin's side stops at the old range's
    ///         edge, so after Chainlink has moved D ticks since the range was last placed the bound on what stays idle
    ///         can grow by 1.0001^(D/2): nothing for a few thousand ticks, about 2.6 times at 19,400 ticks, about 10
    ///         times at 46,000. It stays a bound and moves no principal; not changed (plan 16, part J).
    function trace(
        int24 spotTick,
        int24 refTick,
        uint160 sqrtRef,
        int24 width,
        int24 spacing,
        uint256 total0,
        uint256 total1
    ) internal pure returns (uint8 coin) {
        uint256 small = PoolMath.valueOf(total0, 0, sqrtRef);
        bool token1 = total1 >= small;
        if (!token1) small = total1;
        coin = token1 ? 1 : 2;
        if (small == 0) return coin;
        (bool fits, int24 lower) = _side(spotTick, refTick, width, spacing, token1);
        if (!fits || small >= _gridStep(lower, width, spacing, sqrtRef, token1 ? 0 : total0, total1)) coin = 0;
    }

    /// @dev One grid step's worth, in token1 at the sqrt price `sqrtP` (Chainlink's): L x (sqrtP - sqrtP x
    ///      1.0001^(-spacing/2)) / 2^96, where L is the liquidity the larger coin makes in [lower, lower + width), a
    ///      range wholly on its side of the price (`total0` zero: token1 is the larger coin).
    function _gridStep(int24 lower, int24 width, int24 spacing, uint160 sqrtP, uint256 total0, uint256 total1)
        private
        pure
        returns (uint256)
    {
        uint256 a = TickMath.getSqrtPriceAtTick(lower);
        uint256 b = TickMath.getSqrtPriceAtTick(lower + width);
        uint256 liq = total0 == 0
            ? FullMath.mulDiv(total1, FixedPoint96.Q96, b - a)
            : FullMath.mulDiv(FullMath.mulDiv(total0, a, FixedPoint96.Q96), b, b - a);
        return FullMath.mulDiv(
            liq, sqrtP - FullMath.mulDiv(sqrtP, TickMath.getSqrtPriceAtTick(-spacing), FixedPoint96.Q96), FixedPoint96.Q96
        );
    }

    /// @notice Where a range of `width` ticks goes so that what the pool holds fits it best at the pool's price
    ///         (plan 16, D2). The candidates are the ranges of that width on the grid, from the one that ends at the
    ///         price's grid tick (it takes only token1) to the one that starts one spacing above it (it takes only
    ///         token0). Going up that list, the liquidity token0 pays for falls and the liquidity token1 pays for rises;
    ///         halving finds the two candidates around the point where they cross, and of those two the one that leaves
    ///         less value idle at the pool's price is taken (on a tie, the one holding more liquidity, then the lower). So a pool with no token0 gets the
    ///         range just under the price, a pool with no token1 the range just over it, a balanced pool the centred one.
    /// @dev Reverts OutOfBounds when the candidates do not all fit inside the ticks v4 allows (the edge of the tick
    ///      range): the range is then left where it is.
    function place(int24 spotTick, uint160 sqrtSpot, int24 width, int24 spacing, uint256 total0, uint256 total1)
        internal
        pure
        returns (int24 lower, int24 upper)
    {
        int256 first = int256(_floor(spotTick, spacing)) - width;
        uint256 hi = uint256(int256(width / spacing + 1)); // candidates 0..hi; candidate k starts at first + k x spacing
        {
            (int24 low, int24 high) = usable(spacing);
            if (first < low || first + int256(hi) * spacing + width > high) revert IMandate.OutOfBounds();
        }
        // candidate 0 takes only token1, so token0 pays for "everything" there; candidate hi takes only token0
        uint256 lo;
        while (hi - lo > 1) {
            uint256 mid = (lo + hi) / 2;
            if (_token0Covers(int24(first + int256(mid) * spacing), width, sqrtSpot, total0, total1)) lo = mid;
            else hi = mid;
        }
        lower = int24(first + int256(lo) * spacing);
        lower = _better(lower, int24(first + int256(hi) * spacing), width, sqrtSpot, total0, total1);
        upper = lower + width;
    }

    /// @dev Of two neighbouring candidates, the one that leaves less value idle; on a tie in value (at an extreme price
    ///      one coin's rest can be worth 0 of the other), the one holding more liquidity, then the lower.
    function _better(int24 below, int24 above, int24 width, uint160 sqrtSpot, uint256 total0, uint256 total1)
        private
        pure
        returns (int24)
    {
        (uint256 idleBelow, uint256 fitsBelow) = _idle(below, width, sqrtSpot, total0, total1);
        (uint256 idleAbove, uint256 fitsAbove) = _idle(above, width, sqrtSpot, total0, total1);
        return idleAbove < idleBelow || (idleAbove == idleBelow && fitsAbove > fitsBelow) ? above : below;
    }

    /// @dev True when the liquidity total0 pays for in the candidate is at least what total1 pays for.
    function _token0Covers(int24 lower, int24 width, uint160 sqrtSpot, uint256 total0, uint256 total1)
        private
        pure
        returns (bool)
    {
        (uint256 l0, uint256 l1) = _paysFor(lower, width, sqrtSpot, total0, total1);
        return l0 >= l1;
    }

    /// @dev The most liquidity counted: more than v4 lets any pool hold, so a saturated count never decides wrongly.
    uint256 private constant MAX_LIQUIDITY = 1 << 128;

    /// @dev (the liquidity total0 pays for, the liquidity total1 pays for) in the range [lower, lower + width) at the
    ///      price; a range that needs none of a coin counts as MAX_LIQUIDITY for it. Both capped at MAX_LIQUIDITY.
    function _paysFor(int24 lower, int24 width, uint160 sqrtSpot, uint256 total0, uint256 total1)
        private
        pure
        returns (uint256 l0, uint256 l1)
    {
        uint256 a = TickMath.getSqrtPriceAtTick(lower);
        uint256 b = TickMath.getSqrtPriceAtTick(lower + width);
        uint256 p = sqrtSpot;
        l0 = MAX_LIQUIDITY;
        if (p < b) {
            uint256 from = p > a ? p : a;
            // total0 x from x b / (2^96 x (b - from)), in this order so a low price keeps its digits (from x b / 2^96
            // alone rounds to 0 near the lowest ticks), and saturated: checked first at a scale where it cannot overflow
            uint256 x = FullMath.mulDiv(total0, from, FixedPoint96.Q96);
            if (FullMath.mulDiv(x, b, MAX_LIQUIDITY) < b - from) l0 = FullMath.mulDiv(x, b, b - from);
        }
        l1 = MAX_LIQUIDITY;
        if (p > a) {
            l1 = FullMath.mulDiv(total1, FixedPoint96.Q96, (p < b ? p : b) - a);
            if (l1 > MAX_LIQUIDITY) l1 = MAX_LIQUIDITY;
        }
    }

    /// @dev The value, in token1 at the price, that a candidate leaves idle when it takes all the liquidity that fits,
    ///      and that liquidity.
    function _idle(int24 lower, int24 width, uint160 sqrtSpot, uint256 total0, uint256 total1)
        private
        pure
        returns (uint256 value, uint256 fits)
    {
        (uint256 l0, uint256 l1) = _paysFor(lower, width, sqrtSpot, total0, total1);
        fits = l0 < l1 ? l0 : l1;
        if (fits > type(uint128).max) fits = type(uint128).max;
        (uint256 used0, uint256 used1) = Range.amountsAt(sqrtSpot, lower, lower + width, uint128(fits));
        value = PoolMath.valueOf(total0 > used0 ? total0 - used0 : 0, total1 > used1 ? total1 - used1 : 0, sqrtSpot);
    }

    /// @notice Rounds down to the tick grid (towards minus infinity, also for negative ticks).
    function floor(int24 tick, int24 spacing) internal pure returns (int24) {
        return _floor(tick, spacing);
    }

    /// @dev Rounds down to the tick grid (towards minus infinity, also for negative ticks).
    function _floor(int256 tick, int24 spacing) private pure returns (int24) {
        int256 q = tick / spacing;
        if (tick % spacing < 0) q -= 1;
        return int24(q * spacing);
    }
}
