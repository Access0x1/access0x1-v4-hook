// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {FixedPoint96} from "@uniswap/v4-core/src/libraries/FixedPoint96.sol";
import {SafeCast} from "@uniswap/v4-core/src/libraries/SafeCast.sol";
import {ProtocolFeeLibrary} from "@uniswap/v4-core/src/libraries/ProtocolFeeLibrary.sol";
import {IMandate} from "../interfaces/IMandate.sol";
import {Store} from "./Store.sol";
import {Pay} from "./Pay.sol";
import {Price} from "./Price.sol";

/// @title Waits
/// @notice Waiting swaps (WAIT / TAKE BACK): someone parks a token and waits; a later exact-input swap the
///         other way is filled from it, in beforeSwap, without touching the pool's liquidity. This is the one
///         place the hook returns a non-zero BeforeSwapDelta. Runs by DELEGATECALL.
/// @dev The match is at CHAINLINK's price, never the pool's own (a pool's price can be pushed for one
///      transaction). No live price, no match.
///      The swapper pays half the swap's fee on the matched part, in the token they receive, and that fee
///      goes to the providers (idle). Every rounding is against the swapper. Waiting money is a bucket of
///      its own: it is never part of a pool's shares.
///      A match never trades in the pool, so the PoolManager's protocol fee would not be taken on it, and no hook can
///      credit that fee itself. So while the pool's protocol fee for the swap's direction is not zero, nothing is
///      matched and the whole swap trades in the pool, paying it (2026-11-21, FIXES.md). The waits are paused, never
///      lost: TAKE BACK works throughout, and matching resumes once the fee is zero again.
library Waits {
    using PoolIdLibrary for PoolKey;

    uint8 internal constant WAIT = 9;
    uint8 internal constant TAKE_BACK = 10;
    /// @notice The most waiting swaps one swap looks at.
    uint256 internal constant MAX_MATCHES = 4;
    /// @notice A wait with a limit price must end within this long: a wait whose limit is never met cannot sit in
    ///         the line for ever.
    uint256 internal constant MAX_LIMIT_LIFE = 30 days;

    struct Call {
        PoolKey key;
        address owner;
        bool zeroForOne;
        uint256 amount; // WAIT: the amount parked. TAKE BACK: the wait's number.
        uint160 limit;
        uint40 expiry;
    }

    /// @notice WAIT: park `amountIn` of the token you would sell (token0 if `zeroForOne`). It is filled by
    ///         swaps the other way, at Chainlink's price, until you take it back.
    /// @param limit the worst Chainlink price the owner accepts, as sqrtPriceX96 (token1 per token0): selling token0,
    ///        the wait is filled only while Chainlink's price is at or above it; selling token1, only at or below it.
    ///        0: no limit. A wait with a limit must name an expiry within MAX_LIMIT_LIFE.
    /// @param expiry the last second the wait may be filled (0: until taken back). Past it the wait is only taken back.
    function park(IPoolManager manager, PoolKey calldata key, bool zeroForOne, uint128 amountIn, uint160 limit, uint40 expiry)
        external
        returns (uint256 number)
    {
        if (expiry != 0 && expiry < block.timestamp) revert IMandate.BadOrder();
        if (limit != 0 && (expiry == 0 || expiry > block.timestamp + MAX_LIMIT_LIFE)) revert IMandate.BadOrder();
        bytes memory answer =
            manager.unlock(abi.encode(WAIT, abi.encode(Call(key, msg.sender, zeroForOne, amountIn, limit, expiry))));
        return abi.decode(answer, (uint256));
    }

    /// @notice TAKE BACK: the owner takes what is left of their wait and what the fills gave. Any time.
    function takeBack(IPoolManager manager, PoolKey calldata key, uint256 number) external {
        manager.unlock(abi.encode(TAKE_BACK, abi.encode(Call(key, msg.sender, false, number, 0, 0))));
    }

    function onUnlock(IPoolManager manager, uint8 action, bytes memory args) external returns (bytes memory) {
        Call memory c = abi.decode(args, (Call));
        PoolId id = c.key.toId();
        Store.Layout storage s = Store.store();
        if (s.settings[id].curator == address(0)) revert IMandate.UnknownPool();
        if (action == WAIT) {
            if (c.amount == 0) revert IMandate.BadOrder();
            Currency parked = c.zeroForOne ? c.key.currency0 : c.key.currency1;
            Pay.pull(manager, parked, c.owner, c.amount);
            manager.mint(address(this), parked.toId(), c.amount);
            uint256 number = ++s.waitCount;
            s.waits[number] = Store.Wait(c.owner, c.zeroForOne, id, uint128(c.amount), 0, c.limit, c.expiry);
            bytes32 queue = _line(id, c.zeroForOne, c.limit != 0);
            s.waitQueue[queue][s.waitTail[queue]++] = number;
            emit IMandate.Waiting(id, number, c.owner, c.zeroForOne, c.amount);
            if (c.limit != 0 || c.expiry != 0) emit IMandate.WaitTerms(id, number, c.limit, c.expiry);
            return abi.encode(number);
        }
        if (action != TAKE_BACK) revert IMandate.BadAction();
        Store.Wait storage w = s.waits[c.amount];
        if (w.owner != c.owner || PoolId.unwrap(w.pool) != PoolId.unwrap(id)) revert IMandate.NoOrder();
        (uint256 left, uint256 got) = (w.left, w.got);
        if (left == 0 && got == 0) revert IMandate.NoOrder();
        (w.left, w.got) = (0, 0);
        (Currency sold, Currency bought) = w.zeroForOne ? (c.key.currency0, c.key.currency1) : (c.key.currency1, c.key.currency0);
        _pay(manager, sold, c.owner, left);
        _pay(manager, bought, c.owner, got);
        emit IMandate.TakenBack(id, c.amount, c.owner, left, got);
        return "";
    }

    /// @notice Called in beforeSwap (in a try): fill an exact-input swap from waits the other way.
    /// @param fee the fee this swap pays the pool, in pips; the matched part pays half of it
    /// @param protocolFee the pool's protocol fee as the PoolManager's slot0 holds it before this swap (12 bits per
    ///        direction), from the read Swapping already makes for the tick
    /// @param sqrtPriceX96 the pool's sqrt price before this swap, from the same slot0 read
    /// @return taken how much of the swap's input the waits took (the swap goes on for the rest)
    /// @return given how much of the output token the swapper is given for it
    function matchSwap(
        IPoolManager manager,
        PoolKey calldata key,
        address sender,
        SwapParams calldata params,
        uint24 fee,
        uint24 protocolFee,
        uint160 sqrtPriceX96
    ) external returns (uint128 taken, uint128 given) {
        if (params.amountSpecified >= 0) return (0, 0); // exact input only
        PoolId id = key.toId();
        // no match around the protocol fee: while this direction pays one, the whole swap trades in the pool
        uint16 directionFee = params.zeroForOne
            ? ProtocolFeeLibrary.getZeroForOneFee(protocolFee)
            : ProtocolFeeLibrary.getOneForZeroFee(protocolFee);
        if (directionFee != 0) return (0, 0);
        uint160 sqrtRefX96 = _livePrice(key, id);
        if (sqrtRefX96 == 0) return (0, 0);
        // fix round D4: a wait fills only at no worse for the swapper than the pool. The fill pays Chainlink's price
        // less half the fee, the pool at best its own price less the whole fee; and never past the swap's own limit
        if (
            params.zeroForOne
                ? sqrtRefX96 < params.sqrtPriceLimitX96 || !_noWorse(sqrtRefX96, sqrtPriceX96, fee)
                : sqrtRefX96 > params.sqrtPriceLimitX96 || !_noWorse(sqrtPriceX96, sqrtRefX96, fee)
        ) return (0, 0);
        Sum memory sum = _fill(id, Terms(sqrtRefX96, params.zeroForOne, fee), uint256(-params.amountSpecified));
        if (sum.taken == 0) return (0, 0);
        _settle(manager, key, id, sender, params.zeroForOne, sum);
        return (sum.taken, sum.given);
    }

    /// @dev The money of a match: the waits' proceeds come in as claims, the swapper's part goes out of the
    ///      parked claims, and the half fee stays as claims that now belong to the providers (idle).
    function _settle(IPoolManager manager, PoolKey calldata key, PoolId id, address sender, bool zeroForOne, Sum memory sum)
        private
    {
        (Currency input, Currency output) = zeroForOne ? (key.currency0, key.currency1) : (key.currency1, key.currency0);
        manager.mint(address(this), input.toId(), sum.taken);
        manager.burn(address(this), output.toId(), sum.given);
        Store.Book storage book = Store.store().book[id];
        if (zeroForOne) book.idle1 = SafeCast.toUint128(book.idle1 + sum.fee);
        else book.idle0 = SafeCast.toUint128(book.idle0 + sum.fee);
        // URC-2: a swap the hook filled itself. Amounts are the swapper's, signed like the pool's Swap event.
        // A match too large for a signed 128-bit delta reverts here, inside the swap's try: the match is skipped
        // (MatchSkipped) and the swap trades in the pool. What matchSwap returns therefore always fits an int128.
        int128 paid = -SafeCast.toInt128(uint256(sum.taken));
        int128 got = SafeCast.toInt128(uint256(sum.given));
        emit IMandate.HookSwap(
            PoolId.unwrap(id),
            sender,
            zeroForOne ? paid : got,
            zeroForOne ? got : paid,
            zeroForOne ? 0 : SafeCast.toUint128(sum.fee),
            zeroForOne ? SafeCast.toUint128(sum.fee) : 0
        );
    }

    function _livePrice(PoolKey calldata key, PoolId id) private view returns (uint160 sqrtRefX96) {
        Store.Settings storage set = Store.store().settings[id];
        (, sqrtRefX96) = Price.read(set.source, key.currency0, key.currency1, set.maxAge);
    }

    /// @dev hi^2 x (2,000,000 - fee) >= lo^2 x (2,000,000 - 2 x fee), exactly, with no square of a 160-bit price:
    ///      when hi < lo the quotient below is under hi x 2^21, and the right side is a whole number, so the floor
    ///      decides the same as the exact ratio. Selling token0 hi is Chainlink's price and lo the pool's; selling
    ///      token1 the other way round. A fee is at most 1,000,000 pips, so neither factor goes under zero.
    function _noWorse(uint160 hi, uint160 lo, uint24 fee) private pure returns (bool) {
        if (hi >= lo) return true;
        return FullMath.mulDiv(hi, uint256(hi) * (2_000_000 - uint256(fee)), lo) >= uint256(lo) * (2_000_000 - 2 * uint256(fee));
    }

    struct Terms {
        uint160 sqrtRefX96;
        bool zeroForOne;
        uint24 fee;
    }

    struct Sum {
        uint128 taken;
        uint128 given;
        uint256 fee;
    }

    /// @dev The line a wait stands in, per pool and direction. Plain waits (no limit) and waits with a limit never
    ///      share a line: a plain wait is never behind a wait whose limit may not be met.
    function _line(PoolId id, bool zeroForOne, bool limited) private pure returns (bytes32) {
        return limited ? keccak256(abi.encode(id, zeroForOne, true)) : keccak256(abi.encode(id, zeroForOne));
    }

    /// @dev Fills from the waits the other way in at most MAX_MATCHES steps in all: the plain line first, oldest first,
    ///      then the line of waits with a limit with whatever steps are left. So no number of waits with limits can
    ///      delay a plain wait by a single swap. Only waits that chose a limit can be slowed, by the plain line taking
    ///      the steps and by other limited waits ahead of them (see `_walk`).
    function _fill(PoolId id, Terms memory terms, uint256 remaining) private returns (Sum memory sum) {
        uint256 steps = MAX_MATCHES;
        (remaining, steps) = _walk(_line(id, !terms.zeroForOne, false), terms, remaining, steps, sum);
        if (remaining != 0 && steps != 0) _walk(_line(id, !terms.zeroForOne, true), terms, remaining, steps, sum);
    }

    /// @dev Walks one line, oldest first, for at most `steps` steps. A wait that is empty, taken back, past its expiry
    ///      or dust too small to fill is done: the line's head moves past it. In the limited line, a wait whose limit
    ///      Chainlink's price does not meet now is passed over and keeps its place, except at the head of the line,
    ///      where it is moved to the back (at most one move per swap). The bound, stated: with N unmet waits ahead of
    ///      it, a limited wait whose limit IS met waits about N swaps that reach this line before it is looked at.
    /// @return what is left of the swap's input, and of the steps
    function _walk(bytes32 queue, Terms memory terms, uint256 remaining, uint256 steps, Sum memory sum)
        private
        returns (uint256, uint256)
    {
        Store.Layout storage s = Store.store();
        // end: a wait moved to the back in this swap is not looked at again
        Line memory line = Line(s.waitHead[queue], s.waitTail[queue], 0, false);
        line.cursor = line.head;
        for (; steps != 0 && line.cursor < line.end && remaining != 0; --steps) {
            uint256 number = s.waitQueue[queue][line.cursor];
            Store.Wait storage w = s.waits[number];
            uint256 state = _state(w, terms.sqrtRefX96);
            if (state == UNMET) {
                if (line.cursor == line.head && !line.moved) {
                    s.waitQueue[queue][line.end] = number;
                    s.waitTail[queue] = line.end + 1;
                    line.moved = true;
                    ++line.head;
                }
                ++line.cursor;
                continue;
            }
            uint256 x = state == OVER ? 0 : _one(w, terms, remaining, sum);
            // fix round D5: what is left of the swap converts to nothing; the walk stops and no one moves
            if (x == SWAP_DUST) {
                steps = 0;
                break;
            }
            if (x == 0) {
                if (line.cursor == line.head) ++line.head; // done: the head moves past it
                ++line.cursor;
            }
            remaining -= x;
        }
        s.waitHead[queue] = line.head;
        return (remaining, steps);
    }

    struct Line {
        uint256 head;
        uint256 end;
        uint256 cursor;
        bool moved;
    }

    /// @dev _one's answer when the swap's remainder, not the wait, converts to nothing
    uint256 private constant SWAP_DUST = type(uint256).max;

    uint256 private constant OPEN = 0;
    uint256 private constant OVER = 1;
    uint256 private constant UNMET = 2;

    /// @dev OVER: past its expiry. UNMET: it still holds something and Chainlink's price is worse than its limit
    ///      (selling token0: below it; selling token1: above it). OPEN otherwise.
    function _state(Store.Wait storage w, uint160 sqrtRefX96) private view returns (uint256) {
        (uint160 limit, uint40 expiry) = (w.limit, w.expiry);
        if (expiry != 0 && block.timestamp > expiry) return OVER;
        if (limit != 0 && w.left != 0 && (w.zeroForOne ? sqrtRefX96 < limit : sqrtRefX96 > limit)) return UNMET;
        return OPEN;
    }

    /// @dev One wait against the swap: `x` of the swap's input goes to the wait, part of the wait's parked
    ///      token goes to the swapper, and the half fee (rounded up) goes to the providers. Returns SWAP_DUST and
    ///      changes nothing when the swap's remainder is smaller than the wait's room and converts to nothing.
    function _one(Store.Wait storage w, Terms memory terms, uint256 remaining, Sum memory sum) private returns (uint256 x) {
        // the most input this wait can absorb: what its parked token is worth, rounded down
        uint256 room = _convert(w.left, terms.sqrtRefX96, !terms.zeroForOne);
        // audit A5: never more than keeps the wait's `got` within uint128, so nothing below is cast without a bound
        uint256 space = type(uint128).max - w.got;
        if (room > space) room = space;
        if (room == 0) return 0;
        x = remaining < room ? remaining : room;
        uint256 gross = _convert(x, terms.sqrtRefX96, terms.zeroForOne); // rounded down: never more than w.left
        // dust that can absorb a unit of input and has nothing to give for it is done, like an empty wait: left at the
        // head it would take from every swap for nothing and hold up the line behind it for ever. Only the wait's
        // WHOLE room converting to nothing makes the wait dust; when it is the swap's remainder, the swap is the dust
        if (gross == 0) return x == room ? 0 : SWAP_DUST;
        uint256 half = FullMath.mulDivRoundingUp(gross, terms.fee, 2_000_000);
        w.left -= uint128(gross);
        w.got += uint128(x);
        sum.taken += uint128(x);
        sum.given += uint128(gross - half);
        sum.fee += half;
    }

    /// @dev token0 -> token1 at the price when `zeroForOne`, else token1 -> token0. Rounded down.
    function _convert(uint256 amount, uint160 sqrtPriceX96, bool zeroForOne) private pure returns (uint256) {
        if (zeroForOne) {
            return FullMath.mulDiv(FullMath.mulDiv(amount, sqrtPriceX96, FixedPoint96.Q96), sqrtPriceX96, FixedPoint96.Q96);
        }
        return FullMath.mulDiv(FullMath.mulDiv(amount, FixedPoint96.Q96, sqrtPriceX96), FixedPoint96.Q96, sqrtPriceX96);
    }

    function _pay(IPoolManager manager, Currency currency, address to, uint256 amount) private {
        if (amount == 0) return;
        manager.burn(address(this), currency.toId(), amount);
        manager.take(currency, to, amount);
    }
}
