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
import {BalanceDelta, BalanceDeltaLibrary, toBalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Receipts} from "./Receipts.sol";
import {Price} from "./Price.sol";
import {FeeCurve} from "./FeeCurve.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";

/// @title Swapping
/// @notice What the hook does around a swap (SWAP). Runs by DELEGATECALL from the hook.
///         Nothing in here can refuse a swap.
library Swapping {
    using PoolIdLibrary for PoolKey;

    /// @dev How many blocks back the pool's last swap may be for the first swap of a block to pay Chainlink's move
    ///      since then. Further back, that swap's move term is 0: a quiet pool's first swap does not pay for the
    ///      whole drift of a quiet stretch, so a router's quote on it shows the fee a real swap pays. It is also how
    ///      long a running move stays owed from the block it last grew in (fix round D10).
    uint256 private constant MOVE_BLOCKS = 5;

    /// @notice Before a swap: on the first swap of a block, try the rule (it moves the range only when the price has
    ///         left it).
    ///         If the move fails for ANY reason the swap goes on with the old range, and the reason is logged.
    /// @return delta what waiting swaps took of this swap and gave for it (zero when nothing matched)
    /// @return feeOverride zero for a fixed-fee pool; for a changing-fee pool the fee of THIS swap with
    ///         v4's override flag: min(cap, base + gap x gapSlope + move x moveSlope), where gap counts only on the
    ///         pool's chosen side, or the base when
    ///         Chainlink has no live price
    function beforeSwap(IPoolManager manager, PoolKey calldata key, address sender, SwapParams calldata params)
        external
        returns (BeforeSwapDelta delta, uint24 feeOverride)
    {
        uint24 fee;
        uint24 protocolFee;
        uint160 sqrtPriceX96;
        (fee, feeOverride, protocolFee, sqrtPriceX96) = _fee(manager, key, params);
        // waiting swaps the other way fill this one first; a failure only means the pool fills all of it
        BalanceDelta hookPart = BalanceDeltaLibrary.ZERO_DELTA;
        try Waits.matchSwap(manager, key, sender, params, fee, protocolFee, sqrtPriceX96) returns (uint128 taken, uint128 given) {
            if (taken != 0) {
                // both fit an int128: Waits._settle casts them with SafeCast before matchSwap returns them
                delta = toBeforeSwapDelta(int128(taken), -int128(given));
                // the same delta in currency order, as v4 turns it (Hooks.afterSwap), for a receipt's amounts
                hookPart = (params.amountSpecified < 0 == params.zeroForOne)
                    ? toBalanceDelta(int128(taken), -int128(given))
                    : toBalanceDelta(-int128(given), int128(taken));
            }
        } catch (bytes memory why) {
            emit IMandate.MatchSkipped(key.toId(), bytes4(why));
        }
        // transient, keyed by the pool (next to the tick before), written on every swap so a second swap in the
        // same transaction never reads the first one's
        bytes32 slot = _hookPartSlot(key.toId());
        assembly ("memory-safe") {
            tstore(slot, hookPart)
        }
    }

    function _hookPartSlot(PoolId id) private pure returns (bytes32) {
        return bytes32(uint256(PoolId.unwrap(id)) ^ 1);
    }

    /// @dev The rule, then this swap's fee: (fee in pips, the override to hand the PoolManager, the pool's protocol
    ///      fee and its sqrt price before the swap from the same slot0 read, for the waits). The slot0 read comes AFTER
    ///      the rule: a move may set a floating pool's price to Chainlink's (plan 16, D2), and this swap starts there.
    function _fee(IPoolManager manager, PoolKey calldata key, SwapParams calldata params)
        private
        returns (uint24 fee, uint24 feeOverride, uint24 protocolFee, uint160 sqrtPriceX96)
    {
        PoolId id = key.toId();
        Store.Layout storage s = Store.store();
        Store.Book storage book = s.book[id];
        uint256 since = _rule(manager, key, id, book, params);
        {
            // the tick before the swap, for afterSwap: transient, keyed by the pool, gone when the transaction ends
            int24 tickBefore;
            (sqrtPriceX96, tickBefore, protocolFee,) = StateLibrary.getSlot0(manager, id);
            assembly ("memory-safe") {
                tstore(id, tickBefore)
            }
        }
        Store.Settings storage set = s.settings[id];
        if (set.feeCap == 0) return (key.fee, 0, protocolFee, sqrtPriceX96);
        fee = _curve(manager, key, set, book, since, params.zeroForOne);
        feeOverride = fee | LPFeeLibrary.OVERRIDE_FEE_FLAG;
    }

    /// @dev min(cap, base + gap x gapSlope + move x moveSlope), or the base when Chainlink has no live price.
    function _curve(
        IPoolManager manager,
        PoolKey calldata key,
        Store.Settings storage set,
        Store.Book storage book,
        uint256 since,
        bool zeroForOne
    ) private returns (uint24) {
        (bool live, uint160 sqrtRefX96) = Price.read(set.source, key.currency0, key.currency1, set.maxAge);
        if (!live) return set.feeBase;
        int24 refTick = TickMath.getTickAtSqrtPrice(sqrtRefX96);
        (, int24 spot,,) = StateLibrary.getSlot0(manager, key.toId());
        // Chainlink's move is charged to EVERY swap while it is owed, not only to the first that sees it: otherwise a
        // dust swap sent first would pay it and the real swap behind it would not. It stays owed for MOVE_BLOCKS blocks
        // from the block it last grew in (fix round D10: a dust swap in the block of a move cannot take it from the
        // next block's swap), then it is forgotten. The first swap of a block (since != 0) adds the move since the
        // pool's last swap only when that swap is at most MOVE_BLOCKS back
        if (book.moveBlock > block.number || block.number - book.moveBlock > MOVE_BLOCKS) book.moveTicks = 0; // forgotten
        uint256 move = since <= MOVE_BLOCKS ? _distance(refTick, book.lastRefTick) : 0;
        if (move != 0) book.moveBlock = uint40(block.number); // the running move grew in this block
        move += book.moveTicks;
        if (move > type(uint24).max) move = type(uint24).max;
        book.moveTicks = uint24(move);
        book.lastRefTick = refTick;
        // only the swaps on the pool's chosen side pay the gap; the move term and the cap are unaffected
        uint256 gap = FeeCurve.gap(set.flow, spot, refTick, zeroForOne);
        return FeeCurve.lpFee(set.feeBase, set.feeCap, set.gapSlope, set.moveSlope, gap, move);
    }

    /// @notice After a swap: fill the limit orders it crossed, then write the receipt it asks for. A failure
    ///         is logged and never refuses the swap.
    /// @param ammPart the AMM's part of the swap, as v4 hands it to afterSwap (without what waiting swaps filled)
    function afterSwap(
        IPoolManager manager,
        PoolKey calldata key,
        address sender,
        BalanceDelta ammPart,
        bytes calldata hookData
    ) external {
        PoolId id = key.toId();
        if (hookData.length != 0) {
            bytes32 slot = _hookPartSlot(id);
            BalanceDelta hookPart;
            assembly ("memory-safe") {
                hookPart := tload(slot)
            }
            // the swapper's whole delta: what v4 settles with them (Hooks.afterSwap: swapDelta - hookDelta)
            Receipts.write(key, sender, ammPart - hookPart, hookData);
        }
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

    /// @return since 0 for a later swap of a block; for the first swap of a block, how many blocks back the pool was
    ///         last looked at (its last swap), read before it is overwritten, and type(uint256).max for a pool never
    ///         swapped in (lookedBlock 0) or looked at in a block numbered above this one (a chain that renumbers its
    ///         blocks: never recent, and never a reason to stop a swap)
    function _rule(IPoolManager manager, PoolKey calldata key, PoolId id, Store.Book storage book, SwapParams calldata params)
        private
        returns (uint256 since)
    {
        uint256 previous = book.lookedBlock;
        if (previous == block.number) return 0; // only the first swap of a block asks
        since = (previous == 0 || previous > block.number) ? type(uint256).max : block.number - previous;
        book.lookedBlock = uint40(block.number);
        if (book.movedBlock == block.number) return since; // a signed range already moved it in this block
        // no gas floor: a try that runs out of gas leaves 1/64 of it, too little to finish the swap, so the
        // transaction reverts as a whole and this block's attempt is not used up (a test sweeps the gas limits)
        try Curation.recentre(manager, key, params.zeroForOne, params.sqrtPriceLimitX96) {}
        catch (bytes memory why) {
            emit IMandate.RecentreSkipped(id, bytes4(why));
        }
    }
}
