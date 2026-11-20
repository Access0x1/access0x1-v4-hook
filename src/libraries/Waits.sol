// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {FixedPoint96} from "@uniswap/v4-core/src/libraries/FixedPoint96.sol";
import {SafeCast} from "@uniswap/v4-core/src/libraries/SafeCast.sol";
import {IMandate} from "../interfaces/IMandate.sol";
import {Store} from "./Store.sol";
import {Pay} from "./Pay.sol";
import {Price} from "./Price.sol";

/// @title Waits
/// @notice Waiting swaps (02, WAIT / TAKE BACK): someone parks a token and waits; a later exact-input swap the
///         other way is filled from it, in beforeSwap, without touching the pool's liquidity. This is the one
///         place the hook returns a non-zero BeforeSwapDelta. Runs by DELEGATECALL.
/// @dev The match is at CHAINLINK's price, never the pool's own (a pool's price can be pushed for one
///      transaction; the plan said "the pool's price", this is the safer reading). No live price, no match.
///      The swapper pays half the swap's fee on the matched part, in the token they receive, and that fee
///      goes to the providers (idle). Every rounding is against the swapper. Waiting money is a bucket of
///      its own (09 pattern 3): it is never part of a pool's shares.
library Waits {
    using PoolIdLibrary for PoolKey;

    uint8 internal constant WAIT = 9;
    uint8 internal constant TAKE_BACK = 10;
    /// @notice The most waiting swaps one swap is matched against.
    uint256 internal constant MAX_MATCHES = 4;

    struct Call {
        PoolKey key;
        address owner;
        bool zeroForOne;
        uint256 amount; // WAIT: the amount parked. TAKE BACK: the wait's number.
    }

    /// @notice WAIT: park `amountIn` of the token you would sell (token0 if `zeroForOne`). It is filled by
    ///         swaps the other way, at Chainlink's price, until you take it back.
    function park(IPoolManager manager, PoolKey calldata key, bool zeroForOne, uint128 amountIn)
        external
        returns (uint256 number)
    {
        bytes memory answer = manager.unlock(abi.encode(WAIT, abi.encode(Call(key, msg.sender, zeroForOne, amountIn))));
        return abi.decode(answer, (uint256));
    }

    /// @notice TAKE BACK: the owner takes what is left of their wait and what the fills gave. Any time.
    function takeBack(IPoolManager manager, PoolKey calldata key, uint256 number) external {
        manager.unlock(abi.encode(TAKE_BACK, abi.encode(Call(key, msg.sender, false, number))));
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
            s.waits[number] = Store.Wait(c.owner, c.zeroForOne, id, uint128(c.amount), 0);
            bytes32 queue = keccak256(abi.encode(id, c.zeroForOne));
            s.waitQueue[queue][s.waitTail[queue]++] = number;
            emit IMandate.Waiting(id, number, c.owner, c.zeroForOne, c.amount);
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
    /// @return taken how much of the swap's input the waits took (the swap goes on for the rest)
    /// @return given how much of the output token the swapper is given for it
    function matchSwap(IPoolManager manager, PoolKey calldata key, address sender, SwapParams calldata params, uint24 fee)
        external
        returns (uint128 taken, uint128 given)
    {
        if (params.amountSpecified >= 0) return (0, 0); // exact input only
        PoolId id = key.toId();
        uint160 sqrtRefX96 = _livePrice(key, id);
        if (sqrtRefX96 == 0) return (0, 0);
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

    /// @dev Walks the queue of waits the other way, oldest first, at most MAX_MATCHES of them.
    function _fill(PoolId id, Terms memory terms, uint256 remaining) private returns (Sum memory sum) {
        Store.Layout storage s = Store.store();
        bytes32 queue = keccak256(abi.encode(id, !terms.zeroForOne));
        uint256 head = s.waitHead[queue];
        for (uint256 i = 0; i < MAX_MATCHES && head < s.waitTail[queue] && remaining != 0; ++i) {
            uint256 x = _one(s.waits[s.waitQueue[queue][head]], terms, remaining, sum);
            if (x == 0) ++head; // empty, taken back, or dust too small to fill: next
            remaining -= x;
        }
        s.waitHead[queue] = head;
    }

    /// @dev One wait against the swap: `x` of the swap's input goes to the wait, part of the wait's parked
    ///      token goes to the swapper, and the half fee (rounded up) goes to the providers.
    function _one(Store.Wait storage w, Terms memory terms, uint256 remaining, Sum memory sum) private returns (uint256 x) {
        // the most input this wait can absorb: what its parked token is worth, rounded down
        uint256 room = _convert(w.left, terms.sqrtRefX96, !terms.zeroForOne);
        // F2 A5: never more than keeps the wait's `got` within uint128, so nothing below is cast without a bound
        uint256 space = type(uint128).max - w.got;
        if (room > space) room = space;
        if (room == 0) return 0;
        x = remaining < room ? remaining : room;
        uint256 gross = _convert(x, terms.sqrtRefX96, terms.zeroForOne); // rounded down: never more than w.left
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
