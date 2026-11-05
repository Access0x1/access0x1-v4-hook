// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";

/// @title IAccess0x1Plugin
/// @notice What another builder implements to build on an Access0x1V4Hook pool without writing a v4 hook: no address to
///         mine, no PoolManager lock, no settlement. The hook tells the plug-in what LPs did, after it is done.
/// @dev Every call comes from the hook, after the PoolManager's lock has closed and the LP's tokens have moved, with
///      exactly PLUGIN_GAS gas. A plug-in that reverts, runs out of gas or returns anything is ignored: it can never
///      block a deposit, a withdrawal or a migration, and it is never on the swap path. It receives no tokens and no
///      authority over anyone's shares.
interface IAccess0x1Plugin {
    function onDeposit(PoolId id, address owner, uint256 shares, uint256 amount0, uint256 amount1) external;

    function onWithdraw(PoolId id, address owner, uint256 shares, uint256 amount0, uint256 amount1) external;

    function onMigrate(PoolId from, PoolId to, address owner, uint256 sharesIn, uint256 sharesOut) external;
}
