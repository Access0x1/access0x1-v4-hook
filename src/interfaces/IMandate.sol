// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";

/// @title IMandate
/// @notice Every event and error of the hook and of its libraries, in one place. The libraries run by
///         DELEGATECALL, so their logs come from the hook's address; a front end or a subgraph decodes
///         them with this interface.
interface IMandate {
    // ---- the share ledger (ERC-6909 shapes; the id of a pool's shares is its pool id) ----
    /// @param caller the account that acted (never the PoolManager, also for a mint or burn inside an unlock)
    event Transfer(address caller, address indexed from, address indexed to, uint256 indexed id, uint256 amount);
    event Approval(address indexed owner, address indexed spender, uint256 indexed id, uint256 amount);
    event OperatorSet(address indexed owner, address indexed operator, bool approved);

    error InsufficientBalance();
    error InsufficientAllowance();
    /// @notice An action of the hook is running: transfers and value views wait until it is over.
    error Locked();
}
