// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {SafeCast} from "@uniswap/v4-core/src/libraries/SafeCast.sol";
import {IMandate} from "../interfaces/IMandate.sol";
import {ISources} from "../interfaces/IReferencePrice.sol";
import {Store} from "./Store.sol";
import {Gate} from "./Gate.sol";
import {Plugins} from "./Plugins.sol";
import {Compass} from "./Compass.sol";
import {FeeBook} from "./FeeBook.sol";
import {PoolMath} from "./PoolMath.sol";
import {Price} from "./Price.sol";
import {Range} from "./Range.sol";
import {Receipts} from "./Receipts.sol";
import {FeeCurve} from "./FeeCurve.sol";
import {FeeSplit} from "./FeeSplit.sol";

/// @title Opening
/// @notice OPEN: the curator opens a pool with settings that never change, at Chainlink's
///         price, with its first range around that price. Runs by DELEGATECALL from the hook.
library Opening {
    using PoolIdLibrary for PoolKey;

    /// @notice A curator fee is released over at least one day (a fee released at once cannot be clawed back).
    uint256 internal constant MIN_VEST = 1 days;
    /// @notice The lowest base fee a pool may open with, in pips (fix round D13): a move's gap is the base fee / 50
    ///         ticks, so under 50 pips it would be 0 and no move could ever go through off Chainlink's exact tick.
    uint24 internal constant MIN_BASE_FEE = 50;

    /// @param manager the PoolManager the hook serves
    /// @param sources the hook's approved list of price sources
    /// @param key the pool; its hook must be this hook
    /// @param settings the pool's settings, for ever
    /// @param width the width of the first range in ticks
    function open(
        IPoolManager manager,
        ISources sources,
        PoolKey calldata key,
        Store.Settings calldata settings,
        int24 width
    ) external returns (PoolId id) {
        // a swap-fee share needs its list: only openWith can name one
        if (settings.shareBps != 0) revert IMandate.BadSplit();
        return _open(manager, sources, key, settings, width);
    }

    /// @notice OPEN with lists: the same as `open`, and the pool may name a curator-fee split (the released
    ///         curator fee shared with the listed recipients) and a swap-fee share (`settings.shareBps` of every
    ///         swap fee, divided among the listed recipients). Both lists are fixed here, for ever.
    function openWith(
        IPoolManager manager,
        ISources sources,
        PoolKey calldata key,
        Store.Settings calldata settings,
        int24 width,
        Store.Lists calldata lists
    ) external returns (PoolId id) {
        if (!FeeSplit.valid(lists.splitTo, lists.splitBps, address(this))) revert IMandate.BadSplit();
        if (!FeeSplit.valid(lists.shareTo, lists.shareBps, address(this))) revert IMandate.BadSplit();
        // a slice needs someone to receive it, and a list needs a slice
        if ((settings.shareBps == 0) != (lists.shareTo.length == 0)) revert IMandate.BadSplit();
        id = _open(manager, sources, key, settings, width);
        Store.Layout storage s = Store.store();
        if (lists.splitTo.length != 0) {
            s.splits[id].to = lists.splitTo;
            s.splits[id].bps = lists.splitBps;
            emit IMandate.SplitSet(id, lists.splitTo, lists.splitBps);
        }
        if (lists.shareTo.length != 0) {
            s.shares[id].to = lists.shareTo;
            s.shares[id].bps = lists.shareBps;
            emit IMandate.ShareSet(id, settings.shareBps, lists.shareTo, lists.shareBps);
        }
    }

    function _open(
        IPoolManager manager,
        ISources sources,
        PoolKey calldata key,
        Store.Settings calldata settings,
        int24 width
    ) private returns (PoolId id) {
        if (address(key.hooks) != address(this)) revert IMandate.WrongHook();
        id = key.toId();
        Store.Layout storage s = Store.store();
        if (s.settings[id].curator != address(0)) revert IMandate.AlreadyOpen();
        if (msg.sender != settings.curator) revert IMandate.NotCurator();
        _check(key, settings);
        if (!sources.isApproved(settings.source)) revert IMandate.SourceNotApproved();

        // nobody chooses the starting price: it is Chainlink's, or the pool does not open
        (bool live, uint160 sqrtPriceX96) = Price.read(settings.source, key.currency0, key.currency1, settings.maxAge);
        if (!live) revert IMandate.NoPrice();
        int24 tick = TickMath.getTickAtSqrtPrice(sqrtPriceX96);
        (int24 lower, int24 upper) = Compass.centre(tick, width, key.tickSpacing);
        if (!Compass.inside(_bounds(settings), lower, upper, tick, key.tickSpacing)) revert IMandate.OutOfBounds();

        s.settings[id] = settings;
        Store.Book storage book = s.book[id];
        book.lower = lower;
        book.upper = upper;
        book.marks = FeeBook.fresh();
        book.lastRefTick = tick;

        // v4 does not call a hook's own callbacks, so beforeInitialize (which refuses) is not asked here
        manager.initialize(key, sqrtPriceX96);
        emit IMandate.PoolOpened(id, settings.curator, settings.source, sqrtPriceX96, lower, upper);
    }

    function _check(PoolKey calldata key, Store.Settings calldata settings) private view {
        // a changing-fee pool must bring a valid curve; a fixed-fee pool must bring none
        if (LPFeeLibrary.isDynamicFee(key.fee)) {
            if (!FeeCurve.valid(settings.feeBase, settings.feeCap) || !FeeCurve.validFlow(settings.flow)) {
                revert IMandate.BadCurve();
            }
        } else if (settings.feeBase | settings.feeCap | settings.gapSlope | settings.moveSlope != 0 || settings.flow != 0) {
            revert IMandate.BadCurve();
        }
        // the base fee (a curve's feeBase, or the key's fixed fee) sets the move gap: under 50 pips it would be 0
        if (_baseFee(key.fee, settings.feeBase) < MIN_BASE_FEE) revert IMandate.BadCurve();
        if (settings.feeCapBps > FeeBook.MAX_FEE_BPS) revert IMandate.FeeCapTooHigh();
        if (settings.feeCapBps != 0 && settings.vestPeriod < MIN_VEST) revert IMandate.VestTooShort();
        if (settings.maxAge == 0 || settings.maxAge > Price.MAX_PRICE_AGE) revert IMandate.BadMaxAge();
        if (settings.capacity <= PoolMath.LOCKED_SHARES) revert IMandate.BadCapacity();
        Compass.validate(_bounds(settings), key.tickSpacing);
        Receipts.check(settings);
        if (settings.standing > 1) revert IMandate.StandingOff();
        if (settings.shareBps > FeeSplit.MAX_SHARE_BPS) revert IMandate.BadSplit();
        // a named registry must list this curator; a named plug-in must be a contract
        if (settings.registry != address(0) && !Plugins.listed(settings.registry, settings.curator)) {
            revert IMandate.NotListed();
        }
        if (settings.plugin != address(0) && settings.plugin.code.length == 0) revert IMandate.BadPlugin();
        Gate.check(settings);
    }

    /// @notice The first deposit's opening (plan 16, D3): an EMPTY pool's price follows Chainlink's only when someone
    ///         swaps, and nobody swaps in a pool with no liquidity, so a pool that sat empty while the market moved could
    ///         never be joined. Called by JOIN only while the pool has no shares, before its price is checked: when the
    ///         PoolManager holds no liquidity for the pool, the hook swaps its price onto Chainlink's (a swap of one unit
    ///         that, with nothing in the way, takes and gives nothing; v4 calls no hook callback for the hook's own swap),
    ///         and the empty range is centred on Chainlink's tick, keeping its width.
    ///         It also admits the deposit's size: more than the locked shares, and never dust (the hold basket the
    ///         first deposit will start, at Chainlink's price in the centred range, has at least MIN_HOLD of each coin;
    ///         a basket rounded to nothing in one coin would pay the curator on the price's direction).
    ///         The range's ticks are re-pointed only over no liquidity (fix round D14): a range that holds some (a waiting
    ///         order's fee, idle before anyone joined, that the rule placed) is first taken out into idle, which the
    ///         first deposit then owns and counts in its hold basket; so is a range already centred (fix round S13), or
    ///         the liquidity in it would be counted by the ratio and not by the basket, and pay the curator a fee. Then the pool's tick must be within the move gap of
    ///         Chainlink's (fix round D12: the base fee in pips / 50 ticks; after the hook's own swap it is Chainlink's
    ///         tick), not offsetMax: a stranger's dust liquidity, which stops the swap, cannot price the first deposit.
    /// @dev Reverts PoolPriceOff when the swap met liquidity (a waiting order in the way), or when the pool's price is
    ///      beyond the move gap: then nothing is moved.
    function align(IPoolManager manager, PoolKey calldata key, uint160 sqrtRefX96, uint256 shares) external {
        if (shares <= PoolMath.LOCKED_SHARES || shares > type(uint128).max) revert IMandate.BadFirstDeposit();
        PoolId id = key.toId();
        Store.Book storage book = Store.store().book[id];
        int24 refTick = TickMath.getTickAtSqrtPrice(sqrtRefX96);
        (int24 lower, int24 upper) = Compass.centre(refTick, book.upper - book.lower, key.tickSpacing);
        // whatever the range holds before anyone joined is taken out into idle first, also when the range is already
        // centred (S13, suspicion i): the first deposit's basket then counts it and its ratio starts at exactly one
        _takeOut(manager, key, id, book);
        // the width is kept, so the range moved exactly when its lower tick did; a range already there is left unwritten and unsaid
        if (lower != book.lower) {
            (book.lower, book.upper) = (lower, upper);
            emit IMandate.Moved(id, lower, upper, false);
        }
        (uint160 spot,,,) = StateLibrary.getSlot0(manager, id);
        if (spot != sqrtRefX96 && StateLibrary.getLiquidity(manager, id) == 0) {
            BalanceDelta moved = manager.swap(
                key, SwapParams({zeroForOne: spot > sqrtRefX96, amountSpecified: -1, sqrtPriceLimitX96: sqrtRefX96}), ""
            );
            if (BalanceDelta.unwrap(moved) != 0) revert IMandate.PoolPriceOff();
        }
        {
            (, int24 tick,,) = StateLibrary.getSlot0(manager, id);
            int256 gap = int256(tick) - refTick;
            if (gap < 0) gap = -gap;
            if (gap > int256(uint256(_baseFee(key.fee, Store.store().settings[id].feeBase) / 50))) revert IMandate.PoolPriceOff();
        }
        // the same basket Money._first stores, from the same price, range and shares
        (uint256 hold0, uint256 hold1) = Range.amountsAt(sqrtRefX96, lower, upper, uint128(shares));
        if (hold0 < PoolMath.MIN_HOLD || hold1 < PoolMath.MIN_HOLD) revert IMandate.BadFirstDeposit();
    }

    /// @dev Takes all of the range's liquidity out into idle (D14), so its ticks can be re-pointed over nothing.
    function _takeOut(IPoolManager manager, PoolKey calldata key, PoolId id, Store.Book storage book) private {
        uint128 mine = Range.liquidity(manager, id, book);
        if (mine == 0) return;
        (uint256 out0, uint256 out1) = Range.remove(manager, key, id, book, mine);
        Range.park(manager, key.currency0, out0);
        Range.park(manager, key.currency1, out1);
        book.idle0 += SafeCast.toUint128(out0);
        book.idle1 += SafeCast.toUint128(out1);
    }

    /// @dev The fee a move's gap is counted from, in pips: a curve's feeBase, or the key's fixed fee (as
    ///      Curation._moveGap reads it).
    function _baseFee(uint24 keyFee, uint24 feeBase) private pure returns (uint24) {
        return LPFeeLibrary.isDynamicFee(keyFee) ? feeBase : keyFee;
    }

    /// @notice ADMIT: anyone records an account a LIST pool's root proves.
    function admit(PoolKey calldata key, address account, bytes32[] calldata proof) external {
        Gate.admit(key.toId(), account, proof);
    }

    /// @notice beforeAddLiquidity for liquidity added by anyone but the hook: a gated pool, and a pool whose registry
    ///         no longer lists its curator (close-only), take money only through JOIN. The hook sees only the router
    ///         here, never the person, so no gate can be asked about them.
    function outside(PoolKey calldata key) external view {
        Store.Settings storage set = Store.store().settings[key.toId()];
        if (set.gate != Gate.NONE) revert IMandate.OutsideLiquidity();
        if (set.registry != address(0) && !Plugins.listed(set.registry, set.curator)) revert IMandate.OutsideLiquidity();
    }

    function _bounds(Store.Settings calldata settings) private pure returns (Compass.Bounds memory) {
        return Compass.Bounds(settings.widthMin, settings.widthMax, settings.offsetMax);
    }
}
