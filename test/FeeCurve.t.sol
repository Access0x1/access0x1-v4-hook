// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {FeeCurve} from "../src/libraries/FeeCurve.sol";

/// M13: which swaps pay the gap term. Above Chainlink's price a swap that moves the tick up (oneForZero) moves the
/// pool AWAY and one that moves it down (zeroForOne) moves it TOWARD; below, the reverse; at equal ticks the gap is 0.
contract FeeCurveTest is Test {
    function test_flow_eachDirectionChargesExactlyItsSwaps() public pure {
        // pool above Chainlink by 50 ticks
        assertEq(FeeCurve.gap(FeeCurve.BOTH, 50, 0, true), 50);
        assertEq(FeeCurve.gap(FeeCurve.BOTH, 50, 0, false), 50);
        assertEq(FeeCurve.gap(FeeCurve.AWAY, 50, 0, false), 50); // tick up: away
        assertEq(FeeCurve.gap(FeeCurve.AWAY, 50, 0, true), 0); // tick down: toward
        assertEq(FeeCurve.gap(FeeCurve.TOWARD, 50, 0, true), 50);
        assertEq(FeeCurve.gap(FeeCurve.TOWARD, 50, 0, false), 0);
        // pool below Chainlink by 70 ticks
        assertEq(FeeCurve.gap(FeeCurve.AWAY, -70, 0, true), 70); // tick down: away
        assertEq(FeeCurve.gap(FeeCurve.AWAY, -70, 0, false), 0);
        assertEq(FeeCurve.gap(FeeCurve.TOWARD, -70, 0, false), 70);
        assertEq(FeeCurve.gap(FeeCurve.TOWARD, -70, 0, true), 0);
        // equal ticks: no gap in any direction
        for (uint8 f; f < 3; ++f) {
            assertEq(FeeCurve.gap(f, 9, 9, true), 0);
            assertEq(FeeCurve.gap(f, 9, 9, false), 0);
        }
    }

    function testFuzz_flow_bothIsThePlainGap_andAwayPlusTowardIsBoth(int24 spot, int24 ref, bool zeroForOne) public pure {
        spot = int24(bound(spot, -887_272, 887_272));
        ref = int24(bound(ref, -887_272, 887_272));
        uint256 plain = spot > ref ? uint256(int256(spot) - ref) : uint256(int256(ref) - spot);
        uint256 both = FeeCurve.gap(FeeCurve.BOTH, spot, ref, zeroForOne);
        assertEq(both, plain);
        uint256 away = FeeCurve.gap(FeeCurve.AWAY, spot, ref, zeroForOne);
        uint256 toward = FeeCurve.gap(FeeCurve.TOWARD, spot, ref, zeroForOne);
        // every swap with a gap is exactly one of the two, never both, never neither
        assertEq(away + toward, plain);
        assertTrue(away == 0 || toward == 0);
        // the side follows the sign of (spot - ref) and the swap's direction
        if (spot != ref) assertEq(away != 0, (spot > ref) != zeroForOne);
    }

    function test_flow_validOnlyUpToToward() public pure {
        assertTrue(FeeCurve.validFlow(0));
        assertTrue(FeeCurve.validFlow(1));
        assertTrue(FeeCurve.validFlow(2));
        assertFalse(FeeCurve.validFlow(3));
        assertFalse(FeeCurve.validFlow(255));
    }
}
