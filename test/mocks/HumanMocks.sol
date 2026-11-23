// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IHuman} from "../../src/interfaces/IHuman.sol";

/// A human check the test sets by hand.
contract SetHuman is IHuman {
    mapping(address => bool) public yes;

    function set(address account, bool value) external {
        yes[account] = value;
    }

    function isHuman(address account) external view returns (bool) {
        return yes[account];
    }
}

/// A human check that always reverts.
contract RevertingHuman is IHuman {
    function isHuman(address) external pure returns (bool) {
        revert("down");
    }
}

/// A human check (or a source, under any function name) that burns every bit of gas it is given.
contract GasHogHuman is IHuman {
    function isHuman(address) external view returns (bool) {
        return _burn() == 0;
    }

    fallback() external {
        uint256 x = _burn();
        assembly {
            mstore(0, x)
            return(0, 0x20)
        }
    }

    function _burn() private view returns (uint256 x) {
        while (gasleft() > 0) x++;
    }
}

/// A human check that answers in the wrong shape (64 bytes, both words "yes").
contract WrongShapeHuman {
    fallback() external {
        assembly {
            mstore(0, 1)
            mstore(0x20, 1)
            return(0, 0x40)
        }
    }
}

/// A human check that answers 2, not 1.
contract TwoHuman {
    fallback() external {
        assembly {
            mstore(0, 2)
            return(0, 0x20)
        }
    }
}

/// World's Address Book, as far as the check reads it.
contract MockAddressBook {
    mapping(address => uint256) public addressVerifiedUntil;

    function set(address account, uint256 until) external {
        addressVerifiedUntil[account] = until;
    }
}

/// The Access0x1 badge contract, as far as the check reads it.
contract MockBadges {
    mapping(address => mapping(bytes32 => bool)) private _valid;

    function set(address account, bytes32 credType, bool value) external {
        _valid[account][credType] = value;
    }

    function hasValidCredential(address subject, bytes32 credType) external view returns (bool) {
        return _valid[subject][credType];
    }
}

/// A source that reverts on every read.
contract RevertingSource {
    fallback() external {
        revert("down");
    }
}
