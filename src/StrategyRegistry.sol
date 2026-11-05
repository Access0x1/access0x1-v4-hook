// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IStrategyRegistry} from "./IStrategy.sol";

/// @title StrategyRegistry
/// @notice A curator's allowlist of strategies, held by its Safe. Every change waits 48 hours in public before it takes
///         effect, so LPs see a listing or a removal two days ahead.
/// @dev Removing a strategy puts every pool that names it in close-only: no new deposits, the range falls back to full
///      range, and withdraw and migrate keep working. A change never touches a live position directly.
contract StrategyRegistry is IStrategyRegistry {
    uint256 public constant DELAY = 48 hours;

    address public immutable safe;
    mapping(address strategy => bool) public isListed;
    /// @notice When a queued change may be executed (0 = nothing queued), and what it sets.
    mapping(address strategy => uint256) public readyAt;
    mapping(address strategy => bool) public queuedListing;

    event Queued(address indexed strategy, bool listed, uint256 readyAt);
    event Executed(address indexed strategy, bool listed);
    event Cancelled(address indexed strategy);

    error NotSafe();
    error NothingQueued();
    error TooEarly(uint256 readyAt);

    constructor(address safe_) {
        if (safe_ == address(0)) revert NotSafe();
        safe = safe_;
    }

    /// @notice What: queue listing or removing `strategy` (Safe only); it can be executed after DELAY.
    function queue(address strategy, bool listed) external {
        if (msg.sender != safe) revert NotSafe();
        uint256 ready = block.timestamp + DELAY;
        readyAt[strategy] = ready;
        queuedListing[strategy] = listed;
        emit Queued(strategy, listed, ready);
    }

    /// @notice What: drop a queued change (Safe only).
    function cancel(address strategy) external {
        if (msg.sender != safe) revert NotSafe();
        if (readyAt[strategy] == 0) revert NothingQueued();
        delete readyAt[strategy];
        emit Cancelled(strategy);
    }

    /// @notice What: apply a queued change once its delay has passed. Anyone may call it.
    function execute(address strategy) external {
        uint256 ready = readyAt[strategy];
        if (ready == 0) revert NothingQueued();
        if (block.timestamp < ready) revert TooEarly(ready);
        delete readyAt[strategy];
        bool listed = queuedListing[strategy];
        isListed[strategy] = listed;
        emit Executed(strategy, listed);
    }
}
