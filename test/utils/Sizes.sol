// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {Fixture} from "./Fixture.sol";
import {IMandate} from "../../src/interfaces/IMandate.sol";
import {Store} from "../../src/libraries/Store.sol";
import {Range} from "../../src/libraries/Range.sol";
import {Compass} from "../../src/libraries/Compass.sol";

/// Pools of every size, coins of 18, 8 and 6 decimals, opened with the LIVE pools' settings (Ethereum, Base and Unichain
/// read 2026-12-01: 20% curator cap, 1 day vest, maxAge 90,000 s, widths 600..6000, offsetMax 120, capacity 1e30, a
/// changing fee 500..10,000 pips with gap slope 10 and move slope 20 on the AWAY flow, a 10% swap-fee share to three
/// recipients 4500/4500/1000, tick spacing 10, width 1200). Only test code: nothing under src/ is touched.
abstract contract Sizes is Fixture {
    using PoolIdLibrary for PoolKey;

    uint256 constant FUND = 1e38; // under int128's 1.7e38, so no amount trips v4's own casts by funding alone
    uint256 constant LIVE_MAX_AGE = 90_000;
    uint256 constant CAPACITY = 1e30;
    int24 constant WIDTH = 1200;
    uint24 constant FEE_CAP = 10_000;
    uint256 constant Q96 = 2 ** 96;
    uint256 constant KINDS = 5;

    address carol = makeAddr("carol"); // the whale
    address swapper = makeAddr("swapper");
    address shareA = makeAddr("shareA");
    address shareB = makeAddr("shareB");
    address pot = makeAddr("pot");
    uint160 sqrtRef;

    /// The pairs: (decimals, dollars) of coin A and of coin B. The hook sees raw units only, so the decimals and the
    /// price together set how many raw units one unit of liquidity holds of each coin: that is what these cover.
    function _kind(uint256 k)
        internal
        pure
        returns (uint8 dA, uint256 usdA, uint8 dB, uint256 usdB, string memory name)
    {
        k %= KINDS;
        if (k == 0) return (18, 3000, 6, 1, "ETH18/USDC6 at 3000");
        if (k == 1) return (8, 90_000, 6, 1, "BTC8/USDC6 at 90000");
        if (k == 2) return (18, 1, 18, 1, "18/18 at one");
        if (k == 3) return (6, 1, 6, 1, "6/6 at one");
        return (8, 90_000, 18, 3000, "BTC8/ETH18 at 30");
    }

    function _setUpKind(uint256 k) internal {
        _setUpKindCap(k, CAPACITY);
    }

    function _setUpKindCap(uint256 k, uint256 capacity) internal {
        (uint8 dA, uint256 usdA, uint8 dB, uint256 usdB,) = _kind(k);
        MockERC20 a = new MockERC20("A", "A", dA);
        MockERC20 b = new MockERC20("B", "B", dB);
        uint256 num;
        uint256 den;
        // raw token1 per raw token0 = (usd0 / 10^d0) / (usd1 / 10^d1)
        if (address(a) < address(b)) {
            (token0, token1) = (a, b);
            (num, den) = (usdA * 10 ** dB, usdB * 10 ** dA);
        } else {
            (token0, token1) = (b, a);
            (num, den) = (usdB * 10 ** dA, usdA * 10 ** dB);
        }
        sqrtRef = uint160(Math.sqrt(FullMath.mulDiv(num, 1 << 192, den)));
        source.set(sqrtRef, block.timestamp);
        key = _keyWith(LPFeeLibrary.DYNAMIC_FEE_FLAG, 10);
        id = key.toId();
        _openLive(capacity);
        _fundAll(alice);
        _fundAll(bob);
        _fundAll(carol);
        _fundAll(swapper);
    }

    function _liveSettings(uint256 capacity) internal view returns (Store.Settings memory s) {
        s = _settings();
        s.feeCapBps = 2000;
        s.vestPeriod = 1 days;
        s.maxAge = uint32(LIVE_MAX_AGE);
        s.capacity = uint128(capacity);
        (s.feeBase, s.feeCap, s.gapSlope, s.moveSlope, s.flow) = (500, FEE_CAP, 10, 20, 1);
        s.shareBps = 1000;
    }

    function _openLive(uint256 capacity) internal {
        address[] memory to = new address[](3);
        uint16[] memory bps = new uint16[](3);
        (to[0], to[1], to[2]) = (shareA, shareB, pot);
        (bps[0], bps[1], bps[2]) = (4500, 4500, 1000);
        vm.prank(curator);
        hook.openWith(key, _liveSettings(capacity), WIDTH, Store.Lists(new address[](0), new uint16[](0), to, bps));
    }

    function _fundAll(address who) internal {
        token0.mint(who, FUND);
        token1.mint(who, FUND);
        vm.startPrank(who);
        token0.approve(address(hook), type(uint256).max);
        token1.approve(address(hook), type(uint256).max);
        token0.approve(address(router), type(uint256).max);
        token1.approve(address(router), type(uint256).max);
        vm.stopPrank();
    }

    /// The smallest first deposit the hook takes at Chainlink's price: its basket holds 1,000 raw of each coin.
    function _minFirst() internal view returns (uint256 l) {
        int24 refTick = TickMath.getTickAtSqrtPrice(sqrtRef);
        (int24 lo, int24 up) = Compass.centre(refTick, WIDTH, 10);
        (uint256 a0, uint256 a1) = Range.amountsAt(sqrtRef, lo, up, 1e24);
        uint256 l0 = FullMath.mulDivRoundingUp(1000, 1e24, a0);
        uint256 l1 = FullMath.mulDivRoundingUp(1000, 1e24, a1);
        l = (l0 > l1 ? l0 : l1);
        if (l < 1001) l = 1001;
        // step down to the exact least, then up past rounding
        while (l > 1001) {
            (uint256 b0, uint256 b1) = Range.amountsAt(sqrtRef, lo, up, uint128(l - 1));
            if (b0 < 1000 || b1 < 1000) break;
            --l;
        }
        while (true) {
            (uint256 b0, uint256 b1) = Range.amountsAt(sqrtRef, lo, up, uint128(l));
            if (b0 >= 1000 && b1 >= 1000) break;
            ++l;
        }
    }

    /// A value between lo and hi, spread over every order of magnitude between them, with the two ends picked often.
    function _logPick(uint256 seed, uint256 lo, uint256 hi) internal pure returns (uint256 v) {
        if (lo >= hi) return lo;
        uint256 span;
        for (uint256 r = hi / lo; r >= 10; r /= 10) ++span;
        uint256 pick = (seed >> 80) % 16;
        if (pick == 0) return lo;
        if (pick == 1) return hi;
        v = lo * 10 ** (seed % (span + 1));
        v += FullMath.mulDiv(v, (seed >> 32) % 1000, 100);
        if (v > hi) v = hi;
    }

    // ---- reading the pool ----

    /// What the pool holds for its holders at its own price: the range plus idle, and what ONE unit of liquidity holds
    /// (rounded up) -- the rounding bound of a payout in raw units.
    function _holdings() internal view returns (uint256 t0, uint256 t1, uint256 per0, uint256 per1) {
        Store.Book memory b = hook.bookOf(id);
        (uint160 spot,) = _poolPrice();
        (t0, t1) = Range.amountsAt(spot, b.lower, b.upper, _rangeLiquidity());
        t0 += b.idle0;
        t1 += b.idle1;
        (per0, per1) = Range.amountsAt(spot, b.lower, b.upper, 1);
        per0 += 1;
        per1 += 1;
    }

    /// The range alone at the pool's price: all a swap can take out of the hook's liquidity.
    function _inRange() internal view returns (uint256 r0, uint256 r1) {
        Store.Book memory b = hook.bookOf(id);
        (uint160 spot,) = _poolPrice();
        (r0, r1) = Range.amountsAt(spot, b.lower, b.upper, _rangeLiquidity());
    }

    /// The range's fees not yet collected (v4's fee growth inside the range since the position last looked).
    function _uncollected() internal view returns (uint256 f0, uint256 f1) {
        Store.Book memory b = hook.bookOf(id);
        bytes32 pos = keccak256(abi.encodePacked(address(hook), b.lower, b.upper, bytes32(0)));
        (uint128 l, uint256 last0, uint256 last1) = StateLibrary.getPositionInfo(manager, id, pos);
        (uint256 in0, uint256 in1) = StateLibrary.getFeeGrowthInside(manager, id, b.lower, b.upper);
        unchecked {
            f0 = FullMath.mulDiv(in0 - last0, l, 1 << 128);
            f1 = FullMath.mulDiv(in1 - last1, l, 1 << 128);
        }
    }

    function _owedAll() internal view returns (uint256 o0, uint256 o1) {
        address[3] memory to = [shareA, shareB, pot];
        for (uint256 i; i < 3; ++i) {
            (uint256 a0, uint256 a1) = hook.owedOf(id, to[i]);
            o0 += a0;
            o1 += a1;
        }
    }

    /// The hook's claims at the PoolManager cover the providers' idle and everything owed to the share list.
    function _assertSolvent() internal view {
        Store.Book memory b = hook.bookOf(id);
        (uint256 o0, uint256 o1) = _owedAll();
        assertGe(manager.balanceOf(address(hook), key.currency0.toId()), uint256(b.idle0) + o0, "claims0 < idle0 + owed0");
        assertGe(manager.balanceOf(address(hook), key.currency1.toId()), uint256(b.idle1) + o1, "claims1 < idle1 + owed1");
    }

    // ---- acting ----

    /// The hook's own named refusals of a size, a price or a balance. Anything else is a finding.
    function _named(bytes memory why) internal pure returns (bool) {
        if (why.length < 4) return false;
        bytes4 s = bytes4(why);
        return s == IMandate.OverCapacity.selector || s == IMandate.NothingPaid.selector
            || s == IMandate.Slippage.selector || s == IMandate.PoolPriceOff.selector
            || s == IMandate.BadFirstDeposit.selector || s == IMandate.InsufficientBalance.selector
            || s == IMandate.NoPrice.selector;
    }

    function _tryJoin(address who, uint256 shares) internal returns (bool ok, uint256 p0, uint256 p1, bytes4 why) {
        vm.prank(who);
        try hook.join(key, shares, type(uint256).max, type(uint256).max, who, block.timestamp) returns (
            uint256 a, uint256 b
        ) {
            return (true, a, b, bytes4(0));
        } catch (bytes memory reason) {
            assertTrue(_named(reason), "join refused with an unnamed revert");
            return (false, 0, 0, bytes4(reason));
        }
    }

    /// Collects the fees and settles the curator (needs a live price), so a payout can be checked against the book.
    function _settleNow() internal {
        hook.settle(key);
    }

    /// An exit, checked: it never reverts for shares the caller holds, it pays no more than its share of what the
    /// pool holds (+2 raw), and no less than that share less one unit of liquidity's worth (+3 raw). Call it with no
    /// fee left uncollected (after `_settleNow`, or right after another exit in the same block and no swap since).
    function _exitChecked(address who, uint256 shares) internal returns (uint256 o0, uint256 o1) {
        uint256[4] memory e; // expected0, expected1, per0, per1
        {
            (uint256 t0, uint256 t1, uint256 per0, uint256 per1) = _holdings();
            uint256 supply = _supply();
            e = [FullMath.mulDiv(t0, shares, supply), FullMath.mulDiv(t1, shares, supply), per0, per1];
        }
        vm.prank(who);
        (o0, o1) = hook.exit(key, shares, 0, 0, who, block.timestamp);
        assertLe(o0, e[0] + 2, "exit paid more than its share of token0");
        assertLe(o1, e[1] + 2, "exit paid more than its share of token1");
        assertGe(o0 + e[2] + 3, e[0], "exit paid less than its share of token0");
        assertGe(o1 + e[3] + 3, e[1], "exit paid less than its share of token1");
    }

    function _exitAllChecked(address who) internal returns (uint256 o0, uint256 o1) {
        uint256 bal = _shares(who);
        if (bal != 0) return _exitChecked(who, bal);
    }

    /// A swap through an ordinary router, exact in or exact out, to the price limit given (0 = to the end of the ticks).
    /// Returns what the swapper paid and got, and the fee v4 charged (from the PoolManager's Swap event).
    function _swapAny(address who, bool zeroForOne, bool exactOut, uint256 amount, uint160 limit)
        internal
        returns (uint256 paid, uint256 got, uint24 fee)
    {
        if (limit == 0) limit = zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1;
        {
            // v4's own refusal (PriceLimitAlreadyExceeded) when the pool already sits at the limit: nothing to trade
            (uint160 spot,) = _poolPrice();
            if (zeroForOne ? spot <= limit : spot >= limit) return (0, 0, 0);
        }
        vm.recordLogs();
        vm.prank(who);
        BalanceDelta d = router.swap(
            key,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: exactOut ? int256(amount) : -int256(amount),
                sqrtPriceLimitX96: limit
            }),
            _plain(),
            ""
        );
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(manager) && logs[i].topics[0] == IPoolManager.Swap.selector) {
                (,,,,, fee) = abi.decode(logs[i].data, (int128, int128, uint160, uint128, int24, uint24));
            }
        }
        (int128 d0, int128 d1) = (d.amount0(), d.amount1());
        if (zeroForOne) {
            paid = d0 < 0 ? uint256(uint128(-d0)) : 0;
            got = d1 > 0 ? uint256(uint128(d1)) : 0;
            assertGe(d1, 0, "a zeroForOne swap took token1");
            assertLe(d0, 0, "a zeroForOne swap paid token0");
        } else {
            paid = d1 < 0 ? uint256(uint128(-d1)) : 0;
            got = d0 > 0 ? uint256(uint128(d0)) : 0;
            assertGe(d0, 0, "a oneForZero swap took token0");
            assertLe(d1, 0, "a oneForZero swap paid token1");
        }
    }

    /// A swap, checked: the fee never exceeds the cap, it never gives out more than the range held of that coin, and
    /// it never pays a better price than the pool's price before it (the swapper never gains a raw unit).
    function _swapChecked(address who, bool zeroForOne, bool exactOut, uint256 amount, uint160 limit)
        internal
        returns (uint256 paid, uint256 got, uint24 fee)
    {
        (uint160 before,) = _poolPrice();
        {
            // the first swap of a block in a floating pool may first set the pool's price to Chainlink's (the hook's own
            // swap through no liquidity, Curation's rule): the swapper then trades from there. Bound by the better one.
            (uint160 ref,) = source.price(key.currency0, key.currency1);
            if (zeroForOne ? ref > before : ref < before) before = ref;
        }
        // the first swap of a block may re-place the range with idle in it first (the hook's rule): range + idle bounds it
        (uint256 r0, uint256 r1,,) = _holdings();
        {
            (uint256 f0, uint256 f1) = _uncollected();
            (r0, r1) = (r0 + f0, r1 + f1);
        }
        (paid, got, fee) = _swapAny(who, zeroForOne, exactOut, amount, limit);
        assertLe(fee, FEE_CAP, "fee above the 1% cap");
        if (exactOut) assertLe(got, amount, "exact out gave more than asked");
        else assertLe(paid, amount, "exact in took more than given");
        if (zeroForOne) {
            assertLe(got, r1 + 1, "swap gave more token1 than the range and idle held");
            uint256 worth = FullMath.mulDivRoundingUp(FullMath.mulDivRoundingUp(paid, before, Q96), before, Q96);
            assertLe(got, worth, "swap paid more token1 than token0 in was worth at the price before");
        } else {
            assertLe(got, r0 + 1, "swap gave more token0 than the range and idle held");
            uint256 worth = FullMath.mulDivRoundingUp(FullMath.mulDivRoundingUp(paid, Q96, before), Q96, before);
            assertLe(got, worth, "swap paid more token0 than token1 in was worth at the price before");
        }
    }

    function _value(uint256 a0, uint256 a1) internal view returns (uint256) {
        (uint160 ref,) = source.price(key.currency0, key.currency1);
        return FullMath.mulDiv(FullMath.mulDiv(a0, ref, Q96), ref, Q96) + a1;
    }

    function _refTick() internal view returns (int24) {
        (uint160 ref,) = source.price(key.currency0, key.currency1);
        return TickMath.getTickAtSqrtPrice(ref);
    }

    function _clampTick(int256 t) internal pure returns (int24) {
        int256 lo = TickMath.MIN_TICK + 6000;
        int256 hi = TickMath.MAX_TICK - 6000;
        if (t < lo) t = lo;
        if (t > hi) t = hi;
        return int24(t);
    }
}
