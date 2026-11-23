// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IStrategyRegistry} from "../interfaces/IStrategyRegistry.sol";

/// @title StrategyRegistry
/// @notice The list of curators a pool may require. Owned by one account (a Safe), set once at deploy; every change
///         is proposed in public and may be carried out by anyone only DELAY later, and the owner may cancel it before.
///         No upgrade and no other power: it cannot touch a pool, a share or an exit. A curator removed from the list
///         makes the pools that require it close-only (they take no new money); everything else keeps working.
contract StrategyRegistry is IStrategyRegistry {
    /// @notice How long a change waits in public before it can be carried out.
    uint256 public constant DELAY = 48 hours;

    address public immutable owner;
    mapping(address curator => bool) public listed;
    /// @notice When a proposed change may be carried out (0 = not proposed). Key: keccak256(abi.encode(curator, yes)).
    mapping(bytes32 change => uint256) public readyAt;

    event Proposed(address indexed curator, bool yes, uint256 readyAt);
    event Cancelled(address indexed curator, bool yes);
    event Changed(address indexed curator, bool yes);

    error NotOwner();
    error NotProposed();
    error AlreadyProposed();
    error TooEarly();
    error BadOwner();

    /// @param first the curators listed from the start (public in the deploy transaction itself)
    constructor(address owner_, address[] memory first) {
        if (owner_ == address(0)) revert BadOwner();
        owner = owner_;
        for (uint256 i; i < first.length; ++i) {
            listed[first[i]] = true;
            emit Changed(first[i], true);
        }
    }

    /// @notice The owner proposes to list (yes) or unlist (no) a curator.
    function propose(address curator, bool yes) external {
        if (msg.sender != owner) revert NotOwner();
        bytes32 change = keccak256(abi.encode(curator, yes));
        if (readyAt[change] != 0) revert AlreadyProposed();
        uint256 when = block.timestamp + DELAY;
        readyAt[change] = when;
        emit Proposed(curator, yes, when);
    }

    /// @notice The owner withdraws a proposal before it is carried out.
    function cancel(address curator, bool yes) external {
        if (msg.sender != owner) revert NotOwner();
        bytes32 change = keccak256(abi.encode(curator, yes));
        if (readyAt[change] == 0) revert NotProposed();
        delete readyAt[change];
        emit Cancelled(curator, yes);
    }

    /// @notice Anyone carries out a proposal once its wait is over.
    function execute(address curator, bool yes) external {
        bytes32 change = keccak256(abi.encode(curator, yes));
        uint256 when = readyAt[change];
        if (when == 0) revert NotProposed();
        if (block.timestamp < when) revert TooEarly();
        delete readyAt[change];
        listed[curator] = yes;
        emit Changed(curator, yes);
    }
}
