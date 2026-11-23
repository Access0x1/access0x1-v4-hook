// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {Position} from "@uniswap/v4-core/src/libraries/Position.sol";

/// The hook writes the PoolManager's position key out itself (src/libraries/Range.sol), so no deployed code comes from v4-core's
/// business-source-licensed Position.sol. This test is the proof that the two are the same function; it is the only place that
/// file is read, and tests are not deployed.
contract RangeKeyTest is Test {
    function testFuzz_theKeyWrittenInRange_equalsTheV4CoreOne(address owner, int24 lower, int24 upper, bytes32 salt) public pure {
        assertEq(keccak256(abi.encodePacked(owner, lower, upper, salt)), Position.calculatePositionKey(owner, lower, upper, salt));
    }

    /// CONTROL: the comparison can fail (a key with the ticks swapped differs).
    function test_control_swappedTicks_differ() public pure {
        assertTrue(keccak256(abi.encodePacked(address(1), int24(-60), int24(60), bytes32(0))) != Position.calculatePositionKey(address(1), 60, -60, bytes32(0)));
    }
}
