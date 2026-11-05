// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {IAccess0x1Plugin} from "../IAccess0x1Plugin.sol";
import {Access0x1V4Hook} from "../Access0x1V4Hook.sol";

/// @title ProviderPoints
/// @notice An example plug-in to copy: points for providers, one per share per second held, per pool. Nothing is paid
///         out and nothing is held; an app reads `points` (a loyalty tier, an allocation, a leaderboard).
/// @dev What a plug-in must do, shown here:
///      - Trust only its hook. Anyone can call these functions; only calls from `hook` count (NotTheHook).
///      - Keep the hook's balance as the truth. Each time the hook tells it about an account, it settles that account's
///        points from the balance it had since its last settlement, then reads the hook's `balanceOf` as the new one.
///        It never adds or subtracts amounts of its own, so a missed call can make points late, never wrong.
///      - Fit in PLUGIN_GAS. The heaviest call, a transfer settling two accounts for the first time after a day (two
///        slots written from zero), measured 60,101 gas above a plug-in that does nothing, of the 100,000 it gets.
///      Shares that vest to a curator inside a checkpoint are not told; they count from the curator's next told action.
///      A plug-in serving several pools is told once about a migration between two of them and settles both.
contract ProviderPoints is IAccess0x1Plugin {
    using SafeCast for uint256;

    /// @dev One slot per account and pool: the balance last read from the hook, and when.
    struct Held {
        uint128 shares;
        uint64 since;
    }

    Access0x1V4Hook public immutable hook;
    mapping(PoolId => mapping(address => Held)) internal _held;
    mapping(PoolId => mapping(address => uint256)) internal _settled;

    error NotTheHook();

    event Settled(PoolId indexed id, address indexed account, uint256 points, uint256 shares);

    constructor(Access0x1V4Hook hook_) {
        hook = hook_;
    }

    modifier onlyHook() {
        if (msg.sender != address(hook)) revert NotTheHook();
        _;
    }

    function onDeposit(PoolId id, address owner, uint256, uint256, uint256) external onlyHook {
        _settle(id, owner);
    }

    function onWithdraw(PoolId id, address owner, uint256, uint256, uint256) external onlyHook {
        _settle(id, owner);
    }

    function onMigrate(PoolId from, PoolId to, address owner, uint256, uint256) external onlyHook {
        _settle(from, owner);
        _settle(to, owner);
    }

    function onTransfer(PoolId id, address from, address to, uint256) external onlyHook {
        _settle(id, from);
        _settle(id, to);
    }

    /// @notice What: the points `account` has in pool `id` up to now.
    function points(PoolId id, address account) external view returns (uint256) {
        Held memory h = _held[id][account];
        return _settled[id][account] + uint256(h.shares) * (block.timestamp - h.since);
    }

    function _settle(PoolId id, address account) internal {
        Held storage h = _held[id][account];
        uint256 total = _settled[id][account];
        if (h.shares > 0) {
            total += uint256(h.shares) * (block.timestamp - h.since);
            _settled[id][account] = total;
        }
        uint256 shares = hook.balanceOf(account, uint256(PoolId.unwrap(id)));
        h.shares = shares.toUint128();
        h.since = block.timestamp.toUint64();
        emit Settled(id, account, total, shares);
    }
}
