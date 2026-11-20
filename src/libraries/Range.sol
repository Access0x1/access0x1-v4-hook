// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {SafeCast} from "@uniswap/v4-core/src/libraries/SafeCast.sol";
import {IMandate} from "../interfaces/IMandate.sol";
import {Store} from "./Store.sol";
import {PoolMath} from "./PoolMath.sol";
import {FeeSplit} from "./FeeSplit.sol";

/// @title Range
/// @notice The hook's one position per pool inside the PoolManager, and the idle claims beside it.
///         Every function that moves money must run inside the PoolManager's unlock.
/// @dev Money is in two labelled buckets here (09 pattern 3): THE RANGE (the position) and IDLE
///      (ERC-6909 claims on the PoolManager, counted per pool in the book, never read from a balance).
library Range {
    using SafeCast for uint256;
    using SafeCast for int128;

    /// @notice The liquidity of the pool's range.
    function liquidity(IPoolManager manager, PoolId id, Store.Book storage book) internal view returns (uint128) {
        // The PoolManager keys a position by keccak256(abi.encodePacked(owner, tickLower, tickUpper, salt)); written out here so this file
        // takes no code from v4-core's one business-source-licensed file (Position.sol). test/Range.key.t.sol proves it equals that function.
        bytes32 position = keccak256(abi.encodePacked(address(this), book.lower, book.upper, bytes32(0)));
        return StateLibrary.getPositionLiquidity(manager, id, position);
    }

    /// @notice Collects the swap fees the range has earned into idle. Does nothing for an empty range.
    function collect(IPoolManager manager, PoolKey memory key, PoolId id, Store.Book storage book) internal {
        if (liquidity(manager, id, book) == 0) return;
        _modify(manager, key, id, book, 0);
    }

    /// @notice Adds liquidity to the range. Returns what the range costs, which the caller must settle.
    function add(IPoolManager manager, PoolKey memory key, PoolId id, Store.Book storage book, uint256 amount)
        internal
        returns (uint256 owed0, uint256 owed1)
    {
        if (amount == 0) return (0, 0);
        BalanceDelta principal = _modify(manager, key, id, book, amount.toInt256());
        owed0 = uint256(uint128(-principal.amount0()));
        owed1 = uint256(uint128(-principal.amount1()));
    }

    /// @notice Removes liquidity from the range. Returns what came out, which the caller must take or keep.
    function remove(IPoolManager manager, PoolKey memory key, PoolId id, Store.Book storage book, uint256 amount)
        internal
        returns (uint256 out0, uint256 out1)
    {
        if (amount == 0) return (0, 0);
        BalanceDelta principal = _modify(manager, key, id, book, -amount.toInt256());
        out0 = uint256(uint128(principal.amount0()));
        out1 = uint256(uint128(principal.amount1()));
    }

    /// @notice Moves an amount into idle: the hook is credited claims on the PoolManager.
    function park(IPoolManager manager, Currency currency, uint256 amount) internal {
        if (amount != 0) manager.mint(address(this), currency.toId(), amount);
    }

    /// @notice Moves an amount out of idle: the hook's claims are burned.
    function unpark(IPoolManager manager, Currency currency, uint256 amount) internal {
        if (amount != 0) manager.burn(address(this), currency.toId(), amount);
    }

    /// @notice The tokens a range of `amount` liquidity holds at a price. Rounded down.
    function amountsAt(uint160 sqrtPriceX96, int24 lower, int24 upper, uint128 amount)
        internal
        pure
        returns (uint256 amount0, uint256 amount1)
    {
        uint160 a = TickMath.getSqrtPriceAtTick(lower);
        uint160 b = TickMath.getSqrtPriceAtTick(upper);
        if (sqrtPriceX96 <= a) {
            amount0 = SqrtPriceMath.getAmount0Delta(a, b, amount, false);
        } else if (sqrtPriceX96 < b) {
            amount0 = SqrtPriceMath.getAmount0Delta(sqrtPriceX96, b, amount, false);
            amount1 = SqrtPriceMath.getAmount1Delta(a, sqrtPriceX96, amount, false);
        } else {
            amount1 = SqrtPriceMath.getAmount1Delta(a, b, amount, false);
        }
    }

    /// @notice The value ratio at Chainlink's price: (range + idle) over the hold basket, scaled by 1e18.
    /// @dev The range's tokens are the ones it would hold AT THE REFERENCE PRICE, never at the pool's own
    ///      price: nothing a swap, a flash loan or a donation does to the pool can move this number.
    function ratio(IPoolManager manager, PoolId id, Store.Book storage book, uint160 sqrtRefX96)
        internal
        view
        returns (uint256)
    {
        (uint256 in0, uint256 in1) = amountsAt(sqrtRefX96, book.lower, book.upper, liquidity(manager, id, book));
        uint256 valueNow = PoolMath.valueOf(in0 + book.idle0, in1 + book.idle1, sqrtRefX96);
        uint256 valueHold = PoolMath.valueOf(book.hold0, book.hold1, sqrtRefX96);
        return PoolMath.ratioOf(valueNow, valueHold);
    }

    /// @dev One modifyLiquidity on the range. Fees that come with it go to idle; the principal is returned.
    function _modify(IPoolManager manager, PoolKey memory key, PoolId id, Store.Book storage book, int256 delta)
        private
        returns (BalanceDelta principal)
    {
        (BalanceDelta total, BalanceDelta fees) = manager.modifyLiquidity(
            key,
            ModifyLiquidityParams({
                tickLower: book.lower, tickUpper: book.upper, liquidityDelta: delta, salt: bytes32(0)
            }),
            ""
        );
        principal = total - fees;
        uint256 fees0 = uint256(uint128(fees.amount0()));
        uint256 fees1 = uint256(uint128(fees.amount1()));
        if (fees0 != 0 || fees1 != 0) {
            park(manager, key.currency0, fees0);
            park(manager, key.currency1, fees1);
            (uint256 given0, uint256 given1) = _share(id, fees0, fees1);
            book.idle0 = (book.idle0 + (fees0 - given0)).toUint128();
            book.idle1 = (book.idle1 + (fees1 - given1)).toUint128();
            emit IMandate.FeesCollected(id, fees0, fees1);
        }
    }

    /// @dev M11: credits each named recipient its part of the pool's slice of these fees, rounded down; nothing is
    ///      sent (a recipient takes it with CLAIM SHARE). The credited parts stay as the hook's claims, outside idle.
    /// @return given0 the token0 credited in all (the rest, rounding included, stays with the providers)
    function _share(PoolId id, uint256 fees0, uint256 fees1) private returns (uint256 given0, uint256 given1) {
        Store.Layout storage s = Store.store();
        uint256 slice = s.settings[id].shareBps;
        if (slice == 0) return (0, 0);
        Store.Split storage list = s.shares[id];
        uint256 cut0 = fees0 * slice / FeeSplit.WHOLE;
        uint256 cut1 = fees1 * slice / FeeSplit.WHOLE;
        for (uint256 i; i < list.to.length; ++i) {
            uint256 part0 = cut0 * list.bps[i] / FeeSplit.WHOLE;
            uint256 part1 = cut1 * list.bps[i] / FeeSplit.WHOLE;
            if (part0 == 0 && part1 == 0) continue;
            Store.Owed storage o = s.owed[id][list.to[i]];
            o.amount0 += part0;
            o.amount1 += part1;
            given0 += part0;
            given1 += part1;
            emit IMandate.ShareCredited(id, list.to[i], part0, part1);
        }
    }
}
