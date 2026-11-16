// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {IMandate} from "../interfaces/IMandate.sol";
import {Store} from "./Store.sol";
import {FeeBook} from "./FeeBook.sol";
import {Ledger} from "./Ledger.sol";
import {Price} from "./Price.sol";
import {Range} from "./Range.sol";

/// @title Curation
/// @notice SETTLE UP (02 section 4): the curator's fee, kept honest. Its own library, so an exit can
///         call it inside a try/catch and nothing in here can ever stop a provider leaving.
///         Runs by DELEGATECALL from the hook. Unreleased fee shares are held by the hook itself.
library Curation {
    using PoolIdLibrary for PoolKey;

    uint8 internal constant SETTLE = 3;

    /// @notice SETTLE UP as a verb: anyone, any time. Needs a live Chainlink price.
    function settleUp(IPoolManager manager, PoolKey calldata key) external {
        manager.unlock(abi.encode(SETTLE, abi.encode(key)));
    }

    /// @notice The unlock callback of `settleUp`: collect, then settle.
    function onUnlock(IPoolManager manager, bytes memory args) external {
        PoolKey memory key = abi.decode(args, (PoolKey));
        PoolId id = key.toId();
        Store.Layout storage s = Store.store();
        Store.Settings storage set = s.settings[id];
        if (set.curator == address(0)) revert IMandate.UnknownPool();
        (bool live, uint160 sqrtRefX96) = Price.read(set.source, key.currency0, key.currency1, set.maxAge);
        if (!live) revert IMandate.NoPrice();
        Range.collect(manager, key, id, s.book[id]);
        settle(manager, id, sqrtRefX96);
    }

    /// @notice CLAWBACK, VEST, FEE, in that order, at Chainlink's price. Fees must be collected first.
    /// @return ratio the pool's value ratio, which this call settled at
    function settle(IPoolManager manager, PoolId id, uint160 sqrtRefX96) public returns (uint256 ratio) {
        Store.Layout storage s = Store.store();
        Store.Book storage book = s.book[id];
        Store.Settings storage set = s.settings[id];
        ratio = Range.ratio(manager, id, book, sqrtRefX96);
        uint256 shareId = uint256(PoolId.unwrap(id));
        FeeBook.Marks memory marks = book.marks;
        (uint256 burned, uint256 released, uint256 minted) =
            FeeBook.settle(marks, ratio, s.totalSupply[shareId], set.feeCapBps, block.timestamp, set.vestPeriod);
        book.marks = marks;
        address escrow = address(this);
        if (burned != 0) {
            Ledger.burn(escrow, escrow, shareId, burned);
            emit IMandate.Clawback(id, burned, ratio);
        }
        if (released != 0) {
            Ledger.transfer(escrow, set.curator, shareId, released);
            emit IMandate.Vested(id, set.curator, released);
        }
        if (minted != 0) {
            Ledger.mint(escrow, escrow, shareId, minted);
            emit IMandate.CuratorFee(id, minted, ratio);
        }
    }

    /// @notice Carries the marks across a JOIN or an exit: the ratio moved from `before` to now only by
    ///         rounding, and rounding must never turn into a fee or a clawback.
    function carry(IPoolManager manager, PoolId id, uint160 sqrtRefX96, uint256 before) external {
        Store.Book storage book = Store.store().book[id];
        uint256 nowRatio = Range.ratio(manager, id, book, sqrtRefX96);
        if (nowRatio == before || before == 0) return;
        book.marks.hwm = FullMath.mulDivRoundingUp(book.marks.hwm, nowRatio, before);
        book.marks.clawTop = FullMath.mulDivRoundingUp(book.marks.clawTop, nowRatio, before);
        book.marks.clawBase = FullMath.mulDivRoundingUp(book.marks.clawBase, nowRatio, before);
    }

    /// @notice The pool's value ratio at Chainlink's price, for anyone who values a share.
    /// @dev Counts fees already collected into idle; fees still inside the range are counted at the next
    ///      JOIN, exit or SETTLE UP.
    /// @return live false when the pool is unknown or has no live price (the ratio is then 0)
    function ratioOf(IPoolManager manager, PoolKey calldata key) external view returns (bool live, uint256 ratio) {
        PoolId id = key.toId();
        Store.Settings storage set = Store.store().settings[id];
        if (set.curator == address(0)) return (false, 0);
        uint160 sqrtRefX96;
        (live, sqrtRefX96) = Price.read(set.source, key.currency0, key.currency1, set.maxAge);
        if (live) ratio = Range.ratio(manager, id, Store.store().book[id], sqrtRefX96);
    }
}
