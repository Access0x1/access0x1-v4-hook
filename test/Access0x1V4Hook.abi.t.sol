// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";

/// @notice SPEC 5.6, no admin: read from the compiled ABI, the hook's only state-changing functions are the pool's own
///         actions, the ERC-6909 share moves and the PoolManager's entry points, and the only calls its fallback takes
///         are the orders' own (IAccess0x1Book). Nobody can pause, set, upgrade, sweep or own it; a function added
///         later fails this test until it is argued for here.
contract Access0x1V4HookAbiTest is Test {
    function _allowed() internal pure returns (string[14] memory a) {
        a = [
            // the pool's actions
            "openPool",
            "openPoolCow",
            "deposit",
            "withdraw",
            "migrate",
            "checkpoint",
            "execute",
            "recentre",
            // the shares (ERC-6909)
            "transfer",
            "transferFrom",
            "approve",
            "setOperator",
            // the PoolManager calls these, and only it (onlyPoolManager)
            "beforeSwap",
            "unlockCallback"
        ];
    }

    function test_abiSurface_noAdminFunction() public view {
        string memory j = vm.readFile("out/Access0x1V4Hook.sol/Access0x1V4Hook.json");
        string[14] memory allowed = _allowed();
        uint256 writes;
        for (uint256 i;; i++) {
            string memory path = string.concat(".abi[", vm.toString(i), "]");
            if (!vm.keyExistsJson(j, path)) break;
            if (keccak256(bytes(vm.parseJsonString(j, string.concat(path, ".type")))) != keccak256("function")) {
                continue;
            }
            bytes32 m = keccak256(bytes(vm.parseJsonString(j, string.concat(path, ".stateMutability"))));
            if (m == keccak256("view") || m == keccak256("pure")) continue;
            string memory name = vm.parseJsonString(j, string.concat(path, ".name"));
            bool found;
            for (uint256 k; k < allowed.length; k++) {
                if (keccak256(bytes(allowed[k])) == keccak256(bytes(name))) found = true;
            }
            assertTrue(found, string.concat("a state-changing function outside the allowed set: ", name));
            writes++;
        }
        assertEq(writes, allowed.length, "an allowed function is gone: update this list and SPEC 5.6");
    }

    /// @dev The calls the fallback hands to the mode's library, each an order's own move: no one else's money moves.
    function _book() internal pure returns (string[4] memory a) {
        a = [
            // CoW mode: an order's own exit. Its owner takes it back at any time; anyone closes it from its expiry, and
            // then it is sold only where its own limit holds and every unit goes to its owner.
            "order",
            // the routed mode: an order is placed with the caller's own money, cancelled by its owner only, and its
            // proceeds taken by its owner only.
            "place",
            "cancel",
            "take"
        ];
    }

    /// @notice The hook has a fallback, and the only calls written for it are the four order calls; any other call it
    ///         receives reverts in the library (tested in each mode's own suite).
    function test_abiSurface_fallbackTakesOnlyTheOrderCalls() public view {
        string memory h = vm.readFile("out/Access0x1V4Hook.sol/Access0x1V4Hook.json");
        bool fallbackFound;
        for (uint256 i;; i++) {
            string memory path = string.concat(".abi[", vm.toString(i), "]");
            if (!vm.keyExistsJson(h, path)) break;
            if (keccak256(bytes(vm.parseJsonString(h, string.concat(path, ".type")))) == keccak256("fallback")) {
                fallbackFound = true;
            }
        }
        assertTrue(fallbackFound, "the hook has no fallback: the order calls and afterSwap cannot reach it");

        string memory j = vm.readFile("out/IAccess0x1Book.sol/IAccess0x1Book.json");
        string[4] memory allowed = _book();
        uint256 calls;
        for (uint256 i;; i++) {
            string memory path = string.concat(".abi[", vm.toString(i), "]");
            if (!vm.keyExistsJson(j, path)) break;
            if (keccak256(bytes(vm.parseJsonString(j, string.concat(path, ".type")))) != keccak256("function")) {
                continue;
            }
            string memory name = vm.parseJsonString(j, string.concat(path, ".name"));
            bool found;
            for (uint256 k; k < allowed.length; k++) {
                if (keccak256(bytes(allowed[k])) == keccak256(bytes(name))) found = true;
            }
            assertTrue(found, string.concat("an order call outside the allowed set: ", name));
            calls++;
        }
        assertEq(calls, allowed.length, "an order call is gone: update this list and SPEC 5.6");
    }
}
