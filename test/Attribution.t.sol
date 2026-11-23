// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";

/// The claim behind attribution: bytes appended after the calldata change nothing in what the hook does.
contract AttributionTest is Fixture {
    /// The Schema 0 suffix of the code "bc_ib8t0623": codes, length 0x0b, schema 0x00, the marker.
    bytes constant SUFFIX = hex"62635f69623874303632330b0080218021802180218021802180218021";

    function test_aJoinWithAnAttributionSuffix_doesExactlyWhatTheSameJoinDoesWithout() public {
        _open();
        _fund(alice);
        bytes memory call = abi.encodeCall(hook.join, (key, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp));
        uint256 snap = vm.snapshotState();
        vm.prank(alice);
        (bool plainOk, bytes memory plain) = address(hook).call(call);
        vm.revertToState(snap);
        vm.prank(alice);
        (bool ok, bytes memory answer) = address(hook).call(bytes.concat(call, SUFFIX));
        assertTrue(plainOk && ok);
        assertEq(answer, plain); // the same amounts paid
        assertEq(_shares(alice), 1e18 - 1000);
        // the last 16 bytes of what was sent are the marker an indexer looks for
        bytes memory sent = bytes.concat(call, SUFFIX);
        bytes16 marker;
        assembly {
            marker := mload(add(add(sent, 0x20), sub(mload(sent), 16)))
        }
        assertEq(marker, bytes16(0x80218021802180218021802180218021));
    }
}
