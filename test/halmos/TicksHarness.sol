// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {CuratorMath} from "src/CuratorMath.sol";

/// @notice External doors onto the pure library, so a symbolic check can ask "does this call revert" with try/catch.
contract HalmosCuratorHarness {
    function usableTicks(int24 spacing) external pure returns (int24, int24) {
        return CuratorMath.usableTicks(spacing);
    }

    function floorTo(int24 tick, int24 spacing) external pure returns (int24) {
        return CuratorMath.floorTo(tick, spacing);
    }

    function place(int24 centre, uint24 width, int24 offset, int24 spacing) external pure returns (int24, int24) {
        return CuratorMath.place(centre, width, offset, spacing);
    }

    function inBounds(int24 centre, int24 lower, int24 upper, int24 spacing, uint24 wMin, uint24 wMax, uint24 oMax)
        external
        pure
        returns (bool)
    {
        return CuratorMath.inBounds(centre, lower, upper, spacing, wMin, wMax, oMax);
    }

    function feeShares(uint256 supply, uint256 ratio, uint256 hwm, uint16 feeBps) external pure returns (uint256) {
        return CuratorMath.feeShares(supply, ratio, hwm, feeBps);
    }

    function clawback(uint256 unvested, uint256 ratio, uint256 base, uint256 level) external pure returns (uint256) {
        return CuratorMath.clawback(unvested, ratio, base, level);
    }

    function clamp(uint24 x, uint24 lo, uint24 hi) external pure returns (uint24) {
        return CuratorMath.clamp(x, lo, hi);
    }

    function clampSigned(int24 x, uint24 m) external pure returns (int24) {
        return CuratorMath.clampSigned(x, m);
    }

    function gap(int24 a, int24 b) external pure returns (uint256) {
        return CuratorMath.gap(a, b);
    }
}
