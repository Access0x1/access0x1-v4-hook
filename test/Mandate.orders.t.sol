// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";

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

    function test_order_isFilledWhenTheSwapCrossesIt_andOnlyItsOwnerTakesTheProceeds() public {
        uint256 rangeBefore = _rangeLiquidity();
        uint256 b0 = token0.balanceOf(bob);
        uint256 b1 = token1.balanceOf(bob);
        vm.startPrank(bob);
        vm.expectRevert(IMandate.BadOrder.selector); // not on the far side: the price is at tick 0
        hook.place(key, -60, true, 1e18);
        hook.place(key, 120, true, 1e18); // sell token0 between ticks 120 and 180
        vm.stopPrank();
        uint256 sold0 = b0 - token0.balanceOf(bob);
        assertGt(sold0, 0);
        assertEq(token1.balanceOf(bob), b1); // one-sided
        assertEq(_rangeLiquidity(), rangeBefore); // the providers' range is untouched
        assertEq(token0.balanceOf(address(hook)), 0);

        vm.prank(bob);
        vm.expectRevert(IMandate.NoOrder.selector); // not filled yet
        hook.take(key, 120, true, 0);

        _swap(swapper, false, 2e16); // the price rises across the order
        (, int24 tick) = _poolPrice();
        assertGt(tick, 180);

        vm.prank(stranger);
        vm.expectRevert(IMandate.NoOrder.selector);
        hook.take(key, 120, true, 0);
        vm.prank(bob);
        hook.take(key, 120, true, 0);
        uint256 got1 = token1.balanceOf(bob) - b1;
        // sold between ticks 120 and 180: at least 1.0001^120 token1 per token0, never worse than the order named
        assertGe(got1 * 1e6, sold0 * 1_012_000);
        assertEq(token0.balanceOf(bob), b0 - sold0); // none of the token0 came back
        vm.prank(bob);
        vm.expectRevert(IMandate.NoOrder.selector); // once
        hook.take(key, 120, true, 0);
        // no claim left behind but the fee counter's rounding (plan 02 F2 A2): at most 1 wei per payout, in the pool's favour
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
}
