// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {Store} from "../libraries/Store.sol";
import {Range} from "../libraries/Range.sol";
import {FeeBook} from "../libraries/FeeBook.sol";
import {Mandate} from "../Mandate.sol";
import {StockGate} from "./StockGate.sol";

/// @title FloatBook
/// @notice What an AgentFloat's positions are worth in its dollars at Chainlink's price: the marks its loss stop reads.
/// @dev A library linked into AgentFloat (called by delegatecall, so it reads AgentFloat's own storage) to keep AgentFloat
///      under EIP-170. It holds nothing; it writes only the book AgentFloat hands it (`prune`, `dropCoin`, `dropPool`).
library FloatBook {
    using StateLibrary for IPoolManager;

    uint256 private constant BPS = 10_000;
    /// @dev 2^128, the scale of the PoolManager's fee growth (v4-core's FixedPoint128.Q128).
    uint256 private constant Q128 = 1 << 128;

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
    ///         shares, valued as an exit would pay were the pool at Chainlink's price (the range's fees not yet collected
    ///         count 0 here; the rounded-up worth `poolOut` gives a leave counts them).
    ///         The pool's own price never enters the book: one swap can move it, and anyone may call `trip`. Every
    ///         rounding and every lower-of errs toward a smaller worth, so the stop errs toward stopping.
    /// @dev Reverts (StockGate's `NoPrice`, or this library's) while a held position has no fresh price.
    function worth(
        StockGate gate,
        Currency cash,
        address owner,
        address[] storage coins,
        PoolKey[] storage pools,
        mapping(bytes32 => uint256) storage units
    ) external view returns (uint256 sum) {
        Where memory w = _at(gate, cash, owner);
        for (uint256 i; i < coins.length; ++i) {
            address coin = coins[i];
            uint256 n = _min(units[bytes32(uint256(uint160(coin)))], IERC20(coin).balanceOf(w.owner));
            if (n != 0) sum += _fair(w.gate, Currency.wrap(coin), w.cash, n, false);
        }
        for (uint256 i; i < pools.length; ++i) {
            PoolKey memory key = pools[i];
            uint256 pid = uint256(PoolId.unwrap(key.toId()));
            uint256 n = _min(units[bytes32(pid)], w.hook.balanceOf(w.owner, pid));
            if (n != 0) sum += _poolWorth(w, key, n, false);
        }
    }

    /// @notice What `amountIn` of `coin` is worth in `cash` at Chainlink's price (rounded down, or with `up` rounded up),
    ///         and what `own` of them (the owner's own, beyond the float's units) are worth, rounded up.
    function coinOut(StockGate gate, Currency coin, Currency cash, uint256 amountIn, uint256 own, bool up)
        external
        view
        returns (uint256 all, uint256 ownWorth)
    {
        all = _fair(gate, coin, cash, amountIn, up);
        if (own != 0) ownWorth = own == amountIn && up ? all : _fair(gate, coin, cash, own, true);
    }

    /// @notice What `shares` of `key`'s pool are worth in `w.cash` as an exit would pay were the pool at Chainlink's
    ///         price, the curator fee it would mint first counted (rounded down, or with `up` rounded up), and what `own`
    ///         of them are worth, rounded up. Rounded down, the range's fees not yet collected count 0; rounded up, the
    ///         shares' slice of them counts, as the exit collects them first and pays that slice.
    function poolOut(
        StockGate gate,
        Currency cash,
        address owner,
        PoolKey memory key,
        uint256 shares,
        uint256 own,
        bool up
    ) external view returns (uint256 all, uint256 ownWorth) {
        if (shares == 0) return (0, 0);
        Where memory w = _at(gate, cash, owner);
        all = _poolWorth(w, key, shares, up);
        if (own != 0) ownWorth = own == shares && up ? all : _poolWorth(w, key, own, true);
    }

    /// @notice Drop `coin` from a book's list of coins.
    function dropCoin(address[] storage list, address coin) external {
        uint256 n = list.length;
        for (uint256 i; i < n; ++i) {
            if (list[i] == coin) {
                list[i] = list[n - 1];
                list.pop();
                return;
            }
        }
    }

    /// @notice Drop the pool `pid` from a book's list of pools.
    function dropPool(PoolKey[] storage list, bytes32 pid) external {
        uint256 n = list.length;
        for (uint256 i; i < n; ++i) {
            if (PoolId.unwrap(list[i].toId()) == pid) {
                list[i] = list[n - 1];
                list.pop();
                return;
            }
        }
    }

    /// @notice PRUNE a full book (`max` positions or more; under that it does nothing): every position the owner holds
    ///         none of is dropped and its units set to 0. Its mark is already 0 (a mark counts the lower of the units and
    ///         the owner's balance), so the loss does not move.
    /// @return held the positions left
    function prune(
        address owner,
        Mandate hook,
        address[] storage coins,
        PoolKey[] storage pools,
        mapping(bytes32 => uint256) storage units,
        uint256 max
    ) external returns (uint256 held) {
        held = coins.length + pools.length;
        if (held < max) return held;
        for (uint256 i = coins.length; i != 0; --i) {
            address coin = coins[i - 1];
            if (IERC20(coin).balanceOf(owner) != 0) continue;
            units[bytes32(uint256(uint160(coin)))] = 0;
            coins[i - 1] = coins[coins.length - 1];
            coins.pop();
        }
        for (uint256 i = pools.length; i != 0; --i) {
            uint256 pid = uint256(PoolId.unwrap(pools[i - 1].toId()));
            if (hook.balanceOf(owner, pid) != 0) continue;
            units[bytes32(pid)] = 0;
            pools[i - 1] = pools[pools.length - 1];
            pools.pop();
        }
        held = coins.length + pools.length;
    }

    /// @dev Where a float's positions are: the gate's own hook and PoolManager, the float's dollars and owner.
    function _at(StockGate gate, Currency cash, address owner) private view returns (Where memory) {
        return Where({hook: gate.hook(), manager: gate.manager(), gate: gate, cash: cash, owner: owner});
    }

    /// @dev `shares` of `key`'s pool in dollars: the cash part as it is, the coin part at Chainlink's price.
    function _poolWorth(Where memory w, PoolKey memory key, uint256 shares, bool up) private view returns (uint256) {
        uint160 sqrtP = _chainlink(w.gate, key);
        (uint256 a0, uint256 a1) = up ? _amountsUp(w, sqrtP, key, shares) : _amounts(w, sqrtP, key, shares);
        bool cashIs0 = key.currency0 == w.cash;
        (uint256 cashPart, uint256 coinPart) = cashIs0 ? (a0, a1) : (a1, a0);
        if (coinPart == 0) return cashPart;
        return cashPart + _fair(w.gate, cashIs0 ? key.currency1 : key.currency0, w.cash, coinPart, up);
    }

    /// @dev Chainlink's price for the pair as a pool's sqrtPriceX96. Reverts `NoPrice` without a live one.
    function _chainlink(StockGate gate, PoolKey memory key) private view returns (uint160 sqrtP) {
        uint256 oldest;
        (sqrtP, oldest) = gate.price(key.currency0, key.currency1);
        if (sqrtP == 0 || block.timestamp - oldest > gate.SWAP_MAX_AGE()) revert NoPrice();
    }

    /// @dev The two amounts an exit of `shares` would pay were the pool at `sqrtP` (Chainlink's price): their slice of the
    ///      range and of idle, each rounded down, over the supply the exit's SETTLE UP would leave.
    function _amounts(Where memory w, uint160 sqrtP, PoolKey memory key, uint256 shares)
        private
        view
        returns (uint256 a0, uint256 a1)
    {
        PoolId pid = key.toId();
        (Store.Book memory book, uint256 supply) = _book(w, key, pid, false);
        (a0, a1) = Range.amountsAt(sqrtP, book.lower, book.upper, _slice(w, pid, book, shares, supply));
        a0 += FullMath.mulDiv(book.idle0, shares, supply);
        a1 += FullMath.mulDiv(book.idle1, shares, supply);
    }

    /// @dev The same two amounts, every step rounded up, with the range's fees not yet collected counted: the most an exit
    ///      of `shares` could pay at Chainlink's price. An exit first collects those fees into idle (`Range.collect`) and
    ///      pays its slice of idle after; it credits the pool's named recipients their part (`shareBps`) first, which this
    ///      counts as idle too, so the figure only rises. The supply is `_book`'s, from the ratio before that collect: the
    ///      collect can only raise the ratio, so the curator fee the exit mints is at least the one counted here.
    function _amountsUp(Where memory w, uint160 sqrtP, PoolKey memory key, uint256 shares)
        private
        view
        returns (uint256 a0, uint256 a1)
    {
        PoolId pid = key.toId();
        (Store.Book memory book, uint256 supply) = _book(w, key, pid, true);
        (uint128 range, uint256 fees0, uint256 fees1) = _uncollected(w, pid, book);
        uint128 l = SafeCast.toUint128(FullMath.mulDivRoundingUp(range, shares, supply));
        uint160 a = TickMath.getSqrtPriceAtTick(book.lower);
        uint160 b = TickMath.getSqrtPriceAtTick(book.upper);
        if (sqrtP <= a) {
            a0 = SqrtPriceMath.getAmount0Delta(a, b, l, true);
        } else if (sqrtP < b) {
            a0 = SqrtPriceMath.getAmount0Delta(sqrtP, b, l, true);
            a1 = SqrtPriceMath.getAmount1Delta(a, sqrtP, l, true);
        } else {
            a1 = SqrtPriceMath.getAmount1Delta(a, b, l, true);
        }
        a0 += FullMath.mulDivRoundingUp(book.idle0 + fees0, shares, supply);
        a1 += FullMath.mulDivRoundingUp(book.idle1 + fees1, shares, supply);
    }

    /// @dev The hook's range liquidity, and the fees the range has earned and not yet collected: what the PoolManager pays
    ///      at its next modifyLiquidity, (fee growth inside the range now - at the last one, wrapping as the PoolManager's
    ///      subtraction does) x liquidity / 2^128, here rounded up (the PoolManager rounds down).
    function _uncollected(Where memory w, PoolId pid, Store.Book memory book)
        private
        view
        returns (uint128 range, uint256 fees0, uint256 fees1)
    {
        uint256 last0;
        uint256 last1;
        (range, last0, last1) = w.manager.getPositionInfo(
            pid, keccak256(abi.encodePacked(address(w.hook), book.lower, book.upper, bytes32(0)))
        );
        (uint256 grown0, uint256 grown1) = w.manager.getFeeGrowthInside(pid, book.lower, book.upper);
        unchecked {
            grown0 -= last0;
            grown1 -= last1;
        }
        fees0 = FullMath.mulDivRoundingUp(grown0, range, Q128);
        fees1 = FullMath.mulDivRoundingUp(grown1, range, Q128);
    }

    /// @dev The pool's book, and its share supply plus the curator fee shares an exit's SETTLE UP would mint first at
    ///      Chainlink's ratio (FeeBook's formula: supply x feeCapBps / 10,000 x (ratio - hwm) / ratio, rounded down as
    ///      the mint is). A vest is a transfer and changes no supply. A clawback burns unvested fee shares, so it RAISES
    ///      what a holder is paid: rounded down it is left out (a larger supply, a smaller worth); with `up` it is taken
    ///      off first, as SETTLE UP does, at the ratio before the exit's collect: that collect can only raise the ratio,
    ///      and a higher ratio burns no more. Reverts `NoPrice` when the fee needs a ratio and the pool has no live price.
    function _book(Where memory w, PoolKey memory key, PoolId pid, bool up)
        private
        view
        returns (Store.Book memory book, uint256 supply)
    {
        book = w.hook.bookOf(pid);
        supply = w.hook.totalSupply(uint256(PoolId.unwrap(pid)));
        uint256 capBps = w.hook.settingsOf(pid).feeCapBps;
        bool claw = up && book.marks.unvested != 0;
        if (capBps == 0 && !claw) return (book, supply);
        (bool live, uint256 ratio) = w.hook.ratioOf(key);
        if (!live) {
            if (capBps != 0) revert NoPrice();
            return (book, supply); // with no live price an exit's SETTLE UP does not run: nothing is burned
        }
        if (claw) supply -= FeeBook.clawback(book.marks, ratio);
        uint256 hwm = book.marks.hwm;
        if (ratio > hwm) supply += FullMath.mulDiv(FullMath.mulDiv(supply, capBps, BPS), ratio - hwm, ratio);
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

    /// @dev `amountIn` of `tokenIn` in `tokenOut` at Chainlink's price: StockGate's floor with its band given back. StockGate
    ///      rounds its price down and then its band down; `up` gives the floor back one unit higher and rounds up, which
    ///      is at least the exact worth rounded up.
    function _fair(StockGate gate, Currency tokenIn, Currency tokenOut, uint256 amountIn, bool up)
        private
        view
        returns (uint256)
    {
        if (amountIn == 0) return 0;
        uint256 gateFloor = gate.minOut(tokenIn, tokenOut, amountIn, gate.SWAP_MAX_AGE());
        uint256 band = gate.bandBps();
        if (up) return FullMath.mulDivRoundingUp(gateFloor + 1, BPS, BPS - band);
        return band == 0 ? gateFloor : FullMath.mulDiv(gateFloor, BPS, BPS - band);
    }

    function _min(uint256 a, uint256 b) private pure returns (uint256) {
        return a < b ? a : b;
    }
}
