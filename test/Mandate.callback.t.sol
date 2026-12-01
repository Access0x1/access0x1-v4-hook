// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {Orders} from "../src/libraries/Orders.sol";
import {Waits} from "../src/libraries/Waits.sol";

/// Runs the Orders library on its own storage, the way the hook runs it: Store's slot names one pool as open.
contract OrdersHarness {
    function openPool(PoolId id) external {
        Store.store().settings[id].curator = address(1);
    }

    function run(IPoolManager manager, uint8 action, bytes memory args) external {
        Orders.onUnlock(manager, action, args);
    }
}

/// The unlock callback is where every coin moves, and the hook numbers what it does there: JOIN 1, EXIT 2, SETTLE 3,
/// STEER 4, SWITCH 5, PLACE 6, CANCEL 7, TAKE 8, WAIT 9, TAKE BACK 10, ORDER 11, CLAIM 12.
/// Must never happen: a number outside that list does anything but refuse. Only the PoolManager reaches the callback,
/// and only with what the hook itself asked it to unlock, so these tests stand in the PoolManager's place.
contract MandateCallbackTest is Fixture {
    using PoolIdLibrary for PoolKey;

    function setUp() public override {
        super.setUp();
        _open();
    }

    /// Zero is below every verb: Money's last check refuses it before any argument is read.
    function test_zeroIsNoVerb() public {
        vm.prank(address(manager));
        vm.expectRevert(IMandate.BadAction.selector);
        hook.unlockCallback(abi.encode(uint8(0), bytes("")));
    }

    /// Every number above CLAIM reaches the waiting-swap verbs (they own 9 and up) and is refused there, even with a
    /// well-formed call on an open pool.
    function testFuzz_aboveEveryVerbIsRefused(uint8 action) public {
        action = uint8(bound(action, 13, 255));
        bytes memory args = abi.encode(Waits.Call(key, alice, true, 1, 0, 0));
        vm.prank(address(manager));
        vm.expectRevert(IMandate.BadAction.selector);
        hook.unlockCallback(abi.encode(action, args));
    }

    /// The control for the two tests above: a known verb with the same arguments does its own work, so the refusals
    /// above are the unknown number, not the arguments. TAKE BACK of a wait nobody placed is NoOrder, not BadAction.
    function test_aKnownVerbIsNotRefusedAsUnknown() public {
        bytes memory args = abi.encode(Waits.Call(key, alice, true, 1, 0, 0));
        vm.prank(address(manager));
        vm.expectRevert(IMandate.NoOrder.selector);
        hook.unlockCallback(abi.encode(Waits.TAKE_BACK, args));
    }

    /// The limit-order verbs are reached only with 6, 7 or 8, so the library's own refusal is unreachable through the
    /// hook. It is tested where it lives: the Orders library on an open pool, every other number refused.
    function testFuzz_ordersRefusesEveryOtherNumber(uint8 action) public {
        vm.assume(action != Orders.PLACE && action != Orders.CANCEL && action != Orders.TAKE);
        OrdersHarness harness = new OrdersHarness();
        harness.openPool(id);
        bytes memory args = abi.encode(Orders.Call(key, alice, 0, true, 1, alice));
        vm.expectRevert(IMandate.BadAction.selector);
        harness.run(manager, action, args);
    }

    /// The control for the harness: the pool's being open is what lets the call reach the action at all.
    function test_ordersOnAnUnknownPoolStopsFirst() public {
        OrdersHarness harness = new OrdersHarness();
        bytes memory args = abi.encode(Orders.Call(key, alice, 0, true, 1, alice));
        vm.expectRevert(IMandate.UnknownPool.selector);
        harness.run(manager, 9, args);
    }
}
