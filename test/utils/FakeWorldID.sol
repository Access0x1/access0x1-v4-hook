// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IWorldIDVerifier} from "src/WorldHumanRegistry.sol";

/// @dev Test-only. Stands in for World ID's verifier: a proof is valid only for the exact public inputs it was issued
///      with, as with the real one. Everything else reverts.
contract FakeWorldID is IWorldIDVerifier {
    mapping(bytes32 => bool) public issued;

    error InvalidProof();

    /// @notice What: makes `proof` valid for exactly these inputs.
    /// @dev Why: test-only: World's app issues proofs; here the test does.
    function issue(
        uint256 nullifier,
        uint256 action,
        uint64 rpId,
        uint256 nonce,
        uint256 signalHash,
        uint64 expiresAtMin,
        uint64 issuerSchemaId,
        uint256[5] calldata proof
    ) external {
        issued[_id(nullifier, action, rpId, nonce, signalHash, expiresAtMin, issuerSchemaId, proof)] = true;
    }

    /// @notice What: reverts unless the proof was issued for these inputs (and no genesis bound was asked).
    function verify(
        uint256 nullifier,
        uint256 action,
        uint64 rpId,
        uint256 nonce,
        uint256 signalHash,
        uint64 expiresAtMin,
        uint64 issuerSchemaId,
        uint256 credentialGenesisIssuedAtMin,
        uint256[5] calldata proof
    ) external view {
        if (
            credentialGenesisIssuedAtMin != 0
                || !issued[_id(nullifier, action, rpId, nonce, signalHash, expiresAtMin, issuerSchemaId, proof)]
        ) revert InvalidProof();
    }

    function _id(
        uint256 nullifier,
        uint256 action,
        uint64 rpId,
        uint256 nonce,
        uint256 signalHash,
        uint64 expiresAtMin,
        uint64 issuerSchemaId,
        uint256[5] calldata proof
    ) internal pure returns (bytes32) {
        return keccak256(abi.encode(nullifier, action, rpId, nonce, signalHash, expiresAtMin, issuerSchemaId, proof));
    }
}
