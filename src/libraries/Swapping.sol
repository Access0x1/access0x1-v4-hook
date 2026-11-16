// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";

/// @title Swapping
/// @notice What the hook does around a swap (02 section 4, SWAP). Runs by DELEGATECALL from the hook.
///         Nothing in here can refuse a swap.
library Swapping {
    /// @notice Before a swap: on the first swap of a block, try to re-centre the range by the rule.
    function beforeSwap(IPoolManager manager, PoolKey calldata key) external {}
}
