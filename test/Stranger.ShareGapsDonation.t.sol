// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {StrangerShareGapsBase} from "./utils/StrangerShareGaps.sol";

/// @title StrangerShareGapsDonationTest
/// @notice Pool shares sent straight to the wrapper with a plain ERC-6909 transfer, not through `wrap`. The wrapper
///         counts its tokens by the tokens it minted, not by the shares it holds, so a donation can neither mint a token
///         nor be taken by anyone: it sits in the wrapper above the supply. These tests pin the safe properties: no
///         token appears, no holder gets more or less than he wrapped, and no account can draw the donation out.
contract StrangerShareGapsDonationTest is StrangerShareGapsBase {
    address internal thief = address(uint160(0xBAD));

    function setUp() public {
        _gapsSetUp();
        for (uint256 i; i < 4; i++) {
            _approveWrapper(who[i]);
        }
    }

    function _donate(address from, uint256 amount) internal {
        vm.prank(from);
        hook.transfer(address(share), sid, amount);
    }

    /// @dev Every public way a stranger could think of to turn shares sitting in the wrapper into something of his own.
    function _tryToDraw(uint256 donated) internal {
        Snap memory before = _snap();
        vm.startPrank(thief);
        vm.expectRevert(abi.encodeWithSignature("ERC20InsufficientBalance(address,uint256,uint256)", thief, 0, 1));
        share.unwrap(1, thief);
        vm.expectRevert(abi.encodeWithSignature("ERC20InsufficientBalance(address,uint256,uint256)", thief, 0, donated));
        share.unwrap(donated, thief);
        vm.expectRevert(
            abi.encodeWithSignature(
                "ERC6909InsufficientAllowance(address,uint256,uint256,uint256)", thief, 0, donated, sid
            )
        );
        hook.transferFrom(address(share), thief, sid, donated);
        vm.expectRevert(abi.encodeWithSignature("ERC20InsufficientAllowance(address,uint256,uint256)", thief, 0, 1));
        share.transferFrom(address(share), thief, 1);
        share.wrap(0, thief); // wrapping nothing mints nothing, whatever the wrapper holds
        share.approve(thief, 1);
        vm.stopPrank();
        assertEq(share.balanceOf(thief), 0, "a token appeared for the stranger");
        assertEq(hook.balanceOf(thief, sid), 0, "shares appeared for the stranger");
        // the only change is the stranger's own approval of himself
        assertEq(share.totalSupply(), before.supply, "the supply moved");
        assertEq(hook.balanceOf(address(share), sid), before.wrapperShares, "the wrapper's shares moved");
    }

    /// @notice Shares donated before anyone has wrapped mint no token, and cannot be drawn out by any account. The first
    ///         account to wrap gets exactly what he wrapped (not that plus the donation), and gets exactly that back.
    function test_stranger_S10_aDonationBeforeTheFirstWrapGivesTheFirstWrapperNothingExtra() public {
        uint256 donated = 2e20;
        _donate(alice, donated);
        assertEq(share.totalSupply(), 0, "a donation minted a token");
        assertEq(hook.balanceOf(address(share), sid), donated);
        _tryToDraw(donated);
        vm.prank(bob);
        share.wrap(1e20, bob);
        assertEq(share.balanceOf(bob), 1e20, "the first wrapper was given the donation or less than he wrapped");
        assertEq(share.totalSupply(), 1e20);
        vm.prank(bob);
        share.unwrap(1e20, bob);
        assertEq(hook.balanceOf(bob, sid), 3e20, "the first wrapper did not get back exactly what he wrapped");
        assertEq(hook.balanceOf(address(share), sid), donated, "the donation is no longer where it was put");
        assertEq(share.totalSupply(), 0);
    }

    /// @notice Shares donated while three holders are wrapped change no holder's token balance, and each of them still
    ///         takes out exactly what he wrapped, in any order. After the last one has left, the wrapper holds exactly the
    ///         donation and no account can touch it.
    function test_stranger_S1_aDonationMidLifeChangesNoHolderAndEveryoneLeavesWithExactlyTheirOwn() public {
        uint256[3] memory wrapped = [uint256(4e20), 2e20, 1e20];
        uint256[3] memory sharesBefore;
        for (uint256 i; i < 3; i++) {
            sharesBefore[i] = hook.balanceOf(who[i], sid);
            vm.prank(who[i]);
            share.wrap(wrapped[i], who[i]);
        }
        Snap memory before = _snap();
        uint256 donated = 5e19;
        _donate(mallory, donated);
        // the donor's own shares and the wrapper's shares are the only cells that moved
        assertEq(
            _changed(before, _snap()), _bitHeld(3) | BIT_WRAPPER, "a donation moved more than the donor and the wrapper"
        );
        for (uint256 i; i < 3; i++) {
            assertEq(share.balanceOf(who[i]), wrapped[i], "a donation changed a holder's tokens");
        }
        _tryToDraw(donated);
        uint256[3] memory order = [uint256(2), 0, 1];
        for (uint256 k; k < 3; k++) {
            uint256 i = order[k];
            vm.prank(who[i]);
            share.unwrap(wrapped[i], who[i]);
            assertEq(hook.balanceOf(who[i], sid), sharesBefore[i], "a holder did not get back exactly what he wrapped");
        }
        assertEq(share.totalSupply(), 0);
        assertEq(
            hook.balanceOf(address(share), sid), donated, "what is left in the wrapper is not exactly the donation"
        );
        _tryToDraw(donated);
    }

    /// @notice A donation is not a way to mint: over any amount donated and wrapped, in either order, the token supply is
    ///         exactly what was wrapped, the wrapper holds exactly the supply plus the donation, and the wrapper's
    ///         holders can all take their own out.
    function testFuzz_stranger_S10_aDonationNeverMintsAndNeverChangesWhatAWrapperGetsBack(
        uint256 donated,
        uint256 wrappedA,
        uint256 wrappedB,
        bool donateFirst
    ) public {
        donated = bound(donated, 0, hook.balanceOf(mallory, sid));
        wrappedA = bound(wrappedA, 0, hook.balanceOf(alice, sid));
        wrappedB = bound(wrappedB, 0, hook.balanceOf(bob, sid));
        uint256 aliceShares = hook.balanceOf(alice, sid);
        uint256 bobShares = hook.balanceOf(bob, sid);
        if (donateFirst) _donate(mallory, donated);
        vm.prank(alice);
        share.wrap(wrappedA, alice);
        if (!donateFirst) _donate(mallory, donated);
        vm.prank(bob);
        share.wrap(wrappedB, carol);
        assertEq(share.totalSupply(), wrappedA + wrappedB, "the supply is not what was wrapped");
        assertEq(share.balanceOf(alice), wrappedA, "a donation changed what Alice was given");
        assertEq(share.balanceOf(carol), wrappedB, "a donation changed what the recipient was given");
        assertEq(hook.balanceOf(address(share), sid), wrappedA + wrappedB + donated, "supply plus donation is not held");
        vm.prank(alice);
        share.unwrap(wrappedA, alice);
        vm.prank(carol);
        share.unwrap(wrappedB, carol);
        assertEq(hook.balanceOf(alice, sid), aliceShares, "Alice did not get back exactly what she wrapped");
        assertEq(hook.balanceOf(carol, sid), 3e20 + wrappedB, "Carol did not get back exactly what she was given");
        assertEq(hook.balanceOf(bob, sid), bobShares - wrappedB);
        assertEq(hook.balanceOf(address(share), sid), donated, "what is left is not exactly the donation");
        assertEq(share.totalSupply(), 0);
    }
}
