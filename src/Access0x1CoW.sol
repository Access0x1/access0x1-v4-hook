// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {ProtocolFeeLibrary} from "@uniswap/v4-core/src/libraries/ProtocolFeeLibrary.sol";
import {SafeCast} from "@uniswap/v4-core/src/libraries/SafeCast.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {SwapMath} from "@uniswap/v4-core/src/libraries/SwapMath.sol";
import {TickBitmap} from "@uniswap/v4-core/src/libraries/TickBitmap.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {
    BeforeSwapDelta,
    BeforeSwapDeltaLibrary,
    toBeforeSwapDelta
} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

/// @title Access0x1CoW
/// @notice Coincidence of wants inside the pool, the hook's CoW mode (address flags 0x2888). A swap may ask to WAIT: the
///         hook keeps its whole input and gives nothing out yet. Any later swap the other way, from any router or bot and
///         with no hook data at all, is filled from the waiting orders before it reaches the pool. After the wait anyone
///         may close an order: it is sold through the pool as far as the pool pays at least its limit, and the rest is
///         returned. Its owner may take it back at any time.
/// @dev A linked library: deployed once, no owner, no way to change. Access0x1V4Hook calls it by DELEGATECALL, so all
///      it reads and writes is the hook's own storage, kept at one ERC-7201 slot (BOOK) so that no slot of the hook moves.
///      The hook calls it only when it was deployed in CoW mode; in the routed mode (0x28C0) nothing here ever runs.
///
///      A wait is asked for in the hook data, exactly 96 bytes: abi.encode(address owner, uint256 blocks, int24 limitTick).
///      Hook data of any other length (empty, as a router sends) is an ordinary swap, so no router is ever refused. Hook
///      data of exactly that length that does not make a valid wait (owner zero, 0 blocks, a limit off the tick range, an
///      exact-output swap) reverts: a waiting swap is sent with a router minimum of 0 (it receives 0 now), so trading it
///      at the market instead would trade it with no protection at all.
///
///      The limit is a price, the same for every unit: an order selling currency0 is never sold below the price of its
///      limit tick (currency1 per currency0), an order selling currency1 never above it. It is rounded to the pool's tick
///      spacing, always to the stricter side.
///
///      Orders with the same pool, direction and limit tick are summed in one BUCKET, so a swap matches them at a cost that
///      does not grow with how many orders there are. A bucket is a queue of EPOCHS: an epoch takes new orders only until
///      its first fill (and stays closed while it holds proceeds), so an order never shares proceeds earned before it
///      came. Inside an epoch each order owns the fraction it put in, of what is unsold and of the proceeds. Rounding is
///      down for the order leaving; the last one out takes the rest.
///
///      A match is priced on the pool's own curve (SwapMath.computeSwapStep from the current price), never past the edge
///      of the current tick-spacing interval and never past the taker's own price limit. Matched takers pay HALF the pool's
///      LP fee, donated to the pool's in-range liquidity: the fund's providers earn on matched flow, and the price does
///      not move. A waiting swap partly matched at once is matched only where its own limit holds after that half fee. No
///      match once the price has moved more than MAX_TICK_DEVIATION ticks since the pool's first swap of the block.
///
///      A swap reads at most MAX_SLOTS_PER_SWAP epochs and MAX_WORDS_SEARCHED empty bitmap words. Everything waiting is
///      held as the PoolManager's ERC-6909 claims, counted in `held` per currency, apart from the fund's idle claims: the
///      hook's claims in a currency are always the pools' idle amounts plus `held`.
library Access0x1CoW {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using TickBitmap for mapping(int16 => uint256);
    using SafeCast for uint256;
    using ProtocolFeeLibrary for uint24;

    // ── constants ────────────────────────────────────────────────────────────────────────────

    /// @notice The exact length of hook data that asks for a wait: abi.encode(address, uint256, int24).
    uint256 internal constant WAIT_DATA_LENGTH = 96;
    /// @notice How many epochs one swap reads while matching.
    uint256 internal constant MAX_SLOTS_PER_SWAP = 4;
    /// @notice How many bitmap words with nothing waiting (256 tick spacings each) one swap searches.
    uint256 internal constant MAX_WORDS_SEARCHED = 2;
    /// @notice No match once the tick is further than this from where it stood at the pool's first swap of the block.
    int24 internal constant MAX_TICK_DEVIATION = 10;
    /// @notice A matched taker pays the pool's LP fee divided by this, donated to the in-range liquidity.
    uint24 internal constant MATCH_FEE_DIVISOR = 2;
    uint256 internal constant PIPS = 1_000_000;
    uint256 internal constant Q96 = 0x1000000000000000000000000;

    /// @dev keccak256(abi.encode(uint256(keccak256("access0x1.cow")) - 1)) & ~bytes32(uint256(0xff)), as ERC-7201 says.
    bytes32 internal constant BOOK = 0xefc28c222861c83ab0b9c5f82f5f3d42ccff32493c913e2a04bea93e3dcf1000;
    /// @notice The selector of order(PoolKey key, uint256 orderId, bool sell) (IAccess0x1Book), which reaches this
    ///         library through the hook's fallback.
    // The first four bytes of the hash, by definition of a selector.
    // forge-lint: disable-next-line(unsafe-typecast)
    bytes4 internal constant ORDER = bytes4(keccak256("order((address,address,uint24,int24,address),uint256,bool)"));
    /// @dev keccak256("access0x1.cow.lock") - 1: a transient slot, set while an order is being closed or withdrawn.
    bytes32 internal constant LOCK = 0x1b9cfeff4c24a8a6e9c75f9553178cd1b9097c06ba95c663e4fb1d1051b59e01;

    // ── types ────────────────────────────────────────────────────────────────────────────────

    struct Epoch {
        uint128 input; // what the orders still in this epoch put in
        uint128 remaining; // their part not yet sold
        uint128 output; // their proceeds not yet paid out, in the other currency
    }

    struct Bucket {
        uint64 head; // the oldest epoch that may still hold something to sell
        uint64 tail; // the epoch new orders join while it is untouched
        uint128 live; // unsold input across all its epochs
    }

    struct Order {
        address owner;
        uint64 expiry; // the first block at which anyone may close it
        bool sellsCurrency0;
        int24 tick;
        uint64 epoch;
        uint128 deposit;
        PoolId poolId;
    }

    struct BlockOpen {
        int24 tick;
        uint64 number;
    }

    /// @custom:storage-location erc7201:access0x1.cow
    struct Book {
        mapping(PoolId => mapping(bool => mapping(int24 => Bucket))) buckets;
        mapping(bytes32 => Epoch) epochs;
        mapping(uint256 => Order) orders;
        uint256 lastOrderId;
        mapping(PoolId => BlockOpen) blockOpen;
        // which limit ticks have something unsold, per pool and direction
        mapping(PoolId => mapping(bool => mapping(int16 => uint256))) live;
        // PoolManager claims held for orders, per currency
        mapping(Currency => uint256) held;
    }

    /// @dev What one swap's matching added up to.
    struct Match {
        uint256 toMakers; // the taker's input that goes to makers
        uint256 fee; // the taker's input donated to the in-range liquidity
        uint256 takerOut; // what the makers give the taker
    }

    /// @dev The running state of one swap's walk along the pool's curve.
    struct Walk {
        uint160 price;
        uint160 target;
        uint128 liquidity;
        uint24 feePips;
        uint256 left;
        uint256 slots;
    }

    struct Wait {
        address owner;
        uint64 expiry;
        int24 tick;
    }

    // ── errors and events ────────────────────────────────────────────────────────────────────

    error InvalidWait();
    error NoSuchOrder();
    error NotTheOwner();
    error NotExpired(uint64 expiry);
    /// @notice A close whose sale through the pool fetched less than the order's limit. The sale stops where one more
    ///         unit after the pool's fees pays exactly the limit, so this happens only at the very edge: the price a hair
    ///         from that stop, a sale of a few units, and the pool's rounding (output down, input and fee up) a unit
    ///         short. Measured on a pool of 100e18 shares: refused while the sqrt price stood within a relative 2.9e-11
    ///         of the stop. Nothing moves; the close can be tried again, and the owner can take the order back at any
    ///         time.
    error BelowLimit();
    error Reentered();
    error UnknownCall();
    error NoEther();

    event Waiting(
        uint256 indexed orderId,
        address indexed owner,
        PoolId indexed poolId,
        bool sellsCurrency0,
        int24 limitTick,
        uint64 epoch,
        uint256 amount,
        uint64 expiry
    );
    event Matched(
        PoolId indexed poolId, bool sellsCurrency0, int24 limitTick, uint64 epoch, uint256 makersSold, uint256 makersGot
    );
    event Closed(
        uint256 indexed orderId,
        address indexed owner,
        uint256 returned,
        uint256 proceeds,
        uint256 soldNow,
        uint256 gotNow
    );

    // ── the one door ─────────────────────────────────────────────────────────────────────────

    /// @notice What: the one way in from the hook. Which part runs is read from the hook's own call, whose calldata is
    ///         passed on whole: beforeSwap (a swap meets what waits), order (an order closed or taken back), and
    ///         unlockCallback (that order settled inside the PoolManager's lock). Anything else reverts.
    /// @dev Why one door: the hook sits at the size limit; one call site carries the call code once, and the hook never
    ///      encodes its arguments a second time.
    /// @param data The hook's msg.data, exactly as the hook received it.
    /// @param orderAction The hook's Action value for orders, with which the PoolManager's unlock comes back to the hook.
    function run(IPoolManager pm, bytes calldata data, uint8 orderAction) external returns (BeforeSwapDelta) {
        // order reaches here through the hook's payable fallback; nothing here takes native ETH.
        uint256 value;
        assembly ("memory-safe") {
            value := callvalue()
        }
        if (value != 0) revert NoEther();
        bytes4 selector = bytes4(data[0:4]);
        if (selector == IHooks.beforeSwap.selector) return _onSwap(pm, data[4:]);
        if (selector == IUnlockCallback.unlockCallback.selector) _closeOrder(pm, abi.decode(data[4:], (bytes)));
        else if (selector == ORDER) _exitOrder(pm, data[4:], orderAction);
        else revert UnknownCall();
        return BeforeSwapDeltaLibrary.ZERO_DELTA;
    }

    // ── the swap ─────────────────────────────────────────────────────────────────────────────

    /// @notice What: the CoW part of every swap in CoW mode. Returns the delta the hook takes and gives: the waiting part
    ///         and the matched part of the input, and the makers' output to the taker.
    /// @dev Why: a taker meets waiting orders before the pool, at the pool's own price for half its fee, so it gets more
    ///      than from the pool alone and the LPs still earn; a maker gets at least its limit.
    ///      How: notes the block's opening tick, parses a wait, walks the buckets on the other side nearest first, then
    ///      mints the held part as claims, burns the makers' claims it pays out, and donates the fee. Never reverts an
    ///      ordinary swap: only a swap that asked to wait in a malformed way, or from inside a payout of this library.
    /// @param args beforeSwap's arguments as the PoolManager sent them: (address sender, PoolKey, SwapParams, bytes
    ///        hookData).
    function _onSwap(IPoolManager pm, bytes calldata args) private returns (BeforeSwapDelta) {
        (, PoolKey memory key, SwapParams memory params, bytes memory hookData) =
            abi.decode(args, (address, PoolKey, SwapParams, bytes));
        // Recorded on every swap, exact output too, so no swap can move the price unseen before a match.
        bool calm = _recordOpen(pm, key.toId());
        bool waits = hookData.length == WAIT_DATA_LENGTH;
        if (!calm && !waits) return BeforeSwapDeltaLibrary.ZERO_DELTA;
        if (_locked()) {
            // A swap sent from inside an order's payout (a token's or a receiver's callback): never matched, never held.
            if (waits) revert Reentered();
            return BeforeSwapDeltaLibrary.ZERO_DELTA;
        }
        Wait memory w;
        if (waits) {
            if (params.amountSpecified >= 0) revert InvalidWait();
            w = _parseWait(pm, hookData, params.zeroForOne, key.tickSpacing);
        } else if (params.amountSpecified >= 0) {
            return BeforeSwapDeltaLibrary.ZERO_DELTA;
        }
        return _trade(pm, key, params, calm, waits, w);
    }

    // ── leaving: the owner at any time, anyone after the wait ────────────────────────────────

    /// @notice What: start closing (`sell`, anyone, from the order's expiry) or withdrawing (the owner, at any time) an
    ///         order. Opens the PoolManager with `action` (the hook's Action for orders), which comes back to _closeOrder.
    /// @param args order's arguments: (PoolKey key, uint256 orderId, bool sell).
    function _exitOrder(IPoolManager pm, bytes calldata args, uint8 action) private {
        (PoolKey memory key, uint256 orderId, bool sell) = abi.decode(args, (PoolKey, uint256, bool));
        Order memory o = _book().orders[orderId];
        if (o.owner == address(0) || PoolId.unwrap(o.poolId) != PoolId.unwrap(key.toId())) revert NoSuchOrder();
        if (sell) {
            if (block.number < o.expiry) revert NotExpired(o.expiry);
        } else if (msg.sender != o.owner) {
            revert NotTheOwner();
        }
        assembly ("memory-safe") {
            tstore(LOCK, 1)
        }
        // forge-lint: disable-next-line(unused-return)
        pm.unlock(abi.encode(action, key, abi.encode(sell, orderId)));
        assembly ("memory-safe") {
            tstore(LOCK, 0)
        }
    }

    /// @notice What: inside the PoolManager's lock, take the order out of its epoch and pay its owner: its proceeds, and
    ///         its unsold part, sold first through the pool when it is being closed.
    /// @dev The sale stops where the pool's next unit, after its LP and protocol fees, would pay less than the limit. When
    ///      the price is already past that point nothing is sold and the order is returned whole. A sale that would still
    ///      fetch less than the limit (rounding on dust) reverts the close: the order stays, and its owner can always
    ///      withdraw it. No try/catch, so no gas limit a closer picks can turn a sale into a return.
    /// @param data The hook's unlockCallback data, as _exitOrder encoded it: (uint8 action, PoolKey, bytes (sell, orderId)).
    function _closeOrder(IPoolManager pm, bytes memory data) private {
        (, PoolKey memory key, bytes memory args) = abi.decode(data, (uint8, PoolKey, bytes));
        (bool sell, uint256 orderId) = abi.decode(args, (bool, uint256));
        Book storage book = _book();
        Order memory o = book.orders[orderId];
        (Currency sold, Currency bought) =
            o.sellsCurrency0 ? (key.currency0, key.currency1) : (key.currency1, key.currency0);
        (uint256 unsold, uint256 proceeds) = _remove(book, key.tickSpacing, sold, bought, o, orderId);
        (uint256 soldNow, uint256 gotNow) = sell && unsold != 0 ? _sell(pm, key, o, unsold) : (0, 0);
        _payOut(pm, sold, o.owner, unsold - soldNow);
        _payOut(pm, bought, o.owner, proceeds);
        emit Closed(orderId, o.owner, unsold - soldNow, proceeds, soldNow, gotNow);
    }

    // ── internals: the swap ──────────────────────────────────────────────────────────────────

    function _book() private pure returns (Book storage b) {
        assembly ("memory-safe") {
            b.slot := BOOK
        }
    }

    function _locked() private view returns (bool l) {
        assembly ("memory-safe") {
            l := tload(LOCK)
        }
    }

    /// @dev An exact-input swap, past the checks: matched (when calm), and its rest held when it waits.
    function _trade(IPoolManager pm, PoolKey memory key, SwapParams memory params, bool calm, bool waits, Wait memory w)
        private
        returns (BeforeSwapDelta)
    {
        // Exact input here: amountSpecified < 0 (checked by onSwap), and negating int256's minimum would revert.
        // forge-lint: disable-next-line(unsafe-typecast)
        uint256 amountIn = uint256(-params.amountSpecified);
        Match memory m;
        // A waiting swapper is matched now only at prices its own limit accepts after the fee it pays.
        if (calm) m = _matchFor(pm, key, params, waits, w.tick, amountIn);
        uint256 kept = waits ? amountIn - m.toMakers - m.fee : 0;
        if (m.toMakers + m.fee + kept == 0) return BeforeSwapDeltaLibrary.ZERO_DELTA;
        _settle(pm, key, params.zeroForOne, m, w, kept);
        // Exact input: specified is the input, taken by the hook; unspecified is the output, given by the hook.
        return toBeforeSwapDelta((m.toMakers + m.fee + kept).toInt128(), -m.takerOut.toInt128());
    }

    /// @dev Notes where the pool's price stood at its first swap of the block; false once it has moved too far since.
    function _recordOpen(IPoolManager pm, PoolId poolId) private returns (bool calm) {
        Book storage book = _book();
        (, int24 tick,,) = pm.getSlot0(poolId);
        BlockOpen memory open = book.blockOpen[poolId];
        if (open.number != block.number) {
            // Block numbers fit uint64 for billions of years.
            // forge-lint: disable-next-line(unsafe-typecast)
            open = BlockOpen({tick: tick, number: uint64(block.number)});
            book.blockOpen[poolId] = open;
        }
        calm = (tick > open.tick ? tick - open.tick : open.tick - tick) <= MAX_TICK_DEVIATION;
    }

    /// @dev The hook is owed `toMakers + fee + kept` of the input and owes `takerOut` of the output. It holds the
    ///      makers' part and the waiting part as claims, pays the taker from the makers' claims, donates the fee to the
    ///      in-range liquidity, and records what waits.
    function _settle(IPoolManager pm, PoolKey memory key, bool zeroForOne, Match memory m, Wait memory w, uint256 kept)
        private
    {
        Book storage book = _book();
        (Currency input, Currency output) = zeroForOne ? (key.currency0, key.currency1) : (key.currency1, key.currency0);
        if (m.toMakers + kept != 0) {
            pm.mint(address(this), input.toId(), m.toMakers + kept);
            book.held[input] += m.toMakers + kept;
        }
        if (m.takerOut != 0) {
            pm.burn(address(this), output.toId(), m.takerOut);
            book.held[output] -= m.takerOut;
        }
        if (m.fee != 0) {
            // forge-lint: disable-next-line(unused-return)
            pm.donate(key, zeroForOne ? m.fee : 0, zeroForOne ? 0 : m.fee, "");
        }
        if (kept != 0) _wait(book, key.tickSpacing, key.toId(), w, zeroForOne, kept);
    }

    function _parseWait(IPoolManager pm, bytes memory data, bool sellsCurrency0, int24 spacing)
        private
        view
        returns (Wait memory w)
    {
        // Exactly 96 bytes (checked by onSwap), read as plain words: decoding them never reverts, and every check is below.
        (uint256 who, uint256 blocks, int256 limit) = abi.decode(data, (uint256, uint256, int256));
        // The casts to uint160 are read only after `who > type(uint160).max` has been ruled out, to their left.
        // forge-lint: disable-start(unsafe-typecast)
        if (
            who == 0 || who > type(uint160).max || address(uint160(who)) == address(this)
                || address(uint160(who)) == address(pm)
        ) revert InvalidWait();
        // forge-lint: disable-end(unsafe-typecast)
        if (blocks == 0 || blocks > type(uint32).max) revert InvalidWait();
        if (limit < TickMath.MIN_TICK || limit > TickMath.MAX_TICK) revert InvalidWait();
        // In int24's range: checked just above.
        // forge-lint: disable-next-line(unsafe-typecast)
        int24 t = int24(limit);
        int24 rounded = TickBitmap.compress(t, spacing) * spacing; // at or below t
        if (sellsCurrency0 && rounded < t) rounded += spacing; // selling currency0: round the floor up
        if (rounded < TickMath.MIN_TICK || rounded > TickMath.MAX_TICK) revert InvalidWait();
        // The block number plus at most 2^32 fits uint64.
        // forge-lint: disable-next-line(unsafe-typecast)
        w = Wait({owner: address(uint160(who)), expiry: uint64(block.number + blocks), tick: rounded});
    }

    /// @dev The tightest of: the swapper's price limit, its own wait limit, and the edge of the current tick-spacing
    ///      interval in the swap's direction, inside which the pool's liquidity cannot change.
    function _target(bool zeroForOne, uint160 swapLimit, uint160 ownLimit, int24 spacing, int24 tick)
        private
        pure
        returns (uint160)
    {
        int24 lower = TickBitmap.compress(tick, spacing) * spacing;
        if (zeroForOne) {
            uint160 edge = TickMath.getSqrtPriceAtTick(lower < TickMath.MIN_TICK ? TickMath.MIN_TICK : lower);
            uint160 t = swapLimit > edge ? swapLimit : edge;
            return ownLimit > t ? ownLimit : t;
        }
        int24 upper = lower + spacing;
        uint160 edgeUp = TickMath.getSqrtPriceAtTick(upper > TickMath.MAX_TICK ? TickMath.MAX_TICK : upper);
        uint160 tUp = swapLimit < edgeUp ? swapLimit : edgeUp;
        return ownLimit < tUp ? ownLimit : tUp;
    }

    /// @dev Reads the pool once and walks the waiting buckets on the other side, nearest limit first, filling along the
    ///      pool's own curve.
    function _matchFor(
        IPoolManager pm,
        PoolKey memory key,
        SwapParams memory params,
        bool waits,
        int24 ownTick,
        uint256 amountIn
    ) private returns (Match memory m) {
        PoolId poolId = key.toId();
        Walk memory walk;
        int24 tick;
        {
            uint160 sqrtPriceX96;
            uint24 lpFee;
            (sqrtPriceX96, tick,, lpFee) = pm.getSlot0(poolId);
            walk.price = sqrtPriceX96;
            walk.feePips = lpFee / MATCH_FEE_DIVISOR;
            uint160 ownLimit = waits
                ? _afterFee(params.zeroForOne, TickMath.getSqrtPriceAtTick(ownTick), walk.feePips)
                : (params.zeroForOne ? 0 : type(uint160).max);
            walk.target = _target(params.zeroForOne, params.sqrtPriceLimitX96, ownLimit, key.tickSpacing, tick);
            walk.liquidity = pm.getLiquidity(poolId);
            walk.left = amountIn;
        }
        if (walk.liquidity == 0 || (params.zeroForOne ? walk.target >= walk.price : walk.target <= walk.price)) {
            return m;
        }
        _walk(_book(), key.tickSpacing, poolId, !params.zeroForOne, tick, walk, m);
    }

    /// @dev The makers sell what this swap buys. Selling currency0 they need the price at or above their limit, so their
    ///      buckets sit at or below the current tick; selling currency1, strictly above it.
    function _walk(
        Book storage book,
        int24 spacing,
        PoolId poolId,
        bool makersSell0,
        int24 tick,
        Walk memory walk,
        Match memory m
    ) private {
        mapping(int16 => uint256) storage live = book.live[poolId][makersSell0];
        int24 cursor = tick;
        uint256 emptyWords = 0;
        while (
            walk.left != 0 && walk.slots < MAX_SLOTS_PER_SWAP && emptyWords < MAX_WORDS_SEARCHED
                && walk.price != walk.target
        ) {
            (int24 next, bool initialized) = live.nextInitializedTickWithinOneWord(cursor, spacing, makersSell0);
            // The library's arithmetic is unchecked; at a word past the tick range it wraps. Stop there.
            if (next < TickMath.MIN_TICK || next > TickMath.MAX_TICK || (makersSell0 ? next > tick : next <= tick)) {
                break;
            }
            if (initialized) _fillBucket(book, poolId, makersSell0, next, spacing, walk, m);
            else emptyWords++;
            cursor = makersSell0 ? next - spacing : next;
        }
    }

    function _fillBucket(
        Book storage book,
        PoolId poolId,
        bool makersSell0,
        int24 t,
        int24 spacing,
        Walk memory walk,
        Match memory m
    ) private {
        uint160 limit = TickMath.getSqrtPriceAtTick(t);
        if (makersSell0 ? walk.price < limit : walk.price > limit) return; // never below a maker's limit
        Bucket storage b = book.buckets[poolId][makersSell0][t];
        uint64 i = b.head;

        while (walk.left != 0 && walk.slots < MAX_SLOTS_PER_SWAP && walk.price != walk.target) {
            walk.slots++;
            Epoch storage e = book.epochs[epochKey(poolId, makersSell0, t, i)];
            uint256 rem = e.remaining;
            if (rem == 0) {
                if (i == b.tail) break;
                b.head = ++i;
                continue;
            }
            // What the rest of the swap's input buys from the curve, with half the LP fee; at most this epoch's rest.
            // walk.left is at most the negated amountSpecified of an int256, so below 2^255; rem is a uint128.
            (
                uint160 next,
                uint256 pay,
                uint256 get,
                uint256 fee
                // forge-lint: disable-next-line(unsafe-typecast)
            ) = SwapMath.computeSwapStep(walk.price, walk.target, walk.liquidity, -int256(walk.left), walk.feePips);
            if (get > rem) {
                (next, pay, get, fee) =
                // forge-lint: disable-next-line(unsafe-typecast)
                SwapMath.computeSwapStep(walk.price, walk.target, walk.liquidity, int256(rem), walk.feePips);
            }
            if (get == 0 || pay == 0 || pay + fee > walk.left) break;

            // get <= rem, which is a uint128.
            // forge-lint: disable-next-line(unsafe-typecast)
            e.remaining = uint128(rem - get);
            e.output += pay.toUint128();
            // forge-lint: disable-next-line(unsafe-typecast)
            b.live -= uint128(get);
            walk.left -= pay + fee;
            walk.price = next;
            m.toMakers += pay;
            m.fee += fee;
            m.takerOut += get;
            // The only external calls before this are reads of the PoolManager, which calls nothing back.
            // forge-lint: disable-next-line(reentrancy-events)
            emit Matched(poolId, makersSell0, t, i, get, pay);
            if (rem == get && i != b.tail) b.head = ++i;
        }
        if (b.live == 0) book.live[poolId][makersSell0].flipTick(t, spacing);
    }

    function _wait(Book storage book, int24 spacing, PoolId poolId, Wait memory w, bool sellsCurrency0, uint256 amount)
        private
    {
        Bucket storage b = book.buckets[poolId][sellsCurrency0][w.tick];
        uint64 i = b.tail;
        Epoch storage e = book.epochs[epochKey(poolId, sellsCurrency0, w.tick, i)];
        if (e.remaining != e.input || e.output != 0) {
            // Filled at least in part: closed to new orders, which start the next epoch. The proceeds are checked too:
            // withdrawals round down, so an epoch can look unfilled again while it still holds a few units of proceeds.
            b.tail = ++i;
            e = book.epochs[epochKey(poolId, sellsCurrency0, w.tick, i)];
        }
        uint128 a = amount.toUint128();
        e.input += a;
        e.remaining += a;
        if (b.live == 0) book.live[poolId][sellsCurrency0].flipTick(w.tick, spacing);
        b.live += a;

        uint256 orderId = ++book.lastOrderId;
        book.orders[orderId] = Order({
            owner: w.owner,
            expiry: w.expiry,
            sellsCurrency0: sellsCurrency0,
            tick: w.tick,
            epoch: i,
            deposit: a,
            poolId: poolId
        });
        // The calls before this are the PoolManager's mint, burn and donate; the hook's own donate calls no hook back.
        // forge-lint: disable-next-line(reentrancy-events)
        emit Waiting(orderId, w.owner, poolId, sellsCurrency0, w.tick, i, amount, w.expiry);
    }

    // ── internals: leaving ───────────────────────────────────────────────────────────────────

    /// @dev Sells `unsold` through the pool from the hook (v4 calls no hook for the hook's own swap) down to where the
    ///      limit still holds after the pool's fees, and pays the owner what it fetched.
    function _sell(IPoolManager pm, PoolKey memory key, Order memory o, uint256 unsold)
        private
        returns (uint256 sold, uint256 got)
    {
        bool zeroForOne = o.sellsCurrency0;
        uint160 limit = TickMath.getSqrtPriceAtTick(o.tick);
        uint160 stop = _stop(pm, key, zeroForOne, limit);
        if (stop == 0) return (0, 0); // the price is already past where the limit holds: returned whole
        // unsold is at most an epoch's uint128 remainder.
        BalanceDelta d = pm.swap(
            key,
            // forge-lint: disable-next-line(unsafe-typecast)
            SwapParams({zeroForOne: zeroForOne, amountSpecified: -int256(unsold), sqrtPriceLimitX96: stop}),
            ""
        );
        (sold, got) = _amounts(d, zeroForOne);
        if (sold == 0) return (0, 0);
        if (got < _atLimit(sold, zeroForOne, limit)) revert BelowLimit();
        pm.burn(address(this), (zeroForOne ? key.currency0 : key.currency1).toId(), sold);
        pm.take(zeroForOne ? key.currency1 : key.currency0, o.owner, got);
    }

    /// @dev The price limit for selling an order through the pool: where one more unit, after the pool's LP fee and its
    ///      protocol fee in that direction, pays exactly the order's limit. Zero when no unit can be sold: the fees are
    ///      100% or more, or the price already stands past that point.
    function _stop(IPoolManager pm, PoolKey memory key, bool zeroForOne, uint160 limit)
        private
        view
        returns (uint160 stop)
    {
        (uint160 price,, uint24 protocolFee, uint24 lpFee) = pm.getSlot0(key.toId());
        uint256 fee = uint256(lpFee) + (zeroForOne ? protocolFee.getZeroForOneFee() : protocolFee.getOneForZeroFee());
        if (fee >= PIPS) return 0;
        stop = _afterFee(zeroForOne, limit, fee);
        // The pool takes a price limit strictly inside its range, and only on the side the swap moves towards.
        if (zeroForOne) {
            if (stop <= TickMath.MIN_SQRT_PRICE) stop = TickMath.MIN_SQRT_PRICE + 1;
            if (price <= stop) return 0;
        } else {
            if (stop >= TickMath.MAX_SQRT_PRICE) stop = TickMath.MAX_SQRT_PRICE - 1;
            if (price >= stop) return 0;
        }
    }

    /// @dev An exact-input swap's deltas read as amounts: the input is negative, the output positive, both within int128.
    function _amounts(BalanceDelta d, bool zeroForOne) private pure returns (uint256 sold, uint256 got) {
        // forge-lint: disable-next-line(unsafe-typecast)
        sold = uint256(int256(-(zeroForOne ? d.amount0() : d.amount1())));
        // forge-lint: disable-next-line(unsafe-typecast)
        got = uint256(int256(zeroForOne ? d.amount1() : d.amount0()));
    }

    /// @dev The pool price at which one more unit, traded after a fee of `fee` pips, pays exactly the limit. At sqrt price
    ///      s a unit of currency0 fetches s^2 (1 - fee) of currency1, so selling currency0 needs s >= limit / sqrt(1 - fee)
    ///      and selling currency1 needs s <= limit * sqrt(1 - fee). sqrt(1 - fee) is taken to 9 decimals and rounded down,
    ///      so each side errs strict, never loose (about 2e-9 of the price). Fees are added, never less than v4's own
    ///      combined fee (p + l - p*l/1e6).
    function _afterFee(bool sellsCurrency0, uint160 limit, uint256 fee) private pure returns (uint160) {
        uint256 root = Math.sqrt((PIPS - fee) * 1e18 / PIPS); // sqrt(1 - fee), 1e9 = 1, rounded down
        // root is at most 1e9, so the result is at most limit, a uint160.
        // forge-lint: disable-next-line(unsafe-typecast)
        if (!sellsCurrency0) return uint160(FullMath.mulDiv(limit, root, 1e9));
        uint256 s = FullMath.mulDivRoundingUp(limit, 1e9, root);
        // Capped at the protocol's highest price just below.
        // forge-lint: disable-next-line(unsafe-typecast)
        return s > TickMath.MAX_SQRT_PRICE ? TickMath.MAX_SQRT_PRICE : uint160(s);
    }

    /// @dev The least `sold` must fetch at the limit price, rounded up.
    function _atLimit(uint256 sold, bool sellsCurrency0, uint160 limit) private pure returns (uint256) {
        if (sellsCurrency0) return FullMath.mulDivRoundingUp(FullMath.mulDivRoundingUp(sold, limit, Q96), limit, Q96);
        return FullMath.mulDivRoundingUp(FullMath.mulDivRoundingUp(sold, Q96, limit), Q96, limit);
    }

    function _remove(Book storage book, int24 spacing, Currency sold, Currency bought, Order memory o, uint256 orderId)
        private
        returns (uint256 unsold, uint256 proceeds)
    {
        Epoch storage e = book.epochs[epochKey(o.poolId, o.sellsCurrency0, o.tick, o.epoch)];
        uint256 input = e.input;
        unsold = uint256(e.remaining) * o.deposit / input;
        proceeds = uint256(e.output) * o.deposit / input;
        // Each is at most the uint128 it was taken from.
        // forge-lint: disable-start(unsafe-typecast)
        e.input = uint128(input - o.deposit);
        e.remaining -= uint128(unsold);
        e.output -= uint128(proceeds);
        // forge-lint: disable-end(unsafe-typecast)
        book.held[sold] -= unsold;
        book.held[bought] -= proceeds;
        if (unsold != 0) {
            Bucket storage b = book.buckets[o.poolId][o.sellsCurrency0][o.tick];
            // forge-lint: disable-next-line(unsafe-typecast)
            b.live -= uint128(unsold);
            if (b.live == 0) book.live[o.poolId][o.sellsCurrency0].flipTick(o.tick, spacing);
        }
        delete book.orders[orderId];
    }

    function _payOut(IPoolManager pm, Currency currency, address to, uint256 amount) private {
        if (amount == 0) return;
        pm.burn(address(this), currency.toId(), amount);
        pm.take(currency, to, amount);
    }

    // ── reading ──────────────────────────────────────────────────────────────────────────────

    /// @notice What: the key of an epoch in `Book.epochs`.
    function epochKey(PoolId poolId, bool sellsCurrency0, int24 tick, uint64 index) internal pure returns (bytes32) {
        return keccak256(abi.encode(poolId, sellsCurrency0, tick, index));
    }
}
