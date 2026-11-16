// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

/// @title Store
/// @notice The hook's one storage slot. The hook and every library reach the same layout through
///         `store()`, so a library that runs by DELEGATECALL reads and writes the hook's own state.
library Store {
    struct Layout {
        // ---- the share ledger ----
        mapping(uint256 id => uint256) totalSupply;
        mapping(address owner => mapping(uint256 id => uint256)) balanceOf;
        mapping(address owner => mapping(address spender => mapping(uint256 id => uint256))) allowance;
        mapping(address owner => mapping(address operator => bool)) isOperator;
    }

    /// @dev keccak256(abi.encode(uint256(keccak256("mandate.store")) - 1)) & ~bytes32(uint256(0xff)) (ERC-7201)
    bytes32 internal constant SLOT = 0x3acd032230c714e0bd8b91b2215121d0e171997db5f2bfe7840bbd50b08f1c00;

    function store() internal pure returns (Layout storage s) {
        bytes32 slot = SLOT;
        assembly ("memory-safe") {
            s.slot := slot
        }
    }
}
