// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {FixedPoint96} from "@uniswap/v4-core/src/libraries/FixedPoint96.sol";

/// @title PoolMath
/// @notice The share maths of a pool. Every result rounds against whoever acts: a joiner pays
///         rounded up, a leaver is paid rounded down, so the rounding always stays with the pool.
library PoolMath {
    /// @notice The shares the first deposit locks for ever (the inflation attack needs them gone).
    uint256 internal constant LOCKED_SHARES = 1000;

    /// @notice The least of each coin the first deposit's hold basket may hold (raw units): the basket's split is then
    ///         right to a thousandth, and no coin of it is rounded to nothing (plan 16, D3).
    uint256 internal constant MIN_HOLD = 1000;

    /// @notice A value ratio of exactly one, and the scale of every ratio.
    uint256 internal constant ONE = 1e18;

    /// @notice What `shares` out of `supply` must pay of a bucket holding `amount`. Rounded up.
    function costOf(uint256 amount, uint256 shares, uint256 supply) internal pure returns (uint256) {
        return FullMath.mulDivRoundingUp(amount, shares, supply);
    }

    /// @notice What `shares` out of `supply` are owed of a bucket holding `amount`. Rounded down.
    function payoutOf(uint256 amount, uint256 shares, uint256 supply) internal pure returns (uint256) {
        return FullMath.mulDiv(amount, shares, supply);
    }

    /// @notice The worth of two amounts in token1 at a price given as a Q64.96 square root. Rounded down.
    function valueOf(uint256 amount0, uint256 amount1, uint160 sqrtPriceX96) internal pure returns (uint256) {
        uint256 half = FullMath.mulDiv(amount0, sqrtPriceX96, FixedPoint96.Q96);
        return FullMath.mulDiv(half, sqrtPriceX96, FixedPoint96.Q96) + amount1;
    }

    /// @notice What the pool holds now over what it would hold had nobody done anything, scaled by ONE.
    ///         A pool with an empty hold basket has a ratio of exactly ONE.
    function ratioOf(uint256 valueNow, uint256 valueHold) internal pure returns (uint256) {
        if (valueHold == 0) return ONE;
        return FullMath.mulDiv(valueNow, ONE, valueHold);
    }
}
