// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";

/// @title Money
/// @notice JOIN and the exit (LEAVE in 02 section 4). Runs by DELEGATECALL from the hook.
///         A share is a slice of the range and of idle; joining pays for that slice rounded up,
///         leaving is paid that slice rounded down, in kind.
library Money {
    uint8 internal constant JOIN = 1;

    struct Call {
        PoolKey key;
        address actor; // who pays (JOIN) or whose shares are burned (exit)
        address to; // who gets the shares (JOIN) or the tokens (exit)
        uint256 shares;
        uint256 limit0; // the most to pay (JOIN) or the least to get (exit)
        uint256 limit1;
    }

    /// @notice JOIN: pay for `shares` of the pool. At most `max0` and `max1` are taken from the caller.
    function join(
        IPoolManager manager,
        PoolKey calldata key,
        uint256 shares,
        uint256 max0,
        uint256 max1,
        address to,
        uint256 deadline
    ) external returns (uint256 paid0, uint256 paid1) {}

    /// @notice The hook's unlock callback: everything that moves money happens in here.
    function onUnlock(IPoolManager manager, bytes calldata data) external returns (bytes memory) {}
}
