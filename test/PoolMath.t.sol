// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolMath} from "src/PoolMath.sol";

/// @notice PoolMath: names that match ENS's own, shares that never round in the actor's favour, a fee cap that is exact.
contract PoolMathTest is Test {
    // ENS's published namehash vectors (docs.ens.domains): `eth`, and `foo.eth`.
    bytes32 internal constant NODE_ETH = 0x93cdeb708b7545dc668eb9280176169d1c33cfd8ed6f04690a0bcc88a93fc4ae;
    bytes32 internal constant NODE_FOO_ETH = 0xde9b09fd7c5f901e23a3f19fecc54828e9c848539801e86591bd9801b019f84f;

    // ------------------------------------------------------------------------------------------------ names

    /// @notice The step is ENS's own: `eth` under the empty node, then `foo` under `eth`.
    function test_child_matchesEnsNamehashVectors() public pure {
        bytes32 eth = PoolMath.child(bytes32(0), keccak256("eth"));
        assertEq(eth, NODE_ETH);
        assertEq(PoolMath.child(eth, keccak256("foo")), NODE_FOO_ETH);
    }

    /// @notice A pool's label is its id as 64 lowercase hex characters, with no `0x`.
    function test_label_isLowercaseHexOfTheId() public pure {
        PoolId id = PoolId.wrap(0x00ff10aB0000000000000000000000000000000000000000000000000000cdEF);
        assertEq(string(PoolMath.labelOf(id)), "00ff10ab0000000000000000000000000000000000000000000000000000cdef");
    }

    /// @notice Whatever the id, the label is 64 characters, each one `0-9` or `a-f`, and reads back to the same id.
    function testFuzz_label_roundTrips(bytes32 raw) public pure {
        bytes memory label = PoolMath.labelOf(PoolId.wrap(raw));
        assertEq(label.length, 64);
        bytes32 back;
        for (uint256 i; i < 64; ++i) {
            uint8 c = uint8(label[i]);
            uint8 nibble;
            if (c >= 0x30 && c <= 0x39) nibble = c - 0x30;
            else if (c >= 0x61 && c <= 0x66) nibble = c - 0x61 + 10;
            else revert("label has a character outside 0-9 a-f");
            back |= bytes32(uint256(nibble)) << (4 * (63 - i));
        }
        assertEq(back, raw);
    }

    /// @notice A pool's node is the namehash step on its label, and two pools never share a node under one parent.
    function testFuzz_node_isTheNamehashStep_andDistinct(bytes32 parent, bytes32 a, bytes32 b) public pure {
        vm.assume(a != b);
        PoolId ia = PoolId.wrap(a);
        PoolId ib = PoolId.wrap(b);
        assertEq(PoolMath.nodeOf(parent, ia), keccak256(abi.encodePacked(parent, keccak256(PoolMath.labelOf(ia)))));
        assertTrue(PoolMath.nodeOf(parent, ia) != PoolMath.nodeOf(parent, ib));
    }

    // ----------------------------------------------------------------------------------------------- shares

    function test_shares_firstDepositIsOneForOne_andAnEmptyPoolPaysNothing() public pure {
        assertEq(PoolMath.sharesForValue(1234, 0, 0), 1234);
        assertEq(PoolMath.valueForShares(5, 100, 0), 0);
        (uint256 a, uint256 b) = PoolMath.amountsForShares(5, 0, 100, 100);
        assertEq(a + b, 0);
    }

    /// @notice A pool that holds shares but no value mints nothing: a deposit there would be a gift to old holders.
    function test_shares_aWorthlessPoolMintsNothing() public pure {
        assertEq(PoolMath.sharesForValue(1_000_000, 0, 1000), 0);
    }

    /// @notice Deposit and withdraw straight away: the depositor never gets back more than they paid in.
    function testFuzz_depositThenWithdraw_neverGainsValue(uint128 valueIn, uint128 totalValue, uint128 supply) public pure {
        valueIn = uint128(bound(valueIn, 1, type(uint96).max));
        totalValue = uint128(bound(totalValue, 1, type(uint96).max));
        supply = uint128(bound(supply, 1, type(uint96).max));
        uint256 minted = PoolMath.sharesForValue(valueIn, totalValue, supply);
        uint256 back = PoolMath.valueForShares(minted, uint256(totalValue) + valueIn, uint256(supply) + minted);
        assertLe(back, valueIn);
    }

    /// @notice Many tiny withdrawals never add up to more than one big one: rounding is always against the withdrawer.
    function testFuzz_manySmallWithdrawals_neverBeatOneBig(uint96 totalValue, uint96 supply, uint8 pieces, uint96 shares)
        public
        pure
    {
        totalValue = uint96(bound(totalValue, 1, type(uint96).max));
        supply = uint96(bound(supply, 100, type(uint96).max));
        pieces = uint8(bound(pieces, 2, 50));
        shares = uint96(bound(shares, pieces, supply));
        uint256 big = PoolMath.valueForShares(shares, totalValue, supply);
        uint256 each = shares / pieces;
        uint256 value = totalValue;
        uint256 left = supply;
        uint256 sum;
        for (uint256 i; i < pieces; ++i) {
            uint256 out = PoolMath.valueForShares(each, value, left);
            sum += out;
            value -= out;
            left -= each;
        }
        assertLe(sum, big);
    }

    /// @notice The two in-kind amounts, each rounded down on its own, never exceed what the pool holds.
    function testFuzz_inKind_neverMoreThanHeld(uint128 shares, uint128 supply, uint128 a0, uint128 a1) public pure {
        supply = uint128(bound(supply, 1, type(uint128).max));
        shares = uint128(bound(shares, 0, supply));
        (uint256 o0, uint256 o1) = PoolMath.amountsForShares(shares, supply, a0, a1);
        assertLe(o0, a0);
        assertLe(o1, a1);
    }

    // ------------------------------------------------------------------------------------------------- fee

    function test_feeCap_boundary() public pure {
        // 20% of 1000 is 200: 200 is inside the cap, 201 is not.
        assertTrue(PoolMath.feeWithinCap(200, 1000, 2000));
        assertFalse(PoolMath.feeWithinCap(201, 1000, 2000));
        assertTrue(PoolMath.feeWithinCap(0, 0, 2000));
        assertFalse(PoolMath.feeWithinCap(1, 0, 2000));
    }

    /// @notice The check is exact for any size, with no overflow: fee at the cap passes, one above fails.
    function testFuzz_feeCap_exact(uint128 gain, uint16 capBps) public pure {
        capBps = uint16(bound(capBps, 0, 10_000));
        uint256 cap = (uint256(gain) * capBps) / 10_000;
        assertTrue(PoolMath.feeWithinCap(cap, gain, capBps));
        assertFalse(PoolMath.feeWithinCap(cap + 1, gain, capBps));
    }
}
