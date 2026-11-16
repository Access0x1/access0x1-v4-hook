// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {Store} from "./Store.sol";
import {Range} from "./Range.sol";

/// @title Curation
/// @notice SETTLE UP (02 section 4): the curator's fee, kept honest. Its own library, so an exit can
///         call it inside a try/catch and nothing in here can ever stop a provider leaving.
///         Runs by DELEGATECALL from the hook. Unreleased fee shares are held by the hook itself.
library Curation {
    /// @notice SETTLE UP as a verb: anyone, any time. Needs a live Chainlink price.
    function settleUp(IPoolManager manager, PoolKey calldata key) external {}

    /// @notice The pool's value ratio at Chainlink's price, for anyone who values a share.
    function ratioOf(IPoolManager manager, PoolKey calldata key) external view returns (bool live, uint256 ratio) {}

    /// @notice SETTLE UP. NOT BUILT YET: for now it only measures the pool's value ratio at Chainlink's price.
    /// @return ratio the pool's value ratio
    function settle(IPoolManager manager, PoolId id, uint160 sqrtRefX96) public view returns (uint256 ratio) {
        return Range.ratio(manager, id, Store.store().book[id], sqrtRefX96);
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
}
