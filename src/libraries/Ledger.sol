// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Store} from "./Store.sol";
import {IMandate} from "../interfaces/IMandate.sol";

/// @title Ledger
/// @notice The share book: who holds how many shares of which pool. ERC-6909 shapes over the hook's
///         storage. `caller` is always the acting account, passed in, because a mint or a burn runs
///         inside the PoolManager's unlock where msg.sender is the PoolManager.
library Ledger {
    function mint(address caller, address to, uint256 id, uint256 amount) internal {}

    function burn(address caller, address from, uint256 id, uint256 amount) internal {}

    /// @notice Moves the caller's own shares.
    function transfer(address caller, address to, uint256 id, uint256 amount) internal {}

    /// @notice Moves `from`'s shares for `caller`: allowed for the owner, an operator, or within an allowance.
    function transferFrom(address caller, address from, address to, uint256 id, uint256 amount) internal {}

    function approve(address caller, address spender, uint256 id, uint256 amount) internal {}

    function setOperator(address caller, address operator, bool approved) internal {}
}
