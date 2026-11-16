// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Compass} from "../src/libraries/Compass.sol";

/// Calls the library through a contract so a revert can be expected.
contract CompassCaller {
    function validate(Compass.Bounds memory b, int24 spacing) external pure {
        Compass.validate(b, spacing);
    }
}

contract CompassTest is Test {
    int24 constant SPACING = 60;
    CompassCaller caller = new CompassCaller();

    function _bounds() internal pure returns (Compass.Bounds memory) {
        return Compass.Bounds({widthMin: 600, widthMax: 6000, offsetMax: 120});
    }

    function test_validate_acceptsSaneBounds() public view {
        caller.validate(_bounds(), SPACING);
    }

    function _refuse(Compass.Bounds memory b) internal {
        vm.expectRevert(Compass.BadBounds.selector);
        caller.validate(b, SPACING);
    }

    function test_validate_refusesAZeroWidth() public {
        _refuse(Compass.Bounds(0, 6000, 120));
    }

    function test_validate_refusesMinAboveMax() public {
        _refuse(Compass.Bounds(6060, 6000, 120));
    }

    function test_validate_refusesWidthsOffTheGrid() public {
        _refuse(Compass.Bounds(601, 6000, 120));
        _refuse(Compass.Bounds(600, 6001, 120));
    }

    function test_validate_refusesAWidthWiderThanTheTickRange() public {
        int24 whole = TickMath.maxUsableTick(SPACING) - TickMath.minUsableTick(SPACING);
        caller.validate(Compass.Bounds(600, whole, 120), SPACING);
        _refuse(Compass.Bounds(600, whole + SPACING, 120));
    }

    function test_validate_refusesAnOffsetBelowOneSpacing() public {
        _refuse(Compass.Bounds(600, 6000, 59));
    }

    /// The reference price must always be inside the range: the offset stays below half the narrowest width.
    function test_validate_refusesAnOffsetOfHalfTheNarrowestWidth() public {
        caller.validate(Compass.Bounds(600, 6000, 299), SPACING);
        _refuse(Compass.Bounds(600, 6000, 300));
    }

    function test_centre_aPositiveTick() public pure {
        (int24 lower, int24 upper) = Compass.centre(12345, 1200, SPACING);
        assertEq(lower, 11700); // floor((12345 - 600) / 60) * 60
        assertEq(upper, 12900);
    }

    function test_centre_aNegativeTickRoundsDownNotTowardsZero() public pure {
        (int24 lower, int24 upper) = Compass.centre(-12345, 1200, SPACING);
        assertEq(lower, -12960); // floor(-12945 / 60) * 60
        assertEq(upper, -11760);
    }

    function test_inside_eachRuleOnItsOwn() public pure {
        Compass.Bounds memory b = _bounds();
        assertTrue(Compass.inside(b, -600, 600, 0, SPACING));
        assertFalse(Compass.inside(b, 600, -600, 0, SPACING), "upside down");
        assertFalse(Compass.inside(b, -601, 599, 0, SPACING), "off the grid");
        assertFalse(Compass.inside(b, -240, 300, 0, SPACING), "narrower than widthMin");
        assertFalse(Compass.inside(b, -3060, 3000, 0, SPACING), "wider than widthMax");
        assertTrue(Compass.inside(b, -480, 720, 0, SPACING), "centre exactly offsetMax away");
        assertFalse(Compass.inside(b, -420, 780, 0, SPACING), "centre one spacing too far");
        assertFalse(Compass.inside(b, -480, 720, -1, SPACING), "the reference moved one tick too far");
    }

    function test_inside_refusesTicksBeyondTheUsableRange() public pure {
        Compass.Bounds memory b = _bounds();
        int24 high = TickMath.maxUsableTick(SPACING);
        assertFalse(Compass.inside(b, high - 540, high + 60, high - 240, SPACING));
    }

    function test_squeeze_leavesAGoodAnswerAlone() public pure {
        (int24 lower, int24 upper) = Compass.squeeze(_bounds(), -480, 720, 0, SPACING);
        assertEq(lower, -480);
        assertEq(upper, 720);
    }

    function _fuzzBounds(uint256 seedMin, uint256 seedMax, uint256 seedOffset, uint256 seedSpacing)
        internal
        pure
        returns (Compass.Bounds memory b, int24 spacing)
    {
        spacing = int24(int256(bound(seedSpacing, 1, 200)));
        int24 widthMin = spacing * int24(int256(bound(seedMin, 3, 100)));
        int24 widthMax = widthMin + spacing * int24(int256(bound(seedMax, 0, 400)));
        int24 offsetMax = int24(int256(bound(seedOffset, uint24(spacing), uint24((widthMin - 1) / 2))));
        b = Compass.Bounds(widthMin, widthMax, offsetMax);
    }

    /// The promise "the range stays inside the bounds": whatever a strategy answers, squeeze returns a
    /// range that is inside them.
    function testFuzz_squeeze_noAnswerCanLeaveTheBounds(
        int24 lower,
        int24 upper,
        int24 refTick,
        uint256 a,
        uint256 c,
        uint256 d,
        uint256 e
    ) public view {
        (Compass.Bounds memory b, int24 spacing) = _fuzzBounds(a, c, d, e);
        caller.validate(b, spacing);
        refTick = int24(bound(refTick, -800_000, 800_000));
        (int24 newLower, int24 newUpper) = Compass.squeeze(b, lower, upper, refTick, spacing);
        assertTrue(Compass.inside(b, newLower, newUpper, refTick, spacing));
    }

    /// A centred range of an allowed width is inside the bounds and holds the reference tick.
    function testFuzz_centre_isInsideTheBoundsAndHoldsTheReference(
        int24 refTick,
        uint256 widthSeed,
        uint256 a,
        uint256 c,
        uint256 d,
        uint256 e
    ) public pure {
        (Compass.Bounds memory b, int24 spacing) = _fuzzBounds(a, c, d, e);
        refTick = int24(bound(refTick, -800_000, 800_000));
        int24 steps = int24(int256(bound(widthSeed, uint24(b.widthMin / spacing), uint24(b.widthMax / spacing))));
        (int24 lower, int24 upper) = Compass.centre(refTick, steps * spacing, spacing);
        assertEq(upper - lower, steps * spacing);
        assertEq(lower % spacing, 0);
        assertLe(lower, refTick);
        assertGt(upper, refTick);
        assertTrue(Compass.inside(b, lower, upper, refTick, spacing));
    }
}
