// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC20Permit} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Permit.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Access0x1V4Hook} from "./Access0x1V4Hook.sol";

/// @title Access0x1Share
/// @notice What: one pool's shares as an ERC-20, one for one with the hook's ERC-6909 shares of that pool, so that
///         they can cross chains as a CCIP cross-chain token, sit in a wallet that lists ERC-20s, or be lent against.
///         `wrap` takes 6909 shares in and mints the same number of ERC-20; `unwrap` burns and gives the shares back.
///         The balance never changes by itself: a rebalance, a fee or a clawback changes what a share is worth, never
///         how many there are, so a bridge's lock-and-release or burn-and-mint books stay right.
/// @dev Why not the hook: ERC-6909 is what keeps every pool's shares in one contract with no deployment per pool; the
///      ERC-20 shape is needed only where an ERC-20 is required, so it is a wrapper, deployed per pool by anyone, with
///      no owner and no role. The pool's plug-in hears the wrap and the unwrap as transfers to and from this contract;
///      it does not hear ERC-20 transfers between holders, so points on wrapped shares accrue to this contract.
contract Access0x1Share is ERC20, ERC20Permit {
    Access0x1V4Hook public immutable hook;
    PoolId public immutable id;
    uint256 public immutable shareId;

    error AddressZero();

    constructor(Access0x1V4Hook hook_, PoolId id_, string memory name_, string memory symbol_)
        ERC20(name_, symbol_)
        ERC20Permit(name_)
    {
        if (address(hook_) == address(0)) revert AddressZero();
        hook = hook_;
        id = id_;
        shareId = uint256(PoolId.unwrap(id_));
    }

    /// @notice What: `amount` of the pool's shares (approved to this contract on the hook, or by operator) become
    ///         the same amount of this token, for `to`.
    function wrap(uint256 amount, address to) external {
        hook.transferFrom(msg.sender, address(this), shareId, amount);
        _mint(to, amount);
    }

    /// @notice What: `amount` of this token becomes the same amount of the pool's shares, for `to`.
    function unwrap(uint256 amount, address to) external {
        _burn(msg.sender, amount);
        hook.transfer(to, shareId, amount);
    }
}
