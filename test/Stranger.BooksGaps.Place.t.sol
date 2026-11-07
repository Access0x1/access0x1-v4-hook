// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {StrangerBooksRoutedBase, StrangerBooksCalls} from "test/utils/StrangerBooks.sol";
import {SettableCredential} from "test/utils/SettableCredential.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {StrategyRegistry} from "src/StrategyRegistry.sol";

/// @notice A limit order is liquidity the hook adds to the pool itself, so the pool's own entry rules (close-only after
///         its strategy was delisted, the credential gate) are not checked by the PoolManager for it: v4 does not call a
///         hook for the hook's own adds. These tests ask what a stranger can do with `place` on such a pool and pin what
///         must hold whichever way the pool answers: a refusal carries the pool's own error and moves nothing; an
///         accepted order can always be cancelled for what it paid, is filled and taken for exactly what the book says,
///         mints no shares, and touches nobody else's order, shares or funds. See test/findings/HC-04.
contract StrangerBooksGapsPlaceTest is StrangerBooksRoutedBase {
    using PoolIdLibrary for PoolKey;

    bytes32 internal constant CRED = keccak256("LP");

    // ── fixtures ─────────────────────────────────────────────────────────────────────────────

    /// @dev A pool of the hook on a registry that lists the base's strategy, funded by the provider; optionally gated by
    ///      a credential the provider and alice hold.
    function _open(uint24 fee, StrategyRegistry registry, SettableCredential cred) internal returns (PoolKey memory k) {
        k = PoolKey({
            currency0: currency0, currency1: currency1, fee: fee, tickSpacing: S, hooks: IHooks(address(hook))
        });
        Access0x1V4Hook.Rules memory r = _rules();
        if (address(cred) != address(0)) {
            r.credential = address(cred);
            r.credentialId = CRED;
            cred.set(lp, CRED, true);
            cred.set(alice, CRED, true);
        }
        Access0x1Compass.Bounds memory b = _bounds();
        b.registry = address(registry);
        vm.prank(curator);
        hook.openPool(k, r, b);
        vm.prank(lp);
        hook.deposit(k, LIQ, type(uint256).max, type(uint256).max);
        pools.push(k);
        _swap(k, false, 1e16);
        vm.roll(block.number + 1);
    }

    /// @dev Its only listed strategy removed and the removal executed: the pool is close-only.
    function _delist(StrategyRegistry registry) internal {
        address safe = registry.safe();
        vm.prank(safe);
        registry.queue(address(strategy), false);
        vm.warp(block.timestamp + 48 hours);
        registry.execute(address(strategy));
        vm.roll(block.number + 1);
    }

    function _registry() internal returns (StrategyRegistry) {
        address[] memory born = new address[](1);
        born[0] = address(strategy);
        return new StrategyRegistry(makeAddr("safe"), born);
    }

    function _putIn(PoolKey memory k, address who, int24 lower, bool asks, uint256 amount)
        internal
        returns (bool ok, bytes memory why, uint256 paid)
    {
        uint256 before = _bal(asks ? currency0 : currency1, who);
        vm.prank(who);
        (ok, why) = address(hook).call(StrangerBooksCalls.place(k, lower, asks, amount));
        paid = before - _bal(asks ? currency0 : currency1, who);
    }

    /// @dev What the other participants own, read through the lens and the balances: the provider's pool, alice's order,
    ///      her balances, and the supply of shares.
    function _others(PoolKey memory k, int24 lower) internal view returns (bytes32 h) {
        PoolId pid = k.toId();
        h = keccak256(
            abi.encode(lens.state(hook, pid), lens.liquidity(hook, pid), hook.totalSupply(uint256(PoolId.unwrap(pid))))
        );
        h = keccak256(
            abi.encode(h, lens.limitSize(hook, pid, true, lower, 0, alice), lens.limitEpoch(hook, pid, true, lower, 0))
        );
        h = keccak256(
            abi.encode(
                h, _bal(currency0, alice), _bal(currency1, alice), hook.balanceOf(lp, uint256(PoolId.unwrap(pid)))
            )
        );
    }

    // ── the properties that hold either way ──────────────────────────────────────────────────

    /// @dev `placer` tries to put 1e18 of currency0 into the bucket [2S, 3S) of `k`, where alice's order already sits (it
    ///      was placed before the restriction began). `refusal` is the pool's own error if the call is refused.
    function _orderOnARestrictedPool(PoolKey memory k, address placer, bytes4 refusal) internal {
        int24 lower = 2 * S;
        assertGt(lens.limitSize(hook, k.toId(), true, lower, 0, alice), 0, "setup: alice has no order");
        bytes32 others = _others(k, lower);
        uint256 supply = hook.totalSupply(uint256(PoolId.unwrap(k.toId())));
        (bool ok, bytes memory why, uint256 paid) = _putIn(k, placer, lower, true, 1e18);
        if (!ok) {
            // Refused: by the pool's own error, and nothing moved.
            assertEq(bytes4(why), refusal, "refused, but not by the pool's own error");
            assertEq(paid, 0, "a refused order cost something");
            assertEq(_others(k, lower), others, "a refused order moved something");
            return;
        }
        _acceptedOrder(k, placer, lower, paid, supply);
        _cancelledOrder(k, placer, lower, paid, others);
        _filledOrder(k, placer, lower);
    }

    /// @dev Accepted: it paid at most what was offered, in the currency it sells. It is not a deposit: no share was
    ///      minted, and nobody else's order, shares or funds changed by being placed.
    function _acceptedOrder(PoolKey memory k, address placer, int24 lower, uint256 paid, uint256 supply) internal view {
        uint256 sid = uint256(PoolId.unwrap(k.toId()));
        assertGt(paid, 0, "an accepted order paid nothing");
        assertLe(paid, 1e18, "an order paid more than was offered");
        assertGt(lens.limitSize(hook, k.toId(), true, lower, 0, placer), 0, "the order is not recorded");
        assertEq(hook.balanceOf(placer, sid), 0, "an order minted shares");
        assertEq(hook.totalSupply(sid), supply, "an order changed the supply of shares");
    }

    /// @dev It can always be cancelled, and pays back what it paid (v4 rounds an add up and a removal down: at most a wei
    ///      of each), and the others are exactly as they were. The state is restored after.
    function _cancelledOrder(PoolKey memory k, address placer, int24 lower, uint256 paid, bytes32 others) internal {
        uint256 snap = vm.snapshotState();
        uint256 c0 = _bal(currency0, placer);
        uint256 c1 = _bal(currency1, placer);
        vm.prank(placer);
        book.cancel(k, lower, true);
        uint256 back = _bal(currency0, placer) - c0;
        assertLe(back, paid, "a cancel paid back more than the order paid");
        assertGe(back + 2, paid, "a cancel kept more than the rounding of a wei or two");
        assertEq(_bal(currency1, placer), c1, "a cancel with no trade paid the other currency");
        assertEq(lens.limitSize(hook, k.toId(), true, lower, 0, placer), 0, "the order is still there after a cancel");
        assertEq(_others(k, lower), others, "a placed and cancelled order changed someone else's position");
        _booksBalance();
        vm.revertToState(snap);
    }

    /// @dev Filled: both orders are taken for exactly what the book says, and the book keeps nothing. The price passes the
    ///      whole bucket.
    function _filledOrder(PoolKey memory k, address placer, int24 lower) internal {
        PoolId pid = k.toId();
        _swap(k, false, 1e27, _sqrt(4 * S));
        assertEq(_inPool(k, true, lower), 0, "setup: the bucket did not fill");
        (, uint256 owedP) = lens.limitOwed(hook, pid, true, lower, 0, placer);
        uint256 got = _bal(currency1, placer);
        vm.prank(placer);
        book.take(k, lower, true, 0);
        assertEq(_bal(currency1, placer) - got, owedP, "the placer was paid other than what the book says");
        (, uint256 owedA) = lens.limitOwed(hook, pid, true, lower, 0, alice);
        got = _bal(currency1, alice);
        vm.prank(alice);
        book.take(k, lower, true, 0);
        assertEq(_bal(currency1, alice) - got, owedA, "alice was paid other than what the book says");
        assertEq(lens.limitHeld(hook, currency1), 0, "the book holds a remainder");
        _booksBalance();
    }

    // ── close-only (S4) ──────────────────────────────────────────────────────────────────────

    /// @notice A pool that is close-only (its strategy was delisted) takes no deposit, but an order is liquidity the hook
    ///         adds by itself. Whichever way `place` answers, a stranger's order there is refused with the pool's own
    ///         CloseOnly error and moves nothing, or it is cancelled for what it paid, filled and taken for exactly the
    ///         book's figure, mints no share, and leaves alice's older order in the same bucket, the provider's pool and
    ///         everyone's funds exactly as they were. (What it does today: test/findings/HC-04.)
    function test_stranger_S4_anOrderOnACloseOnlyPoolIsRefusedOrHarmless() public {
        StrategyRegistry registry = _registry();
        PoolKey memory k = _open(500, registry, SettableCredential(address(0)));
        (bool ok,,) = _putIn(k, alice, 2 * S, true, 3e18);
        assertTrue(ok, "setup: alice could not place before the pool closed");
        _delist(registry);
        assertTrue(lens.closeOnly(hook, k.toId()), "setup: the pool is not close-only");
        // The control: the same stranger is refused a deposit by close-only, so the restriction is in force.
        vm.prank(mallory);
        vm.expectRevert(Access0x1V4Hook.CloseOnly.selector);
        hook.deposit(k, 1e18, type(uint256).max, type(uint256).max);
        _orderOnARestrictedPool(k, mallory, Access0x1V4Hook.CloseOnly.selector);
        assertTrue(lens.closeOnly(hook, k.toId()), "an order reopened the pool");
    }

    /// @notice A pool going close-only never locks an order placed before: alice's order, placed while the pool was open,
    ///         is cancelled afterwards for what she paid, and a stranger's call on her bucket cannot stop it.
    function test_stranger_S3_closeOnlyNeverLocksAnOlderOrder() public {
        StrategyRegistry registry = _registry();
        PoolKey memory k = _open(500, registry, SettableCredential(address(0)));
        (bool ok,, uint256 paid) = _putIn(k, alice, 2 * S, true, 3e18);
        assertTrue(ok);
        _delist(registry);
        // A stranger's attempt on her bucket, whatever it does, comes first.
        _putIn(k, mallory, 2 * S, true, 1e18);
        uint256 a0 = _bal(currency0, alice);
        vm.prank(alice);
        book.cancel(k, 2 * S, true);
        uint256 back = _bal(currency0, alice) - a0;
        assertLe(back, paid, "alice was paid more than she put in");
        assertGe(back + 2, paid, "alice lost more than the rounding of a wei or two");
        _booksBalance();
    }

    // ── a credential gate (S4) ───────────────────────────────────────────────────────────────

    /// @notice A pool that gates new money by a credential refuses a deposit from an account without it, but an order is
    ///         liquidity the hook adds by itself. Whichever way `place` answers for that account, it is refused with the
    ///         pool's own NotCredentialed error and moves nothing, or it is cancelled for what it paid, filled and taken
    ///         for exactly the book's figure, mints no share, and leaves alice's order, the provider's pool and
    ///         everyone's funds as they were. A credentialed account is the control.
    function test_stranger_S4_anOrderByAnUncredentialedAccountIsRefusedOrHarmless() public {
        SettableCredential cred = new SettableCredential();
        PoolKey memory k = _open(500, StrategyRegistry(address(0)), cred);
        (bool ok,,) = _putIn(k, alice, 2 * S, true, 3e18);
        assertTrue(ok, "setup: alice could not place");
        vm.prank(mallory);
        vm.expectRevert(Access0x1V4Hook.NotCredentialed.selector);
        hook.deposit(k, 1e18, type(uint256).max, type(uint256).max);
        // A credentialed account is the control: its order is accepted and harmless.
        cred.set(bob, CRED, true);
        uint256 snap = vm.snapshotState();
        _orderOnARestrictedPool(k, bob, Access0x1V4Hook.NotCredentialed.selector);
        vm.revertToState(snap);
        _orderOnARestrictedPool(k, mallory, Access0x1V4Hook.NotCredentialed.selector);
        assertFalse(cred.held(mallory, CRED), "the credential was handed out");
    }
}
