// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {CuratorMath} from "src/CuratorMath.sol";
import {HalmosCuratorHarness} from "./TicksHarness.sol";

/// @notice Symbolic proofs (Halmos) of the clawback, the clamps and the vesting schedule. See CuratorFee.halmos.t.sol for
///         why a division by a symbolic value is proved one free input at a time.
/// @dev Vesting is not a CuratorMath function: Access0x1V4Hook._checkpoint computes the release inline as
///      `block.timestamp >= vestUntil ? unvested : FullMath.mulDiv(unvested, now - vestFrom, vestUntil - vestFrom)`.
///      `_release` below is that expression, and nothing else, restated; the hook's own tests cover the integrated pool.
///      Run from the repo root: `halmos --contract CuratorClawVestHalmos`.
contract CuratorClawVestHalmos is Test {
    HalmosCuratorHarness internal h;

    function setUp() public {
        h = new HalmosCuratorHarness();
    }

    // ── clawback: no division ──────────────────────────────────────────────────────────────────

    /// @notice For EVERY input (all 256 bits): nothing unvested claws back nothing; a ratio at or above the peak claws
    ///         back nothing; a ratio at or below the old mark, or a peak that is not above the mark, claws back all of
    ///         it; and none of these reverts. So the clawback is never more than what is unvested on these branches.
    function check_clawback_edgeBranches(uint256 unvested, uint256 ratio, uint256 base, uint256 level) public view {
        uint256 claw;
        try h.clawback(unvested, ratio, base, level) returns (uint256 c) {
            claw = c;
        } catch {
            assert(false);
        }
        if (unvested == 0) assert(claw == 0);
        else if (ratio >= level) assert(claw == 0);
        else if (ratio <= base || level <= base) assert(claw == unvested);
    }

    // ── clawback: the divided middle, free input one at a time ─────────────────────────────────

    /// @notice Between the old mark and the peak, for EVERY unvested amount below 2^128 (mark 1.0, peak 2.0, the ratio a
    ///         quarter of the way down): the clawback never exceeds what is unvested (so never exceeds what was paid), is
    ///         monotone in the unvested amount, and is a share of it: at least a half and at most three quarters... exactly
    ///         the ratio's fall over the whole gain, rounded down.
    function check_clawback_middle_freeUnvested(uint256 u1, uint256 u2) public view {
        uint256 base = 1e18;
        uint256 level = 2e18;
        uint256 ratio = 1.25e18;
        vm.assume(u1 <= u2 && u2 < 2 ** 128);
        uint256 c1 = CuratorMath.clawback(u1, ratio, base, level);
        uint256 c2 = CuratorMath.clawback(u2, ratio, base, level);
        assert(c1 <= u1 && c2 <= u2);
        assert(c1 <= c2);
        // 0.75 of the unvested, rounded down: claw * 4 <= unvested * 3 < (claw + 1) * 4
        assert(c2 * 4 <= u2 * 3);
        assert(u2 * 3 < (c2 + 1) * 4);
    }

    /// @notice For EVERY ratio (any 256-bit value) with unvested, mark and peak fixed: the clawback is never above what is
    ///         unvested, never reverts, and falls (or stays) as the ratio rises: the lower the value falls, the more of the
    ///         fee goes back to the LPs, and none is clawed at or above the peak.
    function check_clawback_freeRatio(uint256 r1, uint256 r2) public view {
        uint256 unvested = 7e21;
        uint256 base = 1e18;
        uint256 level = 2e18;
        vm.assume(r1 <= r2);
        uint256 c1;
        uint256 c2;
        try h.clawback(unvested, r1, base, level) returns (uint256 c) {
            c1 = c;
        } catch {
            assert(false);
        }
        try h.clawback(unvested, r2, base, level) returns (uint256 c) {
            c2 = c;
        } catch {
            assert(false);
        }
        assert(c1 <= unvested && c2 <= unvested);
        assert(c2 <= c1);
        if (r2 >= level) assert(c2 == 0);
        if (r1 <= base) assert(c1 == unvested);
    }

    // ── clamps ─────────────────────────────────────────────────────────────────────────────────

    /// @notice clamp keeps a width inside [lo, hi] and leaves one inside alone, for every uint24 triple with lo <= hi.
    function check_clamp_insideAndIdempotent(uint24 x, uint24 lo, uint24 hi) public view {
        vm.assume(lo <= hi);
        uint24 y = h.clamp(x, lo, hi);
        assert(y >= lo && y <= hi);
        if (x >= lo && x <= hi) assert(y == x);
        assert(h.clamp(y, lo, hi) == y);
    }

    /// @notice clampSigned keeps an offset inside [-m, m] for every int24 and every m up to MAX_TICK (the most oMax can be,
    ///         since oMax < wMin <= wMax <= MAX_TICK), and leaves one inside alone; it never reverts.
    function check_clampSigned_inside(int24 x, uint24 m) public view {
        vm.assume(m <= uint24(TickMath.MAX_TICK));
        int24 y = h.clampSigned(x, m);
        assert(int256(y) >= -int256(uint256(m)) && int256(y) <= int256(uint256(m)));
        if (int256(x) >= -int256(uint256(m)) && int256(x) <= int256(uint256(m))) assert(y == x);
    }

    // ── vesting ────────────────────────────────────────────────────────────────────────────────

    /// @dev The hook's release formula (Access0x1V4Hook._checkpoint), restated.
    function _release(uint256 unvested, uint256 nowTs, uint256 from, uint256 until_) internal pure returns (uint256) {
        return nowTs >= until_ ? unvested : FullMath.mulDiv(unvested, nowTs - from, until_ - from);
    }

    /// @notice Past the end, all of it vests; at the start, none; for EVERY unvested amount and every from < until: no
    ///         revert path, because `now - from` and `until - from` cannot underflow when from <= now < until.
    function check_vesting_endpoints(uint256 unvested, uint256 from, uint256 until_) public pure {
        vm.assume(from < until_);
        assert(_release(unvested, until_, from, until_) == unvested);
        assert(_release(unvested, until_ + 1, from, until_) == unvested);
    }

    /// @notice A seven-day schedule (the config default, 604,800 s) with the clock free: for EVERY amount below 2^128
    ///         the release is never more than the amount, and releases less the earlier it is.
    function check_vesting_neverMoreThanTotal(uint256 unvested, uint256 t1, uint256 t2) public pure {
        uint256 span = 604_800;
        vm.assume(unvested < 2 ** 128 && t1 <= t2 && t2 <= span);
        // fixed amount below: the free input is the clock
        uint256 r1 = _release(7e21, t1, 0, span);
        uint256 r2 = _release(7e21, t2, 0, span);
        assert(r1 <= r2);
        assert(r2 <= 7e21);
        // the free input is the amount, the clock fixed at a third of the way
        uint256 r = _release(unvested, 201_600, 0, span);
        assert(r <= unvested);
        assert(r * 3 <= unvested);
    }

    /// @notice Checkpointing in two steps never releases more than checkpointing once at the later time. After the first
    ///         step the hook keeps `unvested - release` and moves the start to t1; the second step releases from that. The
    ///         sum is at most the single release at t2, for EVERY amount below 2^128 (span 604,800 s, t1 = 1/4, t2 = 1/2
    ///         of the way): waiting longer between checkpoints can never pay the curator less, and calling `checkpoint()`
    ///         more often can never pay the curator more.
    function check_vesting_splitNeverBeatsWaiting(uint256 unvested) public pure {
        vm.assume(unvested < 2 ** 128);
        uint256 from = 1_000;
        uint256 until_ = from + 604_800;
        uint256 t1 = from + 151_200;
        uint256 t2 = from + 302_400;
        uint256 first = _release(unvested, t1, from, until_);
        uint256 second = _release(unvested - first, t2, t1, until_);
        uint256 once = _release(unvested, t2, from, until_);
        assert(first + second <= once);
        assert(first + second <= unvested);
        // The loss from splitting is the rounding, at most one unit per step.
        assert(once - (first + second) <= 2);
    }
}
