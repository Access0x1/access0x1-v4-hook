// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {CuratorMath} from "src/CuratorMath.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {HalmosCompassHarness} from "./CompassHarness.sol";

/// @notice Symbolic proofs (Halmos) of the Compass rules that are pure arithmetic: when a price is live, how the
///         volatility average moves, and the bounds check as the hook reaches it (through the linked library, on storage).
/// @dev Run from the repo root: `halmos --contract CompassBoundsHalmos`.
contract CompassBoundsHalmos is Test {
    HalmosCompassHarness internal h;

    int24 internal constant MAX_SPACING = 32767;

    function setUp() public {
        h = new HalmosCompassHarness();
    }

    // ── live: what counts as a price ───────────────────────────────────────────────────────────

    /// @notice A price is live only if it is inside the protocol's sqrt-price range, not from the future and no older than
    ///         maxAge; when it is live the sqrt price is the answer itself, when it is not the sqrt price is zero. Any
    ///         answer, any clock, any maxAge: the check never reverts.
    function check_live_onlyFreshInRangePrices(uint256 p, uint256 updatedAt, uint24 maxAge, uint256 nowTs) public {
        vm.warp(nowTs);
        bool ok;
        uint160 sqrtP;
        (ok, sqrtP) = Access0x1Compass.live(p, updatedAt, maxAge);
        if (ok) {
            assert(p >= TickMath.MIN_SQRT_PRICE && p < TickMath.MAX_SQRT_PRICE);
            assert(updatedAt <= nowTs);
            assert(nowTs - updatedAt <= maxAge);
            assert(uint256(sqrtP) == p);
        } else {
            assert(sqrtP == 0);
        }
    }

    /// @notice The other direction: a stale, future, zero or out-of-range answer is never live, so valuation stops and
    ///         trading goes on without it.
    function check_live_refusesStaleFutureOutOfRange(uint256 p, uint256 updatedAt, uint24 maxAge, uint256 nowTs)
        public
    {
        vm.warp(nowTs);
        (bool ok,) = Access0x1Compass.live(p, updatedAt, maxAge);
        if (updatedAt > nowTs) assert(!ok);
        if (updatedAt <= nowTs && nowTs - updatedAt > maxAge) assert(!ok);
        if (p < TickMath.MIN_SQRT_PRICE || p >= TickMath.MAX_SQRT_PRICE) assert(!ok);
        // and the exact converse: everything else IS live
        if (
            p >= TickMath.MIN_SQRT_PRICE && p < TickMath.MAX_SQRT_PRICE && updatedAt <= nowTs
                && nowTs - updatedAt <= maxAge
        ) {
            assert(ok);
        }
    }

    // ── observe: the volatility average ────────────────────────────────────────────────────────

    /// @notice For any old average and any two ticks of the price range, the new average is at most the larger of the
    ///         old average and the distance the price moved, never rounds past the uint24 cap, so the clamp in `observe`
    ///         is dead code, and the call never reverts. A stranger moving the price cannot make the average exceed the
    ///         largest move.
    function check_observe_neverAboveLargestMove(uint24 oldVol, int24 oldTick, int24 tick) public {
        vm.assume(oldTick >= TickMath.MIN_TICK && oldTick <= TickMath.MAX_TICK);
        vm.assume(tick >= TickMath.MIN_TICK && tick <= TickMath.MAX_TICK);
        h.setSeen(64, oldTick, oldVol);
        try h.observe(tick) {}
        catch {
            assert(false);
        }
        uint256 g = CuratorMath.gap(tick, oldTick);
        uint256 top = g > oldVol ? g : oldVol;
        assert(h.vol() <= top);
        assert(h.priceTick() == tick);
        // The unclamped value already fits: the cap in observe is never what decides the result.
        assert((uint256(oldVol) * 7 + g) / 8 <= type(uint24).max);
    }

    /// @notice gap is the exact distance between two ticks, never reverts, for every pair of int24 values.
    function check_gap_isAbsoluteDifference(int24 a, int24 b) public pure {
        uint256 g = CuratorMath.gap(a, b);
        assert(int256(g) == (a > b ? int256(a) - b : int256(b) - a));
        assert(g == CuratorMath.gap(b, a));
        assert(g <= 2 ** 24);
    }

    // ── allows: the curator's range against the bounds ─────────────────────────────────────────

    /// @notice Through the library on storage, as the hook calls it: `allows` answers exactly as the pure check on the
    ///         bounds and spacing that were stored (spacing 64, a power of two so the remainder decides), for every range.
    function check_allows_isTheBoundsCheck(
        int24 centre,
        int24 lower,
        int24 upper,
        uint24 wMin,
        uint24 wMax,
        uint24 oMax
    ) public {
        h.setBounds(wMin, wMax, oMax, 3600);
        h.setSeen(64, 0, 0);
        bool viaLibrary = h.allows(centre, lower, upper);
        assert(viaLibrary == CuratorMath.inBounds(centre, lower, upper, 64, wMin, wMax, oMax));
    }
}
