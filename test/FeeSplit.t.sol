// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {FeeSplit} from "../src/libraries/FeeSplit.sol";

/// The pure rules of the fee split: what a list may be, and that dividing never makes more than there was.
contract FeeSplitTest is Test {
    address constant HOOK = address(0xBEEF);

    function _a(address x) internal pure returns (address[] memory r) {
        r = new address[](1);
        r[0] = x;
    }

    function _b(uint16 x) internal pure returns (uint16[] memory r) {
        r = new uint16[](1);
        r[0] = x;
    }

    function test_valid_anEmptyList_isAllowed() public pure {
        assertTrue(FeeSplit.valid(new address[](0), new uint16[](0), HOOK));
    }

    function test_valid_oneRecipientAtAnyShareUpToTheWhole() public pure {
        assertTrue(FeeSplit.valid(_a(address(1)), _b(1), HOOK));
        assertTrue(FeeSplit.valid(_a(address(1)), _b(10_000), HOOK));
    }

    function test_valid_refusesAShareOfZero_aZeroAddress_theHookItself_andATotalAboveTheWhole() public pure {
        assertFalse(FeeSplit.valid(_a(address(1)), _b(0), HOOK));
        assertFalse(FeeSplit.valid(_a(address(0)), _b(100), HOOK));
        assertFalse(FeeSplit.valid(_a(HOOK), _b(100), HOOK));
        assertFalse(FeeSplit.valid(_a(address(1)), _b(10_001), HOOK));
        address[] memory two = new address[](2);
        uint16[] memory shares = new uint16[](2);
        two[0] = address(1);
        two[1] = address(2);
        shares[0] = 6000;
        shares[1] = 4001;
        assertFalse(FeeSplit.valid(two, shares, HOOK));
        shares[1] = 4000;
        assertTrue(FeeSplit.valid(two, shares, HOOK));
    }

    function test_valid_refusesListsOfDifferentLengths_andMoreThanEight() public pure {
        assertFalse(FeeSplit.valid(_a(address(1)), new uint16[](0), HOOK));
        address[] memory nine = new address[](9);
        uint16[] memory shares = new uint16[](9);
        for (uint256 i; i < 9; ++i) {
            nine[i] = address(uint160(i + 1));
            shares[i] = 100;
        }
        assertFalse(FeeSplit.valid(nine, shares, HOOK));
        address[] memory eight = new address[](8);
        uint16[] memory eightShares = new uint16[](8);
        for (uint256 i; i < 8; ++i) {
            eight[i] = address(uint160(i + 1));
            eightShares[i] = 100;
        }
        assertTrue(FeeSplit.valid(eight, eightShares, HOOK));
    }

    function test_divide_example() public pure {
        uint16[] memory shares = new uint16[](2);
        shares[0] = 2500;
        shares[1] = 1000;
        (uint256[] memory parts, uint256 rest) = FeeSplit.divide(1000, shares);
        assertEq(parts[0], 250);
        assertEq(parts[1], 100);
        assertEq(rest, 650);
    }

    function test_divide_roundsDown_andTheCuratorKeepsTheDust() public pure {
        uint16[] memory shares = new uint16[](1);
        shares[0] = 3333;
        (uint256[] memory parts, uint256 rest) = FeeSplit.divide(10, shares);
        assertEq(parts[0], 3); // 10 x 0.3333 = 3.333
        assertEq(rest, 7);
    }

    /// The parts and the rest always add up to the amount, and no recipient gets more than their share of it.
    function testFuzz_divide_neverMakesMoreThanThereWas(uint128 amount, uint16 a, uint16 b, uint16 c) public pure {
        uint16[] memory shares = new uint16[](3);
        shares[0] = uint16(bound(a, 1, 4000));
        shares[1] = uint16(bound(b, 1, 3000));
        shares[2] = uint16(bound(c, 1, 3000));
        (uint256[] memory parts, uint256 rest) = FeeSplit.divide(amount, shares);
        assertEq(parts[0] + parts[1] + parts[2] + rest, amount);
        for (uint256 i; i < 3; ++i) {
            assertLe(parts[i] * 10_000, uint256(amount) * shares[i]);
        }
        // the curator keeps at least what the list leaves of the whole
        assertGe(rest * 10_000, uint256(amount) * (10_000 - uint256(shares[0]) - shares[1] - shares[2]));
    }
}
