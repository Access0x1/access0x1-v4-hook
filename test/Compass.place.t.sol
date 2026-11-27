// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {Compass} from "../src/libraries/Compass.sol";
import {Range} from "../src/libraries/Range.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";

/// Compass.place is internal and pure: an external door, so a revert can be expected.
contract PlaceDoor {
    function place(int24 tick, uint160 sqrtSpot, int24 width, int24 spacing, uint256 total0, uint256 total1)
        external
        pure
        returns (int24, int24)
    {
        return Compass.place(tick, sqrtSpot, width, spacing, total0, total1);
    }
}

/// Plan 16, D2: Compass.place(spotTick, sqrtSpot, width, spacing, total0, total1) -> (lower, upper). The two ends, the
/// centre, monotone in the split, and never outside the ticks v4 allows.
contract CompassPlaceTest is Test {
    PlaceDoor door = new PlaceDoor();
    uint256 constant Q96 = 2 ** 96;

    function _floor(int24 tick, int24 spacing) internal pure returns (int24) {
        int24 q = tick / spacing;
        if (tick % spacing < 0) q -= 1;
        return q * spacing;
    }

    function _spacing(uint8 seed) internal pure returns (int24) {
        int24[4] memory s = [int24(1), int24(10), int24(60), int24(200)];
        return s[seed % 4];
    }

    /// a price strictly inside a tick (never on a grid tick), and that tick
    function _price(int256 tickSeed, uint256 inside) internal pure returns (int24 tick, uint160 sqrtP) {
        tick = int24(bound(tickSeed, -800_000, 800_000));
        uint160 a = TickMath.getSqrtPriceAtTick(tick);
        uint160 b = TickMath.getSqrtPriceAtTick(tick + 1);
        sqrtP = uint160(a + 1 + (uint256(b - a - 2) * bound(inside, 0, 1e6)) / 1e6);
    }

    /// No token0: the range just under the price (all token1), ending at the price's grid tick.
    function testFuzz_place_noToken0_isTheRangeJustUnderThePrice(int256 tickSeed, uint256 inside, uint8 s, uint256 w) public view {
        int24 spacing = _spacing(s);
        int24 width = int24(int256(bound(w, 3, 400))) * spacing;
        (int24 tick, uint160 sqrtP) = _price(tickSeed, inside);
        (int24 lower, int24 upper) = door.place(tick, sqrtP, width, spacing, 0, 1e24);
        // MUST NEVER HAPPEN: a pool that holds only token1 gets a range that needs token0
        assertEq(upper, _floor(tick, spacing));
        assertEq(upper - lower, width);
    }

    /// No token1: the range just over the price (all token0), starting one spacing above its grid tick.
    function testFuzz_place_noToken1_isTheRangeJustOverThePrice(int256 tickSeed, uint256 inside, uint8 s, uint256 w) public view {
        int24 spacing = _spacing(s);
        int24 width = int24(int256(bound(w, 3, 400))) * spacing;
        (int24 tick, uint160 sqrtP) = _price(tickSeed, inside);
        (int24 lower, int24 upper) = door.place(tick, sqrtP, width, spacing, 1e24, 0);
        // MUST NEVER HAPPEN: a pool that holds only token0 gets a range that needs token1
        // (on a price that sits on a grid tick, the range starting there already needs no token1)
        int24 g = _floor(tick, spacing);
        assertEq(lower, g == tick && sqrtP == TickMath.getSqrtPriceAtTick(tick) ? g : g + spacing);
        assertEq(upper - lower, width);
    }

    /// What a centred range holds is placed back as the centred range.
    function testFuzz_place_aBalancedPool_getsTheCentredRange(uint8 s, uint256 w, int256 centreSeed) public view {
        int24 spacing = _spacing(s);
        int24 half = int24(int256(bound(w, 2, 200))) * spacing;
        int24 centre = int24(bound(centreSeed, -700_000, 700_000)) / spacing * spacing;
        uint160 sqrtP = TickMath.getSqrtPriceAtTick(centre);
        (uint256 a0, uint256 a1) = Range.amountsAt(sqrtP, centre - half, centre + half, 1e24);
        (int24 lower, int24 upper) = door.place(centre, sqrtP, 2 * half, spacing, a0, a1);
        // MUST NEVER HAPPEN: a balanced pool is placed off its centre
        assertEq(lower, centre - half);
        assertEq(upper, centre + half);
    }

    /// More of the pool's value in token0 never puts the range lower (the price sits lower in it).
    function testFuzz_place_isMonotoneInTheSplit(uint256 f1, uint256 f2, int256 tickSeed, uint8 s, uint256 w)
        public
        view
    {
        int24 spacing = _spacing(s);
        int24 width = int24(int256(bound(w, 3, 400))) * spacing;
        int24 tick = int24(bound(tickSeed, -200_000, 200_000));
        f1 = bound(f1, 0, 1e6);
        f2 = bound(f2, f1, 1e6);
        // MUST NEVER HAPPEN: more token0 puts the range lower
        assertLe(_lowerAt(tick, width, spacing, f1), _lowerAt(tick, width, spacing, f2));
    }

    /// where a pool of 1e24 (in token1) is placed when `share` millionths of its value are token0
    function _lowerAt(int24 tick, int24 width, int24 spacing, uint256 share) internal view returns (int24 lower) {
        uint160 sqrtP = TickMath.getSqrtPriceAtTick(tick) + 1;
        uint256 priceX96 = FullMath.mulDiv(sqrtP, sqrtP, Q96); // token1 per token0, x 2^96
        uint256 total0 = FullMath.mulDiv(1e24 * share / 1e6, Q96, priceX96);
        (lower,) = door.place(tick, sqrtP, width, spacing, total0, 1e24 * (1e6 - share) / 1e6);
    }

    /// Anywhere on the tick range: either the range fits inside what v4 allows, on the grid, next to the price, or
    /// the call says OutOfBounds (the edge of the tick range, where the rule leaves the range where it is).
    function testFuzz_place_isNeverOutsideTheUsableTicks(int256 tickSeed, uint8 s, uint256 w, uint256 t0, uint256 t1) public {
        int24 spacing = _spacing(s);
        int24 width = int24(int256(bound(w, 3, 400))) * spacing;
        int24 tick = int24(bound(tickSeed, TickMath.MIN_TICK, TickMath.MAX_TICK - 1));
        _usable(tick, spacing, width, bound(t0, 0, 1e30), bound(t1, 0, 1e30));
    }

    function _usable(int24 tick, int24 spacing, int24 width, uint256 t0, uint256 t1) internal {
        uint160 sqrtP = TickMath.getSqrtPriceAtTick(tick);
        (int24 low, int24 high) = Compass.usable(spacing);
        int24 g = _floor(tick, spacing);
        if (int256(g) - width < low || int256(g) + spacing + width > high) {
            vm.expectRevert(IMandate.OutOfBounds.selector);
            door.place(tick, sqrtP, width, spacing, t0, t1);
            return;
        }
        (int24 lower, int24 upper) = door.place(tick, sqrtP, width, spacing, t0, t1);
        // MUST NEVER HAPPEN: a range outside v4's usable ticks, off the grid, of another width, or away from the price
        assertGe(lower, low);
        assertLe(upper, high);
        assertEq(lower % spacing, 0);
        assertEq(upper - lower, width);
        assertGe(upper, g);
        assertLe(lower, g + spacing);
    }

    function test_place_atTheEdgeOfTheTickRange_isOutOfBounds() public {
        vm.expectRevert(IMandate.OutOfBounds.selector);
        door.place(-886_300, TickMath.getSqrtPriceAtTick(-886_300), 1200, 60, 1e18, 1e18); // -886,320 - 1,200 < -887,220
        vm.expectRevert(IMandate.OutOfBounds.selector);
        door.place(886_100, TickMath.getSqrtPriceAtTick(886_100), 1200, 60, 1e18, 1e18); // 886,080 + 60 + 1,200 > 887,220
    }
}
