// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {Store} from "../libraries/Store.sol";
import {Range} from "../libraries/Range.sol";
import {Mandate} from "../Mandate.sol";
import {StockGate} from "./StockGate.sol";

/// @title FloatBook
/// @notice What an AgentFloat's positions are worth in its dollars at Chainlink's price: the marks its loss stop reads.
/// @dev A library linked into AgentFloat (called by delegatecall, so it reads AgentFloat's own storage) to keep AgentFloat
///      under EIP-170. It holds nothing and writes nothing.
library FloatBook {
    using StateLibrary for IPoolManager;

    uint256 private constant BPS = 10_000;

    /// @notice A position has no live Chainlink price, so it cannot be marked.
    error NoPrice();

    /// @param hook the Mandate hook whose pools the float joins
    /// @param manager the hook's PoolManager
    /// @param gate the StockGate whose Chainlink prices mark the positions
    /// @param cash the float's dollar token
    /// @param owner the float's owner, whose wallet holds every position
    struct Where {
        Mandate hook;
        IPoolManager manager;
        StockGate gate;
        Currency cash;
        address owner;
    }

    /// @notice What the positions are worth in `w.cash` at Chainlink's price, with no slip. A coin counts the lower of the
    ///         units the float bought and the owner's balance; a pool, the lower of the shares it joined and the owner's
    ///         shares, valued as an exit would pay were the pool at Chainlink's price (fees not yet collected count 0).
    ///         The pool's own price never enters the book: one swap can move it, and anyone may call `trip`. Every
    ///         rounding and every lower-of errs toward a smaller worth, so the stop errs toward stopping.
    /// @dev Reverts (StockGate's `NoPrice`, or this library's) while a held position has no fresh price.
    function worth(
        Where memory w,
        address[] storage coins,
        PoolKey[] storage pools,
        mapping(bytes32 => uint256) storage units
    ) external view returns (uint256 sum) {
        for (uint256 i; i < coins.length; ++i) {
            address coin = coins[i];
            uint256 n = _min(units[bytes32(uint256(uint160(coin)))], IERC20(coin).balanceOf(w.owner));
            if (n != 0) sum += _fair(w.gate, Currency.wrap(coin), w.cash, n);
        }
        for (uint256 i; i < pools.length; ++i) {
            PoolKey memory key = pools[i];
            uint256 pid = uint256(PoolId.unwrap(key.toId()));
            uint256 n = _min(units[bytes32(pid)], w.hook.balanceOf(w.owner, pid));
            if (n != 0) sum += _poolWorth(w, key, n);
        }
    }

    /// @dev `shares` of `key`'s pool in dollars: the cash part as it is, the coin part at Chainlink's price.
    function _poolWorth(Where memory w, PoolKey memory key, uint256 shares) private view returns (uint256) {
        (uint256 a0, uint256 a1) = _amounts(w, _chainlink(w.gate, key), key.toId(), shares);
        bool cashIs0 = key.currency0 == w.cash;
        (uint256 cashPart, uint256 coinPart) = cashIs0 ? (a0, a1) : (a1, a0);
        if (coinPart == 0) return cashPart;
        return cashPart + _fair(w.gate, cashIs0 ? key.currency1 : key.currency0, w.cash, coinPart);
    }

    /// @dev Chainlink's price for the pair as a pool's sqrtPriceX96. Reverts `NoPrice` without a live one.
    function _chainlink(StockGate gate, PoolKey memory key) private view returns (uint160 sqrtP) {
        uint256 oldest;
        (sqrtP, oldest) = gate.price(key.currency0, key.currency1);
        if (sqrtP == 0 || block.timestamp - oldest > gate.SWAP_MAX_AGE()) revert NoPrice();
    }

    /// @dev The two amounts an exit of `shares` would pay were the pool at `sqrtP` (Chainlink's price): their slice of the
    ///      range and of idle, each rounded down.
    function _amounts(Where memory w, uint160 sqrtP, PoolId pid, uint256 shares)
        private
        view
        returns (uint256 a0, uint256 a1)
    {
        uint256 supply = w.hook.totalSupply(uint256(PoolId.unwrap(pid)));
        Store.Book memory book = w.hook.bookOf(pid);
        (a0, a1) = Range.amountsAt(sqrtP, book.lower, book.upper, _slice(w, pid, book, shares, supply));
        a0 += FullMath.mulDiv(book.idle0, shares, supply);
        a1 += FullMath.mulDiv(book.idle1, shares, supply);
    }

    /// @dev `shares`' slice of the hook's range liquidity, rounded down.
    function _slice(Where memory w, PoolId pid, Store.Book memory book, uint256 shares, uint256 supply)
        private
        view
        returns (uint128)
    {
        uint128 range = w.manager.getPositionLiquidity(
            pid, keccak256(abi.encodePacked(address(w.hook), book.lower, book.upper, bytes32(0)))
        );
        return SafeCast.toUint128(FullMath.mulDiv(range, shares, supply));
    }

    /// @dev `amountIn` of `tokenIn` in `tokenOut` at Chainlink's price: StockGate's floor with its band given back.
    function _fair(StockGate gate, Currency tokenIn, Currency tokenOut, uint256 amountIn) private view returns (uint256) {
        uint256 gateFloor = gate.minOut(tokenIn, tokenOut, amountIn, gate.SWAP_MAX_AGE());
        uint256 band = gate.bandBps();
        return band == 0 ? gateFloor : FullMath.mulDiv(gateFloor, BPS, BPS - band);
    }

    function _min(uint256 a, uint256 b) private pure returns (uint256) {
        return a < b ? a : b;
    }
}
