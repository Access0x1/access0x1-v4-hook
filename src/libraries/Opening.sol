// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {IMandate} from "../interfaces/IMandate.sol";
import {ISources} from "../interfaces/IReferencePrice.sol";
import {Store} from "./Store.sol";
import {Gate} from "./Gate.sol";
import {Plugins} from "./Plugins.sol";
import {Compass} from "./Compass.sol";
import {FeeBook} from "./FeeBook.sol";
import {PoolMath} from "./PoolMath.sol";
import {Price} from "./Price.sol";
import {Receipts} from "./Receipts.sol";
import {FeeCurve} from "./FeeCurve.sol";
import {FeeSplit} from "./FeeSplit.sol";

/// @title Opening
/// @notice OPEN (02 section 4): the curator opens a pool with settings that never change, at Chainlink's
///         price, with its first range around that price. Runs by DELEGATECALL from the hook.
library Opening {
    using PoolIdLibrary for PoolKey;

    /// @notice A curator fee is released over at least one day (a fee released at once cannot be clawed back).
    uint256 internal constant MIN_VEST = 1 days;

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

    /// @notice OPEN with lists: the same as `open`, and the pool may name a curator-fee split (M4: the released
    ///         curator fee shared with the listed recipients) and a swap-fee share (M11: `settings.shareBps` of every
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
        if (settings.feeCapBps > FeeBook.MAX_FEE_BPS) revert IMandate.FeeCapTooHigh();
        if (settings.feeCapBps != 0 && settings.vestPeriod < MIN_VEST) revert IMandate.VestTooShort();
        if (settings.maxAge == 0 || settings.maxAge > Price.MAX_PRICE_AGE) revert IMandate.BadMaxAge();
        if (settings.capacity <= PoolMath.LOCKED_SHARES) revert IMandate.BadCapacity();
        Compass.validate(_bounds(settings), key.tickSpacing);
        Receipts.check(settings);
        if (settings.standing > 1) revert IMandate.StandingOff();
        if (settings.shareBps > FeeSplit.MAX_SHARE_BPS) revert IMandate.BadSplit();
        // M10: a named registry must list this curator; M9: a named plug-in must be a contract
        if (settings.registry != address(0) && !Plugins.listed(settings.registry, settings.curator)) {
            revert IMandate.NotListed();
        }
        if (settings.plugin != address(0) && settings.plugin.code.length == 0) revert IMandate.BadPlugin();
        Gate.check(settings);
    }

    /// @notice ADMIT (M8): anyone records an account a LIST pool's root proves.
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
