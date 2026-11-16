// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

/// @title FeeCurve
/// @notice The swap fee of a changing-fee pool: fee = min(cap, base + gap x gapSlope + move x moveSlope).
///         gap is the distance in ticks between the pool's price and Chainlink's; move is how many ticks
///         Chainlink's price moved since the hook last looked. Pure, and nothing a swapper sends lowers it.
library FeeCurve {
    /// @notice The most any pool on this hook may ever charge a swap: 1% (in pips).
    uint24 internal constant MAX_SWAP_FEE = 10_000;

    /// @notice A pool with no curve has a cap of zero. A curve needs base <= cap <= MAX_SWAP_FEE.
    function valid(uint24 base, uint24 cap) internal pure returns (bool) {
        return cap != 0 && base <= cap && cap <= MAX_SWAP_FEE;
    }

    function lpFee(uint24 base, uint24 cap, uint24 gapSlope, uint24 moveSlope, uint256 gap, uint256 move)
        internal
        pure
        returns (uint24)
    {
        // ticks are below 2^21 and slopes below 2^24: the sum cannot overflow
        uint256 fee = uint256(base) + gap * gapSlope + move * moveSlope;
        return fee > cap ? cap : uint24(fee);
    }
}
