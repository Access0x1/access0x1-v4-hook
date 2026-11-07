// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {StrangerShareGapsBase} from "./utils/StrangerShareGaps.sol";

/// @title StrangerShareGapsHostileTest
/// @notice Recipients that a stranger names to hurt others or to break the books: the wrapper itself, the hook, and a
///         contract that cannot receive anything. A wrapped or unwrapped amount sent there is the sender's own choice
///         and his own loss at worst; what must never happen is a loss to anyone else, a token without a share behind
///         it, or a holder who can no longer get his shares out.
contract StrangerShareGapsHostileTest is StrangerShareGapsBase {
    address[3] internal hostile;

    function setUp() public {
        _gapsSetUp();
        for (uint256 i; i < 4; i++) {
            _approveWrapper(who[i]);
        }
        vm.prank(alice);
        share.wrap(5e20, alice);
        vm.prank(bob);
        share.wrap(2e20, bob);
        vm.prank(carol);
        share.wrap(1e20, carol);
        hostile = [address(share), address(hook), address(deaf)];
    }

    function _everyHolderCanLeave() internal {
        uint256[3] memory tokens = [share.balanceOf(alice), share.balanceOf(bob), share.balanceOf(carol)];
        uint256[3] memory sharesBefore =
            [hook.balanceOf(alice, sid), hook.balanceOf(bob, sid), hook.balanceOf(carol, sid)];
        for (uint256 i; i < 3; i++) {
            vm.prank(who[i]);
            share.unwrap(tokens[i], who[i]);
            assertEq(hook.balanceOf(who[i], sid), sharesBefore[i] + tokens[i], "a holder did not get his shares back");
            assertEq(share.balanceOf(who[i]), 0);
        }
    }

    // ── wrap to a hostile recipient ──────────────────────────────────────────────────────────

    /// @notice Wrapping to the wrapper, the hook or a contract that cannot receive is accepted (an ERC-20 mint has no
    ///         receiver hook) and changes exactly: the stranger's shares, the recipient's tokens, the supply and the
    ///         wrapper's shares. The new tokens are covered share for share, nobody else's cell moves, and every
    ///         honest holder can still take all of his shares out afterwards.
    function test_stranger_S10_wrapToAHostileRecipientIsCoveredAndCostsNobodyElse() public {
        uint256 amount = 1e20;
        for (uint256 k; k < 3; k++) {
            Snap memory before = _snap();
            uint256 toBefore = share.balanceOf(hostile[k]);
            vm.prank(mallory);
            share.wrap(amount, hostile[k]);
            assertEq(
                _changed(before, _snap()),
                _bitHeld(3) | BIT_SUPPLY | BIT_WRAPPER,
                "wrap to a hostile recipient changed more than the stranger's shares, the supply and the wrapper's"
            );
            assertEq(share.balanceOf(hostile[k]) - toBefore, amount, "the recipient was not given exactly the amount");
            assertEq(hook.balanceOf(address(share), sid), share.totalSupply(), "the supply is not covered one for one");
        }
        _everyHolderCanLeave();
        assertEq(
            hook.balanceOf(address(share), sid), share.totalSupply(), "after everyone left, not covered one for one"
        );
        assertEq(share.totalSupply(), 3 * amount);
    }

    /// @notice The tokens a stranger parks at the wrapper, the hook or a deaf contract cannot be moved by anyone else:
    ///         a `transferFrom` out of those addresses is refused with the allowance error for the caller and zero.
    function test_stranger_S1_tokensParkedAtAHostileRecipientCannotBeTakenByAnotherStranger() public {
        address thief = address(uint160(0xBAD));
        for (uint256 k; k < 3; k++) {
            vm.prank(mallory);
            share.wrap(1e19, hostile[k]);
            vm.prank(thief);
            vm.expectRevert(
                abi.encodeWithSignature("ERC20InsufficientAllowance(address,uint256,uint256)", thief, 0, 1e19)
            );
            share.transferFrom(hostile[k], thief, 1e19);
            assertEq(share.balanceOf(thief), 0);
            assertEq(share.allowance(hostile[k], thief), 0);
        }
    }

    // ── unwrap to a hostile recipient ────────────────────────────────────────────────────────

    /// @notice Unwrapping to the hook or to a contract that cannot receive moves the shares there and burns the caller's
    ///         tokens: the books stay one for one, and the changes are exactly the caller's tokens, the supply and the
    ///         wrapper's shares. Nobody else is touched.
    function test_stranger_S10_unwrapToTheHookOrADeafContractKeepsTheBooksCovered() public {
        vm.prank(mallory);
        share.wrap(3e20, mallory);
        address[2] memory targets = [address(hook), address(deaf)];
        for (uint256 k; k < 2; k++) {
            Snap memory before = _snap();
            uint256 heldBefore = hook.balanceOf(targets[k], sid);
            vm.prank(mallory);
            share.unwrap(1e20, targets[k]);
            assertEq(
                _changed(before, _snap()),
                _bitErc20(3) | BIT_SUPPLY | BIT_WRAPPER,
                "unwrap to a hostile recipient changed more than the caller's tokens, the supply, the wrapper's shares"
            );
            assertEq(
                hook.balanceOf(targets[k], sid) - heldBefore, 1e20, "the recipient was not given exactly the amount"
            );
            assertEq(hook.balanceOf(address(share), sid), share.totalSupply(), "the supply is not covered one for one");
        }
        _everyHolderCanLeave();
        assertEq(
            hook.balanceOf(address(share), sid), share.totalSupply(), "not covered one for one after everyone left"
        );
        assertEq(share.totalSupply(), 1e20, "the stranger's remaining tokens are not the only ones left");
    }

    /// @notice Unwrapping to the wrapper itself burns the caller's tokens and leaves the shares in the wrapper: the
    ///         wrapper now holds more shares than there are tokens, by exactly the amount, and nobody else is touched.
    ///         The surplus is not claimable by any account: the stranger gets nothing back, and the other holders still
    ///         receive exactly what they wrapped.
    function test_stranger_S2_unwrapToTheWrapperItselfLeavesASurplusNobodyCanTake() public {
        vm.prank(mallory);
        share.wrap(3e20, mallory);
        Snap memory before = _snap();
        vm.prank(mallory);
        share.unwrap(1e20, address(share));
        assertEq(
            _changed(before, _snap()),
            _bitErc20(3) | BIT_SUPPLY,
            "unwrap to the wrapper changed more than the caller's tokens and the supply"
        );
        assertEq(hook.balanceOf(address(share), sid), share.totalSupply() + 1e20, "the surplus is not the amount");
        assertEq(hook.balanceOf(mallory, sid), 0, "the stranger got shares back");
        // every account tries to draw the surplus out through the public ABI: none of it works
        address thief = address(uint160(0xBAD));
        vm.startPrank(thief);
        vm.expectRevert(abi.encodeWithSignature("ERC20InsufficientBalance(address,uint256,uint256)", thief, 0, 1));
        share.unwrap(1, thief);
        vm.expectRevert(
            abi.encodeWithSignature(
                "ERC6909InsufficientAllowance(address,uint256,uint256,uint256)", thief, 0, 1e20, sid
            )
        );
        hook.transferFrom(address(share), thief, sid, 1e20);
        vm.stopPrank();
        _everyHolderCanLeave();
        assertEq(hook.balanceOf(address(share), sid), share.totalSupply() + 1e20, "the surplus changed");
    }
}
