// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";

/// TRANSFER at the hook: shares move only for their owner, and a stranger tries every door.
contract MandateTransferTest is Fixture {
    uint256 constant SHARES = 1e18;
    address swapper = makeAddr("swapper");
    uint256 shareId;

    function setUp() public override {
        super.setUp();
        _open();
        _fund(alice);
        _fundSwapper(swapper);
        _join(alice, SHARES);
        shareId = uint256(PoolId.unwrap(id));
    }

    function test_transfer_movesTheShares_andTheNewHolderCanLeaveWithThem() public {
        vm.prank(alice);
        hook.transfer(bob, shareId, 4e17);
        assertEq(_shares(bob), 4e17);
        (uint256 out0, uint256 out1) = _exit(bob, 4e17);
        assertGt(out0, 0);
        assertGt(out1, 0);
        vm.prank(alice);
        vm.expectRevert(IMandate.InsufficientBalance.selector);
        hook.exit(key, SHARES - 1000, 0, 0, alice, block.timestamp); // she no longer holds those
    }

    function test_transfer_changesNeitherTheSupplyNorTheRatio() public {
        uint256 ratio = _ratio();
        vm.prank(alice);
        hook.transfer(bob, shareId, 4e17);
        assertEq(_supply(), SHARES);
        assertEq(_ratio(), ratio);
    }

    function test_aStranger_cannotMoveAnotherAccountsShares() public {
        vm.startPrank(stranger);
        vm.expectRevert(IMandate.InsufficientBalance.selector);
        hook.transfer(stranger, shareId, 1);
        vm.expectRevert(IMandate.InsufficientAllowance.selector);
        hook.transferFrom(alice, stranger, shareId, 1);
        vm.stopPrank();
        assertEq(_shares(alice), SHARES - 1000);
    }

    function test_aStranger_cannotMoveTheLockedSharesOrTheCuratorsUnreleasedFee() public {
        _churn(swapper, 1e16, 5);
        hook.settle(key);
        assertGt(_shares(address(hook)), 0);
        vm.startPrank(stranger);
        vm.expectRevert(IMandate.InsufficientAllowance.selector);
        hook.transferFrom(address(hook), stranger, shareId, 1);
        vm.expectRevert(IMandate.InsufficientAllowance.selector);
        hook.transferFrom(address(0), stranger, shareId, 1);
        vm.stopPrank();
    }

    /// Not even the curator can take the fee before it is released.
    function test_theCurator_cannotTakeTheUnreleasedFee() public {
        _churn(swapper, 1e16, 5);
        hook.settle(key);
        vm.prank(curator);
        vm.expectRevert(IMandate.InsufficientAllowance.selector);
        hook.transferFrom(address(hook), curator, shareId, 1);
    }

    function test_transferFrom_withinAnAllowance_andByAnOperator() public {
        vm.prank(alice);
        hook.approve(bob, shareId, 100);
        vm.prank(bob);
        hook.transferFrom(alice, bob, shareId, 100);
        assertEq(hook.allowance(alice, bob, shareId), 0);
        vm.prank(alice);
        hook.setOperator(stranger, true);
        assertTrue(hook.isOperator(alice, stranger));
        vm.prank(stranger);
        hook.transferFrom(alice, bob, shareId, 50);
        assertEq(_shares(bob), 150);
    }
}
