// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IMandate} from "../interfaces/IMandate.sol";
import {Store} from "./Store.sol";

/// @notice What a pool's plug-in (M9) is told. It answers nothing the hook reads.
interface IMandatePlugin {
    /// @param what 1 JOIN (from = payer, to = holder), 2 LEAVE (from = owner, to = recipient), 3 TRANSFER (from, to)
    function onMandate(PoolId id, uint8 what, address from, address to, uint256 shares) external;
}

/// @notice What a pool's strategy registry (M10) answers: does it list `curator`.
interface IStrategyRegistry {
    function listed(address curator) external view returns (bool);
}

/// @title Plugins
/// @notice M9 and M10, the two outside contracts a pool may name at OPEN. Neither is ever asked on the way out:
///         a plug-in is told after the money has moved, with a fixed allowance of gas, and cannot stop anything;
///         a registry is asked only by OPEN and JOIN, so a removed curator makes the pool close-only.
library Plugins {
    uint8 internal constant JOINED = 1;
    uint8 internal constant LEFT = 2;
    uint8 internal constant MOVED = 3;

    /// @notice The plug-in's allowance for one notice.
    uint256 internal constant PLUGIN_GAS = 100_000;
    /// @notice The registry's allowance for its one answer.
    uint256 internal constant READ_GAS = 30_000;
    /// @dev The gas this library spends between its check and the call (cold account, memory), with room to spare.
    uint256 private constant OVERHEAD = 5_000;

    /// @notice Tells the pool's plug-in, if it has one. Reverts PluginGas when the caller sent too little gas for
    ///         the plug-in's whole allowance (63/64 of what is left must cover it), so a notice cannot be starved;
    ///         a plug-in that fails anyway is skipped with an event. No return data is copied.
    function tell(PoolId id, uint8 what, address from, address to, uint256 shares) internal {
        address plugin = Store.store().settings[id].plugin;
        if (plugin == address(0)) return;
        bytes memory data = abi.encodeCall(IMandatePlugin.onMandate, (id, what, from, to, shares));
        if (gasleft() < PLUGIN_GAS + PLUGIN_GAS / 63 + OVERHEAD) revert IMandate.PluginGas();
        uint256 gasCap = PLUGIN_GAS;
        bool ok;
        assembly ("memory-safe") {
            ok := call(gasCap, plugin, 0, add(data, 0x20), mload(data), 0, 0)
        }
        if (!ok) emit IMandate.PluginSkipped(id, what);
    }

    /// @notice Does `registry` list `curator`: one staticcall capped at READ_GAS whose answer must be exactly the
    ///         word 1. A revert, no code, a short or odd answer all mean no.
    function listed(address registry, address curator) internal view returns (bool yes) {
        bytes memory data = abi.encodeCall(IStrategyRegistry.listed, (curator));
        uint256 gasCap = READ_GAS;
        assembly ("memory-safe") {
            let ok := staticcall(gasCap, registry, add(data, 0x20), mload(data), 0, 0)
            if and(ok, eq(returndatasize(), 0x20)) {
                returndatacopy(0, 0, 0x20)
                yes := eq(mload(0), 1)
            }
        }
    }
}
