// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {TestBadges} from "../script/utils/TestBadges.sol";
import {HumanCheck} from "../src/helpers/HumanCheck.sol";

/// The test list that stands in for the human badge on Unichain Sepolia, seen from outside, through the production HumanCheck that the
/// pot asks. What must never happen: a wallet nobody listed counts as human; anyone but the keeper writes the list; the list answers for
/// another badge type; it is deployed on a main network.
contract TestBadgesTest is Test {
    address keeper = makeAddr("keeper");
    address tester = makeAddr("tester");
    TestBadges badges;
    HumanCheck check;

    function setUp() public {
        vm.chainId(1301);
        badges = new TestBadges(keeper);
        check = new HumanCheck(address(0), address(badges), keccak256("access0x1.human"));
    }

    function test_says_what_it_is() public view {
        assertEq(badges.WHAT(), "TEST ONLY: a hand-kept list of tester wallets, not World ID");
        assertEq(badges.HUMAN(), keccak256("access0x1.human"));
        assertEq(badges.keeper(), keeper);
    }

    function test_nobody_is_human_until_listed() public {
        assertFalse(check.isHuman(tester));
        vm.prank(keeper);
        badges.list(tester, true);
        assertTrue(check.isHuman(tester));
        vm.prank(keeper);
        badges.list(tester, false);
        assertFalse(check.isHuman(tester));
    }

    function testFuzz_only_the_keeper_writes(address caller, address who) public {
        vm.assume(caller != keeper);
        vm.prank(caller);
        vm.expectRevert(TestBadges.NotKeeper.selector);
        badges.list(who, true);
        assertFalse(check.isHuman(who));
    }

    function testFuzz_answers_for_the_human_badge_only(bytes32 credType) public {
        vm.assume(credType != keccak256("access0x1.human") && credType != bytes32(0)); // HumanCheck refuses a zero type
        vm.prank(keeper);
        badges.list(tester, true);
        assertFalse(badges.hasValidCredential(tester, credType));
        HumanCheck other = new HumanCheck(address(0), address(badges), credType);
        assertFalse(other.isHuman(tester));
    }

    function test_refuses_a_main_network() public {
        uint256[6] memory mains = [uint256(1), 8453, 130, 5042, 57073, 4663];
        for (uint256 i; i < mains.length; ++i) {
            vm.chainId(mains[i]);
            vm.expectRevert(TestBadges.TestnetOnly.selector);
            new TestBadges(keeper);
        }
    }
}
