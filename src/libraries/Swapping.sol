// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IMandate} from "../interfaces/IMandate.sol";
import {Store} from "./Store.sol";
import {Curation} from "./Curation.sol";
import {Orders} from "./Orders.sol";
import {Waits} from "./Waits.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {BeforeSwapDelta, toBeforeSwapDelta} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {Price} from "./Price.sol";
import {FeeCurve} from "./FeeCurve.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";

/// @title Swapping
/// @notice What the hook does around a swap (02 section 4, SWAP). Runs by DELEGATECALL from the hook.
///         Nothing in here can refuse a swap.
library Swapping {
    using PoolIdLibrary for PoolKey;

    /// @notice Before a swap: on the first swap of a block, try to re-centre the range by the rule.
    ///         If the move fails for ANY reason the swap goes on with the old range, and the reason is logged.
    /// @return delta what waiting swaps took of this swap and gave for it (zero when nothing matched)
    /// @return feeOverride zero for a fixed-fee pool; for a changing-fee pool the fee of THIS swap with
    ///         v4's override flag: min(cap, base + gap x gapSlope + move x moveSlope), or the base when
    ///         Chainlink has no live price
    function beforeSwap(IPoolManager manager, PoolKey calldata key, address sender, SwapParams calldata params)
        external
        returns (BeforeSwapDelta delta, uint24 feeOverride)
    {
        uint24 fee;
        (fee, feeOverride) = _fee(manager, key);
        // waiting swaps the other way fill this one first; a failure only means the pool fills all of it
        try Waits.matchSwap(manager, key, sender, params, fee) returns (uint128 taken, uint128 given) {
            if (taken != 0) delta = toBeforeSwapDelta(int128(taken), -int128(given));
        } catch (bytes memory why) {
            emit IMandate.MatchSkipped(key.toId(), bytes4(why));
        }
    }

    /// @dev The rule, then this swap's fee: (fee in pips, the override to hand the PoolManager).
    function _fee(IPoolManager manager, PoolKey calldata key) private returns (uint24, uint24) {
        PoolId id = key.toId();
        Store.Layout storage s = Store.store();
        Store.Book storage book = s.book[id];
        // the tick before the swap, for afterSwap: transient, keyed by the pool, gone when the transaction ends
        (, int24 tickBefore,,) = StateLibrary.getSlot0(manager, id);
        assembly ("memory-safe") {
            tstore(id, tickBefore)
        }
        bool firstOfBlock = _rule(manager, key, id, book);
        Store.Settings storage set = s.settings[id];
        if (set.feeCap == 0) return (key.fee, 0);
        uint24 fee = set.feeBase;
        (bool live, uint160 sqrtRefX96) = Price.read(set.source, key.currency0, key.currency1, set.maxAge);
        if (live) {
            int24 refTick = TickMath.getTickAtSqrtPrice(sqrtRefX96);
            (, int24 spot,,) = StateLibrary.getSlot0(manager, id);
            // Chainlink's move is charged to EVERY swap of the block it is seen in, not only to the first:
            // otherwise a dust swap sent first would pay it and the real swap behind it would not
            uint256 move = (firstOfBlock ? 0 : book.moveTicks) + _distance(refTick, book.lastRefTick);
            if (move > type(uint24).max) move = type(uint24).max;
            book.moveTicks = uint24(move);
            book.lastRefTick = refTick;
            fee = FeeCurve.lpFee(fee, set.feeCap, set.gapSlope, set.moveSlope, _distance(spot, refTick), move);
        }
        return (fee, fee | LPFeeLibrary.OVERRIDE_FEE_FLAG);
    }

    /// @notice After a swap: fill the limit orders it crossed. A failure is logged and never refuses the swap.
    function afterSwap(IPoolManager manager, PoolKey calldata key) external {
        PoolId id = key.toId();
        int24 tickBefore;
        assembly ("memory-safe") {
            tickBefore := tload(id)
        }
        try Orders.fill(manager, key, tickBefore) {}
        catch (bytes memory why) {
            emit IMandate.FillSkipped(id, bytes4(why));
        }
    }

    function _distance(int24 a, int24 b) private pure returns (uint256) {
        return a > b ? uint256(int256(a) - b) : uint256(int256(b) - a);
    }

    /// @return firstOfBlock true for the first swap of a block
    function _rule(IPoolManager manager, PoolKey calldata key, PoolId id, Store.Book storage book)
        private
        returns (bool firstOfBlock)
    {
        if (book.lookedBlock == block.number) return false; // only the first swap of a block asks
        book.lookedBlock = uint48(block.number);
        firstOfBlock = true;
        if (book.movedBlock == block.number) return true; // a signed range already moved it in this block
        // no gas floor: a try that runs out of gas leaves 1/64 of it, too little to finish the swap, so the
        // transaction reverts as a whole and this block's attempt is not used up (a test sweeps the gas limits)
        try Curation.recentre(manager, key) {}
        catch (bytes memory why) {
            emit IMandate.RecentreSkipped(id, bytes4(why));
        }
    }
}
