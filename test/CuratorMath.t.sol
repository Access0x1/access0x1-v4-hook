// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {CuratorMath} from "src/CuratorMath.sol";

/// @notice The pure rules Access0x1V4Hook stands on, each fuzzed alone: a rule range is always inside the bounds, a
///         fee is never above its cap, a clawback never burns more than is unvested.
contract CuratorMathTest is Test {
    int24 internal constant SPACING = 60;

    /// @dev Bounds as a pool would open with them: half-widths on the grid, oMax below wMin.
    function _bounds(uint256 a, uint256 b, uint256 c) internal pure returns (uint24 wMin, uint24 wMax, uint24 oMax) {
        wMin = uint24(bound(a, 1, 100) * uint24(SPACING));
        wMax = uint24(bound(b, wMin / uint24(SPACING), 200) * uint24(SPACING));
        oMax = uint24(bound(c, 0, wMin - 1));
    }

    /// @notice Whatever a strategy answers, once clamped and placed the range contains the centre and passes the same
    ///         check a curator's intent must pass: the rule can never place a range a curator could not.
    function testFuzz_RuleRangeInBounds(int24 centre, uint24 width, int24 offset, uint256 a, uint256 b, uint256 c)
        public
        pure
    {
        (uint24 wMin, uint24 wMax, uint24 oMax) = _bounds(a, b, c);
        // Away from the price edges, where the usable ticks would cut the range short.
        int256 room = int256(TickMath.MAX_TICK) - 2 * int256(uint256(wMax)) - 4 * SPACING;
        centre = int24(bound(centre, -room, room));
        uint24 w = CuratorMath.clamp(width, wMin, wMax);
        int24 o = CuratorMath.clampSigned(offset, oMax);
        (int24 lower, int24 upper) = CuratorMath.place(centre, w, o, SPACING);
        assertLe(lower, centre, "lower above centre");
        assertGt(upper, centre, "upper not above centre");
        assertTrue(CuratorMath.inBounds(centre, lower, upper, SPACING, wMin, wMax, oMax), "rule range out of bounds");
    }

    /// @notice Sabotage of the bound check: a range one spacing too wide, or off the grid, is refused.
    function testFuzz_InBoundsRefusesTooWideAndOffGrid(int24 centre, uint256 a, uint256 b, uint256 c) public pure {
        (uint24 wMin, uint24 wMax, uint24 oMax) = _bounds(a, b, c);
        int256 room = int256(TickMath.MAX_TICK) - 2 * int256(uint256(wMax)) - 4 * SPACING;
        centre = int24(bound(centre, -room, room));
        (int24 lower, int24 upper) = CuratorMath.place(centre, wMax, 0, SPACING);
        assertFalse(
            CuratorMath.inBounds(centre, lower - SPACING, upper, SPACING, wMin, wMax, oMax), "too wide accepted"
        );
        assertFalse(CuratorMath.inBounds(centre, lower + 1, upper, SPACING, wMin, wMax, oMax), "off grid accepted");
    }

    /// @notice A range that does not contain the centre is refused, however well shaped.
    function test_InBoundsRefusesRangeBesideCentre() public pure {
        assertFalse(CuratorMath.inBounds(0, 60, 1260, SPACING, 600, 6000, 300));
        assertFalse(CuratorMath.inBounds(0, -1260, 0, SPACING, 600, 6000, 300));
        assertTrue(CuratorMath.inBounds(0, -600, 660, SPACING, 600, 6000, 300));
    }

    /// @notice Minting `feeShares` gives the curator at most feeBps of the gain above the high-water mark.
    function testFuzz_FeeNeverAboveCap(uint256 supply, uint256 hwm, uint256 ratio, uint16 feeBps) public pure {
        supply = bound(supply, 1, 1e36);
        hwm = bound(hwm, 1e15, 1e21);
        ratio = bound(ratio, 1e15, 1e21);
        feeBps = uint16(bound(feeBps, 0, 2000));
        uint256 fee = CuratorMath.feeShares(supply, ratio, hwm, feeBps);
        if (ratio <= hwm) {
            assertEq(fee, 0, "fee below the high-water mark");
            return;
        }
        // The fee's part of the pool, fee / (supply + fee), against feeBps of the gain's part, (ratio - hwm) / ratio.
        uint256 lhs = FullMath.mulDiv(fee, 1e18, supply + fee);
        uint256 rhs = FullMath.mulDiv(uint256(feeBps) * (ratio - hwm), 1e18, CuratorMath.BPS * ratio);
        assertLe(lhs, rhs, "fee above its cap");
    }

    /// @notice A clawback is never more than what is unvested, all of it at or below the old mark, none at the peak.
    function testFuzz_ClawbackBounded(uint256 unvested, uint256 ratio, uint256 base, uint256 level) public pure {
        unvested = bound(unvested, 0, 1e36);
        base = bound(base, 1e15, 1e21);
        level = bound(level, base, 1e21);
        ratio = bound(ratio, 0, 2e21);
        uint256 claw = CuratorMath.clawback(unvested, ratio, base, level);
        assertLe(claw, unvested, "clawed more than unvested");
        if (ratio >= level) assertEq(claw, 0, "clawed at or above the peak");
        // base == level is a peak with no gain above the old mark: the first check covers it.
        if (ratio <= base && ratio < level) assertEq(claw, unvested, "kept fee for a gain that went away");
    }

    /// @notice floorTo rounds towards minus infinity on both sides of zero.
    function testFuzz_FloorTo(int24 tick) public pure {
        tick = int24(bound(tick, TickMath.MIN_TICK, TickMath.MAX_TICK));
        int24 f = CuratorMath.floorTo(tick, SPACING);
        assertEq(f % SPACING, 0, "not on the grid");
        assertLe(f, tick, "rounded up");
        assertGt(int256(f) + SPACING, tick, "rounded more than one spacing");
    }
}
