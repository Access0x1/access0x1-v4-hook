// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IMandate} from "../interfaces/IMandate.sol";
import {Store} from "./Store.sol";
import {Curation} from "./Curation.sol";

/// @title Swapping
/// @notice What the hook does around a swap (02 section 4, SWAP). Runs by DELEGATECALL from the hook.
///         Nothing in here can refuse a swap.
library Swapping {
    using PoolIdLibrary for PoolKey;

    /// @notice Before a swap: on the first swap of a block, try to re-centre the range by the rule.
    ///         If the move fails for ANY reason the swap goes on with the old range, and the reason is logged.
    function beforeSwap(IPoolManager manager, PoolKey calldata key) external {
        PoolId id = key.toId();
        Store.Book storage book = Store.store().book[id];
        if (book.lookedBlock == block.number) return; // only the first swap of a block asks
        book.lookedBlock = uint64(block.number);
        if (book.movedBlock == block.number) return; // a signed range already moved it in this block
        // no gas floor: a try that runs out of gas leaves 1/64 of it, too little to finish the swap, so the
        // transaction reverts as a whole and this block's attempt is not used up (a test sweeps the gas limits)
        try Curation.recentre(manager, key) {}
        catch (bytes memory why) {
            emit IMandate.RecentreSkipped(id, bytes4(why));
        }
    }
}
