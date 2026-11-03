// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";

/// @title IStrategy
/// @notice A curator's rule: how wide the range should be and how far off centre, from the pool's own measures.
/// @dev The hook calls it with a staticcall and a gas cap, and clamps both answers to the pool's bounds. A strategy that
///      reverts, loops, returns garbage or changes its code after the pool opened is ignored: the hook keeps the last good
///      answer (or full range the first time). So a strategy can only choose a worse range, never touch funds.
interface IStrategy {
    /// @param centre the tick the hook centres on (the reference price, else the slow average; never the spot tick)
    /// @param slowTick the pool's slow tick average
    /// @param spotTick the pool's tick at the end of the last block
    /// @param vol the pool's volatility measure in ticks (a moving average of |tick - slowTick|)
    /// @return width the half-width of the range in ticks
    /// @return offset where the range's middle sits relative to the centre, in ticks
    function range(PoolId id, int24 centre, int24 slowTick, int24 spotTick, uint24 vol, int24 tickSpacing)
        external
        view
        returns (uint24 width, int24 offset);
}

/// @title IStrategyRegistry
/// @notice An allowlist of strategies a pool may name. A pool with no registry is open to any strategy.
interface IStrategyRegistry {
    function isListed(address strategy) external view returns (bool);
}
