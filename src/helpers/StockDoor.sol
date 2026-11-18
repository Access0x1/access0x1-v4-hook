// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Mandate} from "../Mandate.sol";

/// @title StockDoor
/// @notice One transaction in, for a holder of a stock token and a dollar token who wants to provide liquidity in a
///         Mandate pool of that pair. A helper around the hook: no owner, no state, and it holds nothing between
///         calls. The shares always belong to the user, never to this contract, and the user leaves straight
///         through the hook's own `exit`, which pays in kind to any address and needs no token approval.
/// @dev It adds no power: JOIN is the hook's own. A JOIN needs a live Chainlink price, so while a stock's market is
///      closed and its feed is stale the hook refuses it (`NoPrice`); leaving needs no price. It has no exit of its
///      own (F2 A4): moving the user's shares to itself would count as shares leaving the owner and cancel every
///      standing order the user signed.
contract StockDoor {
    using SafeERC20 for IERC20;

    Mandate public immutable hook;

    /// @notice Less arrived than was sent: a token that keeps a fee on transfer is refused.
    error ShortArrival();

    constructor(Mandate hook_) {
        hook = hook_;
    }

    /// @notice Join `key`'s pool for `shares`, paying at most `max0` and `max1` (currency0 and currency1 of the
    ///         pool; one of them is the stock token). What is not needed comes straight back.
    /// @return paid0 what the shares cost in currency0
    /// @return paid1 what the shares cost in currency1
    function join(PoolKey calldata key, uint256 shares, uint256 max0, uint256 max1, uint256 deadline)
        external
        returns (uint256 paid0, uint256 paid1)
    {
        IERC20 token0 = IERC20(Currency.unwrap(key.currency0));
        IERC20 token1 = IERC20(Currency.unwrap(key.currency1));
        _pull(token0, max0);
        _pull(token1, max1);
        (paid0, paid1) = hook.join(key, shares, max0, max1, msg.sender, deadline);
        _back(token0, max0 - paid0);
        _back(token1, max1 - paid1);
    }

    function _pull(IERC20 token, uint256 amount) private {
        if (amount == 0) return;
        uint256 before = token.balanceOf(address(this));
        token.safeTransferFrom(msg.sender, address(this), amount);
        if (token.balanceOf(address(this)) - before != amount) revert ShortArrival();
        token.forceApprove(address(hook), amount);
    }

    function _back(IERC20 token, uint256 amount) private {
        if (amount == 0) return;
        token.forceApprove(address(hook), 0);
        token.safeTransfer(msg.sender, amount);
    }
}
