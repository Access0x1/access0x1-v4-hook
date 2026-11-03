// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IStrategy} from "./IStrategy.sol";

/// @title VolatilityStrategy
/// @notice The first strategy: calm pool, narrow range (more fees per unit of liquidity); moving pool, wide range (less
///         loss to arbitrage). Centred, no offset.
/// @dev width = base + k * vol. The hook clamps it to the pool's bounds, so base and k only shape the curve.
contract VolatilityStrategy is IStrategy {
    uint24 public immutable base;
    uint24 public immutable k;

    constructor(uint24 base_, uint24 k_) {
        base = base_;
        k = k_;
    }

    /// @inheritdoc IStrategy
    function range(PoolId, int24, int24, int24, uint24 vol, int24) external view returns (uint24 width, int24 offset) {
        uint256 w = uint256(base) + uint256(k) * vol;
        // Checked against the uint24 maximum on the same line.
        // forge-lint: disable-next-line(unsafe-typecast)
        width = w > type(uint24).max ? type(uint24).max : uint24(w);
        offset = 0;
    }
}
