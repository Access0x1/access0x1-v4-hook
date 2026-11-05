// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";

/// @title Access0x1Plugins
/// @notice How the hook tells a pool's plug-in (IAccess0x1Plugin) what LPs did. Linked library: its code lives outside
///         the hook.
/// @dev Why: another builder gets our pool (shares, a curated range, Chainlink pricing, exits that never block) and adds
///      their own logic without writing, mining or deploying a v4 hook, and without being able to hurt the pool.
///      How: one plain `call` with exactly PLUGIN_GAS gas and no return data copied. A revert, an out-of-gas or a huge
///      answer is ignored (PluginFailed says so). If the caller did not send enough gas for the plug-in to get its full
///      PLUGIN_GAS, the whole action reverts: the caller sends more gas and tries again, so nobody can skip the plug-in
///      by sending just too little. Always called after the PoolManager's lock has closed, never on the swap path.
library Access0x1Plugins {
    /// @notice Gas every plug-in call receives, exactly.
    uint256 internal constant PLUGIN_GAS = 100_000;
    /// @dev Gas kept for the call itself (a cold account, the memory) beyond what the 63/64 rule withholds.
    uint256 internal constant CALL_RESERVE = 10_000;

    error NotEnoughGasForPlugin();

    event PluginFailed(PoolId indexed id, address indexed plugin, bytes4 selector);

    /// @notice What: tell `plugin` about `data` (an IAccess0x1Plugin call), with exactly PLUGIN_GAS gas.
    function tell(address plugin, PoolId id, bytes memory data) public {
        if (gasleft() < PLUGIN_GAS * 64 / 63 + CALL_RESERVE) revert NotEnoughGasForPlugin();
        bool ok;
        bytes4 selector;
        assembly ("memory-safe") {
            ok := call(PLUGIN_GAS, plugin, 0, add(data, 0x20), mload(data), 0, 0)
            selector := mload(add(data, 0x20))
        }
        if (!ok) emit PluginFailed(id, plugin, selector);
    }
}
