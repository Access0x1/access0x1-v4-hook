// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {ICredential} from "src/interfaces/ICredential.sol";

/// @dev Test-only. A registry the test can set, and can make revert.
contract SettableCredential is ICredential {
    mapping(address => mapping(bytes32 => bool)) public held;
    bool public broken;

    error RegistryDown();

    /// @notice What: sets whether `account` holds credential `id`.
    /// @dev Why: test-only: lets a test give and take the member fee.
    function set(address account, bytes32 id, bool value) external {
        held[account][id] = value;
    }

    /// @notice What: makes every hasValidCredential call revert, or stop reverting.
    /// @dev Why: test-only: proves a registry that reverts never stops a swap (the hook reads "no credential").
    function setBroken(bool value) external {
        broken = value;
    }

    /// @notice What: the stored answer, or a revert RegistryDown while broken.
    /// @dev Why: test-only stand-in for ICredential.
    function hasValidCredential(address account, bytes32 id) external view returns (bool) {
        if (broken) revert RegistryDown();
        return held[account][id];
    }
}
