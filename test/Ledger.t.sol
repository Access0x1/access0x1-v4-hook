// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {Ledger} from "../src/libraries/Ledger.sol";
import {Store} from "../src/libraries/Store.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";

contract LedgerHarness {
    function mint(address to, uint256 id, uint256 amount) external {
        Ledger.mint(msg.sender, to, id, amount);
    }

    function burn(address from, uint256 id, uint256 amount) external {
        Ledger.burn(msg.sender, from, id, amount);
    }

    function transfer(address to, uint256 id, uint256 amount) external {
        Ledger.transfer(msg.sender, to, id, amount);
    }

    function transferFrom(address from, address to, uint256 id, uint256 amount) external {
        Ledger.transferFrom(msg.sender, from, to, id, amount);
    }

    function approve(address spender, uint256 id, uint256 amount) external {
        Ledger.approve(msg.sender, spender, id, amount);
    }

    function setOperator(address operator, bool approved) external {
        Ledger.setOperator(msg.sender, operator, approved);
    }

    function balanceOf(address owner, uint256 id) external view returns (uint256) {
        return Store.store().balanceOf[owner][id];
    }

    function totalSupply(uint256 id) external view returns (uint256) {
        return Store.store().totalSupply[id];
    }

    function allowance(address owner, address spender, uint256 id) external view returns (uint256) {
        return Store.store().allowance[owner][spender][id];
    }
}

contract LedgerTest is Test {
    LedgerHarness ledger = new LedgerHarness();
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address stranger = makeAddr("stranger");
    uint256 constant ID = 7;

    function setUp() public {
        ledger.mint(alice, ID, 100);
    }

    function test_theSlotIsTheErc7201SlotOfItsName() public pure {
        bytes32 expected =
            keccak256(abi.encode(uint256(keccak256("mandate.store")) - 1)) & ~bytes32(uint256(0xff));
        assertEq(Store.SLOT, expected);
    }

    function test_mint_addsToTheHolderAndTheSupply_andNamesTheActor() public {
        vm.expectEmit(address(ledger));
        emit IMandate.Transfer(address(this), address(0), bob, ID, 5);
        ledger.mint(bob, ID, 5);
        assertEq(ledger.balanceOf(bob, ID), 5);
        assertEq(ledger.totalSupply(ID), 105);
    }

    function test_burn_takesFromTheHolderAndTheSupply() public {
        vm.expectEmit(address(ledger));
        emit IMandate.Transfer(address(this), alice, address(0), ID, 40);
        ledger.burn(alice, ID, 40);
        assertEq(ledger.balanceOf(alice, ID), 60);
        assertEq(ledger.totalSupply(ID), 60);
    }

    function test_burn_moreThanHeld_reverts() public {
        vm.expectRevert(IMandate.InsufficientBalance.selector);
        ledger.burn(alice, ID, 101);
    }

    function test_transfer_movesTheSendersShares() public {
        vm.prank(alice);
        vm.expectEmit(address(ledger));
        emit IMandate.Transfer(alice, alice, bob, ID, 30);
        ledger.transfer(bob, ID, 30);
        assertEq(ledger.balanceOf(alice, ID), 70);
        assertEq(ledger.balanceOf(bob, ID), 30);
        assertEq(ledger.totalSupply(ID), 100);
    }

    function test_transfer_aShareTheSenderDoesNotOwn_reverts() public {
        vm.prank(stranger);
        vm.expectRevert(IMandate.InsufficientBalance.selector);
        ledger.transfer(stranger, ID, 1);
    }

    function test_transfer_sharesOfAnotherPool_reverts() public {
        vm.prank(alice);
        vm.expectRevert(IMandate.InsufficientBalance.selector);
        ledger.transfer(bob, ID + 1, 1);
    }

    function test_transferFrom_byAStranger_reverts() public {
        vm.prank(stranger);
        vm.expectRevert(IMandate.InsufficientAllowance.selector);
        ledger.transferFrom(alice, stranger, ID, 1);
    }

    function test_transferFrom_spendsTheAllowance() public {
        vm.prank(alice);
        ledger.approve(bob, ID, 50);
        vm.prank(bob);
        ledger.transferFrom(alice, bob, ID, 20);
        assertEq(ledger.allowance(alice, bob, ID), 30);
        assertEq(ledger.balanceOf(bob, ID), 20);
        vm.prank(bob);
        vm.expectRevert(IMandate.InsufficientAllowance.selector);
        ledger.transferFrom(alice, bob, ID, 31);
    }

    function test_transferFrom_anAllowanceOfOnePoolDoesNotSpendAnother() public {
        ledger.mint(alice, ID + 1, 10);
        vm.prank(alice);
        ledger.approve(bob, ID, 50);
        vm.prank(bob);
        vm.expectRevert(IMandate.InsufficientAllowance.selector);
        ledger.transferFrom(alice, bob, ID + 1, 1);
    }

    function test_transferFrom_anUnlimitedAllowanceIsNotSpent() public {
        vm.prank(alice);
        ledger.approve(bob, ID, type(uint256).max);
        vm.prank(bob);
        ledger.transferFrom(alice, bob, ID, 20);
        assertEq(ledger.allowance(alice, bob, ID), type(uint256).max);
    }

    function test_transferFrom_byAnOperator_andNotAfterItIsRemoved() public {
        vm.prank(alice);
        ledger.setOperator(bob, true);
        vm.prank(bob);
        ledger.transferFrom(alice, bob, ID, 20);
        vm.prank(alice);
        ledger.setOperator(bob, false);
        vm.prank(bob);
        vm.expectRevert(IMandate.InsufficientAllowance.selector);
        ledger.transferFrom(alice, bob, ID, 1);
    }

    function test_transferFrom_byTheOwnerNeedsNoAllowance() public {
        vm.prank(alice);
        ledger.transferFrom(alice, bob, ID, 20);
        assertEq(ledger.balanceOf(bob, ID), 20);
    }

    function testFuzz_transfersNeverChangeTheSupply(uint256 minted, uint256 moved) public {
        minted = bound(minted, 0, 1e36);
        moved = bound(moved, 0, minted);
        ledger.mint(bob, 99, minted);
        vm.prank(bob);
        ledger.transfer(alice, 99, moved);
        assertEq(ledger.totalSupply(99), minted);
        assertEq(ledger.balanceOf(bob, 99) + ledger.balanceOf(alice, 99), minted);
    }
}
