// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {SafeCast} from "@uniswap/v4-core/src/libraries/SafeCast.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IMandate} from "../interfaces/IMandate.sol";
import {Store} from "./Store.sol";

/// @title Orders
/// @notice Limit orders (02 section 11 C: PLACE, CANCEL, TAKE). An order is liquidity one tick-spacing wide
///         on the far side of the price, in a position of its own (never the providers' range). When a swap
///         carries the price all the way across it, afterSwap takes it out: the owner's token has turned
///         into the other token at prices inside that one spacing, never worse. Runs by DELEGATECALL.
/// @dev A third labelled bucket of money (09 pattern 3): order money is counted per bucket here and is never
///      part of a pool's shares. Orders of one tick and direction share a bucket until it is filled; the next
///      order at that tick starts a new one (the epoch).
library Orders {
    using PoolIdLibrary for PoolKey;
    using SafeCast for uint256;

    uint8 internal constant PLACE = 6;
    uint8 internal constant CANCEL = 7;
    uint8 internal constant TAKE = 8;
    /// @notice The most tick-spacings one swap's afterSwap walks. Orders further along stay where they are and
    ///         their owners can still cancel them (they then get the token the swap turned them into).
    uint256 internal constant MAX_STEPS = 32;

    struct Call {
        PoolKey key;
        address owner;
        int24 tick;
        bool zeroForOne;
        uint256 amount; // PLACE: liquidity. TAKE: the epoch.
    }

    function place(IPoolManager manager, PoolKey calldata key, int24 tick, bool zeroForOne, uint128 liquidity) external {
        manager.unlock(abi.encode(PLACE, abi.encode(Call(key, msg.sender, tick, zeroForOne, liquidity))));
    }

    function cancel(IPoolManager manager, PoolKey calldata key, int24 tick, bool zeroForOne) external {
        manager.unlock(abi.encode(CANCEL, abi.encode(Call(key, msg.sender, tick, zeroForOne, 0))));
    }

    function take(IPoolManager manager, PoolKey calldata key, int24 tick, bool zeroForOne, uint256 epoch) external {
        manager.unlock(abi.encode(TAKE, abi.encode(Call(key, msg.sender, tick, zeroForOne, epoch))));
    }

    function onUnlock(IPoolManager manager, uint8 action, bytes memory args) external {
        Call memory c = abi.decode(args, (Call));
        PoolId id = c.key.toId();
        Store.Layout storage s = Store.store();
        if (s.settings[id].curator == address(0)) revert IMandate.UnknownPool();
        bytes32 slot = keccak256(abi.encode(id, c.tick, c.zeroForOne));
        if (action == PLACE) _place(manager, c, id, s, slot);
        else if (action == CANCEL) _cancel(manager, c, id, s, slot);
        else if (action == TAKE) _take(manager, c, id, s, slot);
        else revert IMandate.BadAction();
    }

    function _place(IPoolManager manager, Call memory c, PoolId id, Store.Layout storage s, bytes32 slot) private {
        (, int24 spot,,) = StateLibrary.getSlot0(manager, id);
        // on the far side of the price: an order selling token0 sits above it, one selling token1 below it
        bool farSide = c.zeroForOne ? c.tick > spot : c.tick + c.key.tickSpacing <= spot;
        if (c.tick % c.key.tickSpacing != 0 || !farSide || c.amount == 0) revert IMandate.BadOrder();
        uint256 epoch = s.orderEpoch[slot];
        Store.Bucket storage bucket = s.buckets[keccak256(abi.encode(slot, epoch))];
        BalanceDelta owed = _modify(manager, c, slot, c.amount.toInt256());
        _pull(manager, c.key.currency0, c.owner, uint256(uint128(-owed.amount0())));
        _pull(manager, c.key.currency1, c.owner, uint256(uint128(-owed.amount1())));
        bucket.liquidity += uint128(c.amount);
        bucket.sizes[c.owner] += uint128(c.amount);
        emit IMandate.OrderPlaced(id, c.owner, c.tick, c.zeroForOne, epoch, uint128(c.amount));
    }

    /// @dev Before it is filled: the owner takes their liquidity back out, whatever token it holds by now.
    function _cancel(IPoolManager manager, Call memory c, PoolId id, Store.Layout storage s, bytes32 slot) private {
        uint256 epoch = s.orderEpoch[slot];
        Store.Bucket storage bucket = s.buckets[keccak256(abi.encode(slot, epoch))];
        uint128 size = bucket.sizes[c.owner];
        if (size == 0) revert IMandate.NoOrder();
        bucket.sizes[c.owner] = 0;
        bucket.liquidity -= size;
        BalanceDelta out = _modify(manager, c, slot, -int256(uint256(size)));
        _send(manager, c.key.currency0, c.owner, uint256(uint128(out.amount0())));
        _send(manager, c.key.currency1, c.owner, uint256(uint128(out.amount1())));
        emit IMandate.OrderCancelled(id, c.owner, c.tick, c.zeroForOne, epoch);
    }

    /// @dev After it is filled: the owner takes their slice of what the bucket turned into, rounded down.
    function _take(IPoolManager manager, Call memory c, PoolId id, Store.Layout storage s, bytes32 slot) private {
        Store.Bucket storage bucket = s.buckets[keccak256(abi.encode(slot, c.amount))];
        uint128 size = bucket.sizes[c.owner];
        if (size == 0 || !bucket.filled) revert IMandate.NoOrder();
        bucket.sizes[c.owner] = 0;
        uint256 out0 = FullMath.mulDiv(bucket.amount0, size, bucket.liquidity);
        uint256 out1 = FullMath.mulDiv(bucket.amount1, size, bucket.liquidity);
        if (out0 != 0) manager.burn(address(this), c.key.currency0.toId(), out0);
        if (out1 != 0) manager.burn(address(this), c.key.currency1.toId(), out1);
        _send(manager, c.key.currency0, c.owner, out0);
        _send(manager, c.key.currency1, c.owner, out1);
        emit IMandate.OrderTaken(id, c.owner, c.tick, c.zeroForOne, c.amount, out0, out1);
    }

    /// @notice After a swap: take out every order the swap carried the price all the way across.
    /// @param tickBefore the pool's tick before the swap
    function fill(IPoolManager manager, PoolKey calldata key, int24 tickBefore) external {
        PoolId id = key.toId();
        (, int24 tickAfter,,) = StateLibrary.getSlot0(manager, id);
        if (tickAfter == tickBefore) return;
        bool up = tickAfter > tickBefore; // the price rose: orders selling token0 above the old price were bought
        int24 spacing = key.tickSpacing;
        int24 t = _floor(tickBefore, spacing);
        if (up) t += spacing;
        Store.Layout storage s = Store.store();
        for (uint256 i; i < MAX_STEPS; ++i) {
            // fully crossed: the whole spacing of the order lies behind the new price
            if (up ? t + spacing > tickAfter : t <= tickAfter) break;
            _fillOne(manager, key, id, s, t, up);
            t = up ? t + spacing : t - spacing;
        }
    }

    function _fillOne(IPoolManager manager, PoolKey calldata key, PoolId id, Store.Layout storage s, int24 tick, bool zeroForOne)
        private
    {
        bytes32 slot = keccak256(abi.encode(id, tick, zeroForOne));
        uint256 epoch = s.orderEpoch[slot];
        Store.Bucket storage bucket = s.buckets[keccak256(abi.encode(slot, epoch))];
        uint128 liquidity = bucket.liquidity;
        if (liquidity == 0) return;
        (BalanceDelta out,) = manager.modifyLiquidity(
            key, ModifyLiquidityParams(tick, tick + key.tickSpacing, -int256(uint256(liquidity)), slot), ""
        );
        bucket.amount0 = uint256(uint128(out.amount0()));
        bucket.amount1 = uint256(uint128(out.amount1()));
        bucket.filled = true;
        s.orderEpoch[slot] = epoch + 1;
        if (bucket.amount0 != 0) manager.mint(address(this), key.currency0.toId(), bucket.amount0);
        if (bucket.amount1 != 0) manager.mint(address(this), key.currency1.toId(), bucket.amount1);
        emit IMandate.OrderFilled(id, tick, zeroForOne, epoch, bucket.amount0, bucket.amount1);
    }

    /// @dev The order's own position: the salt is the order's slot, so it is never the providers' range (salt 0).
    function _modify(IPoolManager manager, Call memory c, bytes32 slot, int256 delta) private returns (BalanceDelta total) {
        (total,) = manager.modifyLiquidity(
            c.key, ModifyLiquidityParams(c.tick, c.tick + c.key.tickSpacing, delta, slot), ""
        );
    }

    function _pull(IPoolManager manager, Currency currency, address payer, uint256 amount) private {
        if (amount == 0) return;
        manager.sync(currency);
        SafeERC20.safeTransferFrom(IERC20(Currency.unwrap(currency)), payer, address(manager), amount);
        if (manager.settle() != amount) revert IMandate.ShortPayment();
    }

    function _send(IPoolManager manager, Currency currency, address to, uint256 amount) private {
        if (amount != 0) manager.take(currency, to, amount);
    }

    function _floor(int24 tick, int24 spacing) private pure returns (int24) {
        int24 q = tick / spacing;
        if (tick % spacing < 0) q -= 1;
        return q * spacing;
    }
}
