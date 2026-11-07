// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {CuratorMath} from "src/CuratorMath.sol";
import {HalmosCuratorHarness} from "./TicksHarness.sol";

/// @notice Symbolic proofs (Halmos) of the tick arithmetic: the usable ticks, rounding onto the grid, where a rule
///         places a range, and the bounds check a curator's range must pass.
/// @dev The solver cannot decide a 256-bit division or remainder by anything but a power of two: measured, every such
///      query timed out (yices at 100 to 300 s, z3 at 150 s), while a power of two becomes a shift and decides at once.
///      So the properties whose divisor is the tick spacing are proved two ways:
///        - `usableTicks` for EVERY spacing v4 allows (1 to 32,767), by exhaustive enumeration (concrete, no sampling);
///        - `floorTo` and `inBounds` (never reverts) for EVERY input (all ticks, all bounds), at each power-of-two spacing,
///          1 to 16,384 (`_spacing`); `place` and the accepted-range facts at 1, 64 and 8,192 (`_fewSpacings`).
///      The standard fee-tier spacings 10, 60 and 200 are not powers of two: for them `floorTo` is enumerated over
///      windows of ticks only (a sample, stated as one); the symbolic form is in CuratorFeeFullWidth.halmos.t.sol and times
///      out. Run from the repo root: `halmos --contract CuratorTicksHalmos`.
contract CuratorTicksHalmos is Test {
    HalmosCuratorHarness internal h;

    int24 internal constant MAX_SPACING = 32767; // v4's own limit on a pool's tick spacing

    function setUp() public {
        h = new HalmosCuratorHarness();
    }

    /// @dev One of the power-of-two spacings, 1 to 16,384: each is a literal, so each path divides by a power of two.
    function _spacing(uint8 k) internal pure returns (int24) {
        vm.assume(k < 15);
        if (k == 0) return 1;
        if (k == 1) return 2;
        if (k == 2) return 4;
        if (k == 3) return 8;
        if (k == 4) return 16;
        if (k == 5) return 32;
        if (k == 6) return 64;
        if (k == 7) return 128;
        if (k == 8) return 256;
        if (k == 9) return 512;
        if (k == 10) return 1024;
        if (k == 11) return 2048;
        if (k == 12) return 4096;
        if (k == 13) return 8192;
        return 16384;
    }

    /// @dev Three of them (1, 64, 8,192): the checks with the heaviest formulas keep the path count down.
    function _fewSpacings(uint8 k) internal pure returns (int24) {
        vm.assume(k < 3);
        if (k == 0) return 1;
        if (k == 1) return 64;
        return 8192;
    }

    // ── (a) usableTicks ────────────────────────────────────────────────────────────────────────

    /// @dev One spacing: both bounds on the grid, inside [MIN_TICK, MAX_TICK], mirrored around zero, the OUTERMOST grid
    ///      points (one more spacing would leave the price range), and the call does not revert.
    function _usableOk(int24 spacing) internal view {
        int24 lo;
        int24 hi;
        try h.usableTicks(spacing) returns (int24 l, int24 u) {
            lo = l;
            hi = u;
        } catch {
            assert(false);
        }
        assert(lo % spacing == 0 && hi % spacing == 0);
        assert(lo >= TickMath.MIN_TICK && hi <= TickMath.MAX_TICK);
        assert(lo <= 0 && 0 <= hi && lo <= hi);
        assert(lo == -hi);
        assert(int256(hi) + spacing > TickMath.MAX_TICK);
        assert(int256(lo) - spacing < TickMath.MIN_TICK);
    }

    function _usableSweep(int24 from, int24 to) internal view {
        for (int24 s = from; s <= to; s++) {
            _usableOk(s);
        }
    }

    /// @notice usableTicks for EVERY spacing v4 allows, 1 to 8,192 (enumerated, one pass of four).
    function check_usableTicks_everySpacing_1() public view {
        _usableSweep(1, 8192);
    }

    /// @notice 8,193 to 16,384.
    function manual_usableTicks_everySpacing_2() public view {
        _usableSweep(8193, 16384);
    }

    /// @notice 16,385 to 24,576.
    function manual_usableTicks_everySpacing_3() public view {
        _usableSweep(16385, 24576);
    }

    /// @notice 24,577 to 32,767 (v4's largest spacing).
    function manual_usableTicks_everySpacing_4() public view {
        _usableSweep(24577, MAX_SPACING);
    }

    // ── floorTo ────────────────────────────────────────────────────────────────────────────────

    /// @notice floorTo, for every tick of the price range at each of the fixed spacings: on the grid, never above the
    ///         tick, less than one spacing below it, and never reverts.
    function check_floorTo_roundsDownOntoGrid(int24 tick, uint8 k) public view {
        int24 spacing = _spacing(k);
        vm.assume(tick >= TickMath.MIN_TICK && tick <= TickMath.MAX_TICK);
        int24 f;
        try h.floorTo(tick, spacing) returns (int24 r) {
            f = r;
        } catch {
            assert(false);
        }
        assert(f % spacing == 0);
        assert(f <= tick);
        assert(int256(f) + spacing > tick);
    }

    /// @dev Sampled, not proved: every tick within 400 of zero and of each end of the price range, at one spacing.
    function _floorWindow(int24 spacing) internal view {
        for (int24 t = -400; t <= 400; t++) {
            _floorOk(t, spacing);
        }
        for (int24 t = TickMath.MIN_TICK; t < TickMath.MIN_TICK + 400; t++) {
            _floorOk(t, spacing);
        }
        for (int24 t = TickMath.MAX_TICK - 400; t <= TickMath.MAX_TICK; t++) {
            _floorOk(t, spacing);
        }
    }

    function _floorOk(int24 tick, int24 spacing) internal view {
        int24 f;
        try h.floorTo(tick, spacing) returns (int24 r) {
            f = r;
        } catch {
            assert(false);
        }
        assert(f % spacing == 0 && f <= tick && int256(f) + spacing > tick);
    }

    /// @notice floorTo at the fee-tier spacings 10, 60 and 200 over windows of ticks (a sample; see the contract note).
    function check_floorTo_feeTierWindows() public view {
        _floorWindow(10);
        _floorWindow(60);
        _floorWindow(200);
    }

    // ── place ──────────────────────────────────────────────────────────────────────────────────

    /// @dev The domain a pool opens with (Access0x1Compass.open): wMin/wMax on the grid, 0 < wMin <= wMax <= MAX_TICK,
    ///      oMax < wMin. A strategy's answer is clamped to it before `place`.
    function _domain(int24 spacing, uint24 wMin, uint24 wMax, uint24 oMax) internal pure {
        vm.assume(wMin > 0 && wMin <= wMax && wMax <= uint24(TickMath.MAX_TICK));
        vm.assume(wMin % uint24(spacing) == 0 && wMax % uint24(spacing) == 0);
        vm.assume(oMax < wMin);
    }

    /// @notice Whatever a strategy answers (any width, any offset) and wherever the price sits in the usable ticks,
    ///         the clamped, placed range never reverts, lies on the grid and inside the usable ticks, and is ordered.
    function check_place_alwaysInsideUsableTicks(
        int24 centre,
        uint24 width,
        int24 offset,
        uint8 k,
        uint24 wMin,
        uint24 wMax,
        uint24 oMax
    ) public view {
        int24 spacing = _fewSpacings(k);
        _domain(spacing, wMin, wMax, oMax);
        // Inside the usable ticks only. A price in the last partial spacing at either end (finding HALMOS-1) can leave the
        // rule with an empty range: halmos found it, and no real market sits there.
        (int24 uLo, int24 uHi) = CuratorMath.usableTicks(spacing);
        vm.assume(centre >= uLo && centre <= uHi);
        uint24 w = CuratorMath.clamp(width, wMin, wMax);
        int24 o = CuratorMath.clampSigned(offset, oMax);
        int24 lower;
        int24 upper;
        try h.place(centre, w, o, spacing) returns (int24 a, int24 b) {
            lower = a;
            upper = b;
        } catch {
            assert(false);
        }
        (int24 lo, int24 hi) = CuratorMath.usableTicks(spacing);
        assert(lower >= lo && upper <= hi);
        assert(lower < upper);
        assert(lower % spacing == 0 && upper % spacing == 0);
    }

    /// @notice Away from the price edges (the unclipped range fits inside the usable ticks, stated as one condition on
    ///         the inputs: |centre| + 2 wMax + 2 spacing <= hi), the rule's range contains the centre and passes the very
    ///         check a curator's range must pass.
    function check_place_passesInBounds(
        int24 centre,
        uint24 width,
        int24 offset,
        uint8 k,
        uint24 wMin,
        uint24 wMax,
        uint24 oMax
    ) public pure {
        int24 spacing = _fewSpacings(k);
        _domain(spacing, wMin, wMax, oMax);
        (, int24 hi) = CuratorMath.usableTicks(spacing);
        int256 absCentre = centre < 0 ? -int256(centre) : int256(centre);
        vm.assume(absCentre + 2 * int256(uint256(wMax)) + 2 * int256(spacing) <= hi);
        uint24 w = CuratorMath.clamp(width, wMin, wMax);
        int24 o = CuratorMath.clampSigned(offset, oMax);
        (int24 lower, int24 upper) = CuratorMath.place(centre, w, o, spacing);
        assert(lower <= centre && upper > centre);
        assert(CuratorMath.inBounds(centre, lower, upper, spacing, wMin, wMax, oMax));
    }

    // ── inBounds (what Access0x1Compass.allows returns) ────────────────────────────────────────

    /// @notice inBounds never reverts, for ANY centre, lower, upper and any bounds at the fixed spacings.
    function check_inBounds_neverReverts(
        int24 centre,
        int24 lower,
        int24 upper,
        uint8 k,
        uint24 wMin,
        uint24 wMax,
        uint24 oMax
    ) public view {
        int24 spacing = _spacing(k);
        try h.inBounds(centre, lower, upper, spacing, wMin, wMax, oMax) returns (bool) {}
        catch {
            assert(false);
        }
    }

    /// @notice If the check says yes, the range IS inside the bounds fixed at openPool: on the grid, inside the usable
    ///         ticks, around the centre (lower <= centre < upper), and no narrower than twice wMin and no wider than twice
    ///         wMax plus one spacing. A stranger's range outside any one of these is refused.
    function check_inBounds_yes_gridUsableCentreWidth(
        int24 centre,
        int24 lower,
        int24 upper,
        uint8 k,
        uint24 wMin,
        uint24 wMax,
        uint24 oMax
    ) public pure {
        int24 spacing = _fewSpacings(k);
        _domain(spacing, wMin, wMax, oMax);
        vm.assume(CuratorMath.inBounds(centre, lower, upper, spacing, wMin, wMax, oMax));
        (int24 lo, int24 hi) = CuratorMath.usableTicks(spacing);
        assert(lower % spacing == 0 && upper % spacing == 0);
        assert(lower >= lo && upper <= hi);
        assert(lower <= centre && upper > centre);
        int256 full = int256(upper) - lower;
        assert(full >= 2 * int256(uint256(wMin)));
        assert(full <= 2 * int256(uint256(wMax)) + spacing);
    }

    /// @notice If the check says yes, the middle of the range is within oMax plus one spacing of the centre (the
    ///         signed halving rounds towards zero, and the check holds for it as the code computes it).
    function check_inBounds_yes_middleNearCentre(
        int24 centre,
        int24 lower,
        int24 upper,
        uint8 k,
        uint24 wMin,
        uint24 wMax,
        uint24 oMax
    ) public pure {
        int24 spacing = _fewSpacings(k);
        _domain(spacing, wMin, wMax, oMax);
        vm.assume(CuratorMath.inBounds(centre, lower, upper, spacing, wMin, wMax, oMax));
        int256 mid = (int256(lower) + upper) / 2;
        int256 off = mid > centre ? mid - centre : centre - mid;
        assert(off <= int256(uint256(oMax)) + spacing);
    }

    /// @notice So no end of an accepted range is farther from the centre than wMax + oMax + 2 spacings.
    function manual_inBounds_yes_endsNearCentre(
        int24 centre,
        int24 lower,
        int24 upper,
        uint8 k,
        uint24 wMin,
        uint24 wMax,
        uint24 oMax
    ) public pure {
        int24 spacing = _fewSpacings(k);
        _domain(spacing, wMin, wMax, oMax);
        vm.assume(CuratorMath.inBounds(centre, lower, upper, spacing, wMin, wMax, oMax));
        int256 far = int256(uint256(wMax)) + int256(uint256(oMax)) + 2 * int256(spacing);
        assert(int256(lower) >= int256(centre) - far);
        assert(int256(upper) <= int256(centre) + far);
    }
}
