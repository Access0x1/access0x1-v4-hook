// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {StrangerShareGapsBase} from "./utils/StrangerShareGaps.sol";

/// @title StrangerShareGapsIsolationTest
/// @notice A stranger's call moves only what it names. Alice, Bob and Carol hold wrapped tokens and have approved each
///         other; Mallory is the stranger. Every test takes the whole state (balances, shares, all sixteen allowances,
///         nonces, supply, the wrapper's own shares) before and after, and asserts the exact set of cells that changed:
///         not "the victims are unchanged" but "only these cells changed".
contract StrangerShareGapsIsolationTest is StrangerShareGapsBase {
    function setUp() public {
        _gapsSetUp();
        for (uint256 i; i < 4; i++) {
            _approveWrapper(who[i]);
        }
        vm.prank(alice);
        share.wrap(4e20, alice);
        vm.prank(bob);
        share.wrap(2e20, bob);
        vm.prank(carol);
        share.wrap(1e20, carol);
        vm.prank(mallory);
        share.wrap(1e20, mallory);
        // standing allowances among the three holders, and one each to the stranger
        vm.prank(alice);
        share.approve(bob, 1e20);
        vm.prank(bob);
        share.approve(carol, type(uint256).max);
        vm.prank(carol);
        share.approve(alice, 5e19);
        vm.prank(alice);
        share.approve(mallory, 2e19);
    }

    // ── approve ──────────────────────────────────────────────────────────────────────────────

    /// @notice A stranger's `approve(spender, x)` writes the one cell allowance[stranger][spender] and nothing else, for
    ///         every spender, including a spender who already holds an allowance from a holder.
    function test_stranger_S1_approveWritesOnlyTheCallersOwnCell() public {
        for (uint256 j; j < 3; j++) {
            Snap memory before = _snap();
            vm.prank(mallory);
            share.approve(who[j], 7e19 + j);
            Snap memory after_ = _snap();
            assertEq(_changed(before, after_), _bitAllow(3, j), "approve changed something besides the caller's cell");
            assertEq(share.allowance(mallory, who[j]), 7e19 + j);
        }
    }

    /// @notice The mirror image: a holder's allowance to the stranger is not changed by anything the stranger does with
    ///         it except spending it, and spending it moves the holder's tokens only up to the allowance.
    function test_stranger_S1_aStrangersAllowanceFromAHolderIsSpentExactlyAndMovesOnlyThatHolder() public {
        Snap memory before = _snap();
        vm.prank(mallory);
        share.transferFrom(alice, mallory, 2e19);
        Snap memory after_ = _snap();
        assertEq(
            _changed(before, after_),
            _bitErc20(0) | _bitErc20(3) | _bitAllow(0, 3),
            "spending an allowance changed more than the owner, the spender and that cell"
        );
        assertEq(share.allowance(alice, mallory), 0);
        assertEq(share.balanceOf(alice), 4e20 - 2e19);
        assertEq(share.balanceOf(mallory), 1e20 + 2e19);
        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSignature("ERC20InsufficientAllowance(address,uint256,uint256)", mallory, 0, 1));
        share.transferFrom(alice, mallory, 1);
        assertEq(_changed(after_, _snap()), 0, "a refused call changed state");
    }

    // ── transfer ─────────────────────────────────────────────────────────────────────────────

    /// @notice A stranger's `transfer` moves only the stranger's balance and the recipient's, for each of the three
    ///         holders as recipient, and changes no allowance and no nonce. A transfer to himself changes nothing.
    function test_stranger_S1_transferMovesOnlyTheCallersBalanceAndTheRecipients() public {
        for (uint256 j; j < 3; j++) {
            Snap memory before = _snap();
            vm.prank(mallory);
            share.transfer(who[j], 1e19);
            assertEq(
                _changed(before, _snap()),
                _bitErc20(3) | _bitErc20(j),
                "transfer changed more than the caller's and the recipient's balances"
            );
        }
        Snap memory b2 = _snap();
        vm.prank(mallory);
        share.transfer(mallory, 1e19);
        assertEq(_changed(b2, _snap()), 0, "a self-transfer changed state");
    }

    /// @notice A stranger cannot make a transfer that leaves a holder's balance as the caller's: with the stranger holding
    ///         less than he asks, the call is refused and nothing changes, wherever the tokens would have gone.
    function test_stranger_S1_aTransferBeyondTheCallersBalanceChangesNothingForAnyRecipient() public {
        for (uint256 j; j < 3; j++) {
            Snap memory before = _snap();
            vm.prank(mallory);
            vm.expectRevert(
                abi.encodeWithSignature("ERC20InsufficientBalance(address,uint256,uint256)", mallory, 1e20, 1e20 + 1)
            );
            share.transfer(who[j], 1e20 + 1);
            assertEq(_changed(before, _snap()), 0);
        }
    }

    // ── permit ───────────────────────────────────────────────────────────────────────────────

    /// @notice The stranger signs, with his own key, a permit that names each holder as the owner and himself as the
    ///         spender, for a huge value. Each is refused (the recovered signer is the stranger, not the owner) and not a
    ///         cell of the state changes: no allowance, no nonce.
    function test_stranger_S11_aStrangersSignatureNamingAnotherOwnerChangesNothing() public {
        uint256 deadline = block.timestamp + 1 hours;
        for (uint256 i; i < 3; i++) {
            Snap memory before = _snap();
            (uint8 v, bytes32 r, bytes32 s) =
                _sign(malloryKey, who[i], mallory, type(uint256).max, share.nonces(who[i]), deadline);
            vm.expectRevert(abi.encodeWithSignature("ERC2612InvalidSigner(address,address)", mallory, who[i]));
            share.permit(who[i], mallory, type(uint256).max, deadline, v, r, s);
            assertEq(_changed(before, _snap()), 0, "a forged permit changed state");
        }
    }

    /// @notice A holder's own valid permit, submitted by the stranger, changes exactly two cells: the holder's allowance
    ///         to the named spender and the holder's nonce. The stranger who submitted it gains nothing.
    function test_stranger_S11_aSubmittedPermitChangesOnlyTheOwnersAllowanceAndNonce() public {
        uint256 deadline = block.timestamp + 1 hours;
        Snap memory before = _snap();
        (uint8 v, bytes32 r, bytes32 s) = _sign(aliceKey, alice, bob, 3e20, 0, deadline);
        vm.prank(mallory);
        share.permit(alice, bob, 3e20, deadline, v, r, s);
        assertEq(
            _changed(before, _snap()),
            _bitAllow(0, 1) | _bitNonce(0),
            "a permit changed more than the owner's allowance and nonce"
        );
        assertEq(share.allowance(alice, bob), 3e20);
        assertEq(share.allowance(alice, mallory), 2e19, "the submitter's allowance moved");
    }

    // ── wrap and unwrap ──────────────────────────────────────────────────────────────────────

    /// @notice A stranger's wrap to a third party changes exactly: the stranger's shares, the recipient's tokens, the
    ///         supply and the wrapper's shares. An unwrap to a third party changes the stranger's tokens, the recipient's
    ///         shares, the supply and the wrapper's shares. Nobody else's cell moves.
    function test_stranger_S1_wrapAndUnwrapToAThirdPartyChangeOnlyTheNamedCells() public {
        for (uint256 j; j < 3; j++) {
            Snap memory before = _snap();
            vm.prank(mallory);
            share.wrap(1e19, who[j]);
            assertEq(
                _changed(before, _snap()),
                _bitHeld(3) | _bitErc20(j) | BIT_SUPPLY | BIT_WRAPPER,
                "wrap changed more than the named cells"
            );
        }
        for (uint256 j; j < 3; j++) {
            Snap memory before = _snap();
            vm.prank(mallory);
            share.unwrap(1e19, who[j]);
            assertEq(
                _changed(before, _snap()),
                _bitErc20(3) | _bitHeld(j) | BIT_SUPPLY | BIT_WRAPPER,
                "unwrap changed more than the named cells"
            );
        }
    }
}
