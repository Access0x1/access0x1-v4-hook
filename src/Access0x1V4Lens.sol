// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {Position} from "@uniswap/v4-core/src/libraries/Position.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {SafeCast} from "@uniswap/v4-core/src/libraries/SafeCast.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IReferencePrice} from "./interfaces/IReferencePrice.sol";
import {CuratorMath} from "./CuratorMath.sol";
import {Access0x1V4Hook} from "./Access0x1V4Hook.sol";
import {Access0x1Compass} from "./Access0x1Compass.sol";
import {Access0x1Intents} from "./Access0x1Intents.sol";
import {Access0x1CoW} from "./Access0x1CoW.sol";
import {Access0x1Limits} from "./Access0x1Limits.sol";
import {IStrategyRegistry} from "./IStrategy.sol";
import {ExactRead} from "./ExactRead.sol";

/// @title Access0x1V4Lens
/// @notice Every read of Access0x1V4Hook in one place: a pool's rules, bounds and live state, its Chainlink price and
///         volatility, the LPs' holdings, the value/hold ratio the performance fee is paid on, the capacity, and the
///         digest a curator signs. It holds nothing and writes nothing; nothing on chain depends on it.
/// @dev The hook has no views of its own (it would not fit the 24,576-byte limit); it offers its raw storage through
///      extsload, and this contract decodes it. The slots below are the hook's storage layout
///      (`forge inspect Access0x1V4Hook storageLayout`); Access0x1V4Hook.t.sol checks the decoding against the hook's
///      behaviour, so a layout change that breaks the lens fails the tests.
contract Access0x1V4Lens {
    using StateLibrary for IPoolManager;

    /// @dev ERC6909 takes slots 0-2, ERC6909TokenSupply slot 3; then the hook's two mappings.
    uint256 internal constant RULES_SLOT = 4;
    uint256 internal constant STATE_SLOT = 5;
    uint256 internal constant BOUNDS_SLOT = 6;
    uint256 internal constant SEEN_SLOT = 7;
    uint256 internal constant NONCES_SLOT = 8;
    uint256 internal constant RULES_WORDS = 6;
    uint256 internal constant STATE_WORDS = 12;
    // forge-lint: disable-next-line(unsafe-typecast)
    bytes32 internal constant SALT = bytes32("A0X1");

    /// @notice What: a pool's money rules, as fixed at openPool.
    function rules(Access0x1V4Hook hook, PoolId id) public view returns (Access0x1V4Hook.Rules memory r) {
        bytes32[] memory w = hook.extsload(_slots(id, RULES_SLOT, RULES_WORDS));
        // Each field is read at its offset and width in the packed word, so every narrowing cast is exact.
        // forge-lint: disable-start(unsafe-typecast)
        r.curator = address(uint160(uint256(w[0])));
        r.credential = address(uint160(uint256(w[1])));
        r.credentialId = w[2];
        uint256 p = uint256(w[3]);
        r.minMove = uint24(p);
        r.feeBps = uint16(p >> 24);
        r.vestPeriod = uint32(p >> 40);
        r.capStart = uint128(p >> 72);
        r.capMax = uint128(uint256(w[4]));
        r.plugin = address(uint160(uint256(w[5])));
        // forge-lint: disable-end(unsafe-typecast)
    }

    /// @notice What: a pool's live state: the range, the idle claims, the hold basket, the fee and vesting state, the
    ///         record.
    function state(Access0x1V4Hook hook, PoolId id) public view returns (Access0x1V4Hook.State memory s) {
        bytes32[] memory w = hook.extsload(_slots(id, STATE_SLOT, STATE_WORDS));
        // forge-lint: disable-start(unsafe-typecast)
        uint256 p = uint256(w[0]);
        s.lower = int24(uint24(p));
        s.upper = int24(uint24(p >> 24));
        s.lastObserved = uint64(p >> 48);
        s.lastMoved = uint64(p >> 112);
        s.moves = uint32(p >> 176);
        s.intentMoves = uint32(p >> 208);
        p = uint256(w[1]);
        s.idle0 = uint128(p);
        s.idle1 = uint128(p >> 128);
        s.hold0 = uint256(w[2]);
        s.hold1 = uint256(w[3]);
        s.hwm = uint256(w[4]);
        s.unvested = uint256(w[5]);
        s.clawBase = uint256(w[6]);
        s.clawLevel = uint256(w[7]);
        p = uint256(w[8]);
        s.vestFrom = uint64(p);
        s.vestUntil = uint64(p >> 64);
        s.fees0 = uint256(w[9]);
        s.fees1 = uint256(w[10]);
        s.feesValue = uint256(w[11]);
        // forge-lint: disable-end(unsafe-typecast)
    }

    /// @notice What: where a pool's range may go, as fixed at openPool.
    function bounds(Access0x1V4Hook hook, PoolId id) public view returns (Access0x1Compass.Bounds memory b) {
        bytes32[] memory w = hook.extsload(_slots(id, BOUNDS_SLOT, 2));
        // forge-lint: disable-start(unsafe-typecast)
        b.strategy = address(uint160(uint256(w[0])));
        uint256 p = uint256(w[1]);
        b.registry = address(uint160(p));
        b.wMin = uint24(p >> 160);
        b.wMax = uint24(p >> 184);
        b.oMax = uint24(p >> 208);
        b.maxAge = uint24(p >> 232);
        // forge-lint: disable-end(unsafe-typecast)
    }

    /// @notice What: the pool's Chainlink price now, by the hook's own rule: live only when the source answers exactly,
    ///         inside the protocol's price range, and no older than the pool's maxAge. The hook values everything at this
    ///         price and nothing else.
    function price(Access0x1V4Hook hook, PoolId id) public view returns (bool live, uint160 sqrtP, int24 tick) {
        (bool ok, uint256 p, uint256 updatedAt) = _answer(hook, id);
        if (ok) {
            (live, sqrtP) = Access0x1Compass.live(p, updatedAt, bounds(hook, id).maxAge);
            if (live) tick = TickMath.getTickAtSqrtPrice(sqrtP);
        }
    }

    /// @dev The price source's raw answer for the pool's pair, read the hook's way (gas cap, exact size).
    function _answer(Access0x1V4Hook hook, PoolId id) internal view returns (bool ok, uint256 p, uint256 updatedAt) {
        bytes32[] memory slots = new bytes32[](2);
        uint256 base = uint256(keccak256(abi.encode(PoolId.unwrap(id), SEEN_SLOT)));
        slots[0] = bytes32(base + 1);
        slots[1] = bytes32(base + 2);
        bytes32[] memory w = hook.extsload(slots);
        bytes memory ret;
        (ok, ret) = ExactRead.call(
            address(hook.referencePrice()),
            Access0x1Compass.PRICE_GAS,
            abi.encodeCall(
                IReferencePrice.referencePrice,
                // forge-lint: disable-next-line(unsafe-typecast)
                (Currency.wrap(address(uint160(uint256(w[0])))), Currency.wrap(address(uint160(uint256(w[1])))))
            ),
            64
        );
        if (ok) (p, updatedAt) = abi.decode(ret, (uint256, uint256));
    }

    /// @notice What: the Chainlink price's tick at the pool's last re-centre.
    function priceTick(Access0x1V4Hook hook, PoolId id) public view returns (int24) {
        (int24 t,) = _seen(hook, id);
        return t;
    }

    function volatility(Access0x1V4Hook hook, PoolId id) external view returns (uint24) {
        (, uint24 vol) = _seen(hook, id);
        return vol;
    }

    /// @notice What: whether the pool takes no new money (its strategy was removed from its registry). Same rule as the
    ///         hook: a registry that reverts or answers badly counts as "not listed".
    function closeOnly(Access0x1V4Hook hook, PoolId id) external view returns (bool) {
        Access0x1Compass.Bounds memory b = bounds(hook, id);
        if (b.registry == address(0)) return false;
        (bool ok, bytes memory ret) = ExactRead.call(
            b.registry, Access0x1Compass.READ_GAS, abi.encodeCall(IStrategyRegistry.isListed, (b.strategy)), 32
        );
        return !(ok && abi.decode(ret, (uint256)) == 1);
    }

    /// @notice What: the nonce the pool's next signed intent must carry.
    function nonce(Access0x1V4Hook hook, PoolId id) public view returns (uint256) {
        bytes32[] memory slots = new bytes32[](1);
        slots[0] = keccak256(abi.encode(PoolId.unwrap(id), NONCES_SLOT));
        return uint256(hook.extsload(slots)[0]);
    }

    /// @notice What: the EIP-712 digest a curator signs to move `hook`'s range for pool `id` (domain: name
    ///         "Access0x1V4Hook", version "1", this chain, the hook's address).
    function digest(Access0x1V4Hook hook, PoolId id, int24 tickLower, int24 tickUpper, uint256 n, uint256 deadline)
        external
        view
        returns (bytes32)
    {
        return Access0x1Intents.digest(address(hook), id, tickLower, tickUpper, n, deadline);
    }

    /// @notice What: the liquidity in the hook's range now.
    function liquidity(Access0x1V4Hook hook, PoolId id) public view returns (uint128) {
        Access0x1V4Hook.State memory s = state(hook, id);
        return hook.poolManager()
            .getPositionLiquidity(id, Position.calculatePositionKey(address(hook), s.lower, s.upper, SALT));
    }

    /// @notice What: everything the pool's LPs own at the current pool price (range tokens plus idle claims), without
    ///         the fees not yet collected.
    function holdings(Access0x1V4Hook hook, PoolId id) external view returns (uint256 a0, uint256 a1) {
        (uint160 sqrtP,,,) = hook.poolManager().getSlot0(id);
        return _holdings(hook, id, sqrtP);
    }

    /// @notice What: the pool's value against holding, at the live Chainlink price (reverts NoPrice when stale): 1e18 = exactly what holding would give. The
    ///         performance fee is paid only on rises of this above its high-water mark.
    function ratio(Access0x1V4Hook hook, PoolId id) public view returns (uint256) {
        Access0x1V4Hook.State memory s = state(hook, id);
        uint160 sqrtP = _livePrice(hook, id);
        uint256 hold = CuratorMath.value(s.hold0, s.hold1, sqrtP);
        if (hold == 0) return 0;
        (uint256 a0, uint256 a1) = _holdings(hook, id, sqrtP);
        return FullMath.mulDiv(CuratorMath.value(a0, a1, sqrtP), CuratorMath.ONE, hold);
    }

    /// @notice A curator's record over its pools, every field unit-free so pools of different pairs add up.
    struct Record {
        uint256 pools; // the curator's own pools among those named
        uint256 moves; // range moves in them, by rule and by the curator's signed intent
        uint256 intentMoves; // of which by intent
        uint256 priced; // of the pools, those holding money with a live Chainlink price now (the base of the two below)
        uint256 aboveHold; // of those, the pools whose value is above what holding would be worth now
        uint256 ratioSum; // the sum of their value/hold ratios (1e18 = holding); the average is ratioSum / priced
    }

    error NotIncreasing();
    error NoCurator();

    /// @notice What: `curator`'s record over the pools named: the sum of each pool's own counters, kept by the hook on
    ///         every move. A pool another curator runs (or no pool at all) adds nothing; each pool counts once, because
    ///         the ids must be strictly increasing. The complete list of a curator's pools is the hook's PoolOpened log
    ///         with the curator as its second topic.
    /// @dev Why a read and not a counter in the hook: the hook already writes every move's counters into the pool's
    ///      first slot (no extra write on the swap path), which has 2 bytes to spare (30 of 32 used). Summing at read time costs a move
    ///      nothing. Fees stay per pool (`state`): each is in its own pool's token1.
    function record(Access0x1V4Hook hook, address curator, PoolId[] calldata ids)
        external
        view
        returns (Record memory r)
    {
        if (curator == address(0)) revert NoCurator();
        uint256 last;
        for (uint256 i; i < ids.length; i++) {
            uint256 k = uint256(PoolId.unwrap(ids[i]));
            if (i > 0 && k <= last) revert NotIncreasing();
            last = k;
            if (rules(hook, ids[i]).curator != curator) continue;
            Access0x1V4Hook.State memory s = state(hook, ids[i]);
            r.pools++;
            r.moves += s.moves;
            r.intentMoves += s.intentMoves;
            (bool live,,) = price(hook, ids[i]);
            if (!live) continue;
            uint256 x = ratio(hook, ids[i]);
            if (x == 0) continue; // nothing in it yet: no record to judge
            r.priced++;
            r.ratioSum += x;
            if (x > CuratorMath.ONE) r.aboveHold++;
        }
    }

    /// @notice What: the pool's value in token1 at the live Chainlink price and the capacity it may grow to now.
    function valueAndCap(Access0x1V4Hook hook, PoolId id) external view returns (uint256 v, uint256 cap) {
        Access0x1V4Hook.Rules memory r = rules(hook, id);
        Access0x1V4Hook.State memory s = state(hook, id);
        uint160 sqrtP = _livePrice(hook, id);
        (uint256 a0, uint256 a1) = _holdings(hook, id, sqrtP);
        v = CuratorMath.value(a0, a1, sqrtP);
        uint256 grown = uint256(r.capStart) + hook.CAPACITY_GROWTH() * s.feesValue;
        cap = grown < r.capMax ? grown : r.capMax;
    }

    /// @notice What: what `shares` of the pool cost now, to the wei the hook takes right after a checkpoint: the range part
    ///         rounded up as the PoolManager rounds an add, the idle part rounded up as the hook does. Reverts NoPrice
    ///         when the price is stale, because the hook would. A first deposit (no shares yet) costs nothing but the
    ///         liquidity itself.
    /// @dev Why: a depositor, a zap or a migration must know the two amounts before it sends them; the hook keeps no view
    ///      code. Mirrors Access0x1V4Hook._plan and _addRange. A deposit first collects the range's earned fees into the
    ///      pool's idle tokens and runs the checkpoint (which can mint the curator's fee shares), and a view cannot do
    ///      either, so after any trade this reads the state from before them and is a few parts per million away from
    ///      what the hook takes. It is exact once `hook.checkpoint(key)` has run in the same block, which is what
    ///      Access0x1Deposits and Access0x1Migrate do before they read it; a caller that reads it alone should leave
    ///      that margin in its `max` amounts.
    function cost(Access0x1V4Hook hook, PoolId id, uint256 shares)
        public
        view
        returns (uint256 amount0, uint256 amount1)
    {
        _livePrice(hook, id);
        Access0x1V4Hook.State memory s = state(hook, id);
        uint256 supply = hook.totalSupply(uint256(PoolId.unwrap(id)));
        if (supply == 0) {
            (amount0, amount1) = _rangeCost(hook, id, s, shares);
            return (amount0, amount1);
        }
        uint256 dL = FullMath.mulDiv(shares, liquidity(hook, id), supply);
        (amount0, amount1) = _rangeCost(hook, id, s, dL);
        amount0 += FullMath.mulDivRoundingUp(shares, s.idle0, supply);
        amount1 += FullMath.mulDivRoundingUp(shares, s.idle1, supply);
    }

    /// @notice What: the most shares `amount0` and `amount1` buy now, so that `cost(shares)` fits in both. Zero when the
    ///         pool has shares and one budget is zero while that side is needed, and zero on a pool with no shares when
    ///         the answer would not be more than MIN_SHARES, since the hook refuses a first deposit that small. Like
    ///         `cost`, it is exact after a checkpoint.
    /// @dev Why: a migration brings two amounts, not a share count. The linear per-share cost gives a guess that is off
    ///      by the rounding of one share's cost; a search within a millionth of it makes it exact.
    function sharesFor(Access0x1V4Hook hook, PoolId id, uint256 amount0, uint256 amount1)
        external
        view
        returns (uint256 shares)
    {
        uint256 supply = hook.totalSupply(uint256(PoolId.unwrap(id)));
        if (supply == 0) {
            // The first deposit: shares are liquidity. The pool's price is the Chainlink price it opens at.
            Access0x1V4Hook.State memory s = state(hook, id);
            shares = LiquidityAmounts.getLiquidityForAmounts(
                _livePrice(hook, id),
                TickMath.getSqrtPriceAtTick(s.lower),
                TickMath.getSqrtPriceAtTick(s.upper),
                amount0,
                amount1
            );
            // The hook locks MIN_SHARES of the first deposit for ever and refuses one that is not more than that.
            if (shares <= hook.MIN_SHARES()) return 0;
            return _fits(hook, id, amount0, amount1, shares) ? shares : 0;
        }
        (uint256 c0, uint256 c1) = cost(hook, id, supply);
        uint256 guess = c0 == 0 ? type(uint256).max : FullMath.mulDiv(amount0, supply, c0);
        uint256 by1 = c1 == 0 ? type(uint256).max : FullMath.mulDiv(amount1, supply, c1);
        if (by1 < guess) guess = by1;
        if (guess == type(uint256).max) return 0;
        return _search(hook, id, amount0, amount1, guess);
    }

    /// @dev The largest share count within a millionth of `guess` (plus two) whose cost fits both amounts.
    function _search(Access0x1V4Hook hook, PoolId id, uint256 amount0, uint256 amount1, uint256 guess)
        internal
        view
        returns (uint256 lo)
    {
        uint256 slack = guess / 1e6 + 2;
        lo = guess > slack ? guess - slack : 0;
        uint256 hi = guess + slack;
        if (!_fits(hook, id, amount0, amount1, lo)) lo = 0; // the rounding of tiny amounts: search from nothing
        while (lo < hi) {
            uint256 mid = (lo + hi + 1) / 2;
            if (_fits(hook, id, amount0, amount1, mid)) lo = mid;
            else hi = mid - 1;
        }
    }

    function _fits(Access0x1V4Hook hook, PoolId id, uint256 amount0, uint256 amount1, uint256 shares)
        internal
        view
        returns (bool)
    {
        (uint256 n0, uint256 n1) = cost(hook, id, shares);
        return n0 <= amount0 && n1 <= amount1;
    }

    function _rangeCost(Access0x1V4Hook hook, PoolId id, Access0x1V4Hook.State memory s, uint256 dL)
        internal
        view
        returns (uint256 a0, uint256 a1)
    {
        if (dL == 0) return (0, 0);
        (uint160 sqrtP,,,) = hook.poolManager().getSlot0(id);
        uint160 sqrtA = TickMath.getSqrtPriceAtTick(s.lower);
        uint160 sqrtB = TickMath.getSqrtPriceAtTick(s.upper);
        uint128 l = SafeCast.toUint128(dL);
        if (sqrtP <= sqrtA) {
            a0 = SqrtPriceMath.getAmount0Delta(sqrtA, sqrtB, l, true);
        } else if (sqrtP >= sqrtB) {
            a1 = SqrtPriceMath.getAmount1Delta(sqrtA, sqrtB, l, true);
        } else {
            a0 = SqrtPriceMath.getAmount0Delta(sqrtP, sqrtB, l, true);
            a1 = SqrtPriceMath.getAmount1Delta(sqrtA, sqrtP, l, true);
        }
    }

    function _holdings(Access0x1V4Hook hook, PoolId id, uint160 sqrtP) internal view returns (uint256 a0, uint256 a1) {
        Access0x1V4Hook.State memory s = state(hook, id);
        (a0, a1) = CuratorMath.amountsFor(
            sqrtP, TickMath.getSqrtPriceAtTick(s.lower), TickMath.getSqrtPriceAtTick(s.upper), liquidity(hook, id)
        );
        a0 += s.idle0;
        a1 += s.idle1;
    }

    // ── CoW mode: the waiting orders, from Access0x1CoW's book at its ERC-7201 slot ─────────────

    /// @dev The Book's fields, in order, from Access0x1CoW.BOOK: buckets, epochs, orders, lastOrderId, blockOpen, live,
    ///      held.
    uint256 internal constant BUCKETS = 0;
    uint256 internal constant EPOCHS = 1;
    uint256 internal constant ORDERS = 2;
    uint256 internal constant LAST_ORDER_ID = 3;
    uint256 internal constant HELD = 6;

    /// @dev Access0x1Modes.MODES, the ERC-7201 slot of the mode mapping (PoolId => bool cow).
    bytes32 internal constant MODES = 0xc529c288c10730e8170fef8689af3e815423842dbcf6f20e649ff266b4436600;

    /// @notice What: whether the pool runs in CoW mode (opened by openPoolCow); false for a routed pool. The one hook
    ///         address serves both; the mode is each pool's own, fixed when it was opened.
    function cow(Access0x1V4Hook hook, PoolId id) external view returns (bool) {
        bytes32[] memory slots = new bytes32[](1);
        slots[0] = keccak256(abi.encode(id, MODES));
        return uint256(hook.extsload(slots)[0]) != 0;
    }

    /// @notice What: the hook data that asks a swap to wait in CoW mode: exactly 96 bytes, abi.encode(owner, blocks,
    ///         limitTick). Send the swap with a router minimum of 0: a waiting swap receives nothing now.
    function waitData(address owner, uint256 blocks, int24 limitTick) external pure returns (bytes memory) {
        return abi.encode(owner, blocks, limitTick);
    }

    /// @notice What: the id the next waiting order will get.
    function nextOrderId(Access0x1V4Hook hook) external view returns (uint256) {
        return uint256(_word(hook, _field(LAST_ORDER_ID))) + 1;
    }

    /// @notice What: a waiting order as recorded (owner zero: no such order, or it has left).
    function order(Access0x1V4Hook hook, uint256 orderId) public view returns (Access0x1CoW.Order memory o) {
        bytes32[] memory w = hook.extsload(_run(keccak256(abi.encode(orderId, _field(ORDERS))), 3));
        uint256 a = uint256(w[0]);
        uint256 b = uint256(w[1]);
        // Each field at its offset and width in the packed words: owner, expiry, sellsCurrency0, tick; epoch, deposit.
        // forge-lint: disable-start(unsafe-typecast)
        o.owner = address(uint160(a));
        o.expiry = uint64(a >> 160);
        o.sellsCurrency0 = uint8(a >> 224) != 0;
        o.tick = int24(uint24(a >> 232));
        o.epoch = uint64(b);
        o.deposit = uint128(b >> 64);
        // forge-lint: disable-end(unsafe-typecast)
        o.poolId = PoolId.wrap(w[2]);
    }

    /// @notice What: one epoch of a bucket: what its orders put in, their part unsold, and their proceeds unpaid.
    function epoch(Access0x1V4Hook hook, PoolId id, bool sellsCurrency0, int24 tick, uint64 index)
        public
        view
        returns (Access0x1CoW.Epoch memory e)
    {
        bytes32 slot = keccak256(abi.encode(Access0x1CoW.epochKey(id, sellsCurrency0, tick, index), _field(EPOCHS)));
        bytes32[] memory w = hook.extsload(_run(slot, 2));
        // forge-lint: disable-start(unsafe-typecast)
        e.input = uint128(uint256(w[0]));
        e.remaining = uint128(uint256(w[0]) >> 128);
        e.output = uint128(uint256(w[1]));
        // forge-lint: disable-end(unsafe-typecast)
    }

    /// @notice What: the bucket of one pool, direction and limit tick: its oldest live epoch, its open epoch, and its
    ///         unsold total.
    function bucket(Access0x1V4Hook hook, PoolId id, bool sellsCurrency0, int24 tick)
        public
        view
        returns (Access0x1CoW.Bucket memory b)
    {
        bytes32 inPool = keccak256(abi.encode(PoolId.unwrap(id), _field(BUCKETS)));
        bytes32 inSide = keccak256(abi.encode(sellsCurrency0, inPool));
        uint256 p = uint256(_word(hook, keccak256(abi.encode(tick, inSide))));
        // forge-lint: disable-start(unsafe-typecast)
        b.head = uint64(p);
        b.tail = uint64(p >> 64);
        b.live = uint128(p >> 128);
        // forge-lint: disable-end(unsafe-typecast)
    }

    /// @notice What: the PoolManager claims the hook holds for waiting orders in `currency`, across all its pools. The
    ///         hook's claims in a currency are always its pools' idle amounts plus this.
    function held(Access0x1V4Hook hook, Currency currency) public view returns (uint256) {
        return uint256(_word(hook, keccak256(abi.encode(Currency.unwrap(currency), _field(HELD)))));
    }

    /// @notice What: what an order would be paid if its owner took it back now: its unsold part and its proceeds, each
    ///         its share of its epoch, rounded down (the last one out of an epoch takes the rest).
    function owedTo(Access0x1V4Hook hook, uint256 orderId) external view returns (uint256 unsold, uint256 proceeds) {
        Access0x1CoW.Order memory o = order(hook, orderId);
        if (o.owner == address(0)) return (0, 0);
        Access0x1CoW.Epoch memory e = epoch(hook, o.poolId, o.sellsCurrency0, o.tick, o.epoch);
        unsold = uint256(e.remaining) * o.deposit / e.input;
        proceeds = uint256(e.output) * o.deposit / e.input;
    }

    // ── routed mode: the limit orders, from Access0x1Limits's book at its ERC-7201 slot ─────────

    /// @dev The Book's fields, in order, from Access0x1Limits.BOOK: sides, open, epochs, sizes, live, held, kept, debts.
    uint256 internal constant LIMIT_SIDES = 0;
    uint256 internal constant LIMIT_OPEN = 1;
    uint256 internal constant LIMIT_EPOCHS = 2;
    uint256 internal constant LIMIT_SIZES = 3;
    uint256 internal constant LIMIT_LIVE = 4;
    uint256 internal constant LIMIT_HELD = 5;
    uint256 internal constant LIMIT_KEPT = 6;
    uint256 internal constant LIMIT_DEBTS = 7;

    /// @notice What: a pool's two sides of limit orders: how many buckets hold asks (selling currency0, above the price)
    ///         and bids (selling currency1, below it), and the bounds the fill walks from.
    function limitSides(Access0x1V4Hook hook, PoolId id) public view returns (Access0x1Limits.Side memory s) {
        uint256 p = uint256(_word(hook, keccak256(abi.encode(PoolId.unwrap(id), _limitField(LIMIT_SIDES)))));
        // forge-lint: disable-start(unsafe-typecast)
        s.asks = uint32(p);
        s.bids = uint32(p >> 32);
        s.askFloor = int24(uint24(p >> 64));
        s.bidTop = int24(uint24(p >> 88));
        // forge-lint: disable-end(unsafe-typecast)
    }

    /// @notice What: the epoch a new order in this bucket joins now. Every epoch below it has been filled; `used` is
    ///         false for a bucket no order was ever placed in.
    function limitOpenEpoch(Access0x1V4Hook hook, PoolId id, bool zeroForOne, int24 tickLower)
        public
        view
        returns (uint64 index, bool used)
    {
        bytes32 b = Access0x1Limits.bucketKey(id, zeroForOne, tickLower);
        uint256 stored = uint256(_word(hook, keccak256(abi.encode(b, _limitField(LIMIT_OPEN)))));
        used = stored != 0;
        // forge-lint: disable-next-line(unsafe-typecast)
        if (used) index = uint64(stored - 1);
    }

    /// @notice What: one epoch of a bucket. Open: the liquidity its orders hold in the pool, and the fees it kept.
    ///         Filled: the liquidity still owed a share, and what is left to share: `out` in the currency the orders
    ///         buy, `back` in the one they sell.
    function limitEpoch(Access0x1V4Hook hook, PoolId id, bool zeroForOne, int24 tickLower, uint64 index)
        public
        view
        returns (Access0x1Limits.Epoch memory e)
    {
        bytes32 ek = Access0x1Limits.epochKey(Access0x1Limits.bucketKey(id, zeroForOne, tickLower), index);
        bytes32[] memory w = hook.extsload(_run(keccak256(abi.encode(ek, _limitField(LIMIT_EPOCHS))), 2));
        // forge-lint: disable-start(unsafe-typecast)
        e.liquidity = uint128(uint256(w[0]));
        e.out = uint128(uint256(w[0]) >> 128);
        e.back = uint128(uint256(w[1]));
        // forge-lint: disable-end(unsafe-typecast)
    }

    /// @notice What: an owner's order in one epoch of a bucket, as liquidity (zero: none, or it has left).
    function limitSize(Access0x1V4Hook hook, PoolId id, bool zeroForOne, int24 tickLower, uint64 index, address owner)
        public
        view
        returns (uint128)
    {
        bytes32 ek = Access0x1Limits.epochKey(Access0x1Limits.bucketKey(id, zeroForOne, tickLower), index);
        bytes32 sk = Access0x1Limits.sizeKey(ek, owner);
        return uint128(uint256(_word(hook, keccak256(abi.encode(sk, _limitField(LIMIT_SIZES))))));
    }

    /// @notice What: whether the bucket holds orders waiting to fill (its bit in the side's bitmap).
    function limitLive(Access0x1V4Hook hook, PoolId id, bool zeroForOne, int24 tickLower, int24 tickSpacing)
        public
        view
        returns (bool)
    {
        int24 compressed = tickLower / tickSpacing;
        if (tickLower < 0 && tickLower % tickSpacing != 0) compressed--;
        // The bitmap's word and bit, as TickBitmap.position computes them.
        // forge-lint: disable-start(unsafe-typecast)
        int16 wordPos = int16(compressed >> 8);
        uint8 bitPos = uint8(uint24(compressed) & 0xff);
        // forge-lint: disable-end(unsafe-typecast)
        bytes32 inPool = keccak256(abi.encode(PoolId.unwrap(id), _limitField(LIMIT_LIVE)));
        bytes32 inSide = keccak256(abi.encode(zeroForOne, inPool));
        uint256 word = uint256(_word(hook, keccak256(abi.encode(wordPos, inSide))));
        return (word >> bitPos) & 1 == 1;
    }

    /// @notice What: the PoolManager claims the hook holds for limit orders in `currency`, across all its pools: the
    ///         fees open epochs kept and what filled epochs are owed. The hook's claims in a currency are always its
    ///         pools' idle amounts plus this (and, in CoW mode, `held`).
    function limitHeld(Access0x1V4Hook hook, Currency currency) public view returns (uint256) {
        return uint256(_word(hook, keccak256(abi.encode(Currency.unwrap(currency), _limitField(LIMIT_HELD)))));
    }

    /// @notice What: what `take` pays `owner` now for its order in a filled epoch, in each currency: its share of what
    ///         the epoch has left, rounded down, or all of it for the last order. Nothing for an epoch still open.
    function limitOwed(Access0x1V4Hook hook, PoolId id, bool zeroForOne, int24 tickLower, uint64 index, address owner)
        external
        view
        returns (uint256 amount0, uint256 amount1)
    {
        (uint64 open,) = limitOpenEpoch(hook, id, zeroForOne, tickLower);
        if (index >= open) return (0, 0);
        uint128 size = limitSize(hook, id, zeroForOne, tickLower, index, owner);
        if (size == 0) return (0, 0);
        Access0x1Limits.Epoch memory e = limitEpoch(hook, id, zeroForOne, tickLower, index);
        bytes32 ek = Access0x1Limits.epochKey(Access0x1Limits.bucketKey(id, zeroForOne, tickLower), index);
        bytes32[] memory k = hook.extsload(_run(keccak256(abi.encode(ek, _limitField(LIMIT_KEPT))), 3));
        uint256 d =
            uint256(_word(hook, keccak256(abi.encode(Access0x1Limits.sizeKey(ek, owner), _limitField(LIMIT_DEBTS)))));
        // forge-lint: disable-start(unsafe-typecast)
        uint256 out = _limitPart(e.out, uint128(uint256(k[0])), uint256(k[1]), uint128(d), size, e.liquidity);
        uint256 back =
            _limitPart(e.back, uint128(uint256(k[0]) >> 128), uint256(k[2]), uint128(d >> 128), size, e.liquidity);
        // forge-lint: disable-end(unsafe-typecast)
        (amount0, amount1) = zeroForOne ? (back, out) : (out, back);
    }

    /// @dev Access0x1Limits's `_part`, read-only: one currency of an order's part of a filled epoch.
    function _limitPart(uint128 total, uint128 kept, uint256 acc, uint128 owed, uint128 size, uint128 units)
        internal
        pure
        returns (uint256)
    {
        if (size == units) return total;
        uint256 earned = FullMath.mulDiv(size, acc, 1 << 128);
        uint256 fee = earned > owed ? earned - owed : 0;
        if (fee > kept) fee = kept;
        return FullMath.mulDiv(total - kept, size, units) + fee;
    }

    function _limitField(uint256 n) internal pure returns (bytes32) {
        return bytes32(uint256(Access0x1Limits.BOOK) + n);
    }

    function _field(uint256 n) internal pure returns (bytes32) {
        return bytes32(uint256(Access0x1CoW.BOOK) + n);
    }

    function _word(Access0x1V4Hook hook, bytes32 slot) internal view returns (bytes32) {
        bytes32[] memory slots = new bytes32[](1);
        slots[0] = slot;
        return hook.extsload(slots)[0];
    }

    /// @dev `n` consecutive slots from `base`.
    function _run(bytes32 base, uint256 n) internal pure returns (bytes32[] memory slots) {
        slots = new bytes32[](n);
        for (uint256 i; i < n; i++) {
            slots[i] = bytes32(uint256(base) + i);
        }
    }

    function _livePrice(Access0x1V4Hook hook, PoolId id) internal view returns (uint160 sqrtP) {
        bool live;
        (live, sqrtP,) = price(hook, id);
        if (!live) revert Access0x1Compass.NoPrice();
    }

    /// @dev Seen's third word packs currency1 (20 bytes), spacing, priceTick, vol and goodWidth (3 bytes each).
    function _seen(Access0x1V4Hook hook, PoolId id) internal view returns (int24 tick, uint24 vol) {
        bytes32[] memory slots = new bytes32[](1);
        slots[0] = bytes32(uint256(keccak256(abi.encode(PoolId.unwrap(id), SEEN_SLOT))) + 2);
        uint256 p = uint256(hook.extsload(slots)[0]);
        // forge-lint: disable-start(unsafe-typecast)
        tick = int24(uint24(p >> 184));
        vol = uint24(p >> 208);
        // forge-lint: disable-end(unsafe-typecast)
    }

    /// @dev `n` consecutive slots of a mapping's struct value: keccak256(id . mappingSlot) + i.
    function _slots(PoolId id, uint256 mappingSlot, uint256 n) internal pure returns (bytes32[] memory slots) {
        bytes32 base = keccak256(abi.encode(PoolId.unwrap(id), mappingSlot));
        slots = new bytes32[](n);
        for (uint256 i; i < n; i++) {
            slots[i] = bytes32(uint256(base) + i);
        }
    }
}
