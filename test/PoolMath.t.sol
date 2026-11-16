// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {PoolMath} from "../src/libraries/PoolMath.sol";

contract PoolMathTest is Test {
    uint160 constant Q96 = 2 ** 96;

    function test_costOf_roundsUp() public pure {
        assertEq(PoolMath.costOf(10, 1, 3), 4); // 3.33 -> 4
        assertEq(PoolMath.costOf(9, 1, 3), 3); // exact stays exact
    }

    function test_payoutOf_roundsDown() public pure {
        assertEq(PoolMath.payoutOf(10, 1, 3), 3); // 3.33 -> 3
        assertEq(PoolMath.payoutOf(10, 3, 3), 10); // the whole supply takes the whole bucket
    }

    function test_dustShares_payNothing() public pure {
        assertEq(PoolMath.payoutOf(999, 1, 1000), 0);
    }

    function test_aShareIsNeverFree_whenTheBucketHoldsAnything() public pure {
        assertEq(PoolMath.costOf(1, 1, 1e30), 1);
    }

    function test_valueOf_atPriceOne_isTheSum() public pure {
        assertEq(PoolMath.valueOf(5e18, 7e18, Q96), 12e18);
    }

    function test_valueOf_atPriceFour() public pure {
        assertEq(PoolMath.valueOf(5e18, 7e18, 2 * Q96), 27e18); // sqrt 2 -> price 4
    }

    function test_ratioOf_anEmptyHoldBasket_isOne() public pure {
        assertEq(PoolMath.ratioOf(123, 0), PoolMath.ONE);
    }

    function test_ratioOf_theStoryOf02Section6() public pure {
        assertEq(PoolMath.ratioOf(2100e18, 2000e18), 1.05e18);
    }

    function testFuzz_theJoinerNeverPaysLessThanTheLeaverGets(uint128 amount, uint128 shares, uint128 supply)
        public
        pure
    {
        supply = uint128(bound(supply, 1, type(uint128).max));
        shares = uint128(bound(shares, 0, supply));
        uint256 cost = PoolMath.costOf(amount, shares, supply);
        uint256 payout = PoolMath.payoutOf(amount, shares, supply);
        assertGe(cost, payout);
        assertLe(cost - payout, 1);
        assertLe(payout, amount);
    }

    /// Joining and leaving at once never pays out more than was paid in.
    function testFuzz_aRoundTripNeverProfits(uint128 amount, uint128 shares, uint128 supply) public pure {
        supply = uint128(bound(supply, 1, type(uint128).max));
        uint256 cost = PoolMath.costOf(amount, shares, supply);
        uint256 back = PoolMath.payoutOf(uint256(amount) + cost, shares, uint256(supply) + shares);
        assertLe(back, cost);
    }

    /// The Bunni lesson: many small exits never beat one big exit.
    function testFuzz_manySmallExitsNeverBeatOneBigExit(uint128 amount, uint128 supply, uint128 shares, uint8 parts)
        public
        pure
    {
        supply = uint128(bound(supply, 1, type(uint128).max));
        shares = uint128(bound(shares, 0, supply));
        uint256 n = bound(parts, 1, 44);
        uint256 oneBig = PoolMath.payoutOf(amount, shares, supply);

        uint256 left = amount;
        uint256 supplyLeft = supply;
        uint256 sharesLeft = shares;
        uint256 total;
        for (uint256 i; i < n; ++i) {
            uint256 part = i == n - 1 ? sharesLeft : sharesLeft / (n - i);
            uint256 out = PoolMath.payoutOf(left, part, supplyLeft);
            total += out;
            left -= out;
            supplyLeft -= part;
            sharesLeft -= part;
            if (supplyLeft == 0) break;
        }
        assertLe(total, oneBig);
    }

    function testFuzz_valueOf_growsWithEitherAmount(uint96 a0, uint96 a1, uint96 more, uint160 sqrtP) public pure {
        sqrtP = uint160(bound(sqrtP, 4295128739, 2 ** 128));
        uint256 base = PoolMath.valueOf(a0, a1, sqrtP);
        assertGe(PoolMath.valueOf(uint256(a0) + more, a1, sqrtP), base);
        assertEq(PoolMath.valueOf(a0, uint256(a1) + more, sqrtP), base + more);
    }
}
