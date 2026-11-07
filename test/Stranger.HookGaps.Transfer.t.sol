// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {ERC6909} from "@openzeppelin/contracts/token/ERC6909/ERC6909.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {RecordingPlugin} from "test/utils/Plugins.sol";
import {StrangerHookGapsBase} from "test/utils/StrangerHookGaps.sol";

/// @notice An ERC-6909 share move of ZERO shares, made by a stranger. OpenZeppelin lets `transferFrom(victim, x, id, 0)`
///         through with no allowance (spending nothing needs nothing), and the hook then tells the pool's plug-in. These
///         tests pin the safe side: whatever a zero pull or a zero transfer does or does not do, the victim's balance,
///         allowance, operator status, locked shares, the unvested fee shares, the supply, the exit and the plug-in's
///         points are exactly what they would have been without it; the stranger gains nothing; and a pull of even one
///         share without an allowance is still refused.
abstract contract StrangerHookGapsTransferTests is StrangerHookGapsBase {
    using PoolIdLibrary for PoolKey;

    address internal constant DEAD = address(0xdead);
    bytes32 internal constant MOVED_TOPIC = keccak256("Moved(bytes32,address,address,uint256,address)");

    /// @dev Everything a share move could touch, read through public getters only.
    struct Books {
        uint256 victim;
        uint256 receiver;
        uint256 stranger;
        uint256 supply;
        uint256 locked;
        uint256 hookHeld;
        uint256 unvested;
        uint256 allowance;
        bool operator;
        uint256 claims0;
        uint256 claims1;
        uint256 victimTok0;
        uint256 victimTok1;
        uint256 strangerTok0;
        uint256 strangerTok1;
    }

    function setUp() public {
        _setUpGaps();
        PoolKey[3] memory ks = _pools();
        for (uint256 i; i < 3; i++) {
            _deposit(ks[i], alice, 1e21);
            _deposit(ks[i], bob, 5e20);
            _deposit(ks[i], mallory, 2e18);
        }
    }

    // ── helpers ──────────────────────────────────────────────────────────────────────────────

    function _pools() internal view returns (PoolKey[3] memory ks) {
        ks = [key, keyP, keyS];
    }

    function _books(PoolKey memory k, address victim, address receiver) internal view returns (Books memory b) {
        uint256 sid = _sid(k);
        b.victim = hook.balanceOf(victim, sid);
        b.receiver = hook.balanceOf(receiver, sid);
        b.stranger = hook.balanceOf(mallory, sid);
        b.supply = hook.totalSupply(sid);
        b.locked = hook.balanceOf(DEAD, sid);
        b.hookHeld = hook.balanceOf(address(hook), sid);
        b.unvested = _st(k).unvested;
        b.allowance = hook.allowance(victim, mallory, sid);
        b.operator = hook.isOperator(victim, mallory);
        b.claims0 = _claims(currency0);
        b.claims1 = _claims(currency1);
        b.victimTok0 = _tok(currency0).balanceOf(victim);
        b.victimTok1 = _tok(currency1).balanceOf(victim);
        b.strangerTok0 = _tok(currency0).balanceOf(mallory);
        b.strangerTok1 = _tok(currency1).balanceOf(mallory);
    }

    function _same(Books memory a, Books memory b, string memory what) internal pure {
        assertEq(a.victim, b.victim, string.concat(what, ": the victim's shares moved"));
        assertEq(a.receiver, b.receiver, string.concat(what, ": the receiver's shares moved"));
        assertEq(a.stranger, b.stranger, string.concat(what, ": the stranger's shares moved"));
        assertEq(a.supply, b.supply, string.concat(what, ": the supply moved"));
        assertEq(a.locked, b.locked, string.concat(what, ": the locked shares moved"));
        assertEq(a.hookHeld, b.hookHeld, string.concat(what, ": the hook's unvested fee shares moved"));
        assertEq(a.unvested, b.unvested, string.concat(what, ": the unvested books moved"));
        assertEq(a.allowance, b.allowance, string.concat(what, ": the victim's allowance changed"));
        assertEq(a.operator, b.operator, string.concat(what, ": the victim's operator status changed"));
        assertEq(a.claims0, b.claims0, string.concat(what, ": the hook's claims moved (token0)"));
        assertEq(a.claims1, b.claims1, string.concat(what, ": the hook's claims moved (token1)"));
        assertEq(a.victimTok0, b.victimTok0, string.concat(what, ": the victim's token0 moved"));
        assertEq(a.victimTok1, b.victimTok1, string.concat(what, ": the victim's token1 moved"));
        assertEq(a.strangerTok0, b.strangerTok0, string.concat(what, ": the stranger's token0 moved"));
        assertEq(a.strangerTok1, b.strangerTok1, string.concat(what, ": the stranger's token1 moved"));
    }

    /// @dev `caller` asks the hook to move `amount` shares of `k` from `from` to `to`. The outcome is not asserted:
    ///      the properties are about what is left, whether or not the call went through.
    function _pull(address caller, address from, address to, PoolKey memory k, uint256 amount)
        internal
        returns (bool ok)
    {
        vm.prank(caller);
        (ok,) = address(hook).call(abi.encodeCall(hook.transferFrom, (from, to, _sid(k), amount)));
    }

    function _push(address caller, address to, PoolKey memory k, uint256 amount) internal returns (bool ok) {
        vm.prank(caller);
        (ok,) = address(hook).call(abi.encodeCall(hook.transfer, (to, _sid(k), amount)));
    }

    // ── S1: nothing of the victim's moves ────────────────────────────────────────────────────

    /// @notice A stranger who pulls ZERO shares from a victim, to anyone, with or without an allowance, changes nothing
    ///         of the victim's: not the shares, the allowance, the operator status, the tokens, the supply, the
    ///         hook's claims. The victim's exit pays exactly what it would have paid without the pull. A pull of one
    ///         share without an allowance is still refused with the exact error, so the allowance check is the
    ///         barrier, not luck.
    function test_stranger_S1_zeroPullLeavesTheVictimsBooksAndExitAlone() public {
        PoolKey[3] memory ks = _pools();
        address fresh = makeAddr("fresh receiver");
        for (uint256 i; i < 3; i++) {
            PoolKey memory k = ks[i];
            uint256 sid = _sid(k);
            vm.prank(alice);
            hook.approve(mallory, sid, 7);
            Books memory before_ = _books(k, alice, fresh);

            // The barrier: one share needs an allowance, and eight shares need more than the seven given.
            vm.prank(mallory);
            vm.expectRevert(abi.encodeWithSelector(ERC6909.ERC6909InsufficientAllowance.selector, mallory, 7, 8, sid));
            hook.transferFrom(alice, mallory, sid, 8);
            vm.prank(mallory);
            vm.expectRevert(abi.encodeWithSelector(ERC6909.ERC6909InsufficientAllowance.selector, mallory, 0, 1, sid));
            hook.transferFrom(bob, mallory, sid, 1);

            uint256 snap = vm.snapshotState();
            (uint256 c0, uint256 c1) = _withdraw(k, alice, before_.victim);
            assertTrue(vm.revertToState(snap));

            _pull(mallory, alice, mallory, k, 0);
            _pull(mallory, alice, fresh, k, 0);
            _pull(mallory, alice, alice, k, 0);
            _pull(mallory, alice, bob, k, 0);
            _pull(fresh, alice, mallory, k, 0);
            _same(before_, _books(k, alice, fresh), "after the zero pulls");

            (uint256 o0, uint256 o1) = _withdraw(k, alice, before_.victim);
            assertEq(o0, c0, "the exit paid a different amount of token0 after zero pulls");
            assertEq(o1, c1, "the exit paid a different amount of token1 after zero pulls");
        }
    }

    /// @notice The shares nobody owns in the ordinary sense, the locked ones and the unvested fee the hook holds for
    ///         the curator, cannot be touched by a zero pull either: they stay exactly as they were, the unvested
    ///         books equal the hook's own balance, and the curator is paid exactly what vesting alone gives.
    function test_stranger_S1_zeroPullFromTheHookAndFromTheLockedSharesChangesNothing() public {
        _churn(keyP, 25, 1e19);
        hook.checkpoint(keyP);
        uint256 sid = _sid(keyP);
        assertGt(_st(keyP).unvested, 0, "the fixture charged no fee");
        assertEq(hook.balanceOf(address(hook), sid), _st(keyP).unvested);
        assertEq(hook.balanceOf(DEAD, sid), hook.MIN_SHARES());
        Books memory before_ = _books(keyP, alice, mallory);

        uint256 snap = vm.snapshotState();
        vm.warp(block.timestamp + 8 days);
        hook.checkpoint(keyP);
        uint256 curatorShares = _shares(keyP, curator);
        uint256 supply = hook.totalSupply(sid);
        assertTrue(vm.revertToState(snap));

        _pull(mallory, address(hook), mallory, keyP, 0);
        _pull(mallory, DEAD, mallory, keyP, 0);
        _pull(mallory, address(hook), DEAD, keyP, 0);
        _pull(mallory, DEAD, address(hook), keyP, 0);
        _push(mallory, address(hook), keyP, 0);
        _same(before_, _books(keyP, alice, mallory), "after the zero pulls from the hook and the dead address");
        assertEq(hook.balanceOf(address(hook), sid), _st(keyP).unvested, "the hook's balance left its books");

        vm.warp(block.timestamp + 8 days);
        hook.checkpoint(keyP);
        assertEq(_shares(keyP, curator), curatorShares, "the curator was paid something other than the schedule");
        assertEq(hook.totalSupply(sid), supply, "the supply differs from the run without the pulls");
        assertEq(hook.balanceOf(DEAD, sid), hook.MIN_SHARES(), "the locked shares moved");
    }

    /// @notice A ZERO transfer by a stranger who holds shares, to the victim, to the hook, to the dead address, to
    ///         itself, to a fresh address, moves nothing: every balance is as it was.
    function test_stranger_S1_zeroTransferByAStrangerMovesNothing() public {
        PoolKey[3] memory ks = _pools();
        address nobody = makeAddr("nobody");
        for (uint256 i; i < 3; i++) {
            PoolKey memory k = ks[i];
            Books memory before_ = _books(k, alice, bob);
            uint256 nobodyBefore = hook.balanceOf(nobody, _sid(k));
            _push(mallory, alice, k, 0);
            _push(mallory, bob, k, 0);
            _push(mallory, address(hook), k, 0);
            _push(mallory, DEAD, k, 0);
            _push(mallory, mallory, k, 0);
            _push(mallory, nobody, k, 0);
            _push(nobody, alice, k, 0);
            _push(nobody, mallory, k, 0);
            _same(before_, _books(k, alice, bob), "after the zero transfers");
            assertEq(hook.balanceOf(nobody, _sid(k)), nobodyBefore, "a zero transfer gave a fresh address shares");
            // And a transfer of one share, from an account that has none, is refused with the exact error.
            vm.prank(nobody);
            vm.expectRevert(abi.encodeWithSelector(ERC6909.ERC6909InsufficientBalance.selector, nobody, 0, 1, _sid(k)));
            hook.transfer(alice, _sid(k), 1);
        }
    }

    // ── S2: the plug-in's books ──────────────────────────────────────────────────────────────

    /// @notice The points plug-in keeps the hook's balance as its truth and settles an account whenever it is told. A
    ///         zero pull or a zero transfer that makes it settle the victim must not change what the victim has
    ///         earned: with pulls at any moment, the victim's points, the receiver's and a third party's equal those of
    ///         a run with no pull, to the point.
    function test_stranger_S2_zeroMovesDoNotChangeAnyonesPoints() public {
        address fresh = makeAddr("fresh receiver");
        vm.warp(block.timestamp + 1 hours);
        uint256 snap = vm.snapshotState();

        vm.warp(block.timestamp + 1 days);
        uint256[4] memory control = _pointsOf(alice, bob, mallory, fresh);
        assertGt(control[0], 0, "the victim earned nothing in a day");
        assertGt(control[1], 0);
        assertTrue(vm.revertToState(snap));

        vm.warp(block.timestamp + 6 hours);
        _pull(mallory, alice, mallory, keyP, 0);
        vm.warp(block.timestamp + 6 hours);
        _pull(fresh, alice, fresh, keyP, 0);
        _push(mallory, alice, keyP, 0);
        _push(fresh, bob, keyP, 0);
        vm.warp(block.timestamp + 6 hours);
        _pull(mallory, bob, alice, keyP, 0);
        vm.warp(block.timestamp + 6 hours);
        uint256[4] memory after_ = _pointsOf(alice, bob, mallory, fresh);
        for (uint256 i; i < 4; i++) {
            assertEq(after_[i], control[i], "a zero move changed someone's points");
        }
    }

    function _pointsOf(address a, address b, address c, address d) internal view returns (uint256[4] memory p) {
        p = [points.points(idP, a), points.points(idP, b), points.points(idP, c), points.points(idP, d)];
    }

    /// @notice Whatever a recording plug-in is told by a zero pull, it is told at most once per pull, by the hook,
    ///         about exactly the accounts named and the amount ZERO: a zero pull never tells a plug-in that any share
    ///         moved. (Whether it should be told at all is the finding HC-03.)
    function test_stranger_S2_aZeroPullNeverTellsAPluginThatSharesMoved() public {
        address fresh = makeAddr("fresh receiver");
        uint256 callsBefore = spy.calls();
        vm.recordLogs();
        _pull(mallory, alice, fresh, keyS, 0);
        _pull(mallory, bob, mallory, keyS, 0);
        _push(mallory, alice, keyS, 0);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256 told;
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter != address(spy) || logs[i].topics[0] != MOVED_TOPIC) continue;
            told++;
            (, address from, address to, uint256 shares, address who) =
                abi.decode(logs[i].data, (bytes32, address, address, uint256, address));
            assertEq(shares, 0, "a zero pull told a plug-in that shares moved");
            assertEq(who, address(hook), "the plug-in was told by someone other than the hook");
            assertTrue(
                (from == alice && to == fresh) || (from == bob && to == mallory) || (from == mallory && to == alice),
                "the plug-in was told about accounts nobody named"
            );
        }
        assertLe(told, 3, "a pull told the plug-in more than once");
        assertEq(spy.calls() - callsBefore, told, "the plug-in counted calls the log does not show");
        // A pull that is refused tells nobody: the revert undoes the notification with the rest.
        uint256 callsMid = spy.calls();
        vm.prank(mallory);
        vm.expectRevert();
        hook.transferFrom(alice, mallory, _sid(keyS), 1);
        assertEq(spy.calls(), callsMid, "a refused pull told the plug-in");
    }

    // ── fuzz ─────────────────────────────────────────────────────────────────────────────────

    /// @notice Whoever calls, between whichever accounts (the pools' LPs, the hook, the locked address, the curator,
    ///         an arbitrary pair), for whichever share id (a pool of the hook or any number at all), a pull of ZERO
    ///         changes no balance, no supply, no allowance and no one's points.
    function testFuzz_stranger_S1_zeroPullsMoveNothingAnywhere(
        address caller,
        address from,
        address to,
        uint8 fromPick,
        uint8 toPick,
        uint8 idPick,
        uint256 rawId,
        uint8 times
    ) public {
        address[7] memory who = [alice, bob, mallory, address(hook), DEAD, curator, caller];
        uint256[4] memory ids = [_sid(key), _sid(keyP), _sid(keyS), rawId];
        if (fromPick % 8 < 7) from = who[fromPick % 8];
        if (toPick % 8 < 7) to = who[toPick % 8];
        uint256 id_ = ids[idPick % 4];
        vm.warp(block.timestamp + 1 hours);

        bytes32 before_ = _everything(who, ids, from, to);
        for (uint256 i; i < times % 4 + 1; i++) {
            // A pull of zero may be refused (the zero address) or let through; either way nothing may move.
            _pullId(caller, from, to, id_);
        }
        assertEq(_everything(who, ids, from, to), before_, "a pull of zero moved something");
    }

    function _pullId(address caller, address from, address to, uint256 id_) internal returns (bool ok) {
        vm.prank(caller);
        (ok,) = address(hook).call(abi.encodeCall(hook.transferFrom, (from, to, id_, 0)));
    }

    function _everything(address[7] memory who, uint256[4] memory ids, address from, address to)
        internal
        view
        returns (bytes32 h)
    {
        h = keccak256(abi.encode(_balancesAndSupply(who, ids, from, to), _pointsAndAllowances(who, from)));
    }

    function _balancesAndSupply(address[7] memory who, uint256[4] memory ids, address from, address to)
        internal
        view
        returns (uint256[] memory out)
    {
        out = new uint256[](4 * (7 + 2 + 1));
        uint256 n;
        for (uint256 j; j < 4; j++) {
            for (uint256 i; i < 7; i++) {
                out[n++] = hook.balanceOf(who[i], ids[j]);
            }
            out[n++] = hook.balanceOf(from, ids[j]);
            out[n++] = hook.balanceOf(to, ids[j]);
            out[n++] = hook.totalSupply(ids[j]);
        }
    }

    function _pointsAndAllowances(address[7] memory who, address from) internal view returns (uint256[] memory out) {
        out = new uint256[](3 * 7 + 3);
        uint256 n;
        uint256[3] memory pool = [_sid(key), _sid(keyP), _sid(keyS)];
        for (uint256 i; i < 7; i++) {
            out[n++] = points.points(idP, who[i]);
            out[n++] = hook.allowance(from, who[i], pool[1]);
            out[n++] = hook.isOperator(from, who[i]) ? 1 : 0;
        }
        out[n++] = points.points(idP, from);
        out[n++] = hook.allowance(from, who[6], pool[0]);
        out[n++] = hook.allowance(from, who[6], pool[2]);
    }
}

/// @dev The routed hook (0x28C0).
contract StrangerHookGapsTransferRoutedTest is StrangerHookGapsTransferTests {
    function _cow() internal pure override returns (bool) {
        return false;
    }
}

/// @dev The CoW hook (0x2888).
contract StrangerHookGapsTransferCowTest is StrangerHookGapsTransferTests {
    function _cow() internal pure override returns (bool) {
        return true;
    }
}
