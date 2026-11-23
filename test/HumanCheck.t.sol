// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {HumanCheck} from "../src/helpers/HumanCheck.sol";
import {
    MockAddressBook, MockBadges, RevertingSource, GasHogHuman, TwoHuman, WrongShapeHuman
} from "./mocks/HumanMocks.sol";

/// R1, the human check, from the outside: World's Address Book OR the human badge, either one enough; a source that
/// is not set, reverts, burns its gas or answers in another shape counts as "no", and never stops the other source.
contract HumanCheckTest is Test {
    bytes32 constant HUMAN = keccak256("access0x1.human");
    uint256 constant NOW = 1_800_000_000;

    MockAddressBook book;
    MockBadges badges;
    HumanCheck check;
    address person = makeAddr("person");

    function setUp() public {
        vm.warp(NOW);
        book = new MockAddressBook();
        badges = new MockBadges();
        check = new HumanCheck(address(book), address(badges), HUMAN);
    }

    function test_addressBook_countsOnlyWhileTheVerificationLasts() public {
        assertFalse(check.isHuman(person));
        book.set(person, NOW + 1);
        assertTrue(check.isHuman(person));
        book.set(person, NOW); // ends at this second: no longer verified
        assertFalse(check.isHuman(person));
    }

    function test_badge_countsOnlyForItsOwnType() public {
        badges.set(person, keccak256("something.else"), true);
        assertFalse(check.isHuman(person));
        badges.set(person, HUMAN, true);
        assertTrue(check.isHuman(person));
        badges.set(person, HUMAN, false); // revoked or expired
        assertFalse(check.isHuman(person));
    }

    function testFuzz_isHuman_isAddressBookOrBadge(uint256 until, bool badge) public {
        until = bound(until, 0, NOW * 2);
        book.set(person, until);
        badges.set(person, HUMAN, badge);
        assertEq(check.isHuman(person), until > NOW || badge);
    }

    function test_aBrokenSource_countsAsNo_andTheOtherStillAnswers() public {
        RevertingSource down = new RevertingSource();
        HumanCheck onlyBadge = new HumanCheck(address(down), address(badges), HUMAN);
        assertFalse(onlyBadge.isHuman(person));
        badges.set(person, HUMAN, true);
        assertTrue(onlyBadge.isHuman(person));

        HumanCheck onlyBook = new HumanCheck(address(book), address(down), HUMAN);
        book.set(person, NOW + 1);
        assertTrue(onlyBook.isHuman(person));
    }

    function test_aSourceThatBurnsItsGas_countsAsNo_withinTheGasCap() public {
        GasHogHuman hog = new GasHogHuman();
        HumanCheck c = new HumanCheck(address(hog), address(badges), HUMAN);
        badges.set(person, HUMAN, true);
        uint256 most = 2 * c.SOURCE_GAS() + 20_000;
        uint256 before = gasleft();
        bool yes = c.isHuman(person); // the hog says nothing, the badge still counts
        uint256 used = before - gasleft();
        assertTrue(yes);
        assertGt(used, c.SOURCE_GAS(), "the hog was asked and burned its whole cap");
        assertLt(used, most, "the hog used at most its cap");
    }

    function test_aBadgeThatAnswersTwo_orInAnotherShape_countsAsNo() public {
        assertFalse(new HumanCheck(address(0), address(new TwoHuman()), HUMAN).isHuman(person));
        assertFalse(new HumanCheck(address(0), address(new WrongShapeHuman()), HUMAN).isHuman(person));
    }

    function test_worldChainOnly_andBadgeOnly_bothWork() public {
        HumanCheck worldChain = new HumanCheck(address(book), address(0), bytes32(0));
        book.set(person, NOW + 1);
        assertTrue(worldChain.isHuman(person));
        HumanCheck everyChain = new HumanCheck(address(0), address(badges), HUMAN);
        assertFalse(everyChain.isHuman(person));
        badges.set(person, HUMAN, true);
        assertTrue(everyChain.isHuman(person));
    }

    /// With no badge contract, someone missing from the Address Book is not a human: the badge side asks nobody.
    function test_worldChainOnly_someoneNotInTheBook_isNotHuman() public {
        HumanCheck worldChain = new HumanCheck(address(book), address(0), bytes32(0));
        badges.set(person, HUMAN, true);
        assertFalse(worldChain.isHuman(person));
        book.set(person, NOW + 1);
        assertTrue(worldChain.isHuman(person));
    }

    function test_constructor_refusesNoSource_aSourceWithNoCode_andABadgeWithNoType() public {
        vm.expectRevert(HumanCheck.NoSource.selector);
        new HumanCheck(address(0), address(0), HUMAN);
        vm.expectRevert(HumanCheck.NoCode.selector);
        new HumanCheck(makeAddr("empty"), address(0), bytes32(0));
        vm.expectRevert(HumanCheck.NoCode.selector);
        new HumanCheck(address(0), makeAddr("empty"), HUMAN);
        vm.expectRevert(HumanCheck.NoCode.selector);
        new HumanCheck(address(0), address(badges), bytes32(0));
    }
}
