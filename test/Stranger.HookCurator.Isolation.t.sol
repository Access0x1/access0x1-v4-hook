// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {
    StrangerHookCuratorBase,
    StrangerHookCuratorToken,
    StrangerHookCuratorStrategy,
    StrangerHookCuratorPlugin
} from "test/utils/StrangerHookCurator.sol";

/// @notice A stranger who curates a pool of their own on the shared hook, against every other pool on it. The hook is
///         one contract for many pools and its claims at the PoolManager are per currency, so each test opens a hostile
///         pool (hostile strategy, plug-in, tokens, price answers) beside an honest one and shows the honest pool's
///         shares, claims, fees and exits are exactly what they were.
contract StrangerHookCuratorIsolationTest is StrangerHookCuratorBase {
    using PoolIdLibrary for PoolKey;
    using CurrencyLibrary for Currency;

    StrangerHookCuratorStrategy internal burner;
    StrangerHookCuratorPlugin internal spy;
    uint256 internal malloryKey;

    function setUp() public {
        _setUpHook();
        (mallory, malloryKey) = makeAddrAndKey("mallory");
        _fund(mallory);
        burner = new StrangerHookCuratorStrategy();
        spy = new StrangerHookCuratorPlugin();
        _deposit(key, alice, 1e21);
        _deposit(key, bob, 3e20);
        _churn(key, 10, 1e19);
        hook.checkpoint(key);
        // Everything collected: the honest pool's fingerprint holds still while time passes.
        vm.warp(block.timestamp + 8 days);
        hook.checkpoint(key);
        hook.checkpoint(key);
    }

    // ── helpers ──────────────────────────────────────────────────────────────────────────────

    /// @dev A hostile pool on the SAME pair (so it shares the hook's claims of both tokens): its strategy burns all its
    ///      gas and its plug-in fires a list of theft attempts at the honest pool after every told action.
    function _openHostile(uint24 fee, bool burn) internal returns (PoolKey memory k) {
        k = _key(fee);
        burner.set(burn ? 2 : 0, 600, 0);
        Access0x1V4Hook.Rules memory r = _rules(mallory);
        r.plugin = address(spy);
        _open(k, r, _bounds(address(burner), address(0)));
        spy.add(address(hook), abi.encodeCall(hook.transferFrom, (alice, address(spy), _sid(key), 1)));
        spy.add(address(hook), abi.encodeCall(hook.withdraw, (key, 1, 0, 0, address(spy))));
        spy.add(address(hook), abi.encodeCall(hook.execute, (key, int24(-1200), int24(1260), block.timestamp + 1, "")));
        spy.add(
            address(hook), abi.encodeCall(hook.openPool, (key, _rules(address(spy)), _bounds(address(0), address(0))))
        );
        spy.add(
            address(manager), abi.encodeCall(manager.transferFrom, (address(hook), address(spy), currency0.toId(), 1))
        );
        spy.add(
            address(manager), abi.encodeCall(manager.transferFrom, (address(hook), address(spy), currency1.toId(), 1))
        );
        spy.add(address(hook), abi.encodeCall(hook.unlockCallback, (abi.encode(uint8(1), key, ""))));
        _fund(address(spy));
    }

    function _hostileLife(PoolKey memory x) internal {
        _deposit(x, mallory, 1e21);
        _deposit(x, bob, 2e20); // bob is in both pools
        _churn(x, 5, 1e18);
        uint256 deadline = block.timestamp + 1 days;
        _nextBlock();
        hook.execute(x, -1200, 1260, deadline, _sign(malloryKey, x.toId(), -1200, 1260, 0, deadline));
        vm.prank(mallory);
        hook.transfer(address(spy), _sid(x), 1e20);
        hook.checkpoint(x);
        _withdraw(x, mallory, _shares(x, mallory));
        _withdraw(x, bob, _shares(x, bob));
    }

    function _aliceLeaves() internal returns (uint256 o0, uint256 o1) {
        (o0, o1) = _withdraw(key, alice, _shares(key, alice));
    }

    function _idleSum(PoolKey memory x) internal view returns (uint256 i0, uint256 i1) {
        i0 = _st(key).idle0 + _st(x).idle0;
        i1 = _st(key).idle1 + _st(x).idle1;
    }

    // ── S13: a hostile pool of the same pair ─────────────────────────────────────────────────

    /// @notice A stranger's whole life in a pool of their own (deposits, swaps, signed moves, share transfers, a
    ///         plug-in that tries to steal from the honest pool after each one, a strategy that burns all its gas)
    ///         never changes one word of the honest pool's books.
    function test_stranger_S13_hostilePoolNeverChangesAnotherPoolsBooks() public {
        bytes32 before_ = _fingerprint(key);
        uint256 supply = hook.totalSupply(_sid(key));
        PoolKey memory x = _openHostile(500, true);
        _hostileLife(x);
        assertGt(spy.told(), 3, "the hostile plug-in was barely told: the attacks did not run");
        assertEq(_fingerprint(key), before_, "the honest pool's books moved");
        assertEq(hook.totalSupply(_sid(key)), supply, "the honest pool's share supply moved");
    }

    /// @notice Every theft the hostile plug-in tried against the honest pool failed: those it tried from inside a told
    ///         action, and every one of them again with a whole transaction's gas, each refused with a reason.
    function test_stranger_S13_everyAttackOfAHostilePluginFails() public {
        PoolKey memory x = _openHostile(500, true);
        _hostileLife(x);
        assertEq(spy.worked(), 0, "an attack on the honest pool went through");
        spy.fireAll();
        uint256 n = spy.count();
        for (uint256 i; i < n; i++) {
            assertFalse(spy.didWork(i), "an attack on the honest pool went through");
            assertTrue(spy.refused(i), "an attack was not refused with a reason");
        }
        assertEq(spy.worked(), 0);
        assertEq(n, 7);
    }

    /// @notice What the honest pool's holder is paid on the way out is the same whether or not a hostile pool of the
    ///         same pair lived and died beside it.
    function test_stranger_S13_anExitIsPaidTheSameWithOrWithoutAHostileNeighbour() public {
        uint256 snap = vm.snapshotState();
        PoolKey memory x = _openHostile(500, true);
        _hostileLife(x);
        (uint256 a0, uint256 a1) = _aliceLeaves();
        vm.revertToState(snap);
        (uint256 b0, uint256 b1) = _aliceLeaves();
        assertEq(a0, b0, "token0 paid differs");
        assertEq(a1, b1, "token1 paid differs");
    }

    /// @notice The hook's claims of each token are exactly the idle amounts of the pools that hold that token, at every
    ///         step of a hostile pool's life: nothing of one pool's idle is another's, and nothing is left at rest.
    function test_stranger_S13_claimsAreExactlyTheSumOfEveryPoolsIdle() public {
        PoolKey memory x = _openHostile(500, true);
        PoolKey memory x2 = _openHostileSecond(10_000);
        (uint256 i0, uint256 i1) = _idleSum3(x, x2);
        assertEq(_claims(currency0), i0, "claims of token0 before");
        assertEq(_claims(currency1), i1, "claims of token1 before");
        _hostileLife(x);
        (i0, i1) = _idleSum3(x, x2);
        assertEq(_claims(currency0), i0, "claims of token0 after the first hostile pool");
        _deposit(x2, mallory, 5e20);
        _churn(x2, 3, 1e18);
        _nextBlock();
        ref.setAllTick(900);
        _swap(x2, true, 1e15); // a re-centre of the second hostile pool and of nothing else
        (i0, i1) = _idleSum3(x, x2);
        assertEq(_claims(currency0), i0, "claims of token0 after the second");
        assertEq(_claims(currency1), i1, "claims of token1 after the second");
        _withdraw(x2, mallory, _shares(x2, mallory));
        _aliceLeaves();
        (i0, i1) = _idleSum3(x, x2);
        assertEq(_claims(currency0), i0, "claims of token0 at the end");
        assertEq(_claims(currency1), i1, "claims of token1 at the end");
    }

    function _openHostileSecond(uint24 fee) internal returns (PoolKey memory k) {
        k = _key(fee);
        _open(k, _rules(mallory), _bounds(address(strategy), address(0)));
    }

    function _idleSum3(PoolKey memory x, PoolKey memory x2) internal view returns (uint256 i0, uint256 i1) {
        (i0, i1) = _idleSum(x);
        i0 += _st(x2).idle0;
        i1 += _st(x2).idle1;
    }

    /// @notice One hostile pool among random calls: whatever order a stranger acts in, the honest pool's holder is
    ///         paid exactly what a world without the hostile pool would have paid.
    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_stranger_S13_randomHostileLifeNeverChangesAnExit(uint256 seed) public {
        uint256 snap = vm.snapshotState();
        PoolKey memory x = _openHostile(500, false);
        for (uint256 i; i < 6; i++) {
            seed = uint256(keccak256(abi.encode(seed, i)));
            _hostileStep(x, seed);
        }
        // The price of the pair moves for everyone alike, and that is the same in both worlds; put it back.
        ref.setAllTick(0);
        (uint256 a0, uint256 a1) = _aliceLeaves();
        assertEq(spy.worked(), 0, "a hostile plug-in's attack went through");
        vm.revertToState(snap);
        (uint256 b0, uint256 b1) = _aliceLeaves();
        assertEq(a0, b0, "token0 paid differs");
        assertEq(a1, b1, "token1 paid differs");
    }

    /// @dev One random thing a stranger does in their own pool, or to the shared price; a refusal is ignored.
    function _hostileStep(PoolKey memory x, uint256 seed) internal {
        uint256 op = seed % 8;
        uint256 amt = 1e15 + (seed >> 8) % 1e20;
        uint256 have = _shares(x, mallory);
        if (op == 0) {
            vm.prank(mallory);
            try hook.deposit(x, 2000 + amt, type(uint256).max, type(uint256).max) {} catch {}
        } else if (op == 1) {
            if (have > 0) _withdraw(x, mallory, 1 + (seed >> 40) % have);
        } else if (op == 2) {
            try swapRouter.swap(
                x,
                SwapParams(
                    (seed >> 20) % 2 == 0,
                    -int256(amt % 1e19 + 1),
                    (seed >> 20) % 2 == 0 ? MIN_PRICE_LIMIT : MAX_PRICE_LIMIT
                ),
                PoolSwapTest.TestSettings(false, false),
                ""
            ) {}
                catch {}
        } else if (op == 3) {
            _nextBlock();
            ref.setAllTick(int24(int256((seed >> 60) % 3000)) - 1500);
        } else if (op == 4) {
            vm.prank(mallory);
            try hook.checkpoint(x) {} catch {}
        } else if (op == 5) {
            vm.warp(block.timestamp + (seed >> 70) % 3 days);
        } else if (op == 6) {
            if (have > 0) {
                vm.prank(mallory);
                hook.transfer(address(spy), _sid(x), 1 + (seed >> 90) % have);
            }
        } else {
            _hostileIntent(x, int24(int256((seed >> 100) % 40)) * 60 - 1200);
        }
    }

    function _hostileIntent(PoolKey memory x, int24 lo) internal {
        uint256 deadline = block.timestamp + 1 days;
        uint256 n = lens.nonce(hook, x.toId());
        bytes memory sig = _sign(malloryKey, x.toId(), lo, lo + 1800, n, deadline);
        try hook.execute(x, lo, lo + 1800, deadline, sig) {} catch {}
    }

    // ── S13: hostile tokens ──────────────────────────────────────────────────────────────────

    function _hostileTokenPool() internal returns (StrangerHookCuratorToken h, PoolKey memory k) {
        h = new StrangerHookCuratorToken("H");
        (Currency c0, Currency c1) = address(h) < Currency.unwrap(currency1)
            ? (Currency.wrap(address(h)), currency1)
            : (currency1, Currency.wrap(address(h)));
        k = _keyFor(c0, c1, 3000);
        _open(k, _rules(mallory), _bounds(address(strategy), address(0)));
        h.mint(mallory, FUNDS);
        vm.prank(mallory);
        h.approve(address(hook), type(uint256).max);
        _fundWith(mallory, _tok(currency1));
    }

    /// @notice A token that calls out in the middle of every transfer (as it may, it is a contract) and tries to take the
    ///         hook's claims of the shared token, to move another pool's shares, or to exit another pool for someone:
    ///         none of it works, and the honest pool's books are untouched.
    function test_stranger_S13_aHostileTokenCannotReachAnotherPoolsClaimsOrShares() public {
        (StrangerHookCuratorToken h, PoolKey memory k) = _hostileTokenPool();
        bytes32 before_ = _fingerprint(key);
        uint256 claims1 = _claims(currency1);
        bytes[5] memory probes = [
            abi.encodeCall(manager.transferFrom, (address(hook), address(h), currency1.toId(), 1)),
            abi.encodeCall(hook.transferFrom, (alice, address(h), _sid(key), 1)),
            abi.encodeCall(hook.withdraw, (key, 1, 0, 0, address(h))),
            abi.encodeCall(hook.deposit, (key, 1e18, type(uint256).max, type(uint256).max)),
            abi.encodeCall(hook.checkpoint, (key))
        ];
        for (uint256 i; i < probes.length; i++) {
            h.setProbe(i < 1 ? address(manager) : address(hook), probes[i]);
            uint256 before = h.probesThatWorked();
            _deposit(k, mallory, 1e21);
            _withdraw(k, mallory, _shares(k, mallory));
            assertEq(h.probesThatWorked(), before, "a probe from inside a transfer went through");
            assertGt(h.probes(), 0, "the token never probed");
        }
        assertEq(_fingerprint(key), before_, "the honest pool's books moved");
        assertGe(_claims(currency1), claims1, "the shared claims shrank");
        assertEq(_claims(currency1), _idleOfShared(k), "claims of the shared token are not the pools' idle");
    }

    /// @notice A token that tries to take the manager's tokens of the OTHER pool's currency while it is mid-transfer
    ///         opens a delta it cannot close: its own pool's call reverts whole, and no one else is touched.
    function test_stranger_S13_aTokenThatTakesFromTheManagerOnlyKillsItsOwnCall() public {
        (StrangerHookCuratorToken h, PoolKey memory k) = _hostileTokenPool();
        bytes32 before_ = _fingerprint(key);
        uint256 managerHolds = _tok(currency1).balanceOf(address(manager));
        h.setProbe(address(manager), abi.encodeCall(manager.take, (currency1, address(h), 1)));
        vm.prank(mallory);
        vm.expectRevert();
        hook.deposit(k, 1e21, type(uint256).max, type(uint256).max);
        assertEq(_tok(currency1).balanceOf(address(manager)), managerHolds, "the manager lost tokens");
        assertEq(_tok(currency1).balanceOf(address(h)), 0, "the token took the manager's tokens");
        assertEq(_fingerprint(key), before_, "the honest pool's books moved");
        // The honest pool's holders still exit in full.
        (uint256 o0, uint256 o1) = _aliceLeaves();
        assertGt(o0 + o1, 0);
    }

    /// @notice A token that takes a cut of every transfer leaves its pool unusable (the PoolManager is paid short), not
    ///         the hook out of pocket: nothing of the shared token's claims is spent to cover the cut.
    function test_stranger_S13_aTokenThatTakesACutCannotBeCoveredFromAnotherPoolsClaims() public {
        (StrangerHookCuratorToken h, PoolKey memory k) = _hostileTokenPool();
        bytes32 before_ = _fingerprint(key);
        uint256 claims1 = _claims(currency1);
        uint256 held = _tok(currency1).balanceOf(address(manager));
        h.setCut(100);
        vm.prank(mallory);
        vm.expectRevert();
        hook.deposit(k, 1e21, type(uint256).max, type(uint256).max);
        assertEq(_claims(currency1), claims1, "the shared claims moved");
        assertEq(_tok(currency1).balanceOf(address(manager)), held, "the manager's holding of the shared token moved");
        assertEq(_fingerprint(key), before_, "the honest pool's books moved");
    }

    /// @notice A token that refuses one receiver blocks only exits that pay that receiver in that token: the same
    ///         holder's exit from the honest pool, and from the refusing pool to another address, go on.
    function test_stranger_S13_aTokenThatRefusesAReceiverLocksNoOneElse() public {
        (StrangerHookCuratorToken h, PoolKey memory k) = _hostileTokenPool();
        h.mint(bob, FUNDS);
        vm.prank(bob);
        h.approve(address(hook), type(uint256).max);
        _deposit(k, bob, 1e21);
        h.setRefuses(bob);
        uint256 mine = _shares(k, bob);
        vm.prank(bob);
        vm.expectRevert();
        hook.withdraw(k, mine, 0, 0, bob);
        vm.prank(bob);
        (uint256 p0, uint256 p1) = hook.withdraw(k, mine, 0, 0, makeAddr("friend"));
        assertGt(p0 + p1, 0, "a refused receiver could not send the exit elsewhere");
        (uint256 o0, uint256 o1) = _aliceLeaves();
        assertGt(o0 + o1, 0, "the honest pool's exit waited on another pool's token");
    }

    function _tokenIsCurrency0(PoolKey memory k) internal view returns (bool) {
        return Currency.unwrap(k.currency0) == Currency.unwrap(currency1);
    }

    /// @dev The idle amounts, in the shared token, of the honest pool and of the hostile pool `k`.
    function _idleOfShared(PoolKey memory k) internal view returns (uint256) {
        return _st(key).idle1 + (_tokenIsCurrency0(k) ? _st(k).idle0 : _st(k).idle1);
    }

    // ── S13 and S9: a stale price for one pair stops only that pair ──────────────────────────

    /// @notice The price of a pair the stranger chose to use (a token of their own, no live answer) stops that pair's
    ///         valuation, and changes nothing about a pair that is live.
    function test_stranger_S13_aStalePairStopsOnlyThatPair() public {
        (StrangerHookCuratorToken h, PoolKey memory k) = _hostileTokenPool();
        _deposit(k, mallory, 1e21);
        vm.warp(1_800_000_000);
        ref.setPair(k.currency0, k.currency1, TickMath.getSqrtPriceAtTick(0), block.timestamp - 2 hours, 0);
        _nextBlock();
        // The hostile pair: valuation waits, exits do not.
        vm.prank(mallory);
        vm.expectRevert(Access0x1V4Hook.NoPrice.selector);
        hook.deposit(k, 1e18, type(uint256).max, type(uint256).max);
        vm.expectRevert(Access0x1V4Hook.NoPrice.selector);
        hook.checkpoint(k);
        // The honest pair: all of it works.
        _deposit(key, alice, 1e19);
        hook.checkpoint(key);
        (uint256 m0, uint256 m1) = _withdraw(k, mallory, _shares(k, mallory));
        assertGt(m0 + m1, 0, "the stale pair's exit waited");
        assertEq(h.probes(), 0);
    }

    // ── S13: gas ─────────────────────────────────────────────────────────────────────────────

    /// @notice A swap in the honest pool costs the same with a hostile pool beside it (a strategy that burns all its
    ///         gas is read only for its own pool).
    function test_stranger_S13_aHostileStrategyCostsAnotherPoolsSwapNothing() public {
        _nextBlock();
        ref.setAllTick(300);
        uint256 snap = vm.snapshotState();
        uint256 g0 = gasleft();
        _swap(key, true, 1e16);
        uint256 alone = g0 - gasleft();
        vm.revertToState(snap);
        PoolKey memory x = _openHostile(500, true);
        _deposit(x, mallory, 1e21);
        _nextBlock();
        ref.setAllTick(300);
        g0 = gasleft();
        _swap(key, true, 1e16);
        uint256 beside = g0 - gasleft();
        assertLe(beside, alone + alone / 20, "the honest pool's swap got dearer");
    }

    // ── S13 and S11: one curator, two pools ──────────────────────────────────────────────────

    /// @notice A curator who runs two pools signs for one: the signature runs nowhere else (the pool id is in what is
    ///         signed), and the other pool's nonce is not used up.
    function test_stranger_S13_aSignatureForOnePoolRunsOnNoOtherPool() public {
        PoolKey memory k2 = _key(500);
        _open(k2, _rules(curator), _bounds(address(strategy), address(0)));
        _deposit(k2, alice, 1e21);
        uint256 deadline = block.timestamp + 1 days;
        bytes memory forFirst = _sign(curatorKey, id, -1200, 1260, 0, deadline);
        vm.prank(mallory);
        vm.expectRevert(bytes4(keccak256("BadSignature()")));
        hook.execute(k2, -1200, 1260, deadline, forFirst);
        assertEq(lens.nonce(hook, k2.toId()), 0, "a refused signature used up the other pool's nonce");
        // It still runs where it was signed, by a stranger, and moves only that pool.
        bytes32 other = _fingerprint(k2);
        vm.prank(mallory);
        hook.execute(key, -1200, 1260, deadline, forFirst);
        assertEq(_st(key).lower, -1200);
        assertEq(_fingerprint(k2), other, "the signed move touched another pool");
        assertEq(lens.nonce(hook, id), 1);
        assertEq(lens.nonce(hook, k2.toId()), 0);
    }
}
