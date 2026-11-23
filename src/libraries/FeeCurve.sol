// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

/// @title FeeCurve
/// @notice The swap fee of a changing-fee pool: fee = min(cap, base + gap x gapSlope + move x moveSlope).
///         gap is the distance in ticks between the pool's price and Chainlink's; move is how many ticks
///         Chainlink's price moved since the hook last looked. Pure, and nothing a swapper sends lowers it.
library FeeCurve {
    /// @notice The most any pool on this hook may ever charge a swap: 1% (in pips).
    uint24 internal constant MAX_SWAP_FEE = 10_000;

    /// @notice Which swaps pay the gap term, fixed at OPEN: every swap, only a swap that moves the pool
    ///         further from Chainlink's price, or only a swap that moves it back toward it.
    uint8 internal constant BOTH = 0;
    uint8 internal constant AWAY = 1;
    uint8 internal constant TOWARD = 2;

    function validFlow(uint8 flow) internal pure returns (bool) {
        return flow <= TOWARD;
    }

    /// @notice The gap this swap pays, in ticks. The side is known before the swap from the sign of
    ///         (spot - ref) and the swap's direction: above Chainlink's price a oneForZero swap (tick up) moves
    ///         AWAY and a zeroForOne swap moves TOWARD; below it, the reverse. A swap that starts toward and
    ///         would overshoot is still toward. Outside the pool's direction the gap is 0.
    function gap(uint8 flow, int24 spot, int24 ref, bool zeroForOne) internal pure returns (uint256) {
        if (spot == ref) return 0;
        uint256 d = spot > ref ? uint256(int256(spot) - ref) : uint256(int256(ref) - spot);
        if (flow == BOTH) return d;
        bool away = (spot > ref) != zeroForOne;
        return (flow == AWAY) == away ? d : 0;
    }

    /// @notice A pool with no curve has a cap of zero. A curve needs base <= cap <= MAX_SWAP_FEE.
    function valid(uint24 base, uint24 cap) internal pure returns (bool) {
        return cap != 0 && base <= cap && cap <= MAX_SWAP_FEE;
    }

    function lpFee(uint24 base, uint24 cap, uint24 gapSlope, uint24 moveSlope, uint256 gapTicks, uint256 moveTicks)
        internal
        pure
        returns (uint24)
    {
        // ticks are below 2^21 and slopes below 2^24: the sum cannot overflow
        uint256 fee = uint256(base) + gapTicks * gapSlope + moveTicks * moveSlope;
        return fee > cap ? cap : uint24(fee);
    }
}
