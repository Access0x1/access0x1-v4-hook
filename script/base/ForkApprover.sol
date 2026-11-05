// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

/// @dev Rehearsal only, put on an anvil fork at the curator's address: approves any hash (ERC-1271).
contract ForkApprover {
    function isValidSignature(bytes32, bytes calldata) external pure returns (bytes4) {
        return 0x1626ba7e;
    }
}
