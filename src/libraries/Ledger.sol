// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Store} from "./Store.sol";
import {IMandate} from "../interfaces/IMandate.sol";

/// @title Ledger
/// @notice The share book: who holds how many shares of which pool. ERC-6909 shapes over the hook's
///         storage. `caller` is always the acting account, passed in, because a mint or a burn runs
///         inside the PoolManager's unlock where msg.sender is the PoolManager.
library Ledger {
    function mint(address caller, address to, uint256 id, uint256 amount) internal {
        Store.Layout storage s = Store.store();
        s.totalSupply[id] += amount;
        s.balanceOf[to][id] += amount;
        emit IMandate.Transfer(caller, address(0), to, id, amount);
    }

    function burn(address caller, address from, uint256 id, uint256 amount) internal {
        Store.Layout storage s = Store.store();
        _debit(s, from, id, amount);
        s.totalSupply[id] -= amount;
        emit IMandate.Transfer(caller, from, address(0), id, amount);
    }

    /// @notice Moves the caller's own shares.
    function transfer(address caller, address to, uint256 id, uint256 amount) internal {
        _move(Store.store(), caller, caller, to, id, amount);
    }

    /// @notice Moves `from`'s shares for `caller`: allowed for the owner, an operator, or within an allowance.
    function transferFrom(address caller, address from, address to, uint256 id, uint256 amount) internal {
        Store.Layout storage s = Store.store();
        if (caller != from && !s.isOperator[from][caller]) {
            uint256 allowed = s.allowance[from][caller][id];
            if (allowed < amount) revert IMandate.InsufficientAllowance();
            if (allowed != type(uint256).max) s.allowance[from][caller][id] = allowed - amount;
        }
        _move(s, caller, from, to, id, amount);
    }

    function approve(address caller, address spender, uint256 id, uint256 amount) internal {
        Store.store().allowance[caller][spender][id] = amount;
        emit IMandate.Approval(caller, spender, id, amount);
    }

    function setOperator(address caller, address operator, bool approved) internal {
        Store.store().isOperator[caller][operator] = approved;
        emit IMandate.OperatorSet(caller, operator, approved);
    }

    function _move(Store.Layout storage s, address caller, address from, address to, uint256 id, uint256 amount)
        private
    {
        _debit(s, from, id, amount);
        // shares that leave an owner kill the owner's standing orders (never on zero: anyone may move zero of anyone's)
        if (amount != 0 && from != to) ++s.standingEpoch[from];
        s.balanceOf[to][id] += amount;
        emit IMandate.Transfer(caller, from, to, id, amount);
    }

    function _debit(Store.Layout storage s, address from, uint256 id, uint256 amount) private {
        uint256 held = s.balanceOf[from][id];
        if (held < amount) revert IMandate.InsufficientBalance();
        s.balanceOf[from][id] = held - amount;
    }
}
