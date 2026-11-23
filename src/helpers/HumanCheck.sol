// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IHuman} from "../interfaces/IHuman.sol";

/// @title HumanCheck
/// @notice Answers "is this address a verified human" from two sources, either one enough:
///         - World's Address Book (World Chain only): `addressVerifiedUntil(account)` later than now;
///         - the Access0x1 human badge (CredentialSbt, every chain): `hasValidCredential(account, credType)`,
///           a badge minted once per World ID per chain, valid 365 days, revocable.
///         A source that is not set, reverts, runs out of its gas or answers in a shape it should not counts as "no".
/// @dev Nothing here is owned or can change: a new source means a new HumanCheck, named once by the pot's Safe.
contract HumanCheck is IHuman {
    /// @notice The most gas one source may use for one answer.
    uint256 public constant SOURCE_GAS = 40_000;

    /// @notice World's Address Book, or zero where it does not exist (every chain but World Chain).
    address public immutable addressBook;
    /// @notice The badge contract (CredentialSbt), or zero.
    address public immutable badges;
    /// @notice The badge type that counts: keccak256("access0x1.human").
    bytes32 public immutable credType;

    error NoSource();
    error NoCode();

    constructor(address addressBook_, address badges_, bytes32 credType_) {
        if (addressBook_ == address(0) && badges_ == address(0)) revert NoSource();
        if (addressBook_ != address(0) && addressBook_.code.length == 0) revert NoCode();
        if (badges_ != address(0) && (badges_.code.length == 0 || credType_ == bytes32(0))) revert NoCode();
        addressBook = addressBook_;
        badges = badges_;
        credType = credType_;
    }

    /// @inheritdoc IHuman
    function isHuman(address account) external view returns (bool) {
        return _inAddressBook(account) || _holdsBadge(account);
    }

    function _inAddressBook(address account) private view returns (bool) {
        if (addressBook == address(0)) return false;
        (bool ok, uint256 until) = _read(addressBook, abi.encodeWithSignature("addressVerifiedUntil(address)", account));
        return ok && until > block.timestamp;
    }

    function _holdsBadge(address account) private view returns (bool) {
        if (badges == address(0)) return false;
        (bool ok, uint256 word) =
            _read(badges, abi.encodeWithSignature("hasValidCredential(address,bytes32)", account, credType));
        return ok && word == 1;
    }

    /// @dev One word back, or not ok. The answer is copied only when it is exactly 32 bytes, so a source cannot
    ///      make the caller pay for a large return.
    function _read(address source, bytes memory input) private view returns (bool ok, uint256 word) {
        uint256 gasCap = SOURCE_GAS;
        assembly ("memory-safe") {
            ok := staticcall(gasCap, source, add(input, 0x20), mload(input), 0, 0)
            if ok {
                ok := eq(returndatasize(), 0x20)
                if ok {
                    returndatacopy(0, 0, 0x20)
                    word := mload(0)
                }
            }
        }
    }
}
