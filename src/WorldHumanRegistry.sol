// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";
import {ICredential} from "./interfaces/ICredential.sol";

/// @notice World ID 4.0's on-chain verifier (WorldIDVerifier on World Chain, WorldIDSatellite on other chains).
///         Reverts unless the proof is valid for exactly these public inputs.
interface IWorldIDVerifier {
    function verify(
        uint256 nullifier,
        uint256 action,
        uint64 rpId,
        uint256 nonce,
        uint256 signalHash,
        uint64 expiresAtMin,
        uint64 issuerSchemaId,
        uint256 credentialGenesisIssuedAtMin,
        uint256[5] calldata zeroKnowledgeProof
    ) external view;
}

/// @title WorldHumanRegistry
/// @notice One unique human, one account at a time, proven with World ID's Proof of Human (the Orb credential). A pool
///         that names this registry as its credential admits outside liquidity only from proven accounts, and anyone
///         can read whether a curator is a proven human.
/// @dev What it holds: for each account, the time until which it is a proven human. Nothing else: no name, no
///      biometric data, no identifier that links one person across apps.
///
///      Why it is safe to rely on:
///      - Only the Orb credential (issuer schema 1) is accepted. World's verifier takes the schema as an input, so a
///        consumer that does not insist on it would accept the selfie credential, which does not prove uniqueness.
///      - The proof's signal is the account, hashed here. A proof made for one account cannot credential another, so
///        anyone may submit it and copying it from the mempool gains nothing.
///      - World gives the same person the same nullifier for the same action, and each nullifier is used once.
///        Actions are yearly (`<action>-<year number>`), and a proof counts only until the end of its year, so at any
///        moment one person has at most one proven account. A person proves again each year, or sooner when their
///        credential expires first.
///
///      No owner, no settings, nothing to upgrade here. The verifier address is World's own upgradeable proxy, so
///      World can move it to a new proof version without this registry changing.
contract WorldHumanRegistry is ICredential {
    /// @notice The credential id a pool names to admit only proven humans.
    bytes32 public constant HUMAN = keccak256("world-id/proof-of-human");
    /// @notice World ID's Proof of Human credential (the Orb).
    uint64 public constant ORB = 1;
    /// @notice How long one action lasts.
    uint256 public constant EPOCH = 365 days;

    IWorldIDVerifier public immutable verifier;
    /// @notice This app's World ID relying-party id (the number behind its `rp_` id).
    uint64 public immutable rpId;
    /// @dev The action's text before the year number, for example "human".
    string internal base;

    /// @notice Nullifiers already used. One per person per yearly action.
    mapping(uint256 => bool) public nullifierUsed;
    /// @notice Until when each account is a proven human (0 = never proven).
    mapping(address => uint64) public humanUntil;

    event HumanProven(address indexed account, uint256 indexed epoch, uint64 until);

    error NullifierUsed();
    error ProofExpired();
    error NoVerifier();

    constructor(IWorldIDVerifier verifier_, uint64 rpId_, string memory base_) {
        if (address(verifier_) == address(0)) revert NoVerifier();
        verifier = verifier_;
        rpId = rpId_;
        base = base_;
    }

    /// @notice What: record that `account` belongs to a unique human, from a World ID 4.0 Proof of Human made for this
    ///         year's action with `account` as its signal.
    /// @dev How: every argument but `account` is copied from the IDKit result: `nullifier`, `expiresAtMin` and `proof`
    ///      from the response, `nonce` from the top level. The proof's credential is valid at least until
    ///      `expiresAtMin`, so the account counts until then or the end of the year, whichever comes first.
    function prove(address account, uint256 nullifier, uint256 nonce, uint64 expiresAtMin, uint256[5] calldata proof)
        external
    {
        if (nullifierUsed[nullifier]) revert NullifierUsed();
        uint256 epoch = block.timestamp / EPOCH;
        uint256 end = (epoch + 1) * EPOCH;
        if (expiresAtMin <= block.timestamp) revert ProofExpired();
        verifier.verify(nullifier, actionOf(epoch), rpId, nonce, signalOf(account), expiresAtMin, ORB, 0, proof);
        nullifierUsed[nullifier] = true;
        // forge-lint: disable-next-line(unsafe-typecast)
        uint64 until = expiresAtMin < end ? expiresAtMin : uint64(end); // end fits: years from now, far below 2^64
        if (until > humanUntil[account]) humanUntil[account] = until;
        emit HumanProven(account, epoch, until);
    }

    /// @inheritdoc ICredential
    function hasValidCredential(address account, bytes32 credentialId) external view returns (bool) {
        return credentialId == HUMAN && humanUntil[account] > block.timestamp;
    }

    /// @notice The action text to ask World ID for in `epoch` (the current one is `block.timestamp / EPOCH`).
    function actionText(uint256 epoch) public view returns (string memory) {
        return string.concat(base, "-", Strings.toString(epoch));
    }

    /// @notice The action as World ID's verifier takes it: the text hashed into the proof's field.
    function actionOf(uint256 epoch) public view returns (uint256) {
        return _toField(bytes(actionText(epoch)));
    }

    /// @notice The signal hash a proof for `account` carries. IDKit hashes a `0x…` signal as raw bytes, so the
    ///         request's signal is the account's 20 bytes in hex.
    function signalOf(address account) public pure returns (uint256) {
        return _toField(abi.encodePacked(account));
    }

    /// @dev World ID's hash_to_field: Keccak-256 shifted right 8 bits, so it always fits the proof's field.
    function _toField(bytes memory b) internal pure returns (uint256) {
        return uint256(keccak256(b)) >> 8;
    }
}
