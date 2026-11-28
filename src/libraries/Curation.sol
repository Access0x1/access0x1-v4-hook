// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {SafeCast} from "@uniswap/v4-core/src/libraries/SafeCast.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IMandate} from "../interfaces/IMandate.sol";
import {Store} from "./Store.sol";
import {FeeBook} from "./FeeBook.sol";
import {Ledger} from "./Ledger.sol";
import {FeeSplit} from "./FeeSplit.sol";
import {Price} from "./Price.sol";
import {Range} from "./Range.sol";
import {Compass} from "./Compass.sol";
import {Intents} from "./Intents.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";

/// @title Curation
/// @notice SETTLE UP: the curator's fee, kept honest. Its own library, so an exit can
///         call it inside a try/catch and nothing in here can ever stop a provider leaving.
///         Runs by DELEGATECALL from the hook. Unreleased fee shares are held by the hook itself.
library Curation {
    using PoolIdLibrary for PoolKey;

    uint8 internal constant SETTLE = 3;
    uint8 internal constant STEER = 4;
    /// @dev 12: CLAIM SHARE; Money's unlock callback matches it before its action ranges, as it does ORDER
    uint8 internal constant CLAIM = 12;

    struct Signed {
        PoolKey key;
        int24 width;
        address sender;
        uint256 deadline;
        bytes signature;
    }

    /// @notice SETTLE UP as a verb: anyone, any time. Needs a live Chainlink price.
    function settleUp(IPoolManager manager, PoolKey calldata key) external {
        manager.unlock(abi.encode(SETTLE, abi.encode(key)));
    }

    /// @notice STEER B: anyone may send a WIDTH the curator (an account, or a Safe by ERC-1271) signed; the hook places
    ///         it by what the pool holds (plan 16, D2). Where the range sits is nobody's choice.
    function steer(
        IPoolManager manager,
        PoolKey calldata key,
        int24 width,
        address sender,
        uint256 deadline,
        bytes calldata signature
    ) external {
        // audit A6: a width signed for one sender (a relay the curator trusts) cannot be sent by anyone else
        if (sender != address(0) && sender != msg.sender) revert IMandate.NotSender();
        manager.unlock(abi.encode(STEER, abi.encode(Signed(key, width, sender, deadline, signature))));
    }

    /// @notice CLAIM SHARE: the caller takes what the pool's swap-fee share has credited it, in both currencies.
    function claimShare(IPoolManager manager, PoolKey calldata key) external returns (uint256 amount0, uint256 amount1) {
        bytes memory answer = manager.unlock(abi.encode(CLAIM, abi.encode(key, msg.sender)));
        return abi.decode(answer, (uint256, uint256));
    }

    /// @notice The unlock callback of `claimShare`. Zero first, then burn the hook's claims and pay the caller (native ETH by the PoolManager's call).
    function onClaim(IPoolManager manager, bytes memory args) external returns (bytes memory) {
        (PoolKey memory key, address recipient) = abi.decode(args, (PoolKey, address));
        PoolId id = key.toId();
        Store.Owed storage o = Store.store().owed[id][recipient];
        uint256 amount0 = o.amount0;
        uint256 amount1 = o.amount1;
        if (amount0 == 0 && amount1 == 0) revert IMandate.NothingPaid();
        o.amount0 = 0;
        o.amount1 = 0;
        Range.unpark(manager, key.currency0, amount0);
        Range.unpark(manager, key.currency1, amount1);
        if (amount0 != 0) manager.take(key.currency0, recipient, amount0);
        if (amount1 != 0) manager.take(key.currency1, recipient, amount1);
        emit IMandate.ShareClaimed(id, recipient, amount0, amount1);
        return abi.encode(amount0, amount1);
    }

    /// @notice The unlock callback of `settleUp` and `steer`.
    function onUnlock(IPoolManager manager, uint8 action, bytes memory args) external {
        if (action == STEER) return _steer(manager, abi.decode(args, (Signed)));
        PoolKey memory key = abi.decode(args, (PoolKey));
        PoolId id = key.toId();
        Store.Layout storage s = Store.store();
        Store.Settings storage set = s.settings[id];
        if (set.curator == address(0)) revert IMandate.UnknownPool();
        (bool live, uint160 sqrtRefX96) = Price.read(set.source, key.currency0, key.currency1, set.maxAge);
        if (!live) revert IMandate.NoPrice();
        Range.collect(manager, key, id, s.book[id]);
        settle(manager, id, sqrtRefX96);
    }

    /// @notice CLAWBACK, VEST, FEE, in that order, at Chainlink's price. Fees must be collected first.
    /// @return ratio the pool's value ratio, which this call settled at
    function settle(IPoolManager manager, PoolId id, uint160 sqrtRefX96) public returns (uint256 ratio) {
        Store.Layout storage s = Store.store();
        Store.Book storage book = s.book[id];
        Store.Settings storage set = s.settings[id];
        ratio = Range.ratio(manager, id, book, sqrtRefX96);
        uint256 shareId = uint256(PoolId.unwrap(id));
        FeeBook.Marks memory marks = book.marks;
        (uint256 burned, uint256 released, uint256 minted) =
            FeeBook.settle(marks, ratio, s.totalSupply[shareId], set.feeCapBps, block.timestamp, set.vestPeriod);
        book.marks = marks;
        address escrow = address(this);
        if (burned != 0) {
            Ledger.burn(escrow, escrow, shareId, burned);
            emit IMandate.Clawback(id, burned, ratio);
        }
        if (released != 0) _release(id, shareId, set.curator, released);
        if (minted != 0) {
            Ledger.mint(escrow, escrow, shareId, minted);
            emit IMandate.CuratorFee(id, minted, ratio);
        }
    }

    /// @dev Pays a released fee: the listed recipients get their basis points of it, the curator the rest (FeeSplit).
    function _release(PoolId id, uint256 shareId, address curator, uint256 released) private {
        address escrow = address(this);
        Store.Split storage split = Store.store().splits[id];
        (uint256[] memory parts, uint256 rest) = FeeSplit.divide(released, split.bps);
        for (uint256 i; i < parts.length; ++i) {
            if (parts[i] == 0) continue;
            Ledger.transfer(escrow, split.to[i], shareId, parts[i]);
            emit IMandate.Vested(id, split.to[i], parts[i]);
        }
        if (rest != 0) {
            Ledger.transfer(escrow, curator, shareId, rest);
            emit IMandate.Vested(id, curator, rest);
        }
    }

    /// @notice Carries the marks across a JOIN or an exit: the ratio moved from `before` to now only by
    ///         rounding, and rounding must never turn into a fee or a clawback.
    function carry(IPoolManager manager, PoolId id, uint160 sqrtRefX96, uint256 before) external {
        Store.Book storage book = Store.store().book[id];
        uint256 nowRatio = Range.ratio(manager, id, book, sqrtRefX96);
        if (nowRatio == before || before == 0) return;
        book.marks.hwm = FullMath.mulDivRoundingUp(book.marks.hwm, nowRatio, before);
        book.marks.clawTop = FullMath.mulDivRoundingUp(book.marks.clawTop, nowRatio, before);
        book.marks.clawBase = FullMath.mulDivRoundingUp(book.marks.clawBase, nowRatio, before);
    }

    // ---- STEER ----

    /// @dev NEEDS, in order: deadline, one move per block, the curator's signature over this hook, chain, pool, width
    ///      and the pool's current nonce, the width inside the bounds, a live price. DOES: collect, SETTLE UP, move
    ///      (plan 16, D2: take out, a floating price set to Chainlink's, the price check, placement by the holdings).
    function _steer(IPoolManager manager, Signed memory c) private {
        PoolId id = c.key.toId();
        Store.Layout storage s = Store.store();
        Store.Settings storage set = s.settings[id];
        Store.Book storage book = s.book[id];
        if (set.curator == address(0)) revert IMandate.UnknownPool();
        if (block.timestamp > c.deadline) revert IMandate.Expired();
        if (book.movedBlock == block.number) revert IMandate.AlreadyMoved();
        bytes32 digest = Intents.digest(address(this), id, c.width, c.sender, book.nonce, c.deadline);
        if (!SignatureChecker.isValidSignatureNow(set.curator, digest, c.signature)) revert IMandate.BadSignature();
        book.nonce += 1; // a signed width is used once
        Compass.Bounds memory bounds = Compass.Bounds(set.widthMin, set.widthMax, set.offsetMax);
        if (!Compass.widthAllowed(bounds, c.width, c.key.tickSpacing)) revert IMandate.OutOfBounds();
        _signedMove(manager, c.key, id, set, book, c.width);
    }

    /// @dev The move of a signed width: collect, SETTLE UP, then the move's four steps (a pool holding one coin skips
    ///      steps 2 and 3, fix round D11; one coin means the other is worth under a grid step, D11a).
    function _signedMove(
        IPoolManager manager,
        PoolKey memory key,
        PoolId id,
        Store.Settings storage set,
        Store.Book storage book,
        int24 width
    ) private {
        uint160 sqrtRefX96 = _live(key, set);
        Range.collect(manager, key, id, book);
        settle(manager, id, sqrtRefX96);
        (uint256 total0, uint256 total1, bool wasIn) = _takeOut(manager, id, key, book);
        uint8 coin = _coin(manager, id, width, key.tickSpacing, total0, total1, sqrtRefX96);
        if (coin == 0) {
            // no swap asks a signed move, so no limit binds the reset
            if (!wasIn) _reset(manager, key, id, sqrtRefX96, false, type(uint160).max);
            _near(manager, id, sqrtRefX96, _moveGap(key.fee, set)); // a signed move: the pool's price near Chainlink's
        }
        (int24 lower, int24 upper) = _place(manager, key, id, book, width, total0, total1, sqrtRefX96, coin);
        emit IMandate.Moved(id, lower, upper, true);
    }

    /// @notice STEER A, the rule (plan 16, D2): called inside a swap's callback on the first swap of a block, in a try,
    ///         so any revert in here only means the swap goes on with the old range. The rule is DUE only when the range
    ///         is a grid step or more away from the tick it looks at: Chainlink's when the pool FLOATS (its price is
    ///         outside the hook's range and the PoolManager holds no liquidity at it, so the price is nobody's), the
    ///         pool's own otherwise. Inside the range the range already holds everything and is left alone; a range
    ///         next to that tick (ending at its grid tick, or starting one spacing above it) is not due; nothing to place
    ///         is never due. A due move keeps the width and places the range by what the pool holds.
    ///         A pool that holds ONE coin (fix round D11; D11a: the other coin, if any, is worth under one grid step's
    ///         worth, D15: both valued at Chainlink's price, Compass.trace) is due only when its range is not where that coin's placement
    ///         puts it: next to the nearer of the pool's price and Chainlink's, on that coin's side of both. Its move sets
    ///         no price and asks for no gap: a stranger's dust (a limit order, an outside position) cannot stop it.
    /// @return moved false when the rule was not due (the range is left alone)
    /// @param zeroForOne the direction of the swap that asks the rule, and `limit` its price limit: the hook's own swap
    ///        never sets a floating price at or past that limit, which would make v4 refuse the swap
    ///        (PriceLimitAlreadyExceeded); the move is then skipped with PoolPriceOff and the swap goes on
    function recentre(IPoolManager manager, PoolKey calldata key, bool zeroForOne, uint160 limit)
        external
        returns (bool moved)
    {
        PoolId id = key.toId();
        Store.Book storage book = Store.store().book[id];
        uint160 sqrtRefX96;
        {
            bool due;
            (due, sqrtRefX96) = _due(manager, key, id, book, Store.store().settings[id]);
            if (!due) return false;
        }
        (uint256 total0, uint256 total1, bool wasIn) = _takeOut(manager, id, key, book);
        // the width is kept: the book's ticks are unchanged until _place writes them
        uint8 coin = _coin(manager, id, book.upper - book.lower, key.tickSpacing, total0, total1, sqrtRefX96);
        if (coin == 0) {
            if (!wasIn) _reset(manager, key, id, sqrtRefX96, zeroForOne, limit);
            _near(manager, id, sqrtRefX96, _moveGap(key.fee, Store.store().settings[id])); // the rule's move: the pool's price near Chainlink's
        }
        (int24 lower, int24 upper) =
            _place(manager, key, id, book, book.upper - book.lower, total0, total1, sqrtRefX96, coin);
        emit IMandate.Moved(id, lower, upper, false);
        return true;
    }

    /// @dev Whether the rule is due, and Chainlink's price when it is (NoPrice when that price is needed and stale).
    function _due(
        IPoolManager manager,
        PoolKey calldata key,
        PoolId id,
        Store.Book storage book,
        Store.Settings storage set
    ) private view returns (bool due, uint160 sqrtRefX96) {
        (, int24 tick,,) = StateLibrary.getSlot0(manager, id);
        if (tick >= book.lower && tick < book.upper) return (false, 0); // inside the range: never due
        {
            uint128 mine = Range.liquidity(manager, id, book);
            if (book.idle0 == 0 && book.idle1 == 0 && mine == 0) return (false, 0); // nothing to place
            // one coin (D11a: the other is worth under a grid step): its place is fixed by the two prices, so it is due
            // only when the range is not there. A stale price leaves it to the test below (which then needs the price).
            bool live;
            (live, sqrtRefX96) = Price.read(set.source, key.currency0, key.currency1, set.maxAge);
            if (live) {
                (bool one, bool away) = _sideDue(manager, key, id, book, sqrtRefX96);
                if (one) return (away, sqrtRefX96);
            }
        }
        bool floats = StateLibrary.getLiquidity(manager, id) == 0;
        if (floats) {
            sqrtRefX96 = _live(key, set);
            tick = TickMath.getTickAtSqrtPrice(sqrtRefX96);
        }
        int24 grid = Compass.floor(tick, key.tickSpacing);
        if (book.upper >= grid && book.lower <= grid + key.tickSpacing) return (false, 0); // next to the price: not due
        if (!floats) sqrtRefX96 = _live(key, set);
        // a floating price is set to Chainlink's in the move only where the swap that asked may still start (_reset)
        due = true;
    }

    /// @dev The rule for a pool that holds one coin (D11a), counting the range at the pool's price and idle (fees the
    ///      range has not collected are counted by the move itself), valued at Chainlink's price (D15): whether it
    ///      does, and whether its range is away from where Compass.side puts it.
    function _sideDue(
        IPoolManager manager,
        PoolKey calldata key,
        PoolId id,
        Store.Book storage book,
        uint160 sqrtRefX96
    ) private view returns (bool one, bool away) {
        int24 refTick = TickMath.getTickAtSqrtPrice(sqrtRefX96);
        uint8 coin = _traceNow(manager, id, book, refTick, sqrtRefX96, key.tickSpacing);
        if (coin == 0) return (false, false);
        (, int24 tick,,) = StateLibrary.getSlot0(manager, id);
        (int24 lower,) = Compass.side(tick, refTick, book.upper - book.lower, key.tickSpacing, coin == 1);
        return (true, lower != book.lower);
    }

    /// @dev Compass.trace of what the pool holds now with the range in place: the range at the pool's price and idle,
    ///      valued at Chainlink's (D15).
    function _traceNow(
        IPoolManager manager,
        PoolId id,
        Store.Book storage book,
        int24 refTick,
        uint160 sqrtRefX96,
        int24 spacing
    ) private view returns (uint8) {
        (uint160 spot, int24 tick,,) = StateLibrary.getSlot0(manager, id);
        (uint256 t0, uint256 t1) = Range.amountsAt(spot, book.lower, book.upper, Range.liquidity(manager, id, book));
        t0 += book.idle0;
        t1 += book.idle1;
        return Compass.trace(tick, refTick, sqrtRefX96, book.upper - book.lower, spacing, t0, t1);
    }

    /// @dev Whether the pool holds one coin once the range is out (Compass.trace, fix round D11a): 0 both, 1 token1, 2
    ///      token0, measured at Chainlink's price (fix round D15), never the pool's.
    function _coin(
        IPoolManager manager,
        PoolId id,
        int24 width,
        int24 spacing,
        uint256 total0,
        uint256 total1,
        uint160 sqrtRefX96
    ) private view returns (uint8) {
        (, int24 tick,,) = StateLibrary.getSlot0(manager, id);
        return Compass.trace(tick, TickMath.getTickAtSqrtPrice(sqrtRefX96), sqrtRefX96, width, spacing, total0, total1);
    }

    /// @dev Chainlink's price, or NoPrice.
    function _live(PoolKey memory key, Store.Settings storage set) private view returns (uint160 sqrtRefX96) {
        bool live;
        (live, sqrtRefX96) = Price.read(set.source, key.currency0, key.currency1, set.maxAge);
        if (!live) revert IMandate.NoPrice();
    }

    /// @dev A move's step 1. Notes whether the pool was in range and takes the whole range out into idle.
    /// @return total0 everything the pool holds of token0 (range and idle), all of it idle now
    /// @return total1 the same for token1
    /// @return wasIn whether the pool's price was inside a range that held liquidity
    function _takeOut(IPoolManager manager, PoolId id, PoolKey memory key, Store.Book storage book)
        private
        returns (uint256 total0, uint256 total1, bool wasIn)
    {
        (, int24 tick,,) = StateLibrary.getSlot0(manager, id);
        uint128 mine = Range.liquidity(manager, id, book);
        wasIn = mine != 0 && tick >= book.lower && tick < book.upper;
        (uint256 out0, uint256 out1) = Range.remove(manager, key, id, book, mine);
        Range.park(manager, key.currency0, out0);
        Range.park(manager, key.currency1, out1);
        total0 = book.idle0 + out0;
        total1 = book.idle1 + out1;
    }

    /// @dev A move's step 2, for a pool that holds both coins and was NOT in range: when it now floats with a price
    ///      that is not Chainlink's, the hook's own swap sets it there: one unit, its limit at Chainlink's price (v4
    ///      calls none of the hook's callbacks for it). With nothing in the way it takes and gives nothing; any coin
    ///      moved (a limit order in the way) is PoolPriceOff, and the move is undone. Never at or past the limit of the
    ///      swap that asked (`zeroForOne`, `limit`): v4 would then refuse that swap (PriceLimitAlreadyExceeded), so the
    ///      move is skipped with PoolPriceOff and waits for a later swap. A pool that was in range keeps its price:
    ///      that price is the market's. A pool that holds one coin is never reset (D11, D11a).
    function _reset(
        IPoolManager manager,
        PoolKey memory key,
        PoolId id,
        uint160 sqrtRefX96,
        bool zeroForOne,
        uint160 limit
    ) private {
        (uint160 spot,,,) = StateLibrary.getSlot0(manager, id);
        if (spot == sqrtRefX96 || StateLibrary.getLiquidity(manager, id) != 0) return;
        if (zeroForOne ? limit >= sqrtRefX96 : limit <= sqrtRefX96) revert IMandate.PoolPriceOff();
        BalanceDelta moved = manager.swap(
            key, SwapParams({zeroForOne: spot > sqrtRefX96, amountSpecified: -1, sqrtPriceLimitX96: sqrtRefX96}), ""
        );
        if (BalanceDelta.unwrap(moved) != 0) revert IMandate.PoolPriceOff();
    }

    /// @dev D1 (plan 16): how far, in ticks, a move's pool price may be from Chainlink's: the base fee in pips / 50
    ///      (a fee-curve pool: settings.feeBase; a fixed-fee pool: key.fee), twice the base fee in price. A pusher who
    ///      moves the price d below Chainlink's, has the range re-placed k times denser there and trades back gains at
    ///      most x*d*(k-1)/2 and pays at least fee*x*(k+1) in fees: with d <= 2*fee never more than the fees. A join
    ///      is not a move and keeps offsetMax.
    function _moveGap(uint24 fee, Store.Settings storage set) private view returns (int24) {
        return int24((LPFeeLibrary.isDynamicFee(fee) ? set.feeBase : fee) / 50);
    }

    /// @dev A move's step 3: the pool's own price must be within `limit` ticks (moveGap) of Chainlink's. The range is
    ///      placed at the pool's price, so placing it while that price is pushed away would let the pusher trade
    ///      against it.
    function _near(IPoolManager manager, PoolId id, uint160 sqrtRefX96, int24 limit) private view {
        (, int24 spot,,) = StateLibrary.getSlot0(manager, id);
        int256 gap = int256(spot) - TickMath.getTickAtSqrtPrice(sqrtRefX96);
        if (gap < 0) gap = -gap;
        if (gap > limit) revert IMandate.PoolPriceOff();
    }

    /// @dev A move's step 4: places a range of `width` by everything the pool holds, at the pool's price
    ///      (Compass.place), and puts back everything that fits. What stays idle is under a grid step's worth of one
    ///      coin, still owned by the shares. A pool that holds one coin (`coin` 1 token1, 2 token0) is placed on that
    ///      coin's side of both prices (Compass.side, fix round D11); the other coin's trace stays idle (D11a).
    function _place(
        IPoolManager manager,
        PoolKey memory key,
        PoolId id,
        Store.Book storage book,
        int24 width,
        uint256 total0,
        uint256 total1,
        uint160 sqrtRefX96,
        uint8 coin
    ) private returns (int24 lower, int24 upper) {
        (lower, upper) = _where(manager, id, key.tickSpacing, width, total0, total1, sqrtRefX96, coin);
        (uint160 spot,,,) = StateLibrary.getSlot0(manager, id);
        book.lower = lower;
        book.upper = upper;
        book.movedBlock = uint40(block.number);
        // one wei of each is kept back: v4 rounds what a range costs up
        uint128 fits = LiquidityAmounts.getLiquidityForAmounts(
            spot,
            TickMath.getSqrtPriceAtTick(lower),
            TickMath.getSqrtPriceAtTick(upper),
            total0 == 0 ? 0 : total0 - 1,
            total1 == 0 ? 0 : total1 - 1
        );
        (uint256 in0, uint256 in1) = Range.add(manager, key, id, book, fits);
        Range.unpark(manager, key.currency0, in0);
        Range.unpark(manager, key.currency1, in1);
        book.idle0 = SafeCast.toUint128(total0 - in0);
        book.idle1 = SafeCast.toUint128(total1 - in1);
    }

    /// @dev Where a move's range goes: by both coins at the pool's price (Compass.place), or, for a pool that holds one
    ///      coin, on that coin's side of both prices (Compass.side).
    function _where(
        IPoolManager manager,
        PoolId id,
        int24 spacing,
        int24 width,
        uint256 total0,
        uint256 total1,
        uint160 sqrtRefX96,
        uint8 coin
    ) private view returns (int24, int24) {
        (uint160 spot, int24 tick,,) = StateLibrary.getSlot0(manager, id);
        if (coin == 0) return Compass.place(tick, spot, width, spacing, total0, total1);
        return Compass.side(tick, TickMath.getTickAtSqrtPrice(sqrtRefX96), width, spacing, coin == 1);
    }

    /// @notice The pool's value ratio at Chainlink's price, for anyone who values a share.
    /// @dev Counts fees already collected into idle; fees still inside the range are counted at the next
    ///      JOIN, exit or SETTLE UP.
    /// @return live false when the pool is unknown or has no live price (the ratio is then 0)
    function ratioOf(IPoolManager manager, PoolKey calldata key) external view returns (bool live, uint256 ratio) {
        PoolId id = key.toId();
        Store.Settings storage set = Store.store().settings[id];
        if (set.curator == address(0)) return (false, 0);
        uint160 sqrtRefX96;
        (live, sqrtRefX96) = Price.read(set.source, key.currency0, key.currency1, set.maxAge);
        if (live) ratio = Range.ratio(manager, id, Store.store().book[id], sqrtRefX96);
    }
}
