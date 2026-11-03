// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

/// @title ICredential
/// @notice The one question the hook asks of a credential registry.
interface ICredential {
    /// @notice What: whether `account` holds a credential of kind `credentialId` that is valid in this block.
    /// @dev Why: a pool may admit only credentialed LPs. The hook asks with a gas-capped staticcall on adding liquidity
    ///      only, so a registry that reverts or answers badly counts as "no credential" and can never stop a swap or an
    ///      exit.
    function hasValidCredential(address account, bytes32 credentialId) external view returns (bool);
}
