// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

/// @notice The parts of a Safe (1.5.0, read from safe-global/safe-smart-account at tag v1.5.0) that the curator kit
///         uses: its nonce, owners and threshold, the hash its owners sign, on-chain approval of a hash, and execution.
interface ISafe {
    function nonce() external view returns (uint256);
    function getThreshold() external view returns (uint256);
    function getOwners() external view returns (address[] memory);
    function isOwner(address owner) external view returns (bool);
    function VERSION() external view returns (string memory);
    function approveHash(bytes32 hashToApprove) external;
    function approvedHashes(address owner, bytes32 hash) external view returns (uint256);
    function checkSignatures(address executor, bytes32 dataHash, bytes memory signatures) external view;
    function getTransactionHash(
        address to,
        uint256 value,
        bytes calldata data,
        uint8 operation,
        uint256 safeTxGas,
        uint256 baseGas,
        uint256 gasPrice,
        address gasToken,
        address refundReceiver,
        uint256 nonce
    ) external view returns (bytes32);
    function execTransaction(
        address to,
        uint256 value,
        bytes calldata data,
        uint8 operation,
        uint256 safeTxGas,
        uint256 baseGas,
        uint256 gasPrice,
        address gasToken,
        address payable refundReceiver,
        bytes memory signatures
    ) external payable returns (bool success);
}

/// @notice The Safe's CompatibilityFallbackHandler: it answers ERC-1271 for the Safe, and gives the hash the owners
///         sign for a message (the "SafeMessage" of the Safe's own EIP-712 domain).
interface ISafeMessages {
    function getMessageHashForSafe(address safe, bytes memory message) external view returns (bytes32);
}

/// @title SafeSignatures
/// @notice A Safe's signature bytes, built the way Safe 1.5.0's checkNSignatures reads them: 65 bytes per owner, sorted
///         by owner address, ascending.
///         - approved (v = 1): r is the owner's address. It passes when that owner is the transaction's executor, or
///           when the owner approved the hash on chain (approveHash). For a message (ERC-1271) there is no executor:
///           only an on-chain approval counts.
///         - ECDSA (v = 27 or 28): the owner's key signed the 32-byte hash itself, no prefix
///           (`cast wallet sign --no-hash`). No transaction, no gas.
library SafeSignatures {
    /// @notice keccak256("fallback_manager.handler.address"), the Safe's storage slot for its fallback handler.
    bytes32 internal constant FALLBACK_HANDLER_SLOT =
        0x6c9a6c4a39284e37ed1cf53d337577d14212a4870fb976a4366c693b939918d5;

    error NotASignature(uint256 index);
    error NotAnOwner(address signer);
    error SignedTwice(address signer);

    /// @notice An approval by `owner` (v = 1).
    function approved(address owner) internal pure returns (bytes memory) {
        return abi.encodePacked(bytes32(uint256(uint160(owner))), bytes32(0), uint8(1));
    }

    /// @notice Who signed each 65-byte ECDSA signature in `sigs` over `hash`; reverts on anything else.
    function signers(bytes32 hash, bytes memory sigs)
        internal
        pure
        returns (address[] memory who, bytes[] memory each)
    {
        if (sigs.length % 65 != 0) {
            revert NotASignature(sigs.length);
        }
        uint256 n = sigs.length / 65;
        who = new address[](n);
        each = new bytes[](n);
        for (uint256 i; i < n; i++) {
            bytes32 r;
            bytes32 s;
            uint8 v;
            assembly ("memory-safe") {
                let p := add(add(sigs, 32), mul(i, 65))
                r := mload(p)
                s := mload(add(p, 32))
                v := byte(0, mload(add(p, 64)))
            }
            if (v != 27 && v != 28) revert NotASignature(i);
            address a = ecrecover(hash, v, r, s);
            if (a == address(0)) revert NotASignature(i);
            who[i] = a;
            each[i] = abi.encodePacked(r, s, v);
        }
    }

    /// @notice One signature per owner, sorted by owner, ascending, as the Safe requires. Every signer must be an owner
    ///         of `safe`, and none may appear twice.
    function sorted(address safe, address[] memory who, bytes[] memory each) internal view returns (bytes memory out) {
        uint256 n = who.length;
        for (uint256 i; i < n; i++) {
            if (!ISafe(safe).isOwner(who[i])) revert NotAnOwner(who[i]);
            for (uint256 j = i + 1; j < n; j++) {
                if (who[j] == who[i]) revert SignedTwice(who[i]);
                if (who[j] < who[i]) {
                    (who[i], who[j]) = (who[j], who[i]);
                    (each[i], each[j]) = (each[j], each[i]);
                }
            }
        }
        for (uint256 i; i < n; i++) {
            out = abi.encodePacked(out, each[i]);
        }
    }
}
