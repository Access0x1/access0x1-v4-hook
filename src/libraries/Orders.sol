// SPDX-License-Identifier: MIT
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
import {IMandate} from "../interfaces/IMandate.sol";
import {Store} from "./Store.sol";
import {Pay} from "./Pay.sol";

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
    /// @notice The scale of a bucket's fee counter (F2 A2): fees per unit of liquidity, times 2^128.
    uint256 internal constant Q128 = 1 << 128;

    struct Call {
        PoolKey key;
        address owner;
        int24 tick;
        bool zeroForOne;
        uint256 amount; // PLACE: liquidity. TAKE: the epoch.
        address payer; // PLACE: who pays for the order (the caller); the order is the owner's
    }

    /// @notice PLACE an order that belongs to `owner`, paid for by the caller. Only the owner can cancel it, and what
    ///         it earns and turns into is paid to the owner and to nobody else.
    function place(IPoolManager manager, PoolKey calldata key, int24 tick, bool zeroForOne, uint128 liquidity, address owner)
        external
    {
        if (owner == address(0)) revert IMandate.BadOrder();
        manager.unlock(abi.encode(PLACE, abi.encode(Call(key, owner, tick, zeroForOne, liquidity, msg.sender))));
    }

    function cancel(IPoolManager manager, PoolKey calldata key, int24 tick, bool zeroForOne) external {
        manager.unlock(abi.encode(CANCEL, abi.encode(Call(key, msg.sender, tick, zeroForOne, 0, address(0)))));
    }

    /// @notice TAKE the proceeds of `owner`'s filled order: paid to the owner, whoever calls.
    function take(IPoolManager manager, PoolKey calldata key, int24 tick, bool zeroForOne, uint256 epoch, address owner)
        external
    {
        manager.unlock(abi.encode(TAKE, abi.encode(Call(key, owner, tick, zeroForOne, epoch, address(0)))));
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
        (BalanceDelta owed, BalanceDelta fees) = _modify(manager, c, slot, c.amount.toInt256());
        // F2 A2: the fees waiting in the shared position belong to the liquidity already in it, never to the caller
        _accrue(manager, c.key, bucket, fees);
        _payFees(manager, c.key, bucket, c.owner); // an owner adding to its own order is first paid what that earned
        Pay.pull(manager, c.key.currency0, c.payer, uint256(uint128(-owed.amount0())));
        Pay.pull(manager, c.key.currency1, c.payer, uint256(uint128(-owed.amount1())));
        bucket.liquidity += uint128(c.amount);
        bucket.sizes[c.owner] += uint128(c.amount);
        emit IMandate.OrderPlaced(id, c.owner, c.tick, c.zeroForOne, epoch, uint128(c.amount));
    }

    /// @dev Before it is filled: the owner takes their liquidity back out, whatever token it holds by now, and
    ///      the fees their part of the bucket earned.
    function _cancel(IPoolManager manager, Call memory c, PoolId id, Store.Layout storage s, bytes32 slot) private {
        uint256 epoch = s.orderEpoch[slot];
        Store.Bucket storage bucket = s.buckets[keccak256(abi.encode(slot, epoch))];
        uint128 size = bucket.sizes[c.owner];
        if (size == 0) revert IMandate.NoOrder();
        (BalanceDelta out, BalanceDelta fees) = _modify(manager, c, slot, -int256(uint256(size)));
        _accrue(manager, c.key, bucket, fees); // shared by everyone in the bucket, the caller included
        _payFees(manager, c.key, bucket, c.owner);
        bucket.sizes[c.owner] = 0;
        bucket.liquidity -= size;
        _send(manager, c.key.currency0, c.owner, uint256(uint128(out.amount0())));
        _send(manager, c.key.currency1, c.owner, uint256(uint128(out.amount1())));
        emit IMandate.OrderCancelled(id, c.owner, c.tick, c.zeroForOne, epoch);
    }

    /// @dev After it is filled: the owner takes their slice of what the bucket turned into, rounded down.
    function _take(IPoolManager manager, Call memory c, PoolId id, Store.Layout storage s, bytes32 slot) private {
        Store.Bucket storage bucket = s.buckets[keccak256(abi.encode(slot, c.amount))];
        uint128 size = bucket.sizes[c.owner];
        if (size == 0 || !bucket.filled) revert IMandate.NoOrder();
        _payFees(manager, c.key, bucket, c.owner);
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
        // F2 A1: start at the bucket holding the old price, both ways: a swap may finish crossing an order that
        // an earlier swap only entered
        int24 t = _floor(tickBefore, spacing);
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
        (BalanceDelta total, BalanceDelta fees) = manager.modifyLiquidity(
            key, ModifyLiquidityParams(tick, tick + key.tickSpacing, -int256(uint256(liquidity)), slot), ""
        );
        _accrue(manager, key, bucket, fees);
        BalanceDelta out = total - fees;
        bucket.amount0 = uint256(uint128(out.amount0()));
        bucket.amount1 = uint256(uint128(out.amount1()));
        bucket.filled = true;
        s.orderEpoch[slot] = epoch + 1;
        if (bucket.amount0 != 0) manager.mint(address(this), key.currency0.toId(), bucket.amount0);
        if (bucket.amount1 != 0) manager.mint(address(this), key.currency1.toId(), bucket.amount1);
        emit IMandate.OrderFilled(id, tick, zeroForOne, epoch, bucket.amount0, bucket.amount1);
    }

    /// @dev The order's own position: the salt is the order's slot, so it is never the providers' range (salt 0).
    /// @return principal what the liquidity change itself moved (the caller's)
    /// @return fees what the whole shared position had earned, which v4 pays on any touch (the bucket's)
    function _modify(IPoolManager manager, Call memory c, bytes32 slot, int256 delta)
        private
        returns (BalanceDelta principal, BalanceDelta fees)
    {
        BalanceDelta total;
        (total, fees) = manager.modifyLiquidity(
            c.key, ModifyLiquidityParams(c.tick, c.tick + c.key.tickSpacing, delta, slot), ""
        );
        principal = total - fees;
    }

    /// @dev Keeps the fees as the hook's claims and adds them to the bucket's counter, per unit of the liquidity
    ///      that earned them (the bucket's liquidity before any change in this call), rounded down.
    function _accrue(IPoolManager manager, PoolKey memory key, Store.Bucket storage bucket, BalanceDelta fees) private {
        uint256 fees0 = uint256(uint128(fees.amount0()));
        uint256 fees1 = uint256(uint128(fees.amount1()));
        if (fees0 == 0 && fees1 == 0) return;
        uint128 liquidity = bucket.liquidity;
        if (fees0 != 0) {
            manager.mint(address(this), key.currency0.toId(), fees0);
            bucket.growth0 += FullMath.mulDiv(fees0, Q128, liquidity);
        }
        if (fees1 != 0) {
            manager.mint(address(this), key.currency1.toId(), fees1);
            bucket.growth1 += FullMath.mulDiv(fees1, Q128, liquidity);
        }
    }

    /// @dev Pays `owner` the fees its size earned since it last placed, rounded down, and marks the counter read.
    function _payFees(IPoolManager manager, PoolKey memory key, Store.Bucket storage bucket, address owner) private {
        uint128 size = bucket.sizes[owner];
        uint256 owed0 = FullMath.mulDiv(size, bucket.growth0 - bucket.kept0[owner], Q128);
        uint256 owed1 = FullMath.mulDiv(size, bucket.growth1 - bucket.kept1[owner], Q128);
        bucket.kept0[owner] = bucket.growth0;
        bucket.kept1[owner] = bucket.growth1;
        if (owed0 != 0) manager.burn(address(this), key.currency0.toId(), owed0);
        if (owed1 != 0) manager.burn(address(this), key.currency1.toId(), owed1);
        _send(manager, key.currency0, owner, owed0);
        _send(manager, key.currency1, owner, owed1);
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
