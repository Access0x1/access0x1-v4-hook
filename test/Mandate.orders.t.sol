// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {Fixture} from "./utils/Fixture.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";

/// Limit orders: one focused test on the money. An order is paid for, filled when a swap crosses it,
/// taken only by its owner, and never mixed with the providers' range.
contract MandateOrdersTest is Fixture {
    address swapper = makeAddr("swapper");

    function setUp() public override {
        super.setUp();
        _open();
        _fund(alice);
        _fund(bob);
        _fundSwapper(swapper);
        _join(alice, 1e18);
    }

    /// The epoch the last order placed since `vm.recordLogs()` went into, read from its OrderPlaced event (never typed).
    function _placedEpoch() internal view returns (uint256 epoch) {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bool found;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(hook) && logs[i].topics[0] == IMandate.OrderPlaced.selector) {
                (,, epoch,) = abi.decode(logs[i].data, (int24, bool, uint256, uint128));
                found = true;
            }
        }
        assertTrue(found, "no OrderPlaced event");
    }

    /// The one place the epoch is pinned as a number: the first order at a tick and direction is epoch 0, the bucket
    /// it filled is epoch 0, and the next order there after the fill starts epoch 1. Every other test reads it.
    function test_theFirstOrderAtATick_isEpochZero_andTheNextAfterItsFill_isEpochOne() public {
        vm.recordLogs();
        vm.prank(bob);
        hook.place(key, 120, true, 1e18);
        assertEq(_placedEpoch(), 0, "the first bucket");
        vm.recordLogs();
        _swap(swapper, false, 2e16); // crosses it
        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256 filledEpoch = type(uint256).max;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(hook) && logs[i].topics[0] == IMandate.OrderFilled.selector) {
                (int24 t, bool z, uint256 e,,) = abi.decode(logs[i].data, (int24, bool, uint256, uint256, uint256));
                if (t == 120 && z) filledEpoch = e;
            }
        }
        assertEq(filledEpoch, 0, "the bucket filled");
        _swap(swapper, true, 4e16); // the price comes back below the tick
        (, int24 tick) = _poolPrice();
        assertLt(tick, 120);
        vm.recordLogs();
        vm.prank(alice);
        hook.place(key, 120, true, 1e18);
        assertEq(_placedEpoch(), 1, "the next bucket at that tick");
        vm.prank(bob);
        hook.take(key, 120, true, 0); // bob's filled order is still his to take, in epoch 0
        vm.prank(alice);
        vm.expectRevert(IMandate.NoOrder.selector); // alice's order, in epoch 1, is not filled
        hook.take(key, 120, true, 1);

        // a cancel never moves the epoch: alice takes her order back and places again, into the same bucket
        vm.prank(alice);
        hook.cancel(key, 120, true);
        vm.recordLogs();
        vm.prank(alice);
        hook.place(key, 120, true, 1e18);
        assertEq(_placedEpoch(), 1, "a cancel moved the epoch");
        // the second fill at the tick closes epoch 1, and the next order there starts epoch 2
        vm.recordLogs();
        _swap(swapper, false, 4e16);
        assertEq(_filledEpochAt(120), 1, "the second bucket filled");
        _swap(swapper, true, 8e16);
        (, tick) = _poolPrice();
        assertLt(tick, 120);
        vm.recordLogs();
        vm.prank(bob);
        hook.place(key, 120, true, 1e18);
        assertEq(_placedEpoch(), 2, "the third bucket at that tick");
        vm.prank(alice);
        hook.take(key, 120, true, 1); // alice's second order, filled in epoch 1, is hers to take
    }

    /// The epoch of the bucket at `tick` (selling token0) that the logs since `vm.recordLogs()` say was filled.
    function _filledEpochAt(int24 tick) internal view returns (uint256 epoch) {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        epoch = type(uint256).max;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(hook) && logs[i].topics[0] == IMandate.OrderFilled.selector) {
                (int24 t, bool z, uint256 e,,) = abi.decode(logs[i].data, (int24, bool, uint256, uint256, uint256));
                if (t == tick && z) epoch = e;
            }
        }
    }

    function test_order_isFilledWhenTheSwapCrossesIt_andOnlyItsOwnerTakesTheProceeds() public {
        uint256 rangeBefore = _rangeLiquidity();
        uint256 b0 = token0.balanceOf(bob);
        uint256 b1 = token1.balanceOf(bob);
        vm.startPrank(bob);
        vm.expectRevert(IMandate.BadOrder.selector); // not on the far side: the price is at tick 0
        hook.place(key, -60, true, 1e18);
        vm.recordLogs();
        hook.place(key, 120, true, 1e18); // sell token0 between ticks 120 and 180
        vm.stopPrank();
        uint256 epoch = _placedEpoch();
        uint256 sold0 = b0 - token0.balanceOf(bob);
        assertGt(sold0, 0);
        assertEq(token1.balanceOf(bob), b1); // one-sided
        assertEq(_rangeLiquidity(), rangeBefore); // the providers' range is untouched
        assertEq(token0.balanceOf(address(hook)), 0);

        vm.prank(bob);
        vm.expectRevert(IMandate.NoOrder.selector); // not filled yet
        hook.take(key, 120, true, epoch);

        _swap(swapper, false, 2e16); // the price rises across the order
        (, int24 tick) = _poolPrice();
        assertGt(tick, 180);

        vm.prank(stranger);
        vm.expectRevert(IMandate.NoOrder.selector);
        hook.take(key, 120, true, epoch);
        vm.prank(bob);
        hook.take(key, 120, true, epoch);
        uint256 got1 = token1.balanceOf(bob) - b1;
        // sold between ticks 120 and 180: at least 1.0001^120 token1 per token0, never worse than the order named
        assertGe(got1 * 1e6, sold0 * 1_012_000);
        assertEq(token0.balanceOf(bob), b0 - sold0); // none of the token0 came back
        vm.prank(bob);
        vm.expectRevert(IMandate.NoOrder.selector); // once
        hook.take(key, 120, true, epoch);
        // no claim left behind but the fee counter's rounding (audit A2): at most 1 wei per payout, in the pool's favour
        uint256 left1 = manager.balanceOf(address(hook), key.currency1.toId());
        assertGe(left1, hook.bookOf(id).idle1);
        assertLe(left1, hook.bookOf(id).idle1 + 1);
        _exit(alice, 1e18 - 1000); // and the providers leave as before
    }

    function test_order_cancelledBeforeItIsFilled_returnsWhatWasPaid() public {
        uint256 b0 = token0.balanceOf(bob);
        vm.startPrank(bob);
        hook.place(key, 120, true, 1e18);
        hook.cancel(key, 120, true);
        vm.expectRevert(IMandate.NoOrder.selector);
        hook.cancel(key, 120, true);
        vm.stopPrank();
        assertApproxEqAbs(token0.balanceOf(bob), b0, 2);
        assertLe(token0.balanceOf(bob), b0);
    }

    /// If filling an order fails inside a swap, the swap still goes through, the hook says which order it skipped
    /// and why, and the order stays its owner's to cancel. The failure is made by refusing the one call that
    /// removes the order's liquidity (only the order's own ticks start with 120; the providers' range is -600..600).
    function test_aFillThatFails_neverStopsTheSwap_andTheOrderStaysItsOwners() public {
        vm.recordLogs();
        vm.prank(bob);
        hook.place(key, 120, true, 1e18);
        uint256 epoch = _placedEpoch();
        bytes4 why = bytes4(0xdeadbeef);
        bytes memory theOrdersCall = abi.encodeWithSelector(IPoolManager.modifyLiquidity.selector, key, int24(120));
        vm.mockCallRevert(address(manager), theOrdersCall, abi.encodeWithSelector(why));
        vm.expectEmit(true, false, false, true, address(hook));
        emit IMandate.FillSkipped(id, why);
        _swap(swapper, false, 2e16); // crosses the order
        (, int24 tick) = _poolPrice();
        assertGt(tick, 180);
        vm.clearMockedCalls();
        vm.prank(bob);
        vm.expectRevert(IMandate.NoOrder.selector); // never filled
        hook.take(key, 120, true, epoch);
        uint256 b1 = token1.balanceOf(bob);
        vm.prank(bob);
        hook.cancel(key, 120, true); // the price passed it: the order comes back as token1
        assertGt(token1.balanceOf(bob), b1);
    }

    // ---- an order placed for someone else (2026-11-20) ----

    /// Alice pays for an order that belongs to bob (a helper placing a holder's ladder does this). It is bob's alone:
    /// alice can neither cancel it nor take it, bob paid nothing, and when it is filled anyone may ask for it to be
    /// taken and bob is the one paid.
    function test_orderPlacedFor_belongsToTheOwner_isPaidByTheCaller_andPaysOnlyTheOwner() public {
        uint256 a0 = token0.balanceOf(alice);
        uint256 a1 = token1.balanceOf(alice);
        uint256 b0 = token0.balanceOf(bob);
        uint256 b1 = token1.balanceOf(bob);
        vm.recordLogs();
        vm.prank(alice);
        hook.placeFor(key, 120, true, 1e18, bob);
        uint256 epoch = _placedEpoch();
        uint256 paid0 = a0 - token0.balanceOf(alice);
        assertGt(paid0, 0, "the caller did not pay");
        assertEq(token0.balanceOf(bob), b0, "the owner paid");

        vm.startPrank(alice);
        vm.expectRevert(IMandate.NoOrder.selector);
        hook.cancel(key, 120, true);
        vm.stopPrank();

        _swap(swapper, false, 2e16); // the price rises across the order
        vm.prank(alice);
        vm.expectRevert(IMandate.NoOrder.selector); // alice has no order to take
        hook.take(key, 120, true, epoch);
        uint256 s1 = token1.balanceOf(stranger);
        vm.prank(stranger);
        hook.takeFor(key, 120, true, epoch, bob); // anyone asks, bob is paid
        assertGe((token1.balanceOf(bob) - b1) * 1e6, paid0 * 1_012_000);
        assertEq(token1.balanceOf(stranger), s1, "the caller of takeFor was paid");
        assertEq(token1.balanceOf(alice), a1, "the payer was paid");
        assertEq(token0.balanceOf(alice), a0 - paid0);
        vm.prank(stranger);
        vm.expectRevert(IMandate.NoOrder.selector); // once
        hook.takeFor(key, 120, true, epoch, bob);
    }

    /// Before it is filled, only the owner cancels an order placed for him, and what comes back comes to him.
    function test_orderPlacedFor_isCancelledByItsOwnerOnly_andReturnsToTheOwner() public {
        uint256 b0 = token0.balanceOf(bob);
        vm.recordLogs();
        vm.prank(alice);
        hook.placeFor(key, 120, true, 1e18, bob);
        uint256 epoch = _placedEpoch();
        uint256 a0 = token0.balanceOf(alice);
        vm.prank(stranger);
        vm.expectRevert(IMandate.NoOrder.selector);
        hook.cancel(key, 120, true);
        vm.prank(bob);
        hook.cancel(key, 120, true);
        assertGt(token0.balanceOf(bob), b0, "the cancelled order did not come back to its owner");
        assertEq(token0.balanceOf(alice), a0);
        // cancelled, so nothing is left to take for him. This checks the cancel, not who may take: that a take pays only
        // its owner is proven on a filled order (the test above and test/Mandate.orders.fuzz.t.sol)
        vm.prank(stranger);
        vm.expectRevert(IMandate.NoOrder.selector);
        hook.takeFor(key, 120, true, epoch, bob);
    }

    function test_orderPlacedFor_nobody_isRefused() public {
        vm.prank(alice);
        vm.expectRevert(IMandate.BadOrder.selector);
        hook.placeFor(key, 120, true, 1e18, address(0));
    }
}
