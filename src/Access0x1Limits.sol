// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {CurrencySettler} from "@openzeppelin/uniswap-hooks/src/utils/CurrencySettler.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {FixedPoint128} from "@uniswap/v4-core/src/libraries/FixedPoint128.sol";
import {FixedPoint96} from "@uniswap/v4-core/src/libraries/FixedPoint96.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {Pool} from "@uniswap/v4-core/src/libraries/Pool.sol";
import {SafeCast} from "@uniswap/v4-core/src/libraries/SafeCast.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickBitmap} from "@uniswap/v4-core/src/libraries/TickBitmap.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IAccess0x1Book} from "./interfaces/IAccess0x1Book.sol";

/// @title Access0x1Limits
/// @notice One-tick limit orders in the hook's routed mode (address flags 0x28C0: the routed 0x2880 plus afterSwap), after
///         Cyfrin's LimitOrder (github.com/Cyfrin/defi-uniswap-v4, foundry/src/solutions/LimitOrder.sol). An order is
///         liquidity in one tick-spacing bucket on one side of the price, held by the hook in the pool itself: until it
///         fills it deepens the pool and earns the pool's fees, so every swap through it gets a better price, and no swap
///         carries hook data or meets a returned delta (Uniswap's routing sends any swap here). When a swap carries the
///         price past the whole bucket, the bucket is all the other currency: afterSwap takes it out of the pool, and its
///         owners take their proceeds when they like.
/// @dev A linked library: deployed once, no owner, no way to change. Access0x1V4Hook calls it by DELEGATECALL, so all it
///      reads and writes is the hook's own storage, kept at one ERC-7201 slot (BOOK) so that no slot of the hook moves.
///      The hook calls it only in the routed mode; in CoW mode (0x2888) nothing here ever runs.
///
///      What is kept from Cyfrin: one-tick buckets keyed by pool, side and lower tick; a bucket is a queue of epochs, an
///      epoch closes at its fill (so an order never shares proceeds earned before it came); each order owns the share of
///      its epoch's liquidity it put in; a fill removes the whole bucket.
///
///      What is changed in fees: fees a bucket earns while it waits are kept for its epoch, and each order is paid its
///      liquidity's share of the fees earned from the time it came, never of those earned before (see `Kept`). An order
///      that leaves before the fill takes that share with its principal; a later order, of any size, cannot take it.
///      A bucket's fees are also handed out when an order joins or leaves, and what the pool had earned since the last
///      such change is the same orders' by liquidity. What a fill itself takes out of the pool (the proceeds and the
///      fees earned since the last change) is shared by the epoch's liquidity, as the orders were all in for that time.
///
///      What is changed:
///      - The fill walks a bitmap of the buckets that hold orders, nearest first, from a bound kept per side (`askFloor`,
///        `bidTop`), not every tick spacing the price crossed: at most MAX_FILLS_PER_SWAP fills and MAX_WORDS_SEARCHED
///        empty bitmap words per swap, so what a swapper pays for others' orders is bounded. What a swap leaves is filled
///        by the next swap the same way while the price is still past it.
///      - The fill runs as a call from the hook to itself with a fixed FILL_GAS, never with what the swapper sent: a
///        swap that cannot give it that much reverts (FillOutOfGas) before anything is spent, so no gas limit lets a
///        swap through past orders it leaves unfilled. A fill that fails anyway leaves the swap whole (FillSkipped).
///      - A filled bucket's proceeds are the PoolManager's ERC-6909 claims, counted in `held` per currency, never loose
///        tokens: the hook's claims in a currency are always the pools' idle amounts plus `held`.
///      - Each side has its own position salt, never the range's, so no order's liquidity is ever the fund's.
///      - An order is placed by the amount it sells, not by liquidity, and pays at most that amount.
///      - A bucket whose price is inside it is liquidity in both currencies; it fills only once wholly crossed, by the
///        same rule the PoolManager uses for a position's amounts (a bucket above the price is all currency0 while the
///        tick is below its lower tick, all currency1 once the tick is at or above its upper tick).
library Access0x1Limits {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using TickBitmap for mapping(int16 => uint256);
    using SafeCast for uint256;
    using CurrencySettler for Currency;

    // ── constants ────────────────────────────────────────────────────────────────────────────

    /// @notice How many buckets one swap fills.
    uint256 internal constant MAX_FILLS_PER_SWAP = 4;
    /// @notice How many bitmap words with no order (256 tick spacings each) one swap searches.
    uint256 internal constant MAX_WORDS_SEARCHED = 2;
    /// @notice The gas the fill always runs with, whatever the swap was sent with: more than twice the most it was
    ///         measured to cost (566,284 gas: four bids across two bitmap words, every bucket holding fees in both
    ///         currencies, every account and slot cold, 2026-11-05; Access0x1V4Hook.limits.t.sol measures it again on
    ///         every run and fails at half). The headroom is for future repricing of storage: the hook cannot change.
    ///         What is not used is not paid; a swap that crosses no order never needs it.
    uint256 internal constant FILL_GAS = 1_500_000;
    /// @notice What one bucket's open epoch may hold, as a share of the most liquidity one tick can carry: 1/8. A tick is
    ///         the edge of at most four order buckets (an ask and a bid bucket on each side of it), so orders take at most
    ///         half of any tick and the fund's range always has the other half to land on: no order can fill a tick to
    ///         stop the fund depositing or moving its range, and so stop swaps.
    uint256 internal constant BUCKET_SHARE = 8;
    /// @notice How many one-tick buckets one order may take: an order more than its bucket has room for fills it to
    ///         maxBucketLiquidity and goes on into the next bucket away from the price, each at a better price for the
    ///         order than the one before, up to this many. Beyond that it is refused (TooLarge).
    uint256 internal constant MAX_BUCKETS_PER_ORDER = 4;
    /// @notice What afterSwap must still hold for the fill to get all of FILL_GAS: a call passes on at most 63/64 of
    ///         what is left (EIP-150), and building the call costs a little.
    uint256 internal constant FILL_GAS_NEEDED = FILL_GAS * 64 / 63 + 10_000;
    // Eight-byte string literals, left-aligned in bytes32: nothing is cut. The range's own salt is "A0X1".
    // forge-lint: disable-next-line(unsafe-typecast)
    bytes32 internal constant ASK_SALT = bytes32("A0X1 ask");
    // forge-lint: disable-next-line(unsafe-typecast)
    bytes32 internal constant BID_SALT = bytes32("A0X1 bid");
    /// @dev keccak256(abi.encode(uint256(keccak256("access0x1.limits")) - 1)) & ~bytes32(uint256(0xff)), as ERC-7201 says.
    bytes32 internal constant BOOK = 0x178bb4e0c0071790894435981b0291bc53f9082c0e9da96b9f2e0e1512019400;
    /// @notice The selector of the hook's call to itself that fills, from afterSwap.
    // The first four bytes of the hash, by definition of a selector.
    // forge-lint: disable-next-line(unsafe-typecast)
    bytes4 internal constant FILL = bytes4(keccak256("limitsFill((address,address,uint24,int24,address),bool,int24)"));

    uint8 internal constant PLACE = 0;
    uint8 internal constant CANCEL = 1;
    uint8 internal constant TAKE = 2;

    // ── types ────────────────────────────────────────────────────────────────────────────────

    /// @notice A pool's two sides, one slot. An ask sells currency0 and sits above the price; a bid sells currency1 and
    ///         sits below it. No bucket holding asks lies below askFloor, none holding bids above bidTop.
    struct Side {
        uint32 asks; // buckets holding asks
        uint32 bids; // buckets holding bids
        int24 askFloor;
        int24 bidTop;
    }

    /// @notice One epoch of one bucket. Open: `liquidity` is what its orders hold in the pool, and `out` and `back` are
    ///         the fees it kept (the same as `Kept`'s). Filled: what they are still owed a share of. `out` is in the
    ///         currency the orders buy, `back` in the one they sell (fees earned by swaps that came back through the
    ///         bucket). Always every claim the epoch still holds: what is shared by liquidity at the end, and the fees
    ///         `Kept` accounts for order by order.
    struct Epoch {
        uint128 liquidity;
        uint128 out;
        uint128 back;
    }

    /// @notice The fees an epoch kept before its fill, in the same two currencies as `Epoch`, and what each unit of
    ///         liquidity in the epoch has earned of them so far (`accOut`, `accBack`: Q128, as the pool counts fee growth).
    ///         `out` and `back` are the part of the epoch's own `out` and `back` still unpaid.
    struct Kept {
        uint128 out;
        uint128 back;
        uint256 accOut;
        uint256 accBack;
    }

    /// @notice What an order owes before it earns: the fees its liquidity would have earned had it been there from the
    ///         start of the epoch (rounded up), taken off what it is paid.
    struct Debt {
        uint128 out;
        uint128 back;
    }

    /// @custom:storage-location erc7201:access0x1.limits
    struct Book {
        mapping(PoolId => Side) sides;
        // a bucket's open epoch, plus one (0: the bucket was never used), so a fill never writes a zero slot
        mapping(bytes32 => uint64) open;
        mapping(bytes32 => Epoch) epochs;
        // an order: its liquidity in an epoch
        mapping(bytes32 => uint128) sizes;
        // which lower ticks hold orders, per pool and side (true: asks)
        mapping(PoolId => mapping(bool => mapping(int16 => uint256))) live;
        // PoolManager claims held for orders, per currency
        mapping(Currency => uint256) held;
        // the fees an epoch kept before its fill, and what each unit of its liquidity earned of them
        mapping(bytes32 => Kept) kept;
        // what an order owes before it earns, by order
        mapping(bytes32 => Debt) debts;
    }

    /// @dev What one swap's fill added up to.
    struct Tally {
        uint256 fills;
        uint256 words;
        uint256 got0;
        uint256 got1;
    }

    /// @dev One call to the PoolManager's lock, as the hook's unlockCallback hands it back.
    struct Call {
        uint8 op;
        address owner;
        int24 tickLower;
        bool zeroForOne;
        uint256 x; // the most to pay (place) or the epoch (take)
        uint256 value; // the native ETH sent with place
    }

    // ── errors and events ────────────────────────────────────────────────────────────────────

    error UnknownCall();
    error NotPoolManager();
    error NotSelf();
    error NotThisHook();
    error UnknownPool();
    error NoEther();
    error NotEnoughEther(uint256 sent, uint256 owed);
    error EtherRefundFailed();
    error BadTick();
    error WrongSide();
    error TooSmall();
    /// @notice The order is more than MAX_BUCKETS_PER_ORDER buckets have room for from its first bucket away from the
    ///         price (or runs past the usable ticks first), or its amount is beyond 128 bits.
    error TooLarge();
    error MoreThanAmount(uint256 owed, uint256 amount);
    error NothingToCancel();
    error NotFilled();
    error NothingToTake();
    error FillOutOfGas();

    event LimitPlaced(
        PoolId indexed poolId,
        address indexed owner,
        bool zeroForOne,
        int24 tickLower,
        uint64 epoch,
        uint128 liquidity,
        uint256 paid
    );
    event LimitCancelled(
        PoolId indexed poolId,
        address indexed owner,
        bool zeroForOne,
        int24 tickLower,
        uint64 epoch,
        uint128 liquidity,
        uint256 amount0,
        uint256 amount1
    );
    event LimitFilled(
        PoolId indexed poolId, bool zeroForOne, int24 tickLower, uint64 epoch, uint256 amount0, uint256 amount1
    );
    event LimitTaken(
        PoolId indexed poolId,
        address indexed owner,
        bool zeroForOne,
        int24 tickLower,
        uint64 epoch,
        uint256 amount0,
        uint256 amount1
    );
    /// @notice A fill that had all of FILL_GAS failed; the swap went through and the orders wait for the next one.
    event FillSkipped(PoolId indexed poolId, bool zeroForOne, int24 tick);

    // ── the one door ─────────────────────────────────────────────────────────────────────────

    /// @notice What: the one way in from the hook. Which part runs is read from the hook's own call, whose calldata is
    ///         passed on whole: afterSwap (fill what the swap crossed), the hook's call to itself that fills, place,
    ///         cancel and take (IAccess0x1Book, through the hook's fallback), and unlockCallback (one of those inside the
    ///         PoolManager's lock). Anything else reverts.
    /// @dev Why one door: the hook sits at the size limit; one call site carries the call code once. afterSwap reaches it
    ///      through the hook's fallback too: the word returned starts with afterSwap's selector, which is all the
    ///      PoolManager reads from a hook that may not return a delta.
    /// @param data The hook's msg.data, exactly as the hook received it.
    /// @param action The hook's Action value for orders, with which the PoolManager's unlock comes back to the hook.
    function run(IPoolManager pm, bytes calldata data, uint8 action) external returns (BeforeSwapDelta) {
        bytes4 selector = bytes4(data[0:4]);
        uint256 value = _value();
        if (value != 0 && selector != IAccess0x1Book.place.selector) revert NoEther();
        if (selector == IHooks.afterSwap.selector) {
            if (msg.sender != address(pm)) revert NotPoolManager();
            _afterSwap(pm, data[4:]);
            // The selector in the word's first four bytes; a bit pattern, not a number.
            // forge-lint: disable-next-line(unsafe-typecast)
            return BeforeSwapDelta.wrap(int256(uint256(bytes32(selector))));
        }
        if (selector == IUnlockCallback.unlockCallback.selector) {
            _inLock(pm, abi.decode(data[4:], (bytes)));
        } else if (selector == FILL) {
            if (msg.sender != address(this)) revert NotSelf();
            (PoolKey memory key, bool zeroForOne, int24 tick) = abi.decode(data[4:], (PoolKey, bool, int24));
            _fill(pm, key, zeroForOne, tick);
        } else if (selector == IAccess0x1Book.place.selector) {
            (PoolKey memory key, int24 tickLower, bool zeroForOne, uint256 amount) =
                abi.decode(data[4:], (PoolKey, int24, bool, uint256));
            _enter(pm, key, action, Call(PLACE, msg.sender, tickLower, zeroForOne, amount, value));
        } else if (selector == IAccess0x1Book.cancel.selector) {
            (PoolKey memory key, int24 tickLower, bool zeroForOne) = abi.decode(data[4:], (PoolKey, int24, bool));
            _enter(pm, key, action, Call(CANCEL, msg.sender, tickLower, zeroForOne, 0, 0));
        } else if (selector == IAccess0x1Book.take.selector) {
            (PoolKey memory key, int24 tickLower, bool zeroForOne, uint64 epoch) =
                abi.decode(data[4:], (PoolKey, int24, bool, uint64));
            _enter(pm, key, action, Call(TAKE, msg.sender, tickLower, zeroForOne, epoch, 0));
        } else {
            revert UnknownCall();
        }
        return BeforeSwapDeltaLibrary.ZERO_DELTA;
    }

    // ── the swap ─────────────────────────────────────────────────────────────────────────────

    /// @notice What: after every swap, fill the buckets on the side the swap carried the price past.
    /// @dev How: one read of the pool's two sides; when the swap's side holds orders and the price is past its bound, the
    ///      hook calls itself to fill (FILL) with exactly FILL_GAS. A swap that cannot give the fill that much reverts
    ///      (FillOutOfGas): the gas a swapper sends cannot decide whether orders fill. Why not forward all the gas and
    ///      look at what is left: a call inside the fill that runs out hands its caller back 1/64, so what is left after
    ///      such a failure looks like a revert with gas to spare (measured 2026-11-05: swaps sent with 300,000 to
    ///      600,000 gas reported FillSkipped and failed only further on). Any failure of a fill that had its full gas
    ///      leaves the swap whole and is reported.
    /// @param args afterSwap's arguments as the PoolManager sent them: (address sender, PoolKey, SwapParams,
    ///        BalanceDelta, bytes hookData).
    function _afterSwap(IPoolManager pm, bytes calldata args) private {
        // Only the key (words 1 to 5) and SwapParams.zeroForOne (word 6) are read, so the hook data is never copied.
        PoolKey memory key = abi.decode(args[32:192], (PoolKey));
        // A swap selling currency0 moves the price down, past bids; one selling currency1 moves it up, past asks.
        bool asks = !abi.decode(args[192:224], (bool));
        PoolId id = key.toId();
        Side memory side = _book().sides[id];
        if (asks ? side.asks == 0 : side.bids == 0) return;
        (, int24 tick,,) = pm.getSlot0(id);
        if (asks ? side.askFloor > tick - key.tickSpacing : side.bidTop <= tick) return;
        bytes memory fill = abi.encodeWithSelector(FILL, key, asks, tick);
        if (gasleft() < FILL_GAS_NEEDED) revert FillOutOfGas();
        bool ok;
        // Nothing the fill returns is read, so none of it is copied.
        assembly ("memory-safe") {
            ok := call(FILL_GAS, address(), 0, add(fill, 0x20), mload(fill), 0, 0)
        }
        // A fill that had all of FILL_GAS and failed: the orders wait for the next swap the same way.
        if (!ok) emit FillSkipped(id, asks, tick);
    }

    /// @notice What: fill the buckets of one side that the price now stands past, nearest first, within the bounds.
    /// @dev How: walks the side's bitmap from its bound towards the price. Each bucket found is taken out of the pool
    ///      whole, its amounts go to its epoch, and the bucket moves on to a new epoch. What all of them gave is minted
    ///      as claims once per currency. The side's bound moves to where the walk stopped.
    function _fill(IPoolManager pm, PoolKey memory key, bool asks, int24 tick) private {
        Book storage book = _book();
        PoolId id = key.toId();
        Side memory side = book.sides[id];
        Tally memory t;
        if (asks) {
            side.askFloor = _walkAsks(pm, book, key, id, side.askFloor, tick, t);
            // At most MAX_FILLS_PER_SWAP, each one of the side's counted buckets.
            // forge-lint: disable-next-line(unsafe-typecast)
            side.asks -= uint32(t.fills);
        } else {
            side.bidTop = _walkBids(pm, book, key, id, side.bidTop, tick, t);
            // forge-lint: disable-next-line(unsafe-typecast)
            side.bids -= uint32(t.fills);
        }
        book.sides[id] = side;
        _mint(pm, book, key.currency0, t.got0);
        _mint(pm, book, key.currency1, t.got1);
    }

    /// @dev Asks: every bucket ending at or below the tick, so whose lower tick is at most tick - spacing, is all
    ///      currency1. Walks up from the floor; returns the new floor (nothing holding asks lies below it).
    function _walkAsks(
        IPoolManager pm,
        Book storage book,
        PoolKey memory key,
        PoolId id,
        int24 floor,
        int24 tick,
        Tally memory t
    ) private returns (int24) {
        mapping(int16 => uint256) storage live = book.live[id][true];
        int24 last = tick - key.tickSpacing;
        int24 cur = floor - 1;
        while (true) {
            (int24 next, bool found) = live.nextInitializedTickWithinOneWord(cur, key.tickSpacing, false);
            if (next > last) return last + 1;
            cur = next;
            if (found) {
                _fillBucket(pm, book, key, id, true, next, t);
                if (t.fills == MAX_FILLS_PER_SWAP) break;
            } else if (++t.words == MAX_WORDS_SEARCHED) {
                break;
            }
        }
        return cur + 1;
    }

    /// @dev Bids: every bucket whose lower tick is above the tick is all currency0. Walks down from the top; returns the
    ///      new top (nothing holding bids lies above it).
    function _walkBids(
        IPoolManager pm,
        Book storage book,
        PoolKey memory key,
        PoolId id,
        int24 top,
        int24 tick,
        Tally memory t
    ) private returns (int24) {
        mapping(int16 => uint256) storage live = book.live[id][false];
        int24 cur = top;
        while (true) {
            (int24 next, bool found) = live.nextInitializedTickWithinOneWord(cur, key.tickSpacing, true);
            if (next <= tick) return tick;
            cur = next - 1;
            if (found) {
                _fillBucket(pm, book, key, id, false, next, t);
                if (t.fills == MAX_FILLS_PER_SWAP) break;
            } else if (++t.words == MAX_WORDS_SEARCHED) {
                break;
            }
        }
        return cur;
    }

    /// @dev Takes one bucket out of the pool whole and closes its epoch; adds what the pool gave to the tally.
    function _fillBucket(
        IPoolManager pm,
        Book storage book,
        PoolKey memory key,
        PoolId id,
        bool asks,
        int24 lower,
        Tally memory t
    ) private {
        bytes32 b = bucketKey(id, asks, lower);
        uint64 e = book.open[b] - 1;
        Epoch storage ep = book.epochs[epochKey(b, e)];
        BalanceDelta d = _modify(pm, key, asks, lower, -int256(uint256(ep.liquidity)));
        // A removal: both amounts are at least zero.
        // forge-lint: disable-start(unsafe-typecast)
        uint256 a0 = uint128(d.amount0());
        uint256 a1 = uint128(d.amount1());
        // forge-lint: disable-end(unsafe-typecast)
        _keep(ep, asks, a0, a1);
        book.open[b] = e + 2;
        book.live[id][asks].flipTick(lower, key.tickSpacing);
        t.fills++;
        t.got0 += a0;
        t.got1 += a1;
        emit LimitFilled(id, asks, lower, e, a0, a1);
    }

    // ── place, cancel, take ──────────────────────────────────────────────────────────────────

    /// @dev Opens the PoolManager with the hook's Action for orders; it comes back to _inLock through unlockCallback.
    function _enter(IPoolManager pm, PoolKey memory key, uint8 action, Call memory c) private {
        if (address(key.hooks) != address(this)) revert NotThisHook();
        // forge-lint: disable-next-line(unused-return)
        pm.unlock(abi.encode(action, key, abi.encode(c)));
    }

    /// @param data The hook's unlockCallback data, as _enter encoded it: (uint8 action, PoolKey, bytes Call).
    function _inLock(IPoolManager pm, bytes memory data) private {
        (, PoolKey memory key, bytes memory args) = abi.decode(data, (uint8, PoolKey, bytes));
        Call memory c = abi.decode(args, (Call));
        if (c.op == PLACE) _place(pm, key, c);
        else if (c.op == CANCEL) _cancel(pm, key, c);
        else _take(pm, key, c);
    }

    /// @notice What: add an order's liquidity to its bucket and collect what it sells.
    /// @dev The bucket must be on the tick grid, inside the usable ticks, and wholly on its side of the price, so it holds
    ///      only the currency it sells. The order joins the bucket's open epoch. An order more than the bucket has room
    ///      for (maxBucketLiquidity) fills it and goes on into the next bucket away from the price, up to
    ///      MAX_BUCKETS_PER_ORDER, each part its own order in its own bucket (LimitPlaced for each; cancel and take are
    ///      per bucket). Fees the epochs' earlier orders earned, which the PoolManager hands out on any change to a
    ///      position, are kept for them (`Kept`), and the new order does not share them. Storage is written before anything
    ///      is collected or refunded.
    function _place(IPoolManager pm, PoolKey memory key, Call memory c) private {
        PoolId id = key.toId();
        _checkPlace(pm, key, id, c);
        int24 s = key.tickSpacing;
        uint256 left = c.x;
        uint256 paid = 0;
        bool done = false;
        for (uint256 i; i < MAX_BUCKETS_PER_ORDER; i++) {
            if (i != 0) {
                // The next bucket away from the price: a better price for the order than the one before.
                c.tickLower = c.zeroForOne ? c.tickLower + s : c.tickLower - s;
                if (c.tickLower < TickMath.minUsableTick(s) || c.tickLower > TickMath.maxUsableTick(s) - s) break;
            }
            (uint256 want, uint128 l) = _fit(id, s, c, left);
            // What is left buys no liquidity: the rounding stays with the owner, unspent.
            if (want == 0) {
                done = true;
                break;
            }
            if (l != 0) {
                uint256 pay = _placeIn(pm, key, id, c, l);
                paid += pay;
                left = pay < left ? left - pay : 0;
            }
            if (l == want) {
                done = true;
                break;
            }
        }
        if (!done) revert TooLarge();
        if (paid == 0) revert TooSmall();
        if (paid > c.x) revert MoreThanAmount(paid, c.x);
        _collect(pm, key, c, paid);
    }

    /// @dev The checks a new order passes before anything moves.
    function _checkPlace(IPoolManager pm, PoolKey memory key, PoolId id, Call memory c) private view {
        int24 s = key.tickSpacing;
        int24 lower = c.tickLower;
        (uint160 sqrtP, int24 tick,,) = pm.getSlot0(id);
        if (sqrtP == 0) revert UnknownPool();
        if (lower % s != 0 || lower < TickMath.minUsableTick(s) || lower > TickMath.maxUsableTick(s) - s) {
            revert BadTick();
        }
        if (c.zeroForOne ? tick >= lower : tick < lower + s) revert WrongSide();
        if (c.value != 0 && !(c.zeroForOne && key.currency0.isAddressZero())) revert NoEther();
        if (c.x > type(uint128).max) revert TooLarge();
    }

    /// @dev For `amount` of what the order sells, the liquidity it would buy in its bucket (`want`, rounded down, as
    ///      v4-periphery's LiquidityAmounts but in 256 bits) and the part of it the bucket's open epoch has room for.
    function _fit(PoolId id, int24 s, Call memory c, uint256 amount) private view returns (uint256 want, uint128 l) {
        uint160 sqrtA = TickMath.getSqrtPriceAtTick(c.tickLower);
        uint160 sqrtB = TickMath.getSqrtPriceAtTick(c.tickLower + s);
        want = c.zeroForOne
            ? FullMath.mulDiv(amount, FullMath.mulDiv(sqrtA, sqrtB, FixedPoint96.Q96), sqrtB - sqrtA)
            : FullMath.mulDiv(amount, FixedPoint96.Q96, sqrtB - sqrtA);
        Book storage book = _book();
        bytes32 b = bucketKey(id, c.zeroForOne, c.tickLower);
        uint64 stored = book.open[b];
        uint256 held = stored == 0 ? 0 : book.epochs[epochKey(b, stored - 1)].liquidity;
        uint256 room = maxBucketLiquidity(s) - held;
        // At most maxBucketLiquidity, so it fits.
        // forge-lint: disable-next-line(unsafe-typecast)
        l = uint128(want < room ? want : room);
    }

    /// @dev One bucket's part of an order: its liquidity into the pool and the order into the bucket's open epoch.
    ///      Returns what that part owes: the principal only, as the fees the pool hands out are the epoch's earlier
    ///      orders', which _join keeps for them.
    function _placeIn(IPoolManager pm, PoolKey memory key, PoolId id, Call memory c, uint128 liquidity)
        private
        returns (uint256 pay)
    {
        // The PoolManager the hook was built with, once per bucket, at most MAX_BUCKETS_PER_ORDER times.
        // forge-lint: disable-next-line(calls-loop)
        (BalanceDelta d, BalanceDelta fees) = pm.modifyLiquidity(key, _params(key, c, int256(uint256(liquidity))), "");
        int128 owed = c.zeroForOne ? d.amount0() - fees.amount0() : d.amount1() - fees.amount1();
        // A deposit: owed is below zero, and the bucket lies wholly on its side, so the other principal is zero.
        // forge-lint: disable-next-line(unsafe-typecast)
        pay = uint128(-owed);
        uint64 e = _join(pm, key, id, c, liquidity, fees);
        emit LimitPlaced(id, c.owner, c.zeroForOne, c.tickLower, e, liquidity, pay);
    }

    /// @dev Adds the order to its bucket's open epoch. The fees the pool just handed out were earned by the liquidity
    ///      already there, so they are shared out over it first, and only then does the order's liquidity count: it owes
    ///      what each unit of liquidity has earned so far, so it earns only from now on.
    function _join(IPoolManager pm, PoolKey memory key, PoolId id, Call memory c, uint128 liquidity, BalanceDelta fees)
        private
        returns (uint64 e)
    {
        Book storage book = _book();
        bytes32 b = bucketKey(id, c.zeroForOne, c.tickLower);
        uint64 stored = book.open[b];
        if (stored == 0) {
            stored = 1;
            book.open[b] = 1;
        }
        e = stored - 1;
        bytes32 ek = epochKey(b, e);
        Epoch storage ep = book.epochs[ek];
        if (ep.liquidity == 0) _activate(book, id, c.zeroForOne, c.tickLower, key.tickSpacing);
        _retain(pm, book, key, ek, ep, c.zeroForOne, fees);
        ep.liquidity += liquidity;
        bytes32 sk = sizeKey(ek, c.owner);
        book.sizes[sk] += liquidity;
        Kept storage k = book.kept[ek];
        Debt storage debt = book.debts[sk];
        debt.out += FullMath.mulDivRoundingUp(liquidity, k.accOut, FixedPoint128.Q128).toUint128();
        debt.back += FullMath.mulDivRoundingUp(liquidity, k.accBack, FixedPoint128.Q128).toUint128();
    }

    /// @dev Collects what the order sells, after its storage is written. Native ETH is paid from what came with the call
    ///      and the rest refunded.
    function _collect(IPoolManager pm, PoolKey memory key, Call memory c, uint256 pay) private {
        Currency sold = c.zeroForOne ? key.currency0 : key.currency1;
        if (!sold.isAddressZero()) {
            sold.settle(pm, c.owner, pay, false);
            return;
        }
        if (c.value < pay) revert NotEnoughEther(c.value, pay);
        sold.settle(pm, address(this), pay, false);
        if (c.value > pay) {
            (bool ok,) = c.owner.call{value: c.value - pay}("");
            if (!ok) revert EtherRefundFailed();
        }
    }

    /// @notice What: take the owner's order out of its bucket's open epoch, as it stands.
    /// @dev The owner gets the principal the pool gives for its liquidity and its liquidity's share of the fees earned
    ///      since it came (this removal's included); the last order out also takes what rounding left of the epoch's
    ///      fees. Storage is written before anything is paid.
    function _cancel(IPoolManager pm, PoolKey memory key, Call memory c) private {
        (bytes32 ek, uint64 e, uint128 size) = _openOrder(key, c);
        (BalanceDelta d, BalanceDelta fees) = pm.modifyLiquidity(key, _params(key, c, -int256(uint256(size))), "");
        (uint256 give0, uint256 give1) = _leave(pm, key, c, ek, size, fees);
        // A removal: the principal and the fees are each at least zero.
        // forge-lint: disable-start(unsafe-typecast)
        give0 += uint128(d.amount0() - fees.amount0());
        give1 += uint128(d.amount1() - fees.amount1());
        // forge-lint: disable-end(unsafe-typecast)
        emit LimitCancelled(key.toId(), c.owner, c.zeroForOne, c.tickLower, e, size, give0, give1);
        key.currency0.take(pm, c.owner, give0, false);
        key.currency1.take(pm, c.owner, give1, false);
    }

    /// @dev The owner's order in the bucket's open epoch, its size cleared. Reverts NothingToCancel when there is none.
    function _openOrder(PoolKey memory key, Call memory c) private returns (bytes32 ek, uint64 e, uint128 size) {
        Book storage book = _book();
        bytes32 b = bucketKey(key.toId(), c.zeroForOne, c.tickLower);
        uint64 stored = book.open[b];
        if (stored == 0) revert NothingToCancel();
        e = stored - 1;
        ek = epochKey(b, e);
        bytes32 sk = sizeKey(ek, c.owner);
        size = book.sizes[sk];
        if (size == 0) revert NothingToCancel();
        book.sizes[sk] = 0;
    }

    /// @dev What a leaving order is paid out of its epoch, in currency0 and currency1: its share of the fees the epoch
    ///      kept (this removal's fees are shared out first, over the liquidity that earned them, the leaving order's
    ///      included). The last order out takes everything the epoch kept, and its bucket is unmarked. The claims paid
    ///      are burned.
    function _leave(IPoolManager pm, PoolKey memory key, Call memory c, bytes32 ek, uint128 size, BalanceDelta fees)
        private
        returns (uint256 give0, uint256 give1)
    {
        Book storage book = _book();
        _retain(pm, book, key, ek, book.epochs[ek], c.zeroForOne, fees);
        if (book.epochs[ek].liquidity == size) {
            _deactivate(book, key.toId(), c.zeroForOne, c.tickLower, key.tickSpacing);
        }
        (uint256 out, uint256 back) = _cut(book, ek, sizeKey(ek, c.owner), size);
        (give0, give1) = c.zeroForOne ? (back, out) : (out, back);
        _burn(pm, book, key.currency0, give0);
        _burn(pm, book, key.currency1, give1);
    }

    /// @notice What: pay the owner its share of a filled epoch.
    /// @dev Rounding is down for the order leaving; the last one out takes the rest, so the epoch ends at exactly zero.
    function _take(IPoolManager pm, PoolKey memory key, Call memory c) private {
        (uint64 e, uint256 a0, uint256 a1) = _share(key, c);
        emit LimitTaken(key.toId(), c.owner, c.zeroForOne, c.tickLower, e, a0, a1);
        Book storage book = _book();
        _payOut(pm, book, key.currency0, c.owner, a0);
        _payOut(pm, book, key.currency1, c.owner, a1);
    }

    /// @dev The owner's share of a filled epoch, in each currency, taken out of the epoch.
    function _share(PoolKey memory key, Call memory c) private returns (uint64 e, uint256 a0, uint256 a1) {
        Book storage book = _book();
        bytes32 b = bucketKey(key.toId(), c.zeroForOne, c.tickLower);
        uint64 stored = book.open[b];
        if (stored == 0 || c.x >= stored - 1) revert NotFilled();
        // Below the open epoch, so it fits uint64.
        // forge-lint: disable-next-line(unsafe-typecast)
        e = uint64(c.x);
        bytes32 ek = epochKey(b, e);
        bytes32 sk = sizeKey(ek, c.owner);
        uint128 size = book.sizes[sk];
        if (size == 0) revert NothingToTake();
        book.sizes[sk] = 0;
        (uint256 out, uint256 back) = _cut(book, ek, sk, size);
        (a0, a1) = c.zeroForOne ? (back, out) : (out, back);
    }

    /// @dev Takes an order's part of an epoch out of it, in the currency its orders buy (`out`) and the one they sell
    ///      (`back`). The part is the order's liquidity share of everything the epoch holds that is not Kept (what the
    ///      pool gave at the fill), plus its share of the Kept fees from the time it came. `size` equal to what is left
    ///      takes the rest, so the epoch ends at exactly zero.
    function _cut(Book storage book, bytes32 ek, bytes32 sk, uint128 size) private returns (uint256 out, uint256 back) {
        Epoch storage ep = book.epochs[ek];
        Kept storage k = book.kept[ek];
        Debt memory owed = book.debts[sk];
        delete book.debts[sk];
        uint128 liquidity = ep.liquidity;
        uint256 feeOut;
        uint256 feeBack;
        (out, feeOut) = _part(ep.out, k.out, k.accOut, owed.out, size, liquidity);
        (back, feeBack) = _part(ep.back, k.back, k.accBack, owed.back, size, liquidity);
        ep.liquidity = liquidity - size;
        // Each is at most what it is taken from (see _part).
        // forge-lint: disable-start(unsafe-typecast)
        ep.out -= uint128(out);
        ep.back -= uint128(back);
        k.out -= uint128(feeOut);
        k.back -= uint128(feeBack);
        // forge-lint: disable-end(unsafe-typecast)
    }

    /// @dev One currency of an order's part: `total` is all the epoch holds, `kept` the fees among it that are shared by
    ///      what each unit of liquidity earned (`acc`, less what the order owed), and the rest is shared by liquidity.
    ///      Rounded down and never above `kept` or `total`; the last order (`size` is all that is left) takes all.
    function _part(uint128 total, uint128 kept, uint256 acc, uint128 owed, uint128 size, uint128 liquidity)
        private
        pure
        returns (uint256 pay, uint256 fee)
    {
        if (size == liquidity) return (total, kept);
        uint256 earned = FullMath.mulDiv(size, acc, FixedPoint128.Q128);
        fee = earned > owed ? earned - owed : 0;
        if (fee > kept) fee = kept;
        pay = FullMath.mulDiv(total - kept, size, liquidity) + fee;
    }

    // ── internals ────────────────────────────────────────────────────────────────────────────

    function _book() private pure returns (Book storage b) {
        assembly ("memory-safe") {
            b.slot := BOOK
        }
    }

    /// @dev The native ETH sent with the hook's call. A library function cannot be payable; DELEGATECALL keeps the value.
    function _value() private view returns (uint256 v) {
        assembly ("memory-safe") {
            v := callvalue()
        }
    }

    function _salt(bool asks) private pure returns (bytes32) {
        return asks ? ASK_SALT : BID_SALT;
    }

    function _params(PoolKey memory key, Call memory c, int256 delta)
        private
        pure
        returns (ModifyLiquidityParams memory)
    {
        return ModifyLiquidityParams(c.tickLower, c.tickLower + key.tickSpacing, delta, _salt(c.zeroForOne));
    }

    function _modify(IPoolManager pm, PoolKey memory key, bool asks, int24 lower, int256 delta)
        private
        returns (BalanceDelta d)
    {
        // The PoolManager is the one the hook was built with, and a fill calls it at most MAX_FILLS_PER_SWAP times.
        // The fees it reports second are already inside the caller's delta it reports first.
        // forge-lint: disable-next-item(calls-loop,unused-return)
        (d,) = pm.modifyLiquidity(key, ModifyLiquidityParams(lower, lower + key.tickSpacing, delta, _salt(asks)), "");
    }

    /// @dev Adds what a bucket gave (or the fees it handed out) to its epoch: `out` in the currency its orders buy.
    function _keep(Epoch storage ep, bool asks, uint256 a0, uint256 a1) private {
        (uint256 got, uint256 back) = asks ? (a1, a0) : (a0, a1);
        if (got != 0) ep.out += got.toUint128();
        if (back != 0) ep.back += back.toUint128();
    }

    /// @dev Fees a change to an open bucket handed out: kept for the epoch as claims, and added to what each unit of the
    ///      epoch's liquidity has earned. The change has not yet been applied to `ep.liquidity`, so it is the liquidity
    ///      that earned them.
    function _retain(
        IPoolManager pm,
        Book storage book,
        PoolKey memory key,
        bytes32 ek,
        Epoch storage ep,
        bool asks,
        BalanceDelta fees
    ) private {
        // Fees are never below zero.
        // forge-lint: disable-start(unsafe-typecast)
        uint256 f0 = uint128(fees.amount0());
        uint256 f1 = uint128(fees.amount1());
        // forge-lint: disable-end(unsafe-typecast)
        if (f0 == 0 && f1 == 0) return;
        _keep(ep, asks, f0, f1);
        Kept storage k = book.kept[ek];
        (uint256 fo, uint256 fb) = asks ? (f1, f0) : (f0, f1);
        uint128 liquidity = ep.liquidity;
        if (fo != 0) {
            k.out += fo.toUint128();
            if (liquidity != 0) k.accOut += FullMath.mulDiv(fo, FixedPoint128.Q128, liquidity);
        }
        if (fb != 0) {
            k.back += fb.toUint128();
            if (liquidity != 0) k.accBack += FullMath.mulDiv(fb, FixedPoint128.Q128, liquidity);
        }
        _mint(pm, book, key.currency0, f0);
        _mint(pm, book, key.currency1, f1);
    }

    function _mint(IPoolManager pm, Book storage book, Currency c, uint256 amount) private {
        if (amount == 0) return;
        // The PoolManager the hook was built with; a place mints at most once per bucket it takes.
        // forge-lint: disable-next-line(calls-loop)
        pm.mint(address(this), c.toId(), amount);
        book.held[c] += amount;
    }

    function _burn(IPoolManager pm, Book storage book, Currency c, uint256 amount) private {
        if (amount == 0) return;
        pm.burn(address(this), c.toId(), amount);
        book.held[c] -= amount;
    }

    function _payOut(IPoolManager pm, Book storage book, Currency c, address to, uint256 amount) private {
        if (amount == 0) return;
        _burn(pm, book, c, amount);
        pm.take(c, to, amount);
    }

    /// @dev A bucket gets its first order of an epoch: it is marked in the bitmap and the side's bound takes it in.
    function _activate(Book storage book, PoolId id, bool asks, int24 lower, int24 s) private {
        book.live[id][asks].flipTick(lower, s);
        Side storage side = book.sides[id];
        if (asks) {
            if (side.asks == 0 || lower < side.askFloor) side.askFloor = lower;
            side.asks++;
        } else {
            if (side.bids == 0 || lower > side.bidTop) side.bidTop = lower;
            side.bids++;
        }
    }

    /// @dev A bucket's last order left before a fill. The bound stays: it is a bound, not the nearest bucket.
    function _deactivate(Book storage book, PoolId id, bool asks, int24 lower, int24 s) private {
        book.live[id][asks].flipTick(lower, s);
        Side storage side = book.sides[id];
        if (asks) side.asks--;
        else side.bids--;
    }

    // ── reading ──────────────────────────────────────────────────────────────────────────────

    /// @notice What: the most liquidity one bucket's open epoch may hold in a pool of this tick spacing (BUCKET_SHARE).
    function maxBucketLiquidity(int24 tickSpacing) internal pure returns (uint256) {
        return Pool.tickSpacingToMaxLiquidityPerTick(tickSpacing) / BUCKET_SHARE;
    }

    /// @notice What: the key of a bucket in `Book.open`.
    function bucketKey(PoolId poolId, bool zeroForOne, int24 tickLower) internal pure returns (bytes32) {
        return keccak256(abi.encode(poolId, zeroForOne, tickLower));
    }

    /// @notice What: the key of an epoch in `Book.epochs`.
    function epochKey(bytes32 bucket, uint64 epoch) internal pure returns (bytes32) {
        return keccak256(abi.encode(bucket, epoch));
    }

    /// @notice What: the key of an order in `Book.sizes`.
    function sizeKey(bytes32 epoch, address owner) internal pure returns (bytes32) {
        return keccak256(abi.encode(epoch, owner));
    }
}
