// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";

/// @title IAccess0x1Plugin
/// @notice What another builder implements to build on an Access0x1V4Hook pool without writing a v4 hook: no address to
///         mine, no PoolManager lock, no settlement. The hook tells the plug-in what providers did, after it is done:
///         deposits, withdrawals, migrations and share transfers (`transfer`, `transferFrom`).
/// @dev Every call comes from the hook, after the tokens or shares have moved, with exactly PLUGIN_GAS gas. A deposit,
///      a withdrawal or a migration is told after the PoolManager's lock has closed; a transfer is told when it is
///      made, which can be inside another contract's PoolManager unlock. A plug-in that reverts, runs out of gas or
///      returns anything is ignored: it can never block a deposit, a withdrawal, a migration or a transfer made outside
///      an unlock, and it is never on the swap path. (Inside another contract's unlock, a plug-in that opens a delta of
///      its own fails that unlock at its end; it takes nothing.) It receives no tokens and no authority over anyone's
///      shares, and it cannot set off a told action from inside one (the nested plug-in call never fits its gas).
///      Anyone can call these functions directly: a plug-in must accept calls only from its hook (`msg.sender`), and
///      should read the hook's `balanceOf` rather than keep counts of its own. Shares that vest to a curator inside a
///      checkpoint are not told. `src/examples/ProviderPoints.sol` does all of this.
interface IAccess0x1Plugin {
    function onDeposit(PoolId id, address owner, uint256 shares, uint256 amount0, uint256 amount1) external;

    function onWithdraw(PoolId id, address owner, uint256 shares, uint256 amount0, uint256 amount1) external;

    function onMigrate(PoolId from, PoolId to, address owner, uint256 sharesIn, uint256 sharesOut) external;

    function onTransfer(PoolId id, address from, address to, uint256 shares) external;
}
