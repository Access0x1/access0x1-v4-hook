// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {StrangerHookLpBase} from "test/utils/StrangerHookLp.sol";
import {ERC6909} from "@openzeppelin/contracts/token/ERC6909/ERC6909.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";

/// @notice A stranger against other people's shares: transfer, transferFrom, approve and setOperator. Every property
///         is tried from an address with no standing, and runs in both modes (routed and CoW).
abstract contract StrangerHookLpSharesSuite is StrangerHookLpBase {
    address internal carol = makeAddr("carol");

    function setUp() public virtual override {
        super.setUp();
        _dep(key, alice, SHARES);
        _dep(keyB, alice, SHARES);
        _dep(key, bob, SHARES);
    }

    // ── transferFrom needs standing (S1) ─────────────────────────────────────────────────────

    /// @notice A stranger with no allowance and no operator status must never move anyone's shares with transferFrom,
    ///         not one unit and not the whole balance.
    function test_stranger_S1_transferFromWithoutStandingMovesNothing() public {
        uint256 sid = _sid(key);
        uint256 held = _shares(key, alice);
        for (uint256 i; i < 3; i++) {
            uint256 amount = i == 0 ? 1 : (i == 1 ? held : type(uint256).max);
            vm.prank(mallory);
            vm.expectRevert(
                abi.encodeWithSelector(ERC6909.ERC6909InsufficientAllowance.selector, mallory, 0, amount, sid)
            );
            hook.transferFrom(alice, mallory, sid, amount);
        }
        assertEq(_shares(key, alice), held, "a stranger moved alice's shares");
        assertEq(_shares(key, mallory), 0, "a stranger received alice's shares");
    }

    /// @notice A stranger must never move the locked shares (held by 0xdead) or the hook's own, or shares of a holder
    ///         that is the zero address.
    function test_stranger_S1_lockedAndHookSharesCannotBeTaken() public {
        uint256 sid = _sid(key);
        uint256 locked = hook.balanceOf(DEAD, sid);
        assertEq(locked, hook.MIN_SHARES(), "the first deposit did not lock");
        address[3] memory victims = [DEAD, address(hook), address(0)];
        for (uint256 i; i < victims.length; i++) {
            vm.prank(mallory);
            vm.expectRevert();
            hook.transferFrom(victims[i], mallory, sid, 1);
        }
        assertEq(hook.balanceOf(DEAD, sid), locked, "locked shares moved");
        assertEq(_shares(key, mallory), 0);
    }

    /// @notice An allowance is per owner, per spender and per pool: nothing granted by or to someone else, or for
    ///         another pool, lets a stranger move alice's shares.
    function test_stranger_S1_allowancesNeverLeak() public {
        uint256 sid = _sid(key);
        uint256 sidB = _sid(keyB);
        // Alice grants carol on pool B only; bob grants mallory on pool A; carol is granted by alice, not mallory.
        vm.prank(alice);
        hook.approve(carol, sidB, 5e20);
        vm.prank(bob);
        hook.approve(mallory, sid, 5e20);

        vm.prank(carol);
        vm.expectRevert();
        hook.transferFrom(alice, carol, sid, 1); // carol holds an allowance on pool B, not on pool A
        vm.prank(mallory);
        vm.expectRevert();
        hook.transferFrom(alice, mallory, sid, 1); // mallory's allowance is bob's, not alice's
        vm.prank(mallory);
        vm.expectRevert();
        hook.transferFrom(alice, mallory, sidB, 1); // and says nothing about pool B
        vm.prank(carol);
        vm.expectRevert();
        hook.transferFrom(bob, carol, sidB, 1);

        assertEq(hook.allowance(alice, mallory, sid), 0);
        assertEq(hook.allowance(alice, mallory, sidB), 0);
        assertEq(hook.allowance(alice, carol, sid), 0);
        assertEq(hook.allowance(alice, carol, sidB), 5e20, "the grant changed");
        assertEq(_shares(key, alice), SHARES - hook.MIN_SHARES());
    }

    /// @notice An operator is per owner: bob naming mallory an operator gives her no power over alice, and a stranger
    ///         naming herself an operator of her own account gives her none over anyone else's.
    function test_stranger_S1_operatorsAreOnePerOwnerAndNeverLeak() public {
        uint256 sid = _sid(key);
        vm.prank(bob);
        hook.setOperator(mallory, true);
        vm.prank(mallory);
        hook.setOperator(mallory, true);
        vm.prank(mallory);
        hook.setOperator(alice, true); // the stranger "grants" alice: it is the stranger's own account that changes

        assertTrue(hook.isOperator(bob, mallory));
        assertFalse(hook.isOperator(alice, mallory), "an operator of bob became an operator of alice");
        assertFalse(hook.isOperator(alice, alice));
        assertFalse(hook.isOperator(bob, carol));

        vm.prank(mallory);
        vm.expectRevert();
        hook.transferFrom(alice, mallory, sid, 1);
        // What an operator of bob really may do: everything with bob's shares, in every pool bob holds, and no more.
        uint256 held = _shares(key, bob);
        vm.prank(mallory);
        hook.transferFrom(bob, mallory, sid, held);
        assertEq(_shares(key, mallory), held);
        assertEq(_shares(key, alice), SHARES - hook.MIN_SHARES(), "alice was touched");
    }

    /// @notice Revoking is final and exact: after setOperator(false) and approve(0) the former spender is a stranger.
    function test_stranger_S1_revokedStandingIsGone() public {
        uint256 sid = _sid(key);
        vm.startPrank(alice);
        hook.setOperator(carol, true);
        hook.approve(mallory, sid, 100);
        hook.setOperator(carol, false);
        hook.approve(mallory, sid, 0);
        vm.stopPrank();
        vm.prank(carol);
        vm.expectRevert();
        hook.transferFrom(alice, carol, sid, 1);
        vm.prank(mallory);
        vm.expectRevert();
        hook.transferFrom(alice, mallory, sid, 1);
    }

    /// @notice A stranger's own approve and setOperator write under the stranger's name only; the zero address is no
    ///         spender and no approver, so no entry can be made for "everyone".
    function test_stranger_S1_approveAndOperatorWriteOnlyUnderTheCaller() public {
        uint256 sid = _sid(key);
        vm.prank(mallory);
        hook.approve(carol, sid, 77);
        vm.prank(mallory);
        hook.setOperator(carol, true);
        assertEq(hook.allowance(mallory, carol, sid), 77);
        assertEq(hook.allowance(alice, carol, sid), 0);
        assertEq(hook.allowance(bob, carol, sid), 0);
        assertFalse(hook.isOperator(alice, carol));

        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSelector(ERC6909.ERC6909InvalidSpender.selector, address(0)));
        hook.approve(address(0), sid, 1);
        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSelector(ERC6909.ERC6909InvalidSpender.selector, address(0)));
        hook.setOperator(address(0), true);
    }

    // ── allowances are spent exactly (S1, S2) ────────────────────────────────────────────────

    /// @notice A finite allowance falls by exactly what is moved, never lets more through, and an infinite one is not
    ///         spent.
    function test_stranger_S1_allowanceSpentExactlyAndInfiniteIsKept() public {
        uint256 sid = _sid(key);
        vm.prank(alice);
        hook.approve(carol, sid, 1000);
        vm.prank(carol);
        hook.transferFrom(alice, carol, sid, 400);
        assertEq(hook.allowance(alice, carol, sid), 600, "the allowance was not spent exactly");
        vm.prank(carol);
        vm.expectRevert(abi.encodeWithSelector(ERC6909.ERC6909InsufficientAllowance.selector, carol, 600, 601, sid));
        hook.transferFrom(alice, carol, sid, 601);
        vm.prank(carol);
        hook.transferFrom(alice, carol, sid, 600);
        assertEq(hook.allowance(alice, carol, sid), 0);
        vm.prank(carol);
        vm.expectRevert();
        hook.transferFrom(alice, carol, sid, 1);

        vm.prank(alice);
        hook.approve(mallory, sid, type(uint256).max);
        vm.prank(mallory);
        hook.transferFrom(alice, mallory, sid, 12345);
        assertEq(hook.allowance(alice, mallory, sid), type(uint256).max, "an infinite allowance was spent");
    }

    /// @notice A spender cannot move more than the owner holds, whatever the allowance says; the owner's balance, not
    ///         the grant, is the limit.
    function test_stranger_S1_allowanceIsNeverMoreThanTheBalance() public {
        uint256 sid = _sid(key);
        uint256 held = _shares(key, alice);
        vm.prank(alice);
        hook.approve(mallory, sid, type(uint256).max);
        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSelector(ERC6909.ERC6909InsufficientBalance.selector, alice, held, held + 1, sid));
        hook.transferFrom(alice, mallory, sid, held + 1);
        // After the owner moves its shares away, the grant is worth what is left.
        vm.prank(alice);
        hook.transfer(bob, sid, held);
        vm.prank(mallory);
        vm.expectRevert();
        hook.transferFrom(alice, mallory, sid, 1);
    }

    // ── plain transfers (S1, S2, S3) ─────────────────────────────────────────────────────────

    /// @notice Nobody moves more than they hold: a transfer of one unit too many changes no balance and no supply.
    function test_stranger_S1_transferBeyondBalanceChangesNothing() public {
        uint256 sid = _sid(key);
        uint256 supply = hook.totalSupply(sid);
        uint256 aliceHeld = _shares(key, alice);
        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSelector(ERC6909.ERC6909InsufficientBalance.selector, mallory, 0, 1, sid));
        hook.transfer(alice, sid, 1);
        vm.prank(alice);
        vm.expectRevert();
        hook.transfer(bob, sid, aliceHeld + 1);
        assertEq(hook.totalSupply(sid), supply);
        assertEq(_shares(key, alice), aliceHeld);
    }

    /// @notice A transfer to oneself, of zero, to the zero address, to the hook and to the PoolManager: none mints,
    ///         burns or moves anyone else's shares, and the supply never changes. (Shares sent to the hook or the
    ///         manager are the sender's loss only.)
    function test_stranger_S2_selfZeroAndOddReceiversKeepTheSupply() public {
        uint256 sid = _sid(key);
        uint256 supply = hook.totalSupply(sid);
        uint256 held = _shares(key, alice);

        vm.startPrank(alice);
        assertTrue(hook.transfer(alice, sid, held), "self transfer");
        assertEq(_shares(key, alice), held, "a self transfer changed the balance");
        assertTrue(hook.transfer(bob, sid, 0), "zero transfer");
        vm.expectRevert(abi.encodeWithSelector(ERC6909.ERC6909InvalidReceiver.selector, address(0)));
        hook.transfer(address(0), sid, 1);
        // A self transfer of more than the balance still reverts.
        vm.expectRevert();
        hook.transfer(alice, sid, held + 1);
        hook.transfer(address(hook), sid, 10);
        hook.transfer(address(manager), sid, 20);
        vm.stopPrank();

        assertEq(hook.totalSupply(sid), supply, "the supply moved");
        assertEq(_shares(key, alice), held - 30);
        assertEq(hook.balanceOf(address(hook), sid), 10);
        assertEq(hook.balanceOf(address(manager), sid), 20);
        assertEq(_sumOfHolders(key, _noExtra()), supply, "shares appeared or vanished");
        // Shares sitting in the hook or the manager cannot be taken out by a stranger.
        vm.prank(mallory);
        vm.expectRevert();
        hook.transferFrom(address(hook), mallory, sid, 10);
        vm.prank(mallory);
        vm.expectRevert();
        hook.transferFrom(address(manager), mallory, sid, 20);
    }

    /// @notice Dust or shares pushed onto a victim, or onto the hook, never stop the victim from moving or exiting
    ///         and never change what the other holders are owed.
    function test_stranger_S3_sharesPushedOnAVictimBlockNothing() public {
        uint256 sid = _sid(key);
        (uint256 b0, uint256 b1) = _redeem(key, bob);
        _dep(key, mallory, SHARES);
        vm.startPrank(mallory);
        hook.transfer(bob, sid, 1);
        hook.transfer(address(hook), sid, 7);
        hook.transfer(alice, sid, 3);
        vm.stopPrank();

        (uint256 a0, uint256 a1) = _redeem(key, bob);
        assertGe(a0 + 2, b0, "bob's token0 fell");
        assertGe(a1 + 2, b1, "bob's token1 fell");
        uint256 bobHeld = _shares(key, bob);
        vm.prank(bob);
        hook.transfer(carol, sid, bobHeld / 2);
        _wd(key, bob, _shares(key, bob));
        _wd(key, alice, _shares(key, alice));
        assertEq(_shares(key, bob), 0);
        assertEq(_shares(key, alice), 0);
    }

    // ── fuzz: no sequence of share moves changes a total or hurts a third party ──────────────

    /// @notice Whatever strangers transfer, approve and pull between four accounts, the supply stays put, every
    ///         balance change is explained by a call whose sender or spender had standing, and a holder that was not
    ///         involved keeps its shares.
    function testFuzz_stranger_S1_randomShareMovesKeepSupplyAndUninvolvedHolders(uint256 seed) public {
        uint256 sid = _sid(key);
        _dep(key, mallory, SHARES / 2);
        uint256 supply = hook.totalSupply(sid);
        address[] memory extra = new address[](1);
        extra[0] = carol;
        uint256 curatorBefore = hook.balanceOf(curator, sid);
        uint256 lockedBefore = hook.balanceOf(DEAD, sid);

        for (uint256 i; i < 8; i++) {
            seed = uint256(keccak256(abi.encode(seed, i)));
            _randomMove(sid, seed);
            assertEq(hook.totalSupply(sid), supply, "a share move changed the supply");
            assertEq(_sumOfHolders(key, extra), supply, "shares appeared or vanished");
        }
        assertEq(hook.balanceOf(curator, sid), curatorBefore, "an uninvolved holder's shares changed");
        assertEq(hook.balanceOf(DEAD, sid), lockedBefore, "locked shares changed");
    }

    function _who(uint256 n) internal view returns (address) {
        address[4] memory who = [alice, bob, mallory, carol];
        return who[n % 4];
    }

    /// @dev One random call by a random account; a pull must have had standing, a push must have had the shares.
    function _randomMove(uint256 sid, uint256 seed) internal {
        address from = _who(seed);
        address to = _who(seed >> 8);
        address spender = _who(seed >> 16);
        uint256 amount = (seed >> 32) % (_shares(key, from) + 2);
        uint256 op = (seed >> 24) % 4;
        uint256 beforeFrom = _shares(key, from);
        if (op == 0) {
            vm.prank(from);
            try hook.transfer(to, sid, amount) {
                assertLe(amount, beforeFrom, "a push moved shares the sender did not have");
            } catch {
                assertGt(amount, beforeFrom, "a push with the shares in hand was refused");
            }
        } else if (op == 1) {
            vm.prank(from);
            hook.approve(spender, sid, amount);
        } else if (op == 2) {
            bool allowed =
                from == spender || hook.isOperator(from, spender) || hook.allowance(from, spender, sid) >= amount;
            vm.prank(spender);
            try hook.transferFrom(from, to, sid, amount) {
                assertTrue(allowed, "a pull without standing went through");
            } catch {}
        } else {
            vm.prank(from);
            hook.setOperator(spender, (seed >> 40) % 2 == 0);
        }
    }
}

contract StrangerHookLpSharesRouted is StrangerHookLpSharesSuite {
    function _cow() internal pure override returns (bool) {
        return false;
    }
}

contract StrangerHookLpSharesCoW is StrangerHookLpSharesSuite {
    function _cow() internal pure override returns (bool) {
        return true;
    }
}
