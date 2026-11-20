// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {SafeCast} from "@uniswap/v4-core/src/libraries/SafeCast.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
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
/// @notice SETTLE UP (02 section 4): the curator's fee, kept honest. Its own library, so an exit can
///         call it inside a try/catch and nothing in here can ever stop a provider leaving.
///         Runs by DELEGATECALL from the hook. Unreleased fee shares are held by the hook itself.
library Curation {
    using PoolIdLibrary for PoolKey;

    uint8 internal constant SETTLE = 3;
    uint8 internal constant STEER = 4;
    /// @dev 12: CLAIM SHARE (M11); Money's unlock callback matches it before its action ranges, as it does ORDER
    uint8 internal constant CLAIM = 12;

    struct Signed {
        PoolKey key;
        int24 lower;
        int24 upper;
        address sender;
        uint256 deadline;
        bytes signature;
    }

    /// @notice SETTLE UP as a verb: anyone, any time. Needs a live Chainlink price.
    function settleUp(IPoolManager manager, PoolKey calldata key) external {
        manager.unlock(abi.encode(SETTLE, abi.encode(key)));
    }

    /// @notice STEER B: anyone may send a range the curator (an account, or a Safe by ERC-1271) signed.
    function steer(
        IPoolManager manager,
        PoolKey calldata key,
        int24 lower,
        int24 upper,
        address sender,
        uint256 deadline,
        bytes calldata signature
    ) external {
        // F2 A6: a range signed for one sender (a relay the curator trusts) cannot be sent, and sandwiched, by anyone else
        if (sender != address(0) && sender != msg.sender) revert IMandate.NotSender();
        manager.unlock(abi.encode(STEER, abi.encode(Signed(key, lower, upper, sender, deadline, signature))));
    }

    /// @notice CLAIM SHARE (M11): the caller takes what the pool's swap-fee share has credited it, in both currencies.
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

    /// @dev NEEDS in the order of 02 section 4: deadline, one move per block, the curator's signature over
    ///      this hook, chain, pool, range and the pool's current nonce, a live price with the pool's own price
    ///      near it, the range inside the bounds. DOES: collect, SETTLE UP, move.
    function _steer(IPoolManager manager, Signed memory c) private {
        PoolId id = c.key.toId();
        Store.Layout storage s = Store.store();
        Store.Settings storage set = s.settings[id];
        Store.Book storage book = s.book[id];
        if (set.curator == address(0)) revert IMandate.UnknownPool();
        if (block.timestamp > c.deadline) revert IMandate.Expired();
        if (book.movedBlock == block.number) revert IMandate.AlreadyMoved();
        bytes32 digest = Intents.digest(address(this), id, c.lower, c.upper, c.sender, book.nonce, c.deadline);
        if (!SignatureChecker.isValidSignatureNow(set.curator, digest, c.signature)) revert IMandate.BadSignature();
        book.nonce += 1; // a signed range is used once
        (uint160 sqrtRefX96, int24 refTick) = _reference(manager, c.key, id, set);
        Compass.Bounds memory bounds = Compass.Bounds(set.widthMin, set.widthMax, set.offsetMax);
        if (!Compass.inside(bounds, c.lower, c.upper, refTick, c.key.tickSpacing)) revert IMandate.OutOfBounds();
        Range.collect(manager, c.key, id, book);
        settle(manager, id, sqrtRefX96);
        _move(manager, c.key, id, book, c.lower, c.upper);
        emit IMandate.Moved(id, c.lower, c.upper, true);
    }

    /// @notice STEER A, the rule: centre the range on Chainlink's price, keeping its width, when the range
    ///         in place is no longer inside the bounds around that price. Called inside a swap's callback,
    ///         in a try: any revert in here only means the swap goes on with the old range.
    /// @return moved false when the range in place is still inside the bounds (it is left alone)
    function recentre(IPoolManager manager, PoolKey calldata key) external returns (bool moved) {
        PoolId id = key.toId();
        Store.Layout storage s = Store.store();
        Store.Settings storage set = s.settings[id];
        Store.Book storage book = s.book[id];
        (, int24 refTick) = _reference(manager, key, id, set);
        Compass.Bounds memory bounds = Compass.Bounds(set.widthMin, set.widthMax, set.offsetMax);
        if (Compass.inside(bounds, book.lower, book.upper, refTick, key.tickSpacing)) return false;
        (int24 lower, int24 upper) = Compass.centre(refTick, book.upper - book.lower, key.tickSpacing);
        if (!Compass.inside(bounds, lower, upper, refTick, key.tickSpacing)) revert IMandate.OutOfBounds();
        _move(manager, key, id, book, lower, upper);
        emit IMandate.Moved(id, lower, upper, false);
        return true;
    }

    /// @dev Chainlink's price and tick for a move. Reverts with no live price, and when the pool's own price
    ///      is further from Chainlink's than the pool's offset limit: the range is put back at the pool's
    ///      own price, so moving it while that price is pushed away would let the mover be traded against.
    function _reference(IPoolManager manager, PoolKey memory key, PoolId id, Store.Settings storage set)
        private
        view
        returns (uint160 sqrtRefX96, int24 refTick)
    {
        bool live;
        (live, sqrtRefX96) = Price.read(set.source, key.currency0, key.currency1, set.maxAge);
        if (!live) revert IMandate.NoPrice();
        refTick = TickMath.getTickAtSqrtPrice(sqrtRefX96);
        (, int24 spot,,) = StateLibrary.getSlot0(manager, id);
        int256 gap = int256(spot) - refTick;
        if (gap < 0) gap = -gap;
        if (gap > set.offsetMax) revert IMandate.PoolPriceOff();
    }

    /// @dev Takes the whole range out into idle, moves the ticks, and puts back as much of idle as fits
    ///      the new range at the pool's price. The rest stays idle, still owned by the shares.
    function _move(
        IPoolManager manager,
        PoolKey memory key,
        PoolId id,
        Store.Book storage book,
        int24 lower,
        int24 upper
    ) private {
        (uint256 out0, uint256 out1) = Range.remove(manager, key, id, book, Range.liquidity(manager, id, book));
        Range.park(manager, key.currency0, out0);
        Range.park(manager, key.currency1, out1);
        uint256 idle0 = book.idle0 + out0;
        uint256 idle1 = book.idle1 + out1;
        book.lower = lower;
        book.upper = upper;
        book.movedBlock = uint48(block.number);

        (uint160 spot,,,) = StateLibrary.getSlot0(manager, id);
        // one wei of each is kept back: v4 rounds what a range costs up
        uint128 fits = LiquidityAmounts.getLiquidityForAmounts(
            spot,
            TickMath.getSqrtPriceAtTick(lower),
            TickMath.getSqrtPriceAtTick(upper),
            idle0 == 0 ? 0 : idle0 - 1,
            idle1 == 0 ? 0 : idle1 - 1
        );
        (uint256 in0, uint256 in1) = Range.add(manager, key, id, book, fits);
        Range.unpark(manager, key.currency0, in0);
        Range.unpark(manager, key.currency1, in1);
        book.idle0 = SafeCast.toUint128(idle0 - in0);
        book.idle1 = SafeCast.toUint128(idle1 - in1);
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
