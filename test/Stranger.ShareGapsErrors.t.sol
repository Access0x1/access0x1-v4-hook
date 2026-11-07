// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Access0x1Share} from "src/Access0x1Share.sol";
import {StrangerShareGapsBase} from "./utils/StrangerShareGaps.sol";

/// @title StrangerShareGapsErrorsTest
/// @notice The wrapper's refusals, each with the exact error and its arguments, and each proved to be for the reason it
///         names: the same call goes through once that one cause is taken away. A refusal for some other reason (a
///         missing approval where a missing balance is claimed, say) would pass a bare `expectRevert` and fail here.
contract StrangerShareGapsErrorsTest is StrangerShareGapsBase {
    function setUp() public {
        _gapsSetUp();
    }

    function _erc6909NoAllowance(uint256 have, uint256 need) internal view returns (bytes memory) {
        return abi.encodeWithSignature(
            "ERC6909InsufficientAllowance(address,uint256,uint256,uint256)", address(share), have, need, sid
        );
    }

    function _erc6909NoBalance(address from, uint256 have, uint256 need) internal view returns (bytes memory) {
        return
            abi.encodeWithSignature(
                "ERC6909InsufficientBalance(address,uint256,uint256,uint256)", from, have, need, sid
            );
    }

    function _erc20NoBalance(address from, uint256 have, uint256 need) internal pure returns (bytes memory) {
        return abi.encodeWithSignature("ERC20InsufficientBalance(address,uint256,uint256)", from, have, need);
    }

    function _erc20NoAllowance(address spender, uint256 have, uint256 need) internal pure returns (bytes memory) {
        return abi.encodeWithSignature("ERC20InsufficientAllowance(address,uint256,uint256)", spender, have, need);
    }

    // ── wrap ─────────────────────────────────────────────────────────────────────────────────

    /// @notice A stranger who holds shares but never approved the wrapper on the hook cannot wrap: the hook refuses with
    ///         the allowance error naming the wrapper, zero allowed, the amount wanted. Once he approves, the same call
    ///         mints exactly that amount to him. Nothing moves in the refused call.
    function test_stranger_S1_wrapWithNoApprovalRefusesWithTheExactAllowanceError() public {
        uint256 amount = 2e20;
        Snap memory before = _snap();
        vm.prank(mallory);
        vm.expectRevert(_erc6909NoAllowance(0, amount));
        share.wrap(amount, mallory);
        assertEq(_changed(before, _snap()), 0, "the refused wrap changed state");
        _approveWrapper(mallory);
        vm.prank(mallory);
        share.wrap(amount, mallory);
        assertEq(share.balanceOf(mallory), amount, "the same call did not work once approved");
    }

    /// @notice A finite approval that is too small is refused with the allowance error carrying what is left; wrapping
    ///         exactly what is left works and spends it to zero on the hook.
    function test_stranger_S1_wrapBeyondAFiniteApprovalRefusesWithTheExactAllowanceError() public {
        vm.prank(mallory);
        hook.approve(address(share), sid, 1e20);
        vm.prank(mallory);
        vm.expectRevert(_erc6909NoAllowance(1e20, 1e20 + 1));
        share.wrap(1e20 + 1, mallory);
        vm.prank(mallory);
        share.wrap(1e20, mallory);
        assertEq(hook.allowance(mallory, address(share), sid), 0, "the approval was not spent to zero");
        assertEq(share.balanceOf(mallory), 1e20);
    }

    /// @notice With a full approval but fewer shares than asked, the hook refuses with the balance error naming the
    ///         stranger, what he holds and what he asked for. Asking for exactly what he holds works.
    function test_stranger_S2_wrapMoreThanHeldRefusesWithTheExactBalanceError() public {
        _approveWrapper(mallory);
        uint256 held = hook.balanceOf(mallory, sid);
        vm.prank(mallory);
        vm.expectRevert(_erc6909NoBalance(mallory, held, held + 1));
        share.wrap(held + 1, mallory);
        vm.prank(mallory);
        vm.expectRevert(_erc6909NoBalance(mallory, held, type(uint256).max));
        share.wrap(type(uint256).max, mallory);
        vm.prank(mallory);
        share.wrap(held, mallory);
        assertEq(share.balanceOf(mallory), held, "the same call did not work with the amount he holds");
        assertEq(hook.balanceOf(mallory, sid), 0);
    }

    /// @notice Wrapping to the zero address is refused by the token with the invalid-receiver error, and the whole call
    ///         is undone: the shares stay with the caller, nothing is minted. To any other recipient the call works.
    function test_stranger_S2_wrapToTheZeroAddressRefusesAndLosesNothing() public {
        _approveWrapper(mallory);
        Snap memory before = _snap();
        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSignature("ERC20InvalidReceiver(address)", address(0)));
        share.wrap(1e20, address(0));
        assertEq(_changed(before, _snap()), 0, "the refused wrap changed state");
        vm.prank(mallory);
        share.wrap(1e20, bob);
        assertEq(share.balanceOf(bob), 1e20, "the same call did not work with a real recipient");
    }

    // ── unwrap ───────────────────────────────────────────────────────────────────────────────

    /// @notice Unwrapping more tokens than the caller holds is refused with the token's balance error carrying the
    ///         caller, his balance and the amount; a stranger with no tokens holds zero. Unwrapping what he holds works.
    function test_stranger_S1_unwrapMoreThanHeldRefusesWithTheExactBalanceError() public {
        _approveWrapper(bob);
        vm.prank(bob);
        share.wrap(1e20, bob);
        Snap memory before = _snap();
        vm.prank(mallory);
        vm.expectRevert(_erc20NoBalance(mallory, 0, 1));
        share.unwrap(1, mallory);
        vm.prank(bob);
        vm.expectRevert(_erc20NoBalance(bob, 1e20, 1e20 + 1));
        share.unwrap(1e20 + 1, bob);
        assertEq(_changed(before, _snap()), 0, "a refused unwrap changed state");
        vm.prank(bob);
        share.unwrap(1e20, bob);
        assertEq(hook.balanceOf(bob, sid), 3e20, "the same call did not work with the amount he holds");
    }

    /// @notice Unwrapping to the zero address is refused by the hook with the invalid-receiver error and the burn is
    ///         undone with it: the caller keeps his tokens. To a real recipient the call works.
    function test_stranger_S2_unwrapToTheZeroAddressRefusesAndKeepsTheTokens() public {
        _approveWrapper(bob);
        vm.prank(bob);
        share.wrap(1e20, bob);
        Snap memory before = _snap();
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSignature("ERC6909InvalidReceiver(address)", address(0)));
        share.unwrap(1e20, address(0));
        assertEq(_changed(before, _snap()), 0, "the refused unwrap changed state");
        vm.prank(bob);
        share.unwrap(1e20, carol);
        assertEq(hook.balanceOf(carol, sid), 4e20, "the same call did not work with a real recipient");
    }

    // ── transfer, transferFrom, approve ──────────────────────────────────────────────────────

    /// @notice A transfer of more than the sender holds is refused with the balance error naming him; of exactly what he
    ///         holds it works. A transfer to the zero address is refused with the receiver error; to anyone else it works.
    function test_stranger_S2_transferRefusesWithTheExactBalanceAndReceiverErrors() public {
        _approveWrapper(mallory);
        vm.prank(mallory);
        share.wrap(2e20, mallory);
        vm.startPrank(mallory);
        vm.expectRevert(_erc20NoBalance(mallory, 2e20, 2e20 + 1));
        share.transfer(bob, 2e20 + 1);
        vm.expectRevert(abi.encodeWithSignature("ERC20InvalidReceiver(address)", address(0)));
        share.transfer(address(0), 1);
        share.transfer(bob, 2e20);
        vm.stopPrank();
        assertEq(share.balanceOf(bob), 2e20, "the same transfer did not work with the amount he holds");
        assertEq(share.balanceOf(mallory), 0);
    }

    /// @notice `transferFrom` without an allowance is refused with the allowance error naming the caller and zero; with
    ///         too small an allowance, with what is left; with enough allowance but too few tokens held by the owner,
    ///         with the owner's balance error (the allowance is read first). After each cause is removed, the call works.
    function test_stranger_S1_transferFromRefusesWithTheExactAllowanceAndBalanceErrors() public {
        _approveWrapper(bob);
        vm.prank(bob);
        share.wrap(2e20, bob);
        vm.prank(mallory);
        vm.expectRevert(_erc20NoAllowance(mallory, 0, 1));
        share.transferFrom(bob, mallory, 1);
        vm.prank(bob);
        share.approve(mallory, 5e19);
        vm.prank(mallory);
        vm.expectRevert(_erc20NoAllowance(mallory, 5e19, 5e19 + 1));
        share.transferFrom(bob, mallory, 5e19 + 1);
        vm.prank(bob);
        share.approve(mallory, type(uint256).max);
        vm.prank(mallory);
        vm.expectRevert(_erc20NoBalance(bob, 2e20, 2e20 + 1));
        share.transferFrom(bob, mallory, 2e20 + 1);
        vm.prank(mallory);
        share.transferFrom(bob, mallory, 2e20);
        assertEq(share.balanceOf(mallory), 2e20, "the same call did not work once the causes were removed");
        assertEq(share.balanceOf(bob), 0);
    }

    /// @notice A zero spender cannot be approved (the token refuses with the spender error); any other spender can.
    function test_stranger_S2_approveOfTheZeroSpenderRefuses() public {
        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSignature("ERC20InvalidSpender(address)", address(0)));
        share.approve(address(0), 1);
        vm.prank(mallory);
        share.approve(bob, 1);
        assertEq(share.allowance(mallory, bob), 1);
    }

    // ── permit ───────────────────────────────────────────────────────────────────────────────

    function _invalidSigner(address signer, address owner) internal pure returns (bytes memory) {
        return abi.encodeWithSignature("ERC2612InvalidSigner(address,address)", signer, owner);
    }

    /// @notice A permit for Alice signed by a stranger's key is refused with the signer error naming the stranger's
    ///         address as the signer and Alice as the owner. Signed by Alice's key, the same call works.
    function test_stranger_S11_permitSignedByAStrangerForAnotherOwnerNamesBothInTheError() public {
        uint256 deadline = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _sign(malloryKey, alice, mallory, 9e20, 0, deadline);
        vm.expectRevert(_invalidSigner(mallory, alice));
        share.permit(alice, mallory, 9e20, deadline, v, r, s);
        assertEq(share.allowance(alice, mallory), 0);
        assertEq(share.nonces(alice), 0, "a refused permit spent the owner's nonce");
        (v, r, s) = _sign(aliceKey, alice, mallory, 9e20, 0, deadline);
        share.permit(alice, mallory, 9e20, deadline, v, r, s);
        assertEq(share.allowance(alice, mallory), 9e20, "the same call did not work with the owner's own signature");
    }

    /// @notice A signature altered after signing (another spender, another value, another deadline) recovers to some
    ///         other address: the error names exactly that address (computed here by recovering the signature over the
    ///         altered fields) and Alice. With the signed fields, the call works.
    function test_stranger_S11_aSignatureAlteredAfterSigningRecoversToAnotherSignerAndIsRefused() public {
        uint256 deadline = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _sign(aliceKey, alice, bob, 1e20, 0, deadline);
        address other = ecrecover(_digest(alice, mallory, 1e20, 0, deadline), v, r, s);
        assertTrue(other != address(0) && other != alice, "the altered digest recovered to the owner");
        vm.expectRevert(_invalidSigner(other, alice));
        share.permit(alice, mallory, 1e20, deadline, v, r, s);
        other = ecrecover(_digest(alice, bob, 1e21, 0, deadline), v, r, s);
        vm.expectRevert(_invalidSigner(other, alice));
        share.permit(alice, bob, 1e21, deadline, v, r, s);
        other = ecrecover(_digest(alice, bob, 1e20, 0, deadline + 1), v, r, s);
        vm.expectRevert(_invalidSigner(other, alice));
        share.permit(alice, bob, 1e20, deadline + 1, v, r, s);
        assertEq(share.nonces(alice), 0);
        share.permit(alice, bob, 1e20, deadline, v, r, s);
        assertEq(share.allowance(alice, bob), 1e20, "the same call did not work with the signed fields");
    }

    /// @notice An expired permit is refused with the expiry error carrying the deadline, and spends no nonce. A permit
    ///         submitted at the very second of its deadline is still good (the check is strictly after).
    function test_stranger_S11_anExpiredPermitRefusesWithTheDeadlineAndTheLastSecondIsGood() public {
        uint256 deadline = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _sign(aliceKey, alice, bob, 1e20, 0, deadline);
        vm.warp(deadline + 1);
        vm.expectRevert(abi.encodeWithSignature("ERC2612ExpiredSignature(uint256)", deadline));
        share.permit(alice, bob, 1e20, deadline, v, r, s);
        assertEq(share.nonces(alice), 0, "an expired permit spent the nonce");
        vm.warp(deadline);
        share.permit(alice, bob, 1e20, deadline, v, r, s);
        assertEq(share.allowance(alice, bob), 1e20, "the same permit was refused at its own deadline");
    }

    /// @notice A permit used once cannot be used again: the second use is checked against the next nonce, so the
    ///         signature recovers to another address and the error names it (computed here against nonce 1). The
    ///         allowance Alice set in between is not reset by the replay.
    function test_stranger_S11_aReplayedPermitRefusesWithTheSignerErrorForTheNextNonce() public {
        uint256 deadline = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _sign(aliceKey, alice, bob, 1e20, 0, deadline);
        share.permit(alice, bob, 1e20, deadline, v, r, s);
        vm.prank(alice);
        share.approve(bob, 3e20);
        address other = ecrecover(_digest(alice, bob, 1e20, 1, deadline), v, r, s);
        vm.expectRevert(_invalidSigner(other, alice));
        share.permit(alice, bob, 1e20, deadline, v, r, s);
        assertEq(share.allowance(alice, bob), 3e20, "the replay reset the allowance");
        assertEq(share.nonces(alice), 1);
        (v, r, s) = _sign(aliceKey, alice, bob, 1e20, 1, deadline);
        share.permit(alice, bob, 1e20, deadline, v, r, s);
        assertEq(share.allowance(alice, bob), 1e20, "a fresh permit at the next nonce was refused");
    }

    /// @notice A signature that is not a signature at all (all zero) is refused by the signature check itself, with its
    ///         own error, not by the signer comparison. A real one works.
    function test_stranger_S11_aZeroSignatureRefusesWithTheSignatureError() public {
        uint256 deadline = block.timestamp + 1 hours;
        vm.expectRevert(abi.encodeWithSignature("ECDSAInvalidSignature()"));
        share.permit(alice, mallory, 1, deadline, 0, bytes32(0), bytes32(0));
        (uint8 v, bytes32 r, bytes32 s) = _sign(aliceKey, alice, mallory, 1, 0, deadline);
        share.permit(alice, mallory, 1, deadline, v, r, s);
        assertEq(share.allowance(alice, mallory), 1);
    }
}
