// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {ISources} from "../interfaces/IReferencePrice.sol";
import {Store} from "./Store.sol";

/// @title Opening
/// @notice OPEN (02 section 4): the curator opens a pool with settings that never change, at Chainlink's
///         price, with its first range around that price. Runs by DELEGATECALL from the hook.
library Opening {
    /// @param manager the PoolManager the hook serves
    /// @param sources the hook's approved list of price sources
    /// @param key the pool; its hook must be this hook
    /// @param settings the pool's settings, for ever
    /// @param width the width of the first range in ticks
    function open(
        IPoolManager manager,
        ISources sources,
        PoolKey calldata key,
        Store.Settings calldata settings,
        int24 width
    ) external returns (PoolId id) {}
}
