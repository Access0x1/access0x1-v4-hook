// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IReferencePrice} from "./interfaces/IReferencePrice.sol";
import {CuratorMath} from "./CuratorMath.sol";
import {ExactRead} from "./ExactRead.sol";
import {IStrategy, IStrategyRegistry} from "./IStrategy.sol";

/// @title Access0x1Compass
/// @notice Where each pool's range should be: the Chainlink price (the only price the hook uses), its volatility, the
///         pool's strategy, and every answer held to the pool's bounds.
/// @dev A linked library: deployed once, no state, no owner. Access0x1V4Hook calls it by DELEGATECALL, so every read and
///      write below is on the hook's own storage, passed in as storage pointers. Its code is outside the hook only to keep
///      the hook under the 24,576-byte limit; what it decides is part of the hook.
library Access0x1Compass {
    /// @notice Gas a strategy may use; past it the pool keeps the last good answer.
    uint256 public constant STRATEGY_GAS = 100_000;
    /// @notice Gas the registry may use (one storage read).
    uint256 public constant READ_GAS = 60_000;
    /// @notice Gas the price source may use. Measured cold, every pair of every list the deploy kit sends to, against
    ///         live Chainlink feeds (test/fork/PriceReadGas.fork.t.sol, 2026-11-05): Unichain mainnet 65,807 at most (its
    ///         sequencer uptime feed and two feeds behind their proxies), the testnets 49,523. 60,000 left no ETH/USDC
    ///         pool able to open on Unichain mainnet. Fixed for the hook's life, so it holds four times the worst:
    ///         Chainlink can point a feed's proxy at a new aggregator, and a network upgrade can reprice cold reads.
    uint256 public constant PRICE_GAS = 300_000;

    /// @notice A pool's bounds, fixed when it opens.
    struct Bounds {
        address strategy; // 0 = full range
        address registry; // 0 = any strategy; else the strategy must stay listed or the pool is close-only
        uint24 wMin; // half-width bounds in ticks, multiples of the spacing
        uint24 wMax;
        uint24 oMax; // largest offset of the range's middle from the centre; < wMin
        uint24 maxAge; // seconds: an older price is no price (uint24, up to 194 days, so Bounds fits 2 slots, not 3)
    }

    /// @notice What the pool has seen.
    struct Seen {
        bytes32 strategyCodeHash; // strategy.codehash at opening; a strategy whose code changes is ignored
        Currency currency0;
        Currency currency1;
        int24 spacing;
        int24 priceTick; // the price's tick at the last re-centre
        uint24 vol; // moving average of how far the price moved between re-centres, in ticks
        uint24 goodWidth; // the strategy's last good answer, clamped
        int24 goodOffset;
        bool hasGood;
    }

    error BadBounds();
    error StrategyNotListed();
    error NoPrice();

    /// @notice What: record a new pool's bounds and read its opening price. Reverts NoPrice when the price is not live:
    ///         a pool never opens at a price anyone chose.
    function open(
        Bounds storage b,
        Seen storage s,
        Bounds calldata nb,
        Currency c0,
        Currency c1,
        int24 spacing,
        IReferencePrice ref
    ) public returns (uint160 sqrtP, int24 tick) {
        // A PoolKey's tick spacing is at least 1, so it fits uint24 exactly.
        // forge-lint: disable-next-line(unsafe-typecast)
        uint24 sp = uint24(spacing);
        if (
            nb.maxAge == 0 || nb.wMin == 0 || nb.wMin > nb.wMax || nb.wMin % sp != 0 || nb.wMax % sp != 0
                || nb.oMax >= nb.wMin
                // MAX_TICK is positive, so the cast is exact.
                // forge-lint: disable-next-line(unsafe-typecast)
                || nb.wMax > uint24(TickMath.MAX_TICK)
        ) {
            revert BadBounds();
        }
        if (nb.registry != address(0) && !_listed(nb.registry, nb.strategy)) revert StrategyNotListed();
        b.strategy = nb.strategy;
        b.registry = nb.registry;
        b.wMin = nb.wMin;
        b.wMax = nb.wMax;
        b.oMax = nb.oMax;
        b.maxAge = nb.maxAge;
        s.strategyCodeHash = nb.strategy.codehash;
        s.currency0 = c0;
        s.currency1 = c1;
        s.spacing = spacing;
        bool ok;
        (ok, sqrtP, tick) = price(b, s, ref);
        if (!ok) revert NoPrice();
        s.priceTick = tick;
    }

    /// @notice What: the pool's price from its source: live only when it answers exactly, is inside the protocol's price
    ///         range, and is no older than the pool's maxAge. There is no other price: when it is not live, `ok` is false.
    function price(Bounds storage b, Seen storage s, IReferencePrice ref)
        public
        view
        returns (bool ok, uint160 sqrtP, int24 tick)
    {
        bytes memory ret;
        (ok, ret) = ExactRead.call(
            address(ref), PRICE_GAS, abi.encodeCall(IReferencePrice.referencePrice, (s.currency0, s.currency1)), 64
        );
        if (ok) {
            (uint256 p, uint256 updatedAt) = abi.decode(ret, (uint256, uint256));
            (ok, sqrtP) = live(p, updatedAt, b.maxAge);
            if (ok) tick = TickMath.getTickAtSqrtPrice(sqrtP);
        }
    }

    /// @notice What: whether an answer (sqrt price, time) is a live price for a pool with `maxAge`.
    function live(uint256 p, uint256 updatedAt, uint24 maxAge) internal view returns (bool ok, uint160 sqrtP) {
        ok = p >= TickMath.MIN_SQRT_PRICE && p < TickMath.MAX_SQRT_PRICE && updatedAt <= block.timestamp
            && block.timestamp - updatedAt <= maxAge;
        // p is inside the sqrt price bounds when ok, so it fits in uint160.
        // forge-lint: disable-next-line(unsafe-typecast)
        if (ok) sqrtP = uint160(p);
    }

    /// @notice What: record the live price's tick and move the volatility average 1/8 of the way to how far the price
    ///         moved since the last re-centre.
    function observe(Seen storage s, int24 tick) public {
        uint256 v = (uint256(s.vol) * 7 + CuratorMath.gap(tick, s.priceTick)) / 8;
        s.priceTick = tick;
        // Checked against the uint24 maximum on the same line.
        // forge-lint: disable-next-line(unsafe-typecast)
        s.vol = v > type(uint24).max ? type(uint24).max : uint24(v);
    }

    /// @notice What: the range the rule places now: the strategy's answer clamped to the bounds; its last good answer if
    ///         it misbehaves; full range when the pool is close-only or has never had a good answer.
    function ruleRange(Bounds storage b, Seen storage s, PoolId id, int24 centre, int24 spot)
        public
        returns (int24 lower, int24 upper)
    {
        if (_closeOnly(b) || b.strategy == address(0)) return CuratorMath.usableTicks(s.spacing);
        if (b.strategy.codehash == s.strategyCodeHash) {
            (bool ok, uint256 w, int256 o) = _ask(s, b.strategy, id, centre, spot);
            if (ok && w <= type(uint24).max && o >= type(int24).min && o <= type(int24).max) {
                // The range checks above make the narrowing casts exact.
                // forge-lint: disable-next-line(unsafe-typecast)
                s.goodWidth = CuratorMath.clamp(uint24(w), b.wMin, b.wMax);
                // forge-lint: disable-next-line(unsafe-typecast)
                s.goodOffset = CuratorMath.clampSigned(int24(o), b.oMax);
                s.hasGood = true;
            }
        }
        if (!s.hasGood) return CuratorMath.usableTicks(s.spacing);
        return CuratorMath.place(centre, s.goodWidth, s.goodOffset, s.spacing);
    }

    /// @notice What: whether a curator's range is one the pool's bounds allow now.
    function allows(Bounds storage b, Seen storage s, int24 centre, int24 lower, int24 upper)
        public
        view
        returns (bool)
    {
        return CuratorMath.inBounds(centre, lower, upper, s.spacing, b.wMin, b.wMax, b.oMax);
    }

    /// @notice What: the tokens `liquidity` holds in [lower, upper) when the pool's price is `sqrtP`, rounded down.
    /// @dev Why: the hook values the LPs' range with it on every deposit, exit and checkpoint; the maths is pure, so it
    ///      lives here and not in the hook's own bytes.
    function holdings(uint160 sqrtP, int24 lower, int24 upper, uint128 liquidity)
        public
        pure
        returns (uint256 a0, uint256 a1)
    {
        return CuratorMath.amountsFor(
            sqrtP, TickMath.getSqrtPriceAtTick(lower), TickMath.getSqrtPriceAtTick(upper), liquidity
        );
    }

    /// @notice What: whether the pool takes no new money (its strategy was removed from its registry).
    function closeOnly(Bounds storage b) public view returns (bool) {
        return _closeOnly(b);
    }

    function _closeOnly(Bounds storage b) internal view returns (bool) {
        return b.registry != address(0) && !_listed(b.registry, b.strategy);
    }

    /// @dev A strategy's answer, read with its gas cap and only when it is exactly (uint256 width, int256 offset).
    function _ask(Seen storage s, address strategy, PoolId id, int24 centre, int24 spot)
        internal
        view
        returns (bool ok, uint256 w, int256 o)
    {
        bytes memory ret;
        (ok, ret) = ExactRead.call(strategy, STRATEGY_GAS, _rangeCall(s, id, centre, spot), 64);
        if (ok) (w, o) = abi.decode(ret, (uint256, int256));
    }

    function _rangeCall(Seen storage s, PoolId id, int24 centre, int24 spot) internal view returns (bytes memory) {
        return abi.encodeCall(IStrategy.range, (id, centre, spot, s.vol, s.spacing));
    }

    /// @dev A registry that reverts or answers badly counts as "not listed": the pool takes no new money, exits stay open.
    function _listed(address registry, address strategy) internal view returns (bool) {
        (bool ok, bytes memory ret) =
            ExactRead.call(registry, READ_GAS, abi.encodeCall(IStrategyRegistry.isListed, (strategy)), 32);
        return ok && abi.decode(ret, (uint256)) == 1;
    }
}
