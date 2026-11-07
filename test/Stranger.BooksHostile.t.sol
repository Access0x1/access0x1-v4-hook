// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {
    StrangerBooksRoutedBase,
    StrangerBooksCowBase,
    StrangerBooksOwner,
    StrangerBooksEvilToken,
    StrangerBooksCalls
} from "test/utils/StrangerBooks.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1Limits} from "src/Access0x1Limits.sol";

/// @notice The routed order book against hostile contracts: an owner that is a contract and re-enters from inside the
///         PoolManager's lock when it is paid ETH, and a pool of the same hook built on a hostile token that re-enters
///         from its own transfers. Every test names what must never happen.
contract StrangerBooksRoutedHostileTest is StrangerBooksRoutedBase {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    Currency internal constant ETH = Currency.wrap(address(0));

    StrangerBooksOwner internal owner;
    PoolKey internal ethKey;

    function _ethPool() internal {
        ethKey = PoolKey({currency0: ETH, currency1: currency1, fee: FEE, tickSpacing: S, hooks: IHooks(address(hook))});
        _openAndFill(ethKey, 10 ether);
        _swap(ethKey, false, 1e16, MAX_PRICE_LIMIT);
        vm.roll(block.number + 1);
        owner = new StrangerBooksOwner(manager);
        vm.deal(address(owner), 100 ether);
        _token1().mint(address(owner), 1e24);
        owner.approve(Currency.unwrap(currency1), address(hook));
        owner.approve(Currency.unwrap(currency1), address(manager));
    }

    function _token1() internal view returns (MockERC20) {
        return MockERC20(Currency.unwrap(currency1));
    }

    function _plan(PoolKey memory k) internal view returns (StrangerBooksOwner.Step[] memory p) {
        p = new StrangerBooksOwner.Step[](5);
        p[0] = StrangerBooksOwner.Step(address(hook), StrangerBooksCalls.cancel(k, S, true));
        p[1] = StrangerBooksOwner.Step(address(hook), StrangerBooksCalls.take(k, S, true, 0));
        p[2] = StrangerBooksOwner.Step(address(hook), StrangerBooksCalls.place(k, 2 * S, true, 1e15));
        p[3] = StrangerBooksOwner.Step(address(hook), StrangerBooksCalls.order(k, 1, true));
        // A swap straight on the PoolManager, which the hook has unlocked, selling this contract's own currency1 and
        // carrying the price past the order it is in the middle of placing, cancelling or taking.
        p[4] = StrangerBooksOwner.Step(
            address(owner), abi.encodeCall(StrangerBooksOwner.swapInside, (k, false, -1e19, _sqrtAbove()))
        );
    }

    function _sqrtAbove() internal pure returns (uint160) {
        return TickMath.getSqrtPriceAtTick(6 * S); // a price past the buckets used here
    }

    function _assertPlan(uint256 swapExpected) internal view {
        StrangerBooksOwner.Outcome[] memory seen = owner.seen();
        assertEq(seen.length, 5, "the owner was not paid in the middle of the call");
        for (uint256 i; i < 4; i++) {
            assertFalse(seen[i].ok, "a call back into the hook from inside the lock went through");
            // The CoW order call is not this mode's: the library refuses it before it reaches the lock.
            bytes4 why = i == 3 ? Access0x1Limits.UnknownCall.selector : IPoolManager.AlreadyUnlocked.selector;
            assertEq(bytes4(seen[i].reason), why, "refused, but not as expected");
        }
        assertEq(seen[4].ok ? 1 : 0, swapExpected, "the owner's own swap from inside the lock");
    }

    function _balanceFor(Currency c) internal view {
        uint256 idle;
        for (uint256 i; i < pools.length; i++) {
            Access0x1V4Hook.State memory st = lens.state(hook, pools[i].toId());
            if (pools[i].currency0 == c) idle += st.idle0;
            if (pools[i].currency1 == c) idle += st.idle1;
        }
        assertEq(manager.balanceOf(address(hook), c.toId()), idle + lens.limitHeld(hook, c), "claims != idle + held");
    }

    // ── S6: an owner that is a contract ──────────────────────────────────────────────────────

    /// @notice An owner paid its ETH refund in the middle of a place calls back into the hook (cancel, take, place,
    ///         the CoW order) and every one is refused by the PoolManager's lock; a swap it makes on the PoolManager
    ///         itself, past its own new order, fills it, and the call ends with every claim idle plus held, no loose
    ///         ETH or token in the hook, and the owner paid once.
    function test_stranger_S6_aRefundedOwnerCannotReenterTheBookFromInsidePlace() public {
        _ethPool();
        owner.arm(_plan(ethKey));
        owner.call(address(hook), StrangerBooksCalls.place(ethKey, S, true, 1e17), 1 ether);
        _assertPlan(1);
        assertEq(_inPool(ethKey, true, S), 0, "the swap from inside the place did not fill the new order");
        _balanceFor(ETH);
        _balanceFor(currency1);
        assertEq(address(hook).balance, 0, "the hook kept ETH");
        owner.call(address(hook), StrangerBooksCalls.take(ethKey, S, true, 0), 0);
        vm.expectRevert(Access0x1Limits.NothingToTake.selector);
        owner.call(address(hook), StrangerBooksCalls.take(ethKey, S, true, 0), 0);
        _balanceFor(ETH);
        _balanceFor(currency1);
    }

    /// @notice The same from inside a cancel's ETH payout and a take's ETH payout: the call back into the hook is
    ///         refused, and the owner, whatever it does inside, is paid once for each.
    function test_stranger_S6_anOwnerPaidEthByCancelOrTakeCannotReenterTheBook() public {
        _ethPool();
        // Cancel: an ask selling ETH, taken back while the price is below it: the ETH principal comes back by call.
        owner.call(address(hook), StrangerBooksCalls.place(ethKey, S, true, 1e17), 1 ether);
        uint256 before = address(owner).balance;
        owner.arm(_plan(ethKey));
        owner.call(address(hook), StrangerBooksCalls.cancel(ethKey, S, true), 0);
        _assertPlan(1);
        assertGt(address(owner).balance, before - 1e16, "the cancel did not pay the ETH back");
        _balanceFor(ETH);
        _balanceFor(currency1);

        // Take: a bid selling currency1, filled by a swap down, whose proceeds are ETH paid by call.
        owner.call(address(hook), StrangerBooksCalls.place(ethKey, -2 * S, false, 1e16), 0);
        _swapNative(ethKey, true, -5e18, 5e18);
        assertEq(_inPool(ethKey, false, -2 * S), 0, "setup: the bid did not fill");
        before = address(owner).balance;
        owner.arm(_plan(ethKey));
        owner.call(address(hook), StrangerBooksCalls.take(ethKey, -2 * S, false, 0), 0);
        assertEq(owner.seen().length, 5, "the owner was not paid ETH in the middle of the take");
        assertGt(address(owner).balance, before, "the take paid no ETH");
        vm.expectRevert(Access0x1Limits.NothingToTake.selector);
        owner.call(address(hook), StrangerBooksCalls.take(ethKey, -2 * S, false, 0), 0);
        _balanceFor(ETH);
        _balanceFor(currency1);
    }

    /// @notice An owner that refuses ETH can strand only its own order: an order beside it, in the same bucket, is
    ///         taken back in full, every LP withdraws, and the refusing owner is paid the moment it accepts ETH again.
    function test_stranger_S3_anOwnerThatRefusesEthStrandsOnlyItsOwnOrder() public {
        _ethPool();
        owner.call(address(hook), StrangerBooksCalls.place(ethKey, S, true, 1e17), 1 ether);
        owner.setRefuse(true);
        vm.prank(alice);
        book.place{value: 1 ether}(ethKey, S, true, 1e17);
        uint128 both = _inPool(ethKey, true, S);
        vm.expectRevert();
        owner.call(address(hook), StrangerBooksCalls.cancel(ethKey, S, true), 0);
        assertEq(_inPool(ethKey, true, S), both, "a refused payout changed the bucket");

        uint256 before = alice.balance;
        vm.prank(alice);
        book.cancel(ethKey, S, true);
        assertGt(alice.balance, before, "the order beside the refuser could not leave");
        uint256 shares = hook.balanceOf(lp, uint256(PoolId.unwrap(ethKey.toId())));
        vm.prank(lp);
        hook.withdraw(ethKey, shares, 0, 0, lp);
        assertEq(hook.balanceOf(lp, uint256(PoolId.unwrap(ethKey.toId()))), 0, "the LP could not withdraw");

        owner.setRefuse(false);
        before = address(owner).balance;
        owner.call(address(hook), StrangerBooksCalls.cancel(ethKey, S, true), 0);
        assertGt(address(owner).balance, before, "the refuser was not paid once it accepted ETH");
        assertEq(lens.limitHeld(hook, ETH) + lens.limitHeld(hook, currency1), 0, "the book holds a remainder");
        _balanceFor(ETH);
        _balanceFor(currency1);
    }

    // ── S13: a hostile pool on the same hook ─────────────────────────────────────────────────

    /// @notice A stranger opens a pool of the same hook on a hostile token that, from inside its own transfers, swaps on
    ///         the victims' pool through the PoolManager's open lock, while the stranger places and cancels in its own
    ///         pool. The victims' orders fill and are paid exactly what the book says, every LP withdraws, and across
    ///         both pools every claim of every currency is idle plus held.
    function test_stranger_S13_aHostileTokensPoolNeverChangesAnotherPoolsOrdersOrExits() public {
        _put(alice, S, true, 1e18);
        _put(bob, -2 * S, false, 1e18);
        StrangerBooksEvilToken evil = new StrangerBooksEvilToken();
        bool evilFirst = address(evil) < Currency.unwrap(currency1);
        PoolKey memory k2 = PoolKey({
            currency0: evilFirst ? Currency.wrap(address(evil)) : currency1,
            currency1: evilFirst ? currency1 : Currency.wrap(address(evil)),
            fee: FEE,
            tickSpacing: S,
            hooks: IHooks(address(hook))
        });
        evil.mint(mallory, FUNDS);
        evil.mint(address(this), FUNDS);
        vm.startPrank(mallory);
        evil.approve(address(hook), type(uint256).max);
        Access0x1V4Hook.Rules memory r = _rules();
        r.curator = mallory;
        hook.openPool(k2, r, _bounds());
        hook.deposit(k2, LIQ, type(uint256).max, type(uint256).max);
        vm.stopPrank();
        pools.push(k2);

        owner = new StrangerBooksOwner(manager);
        _token1().mint(address(owner), 1e24);
        owner.approve(Currency.unwrap(currency1), address(manager));
        bytes memory swapIn = abi.encodeCall(StrangerBooksOwner.swapInside, (key, false, -1e19, _sqrtAbove()));
        // The order that sells the hostile token: an ask when it is currency0 of its pool, a bid otherwise.
        int24 lower = evilFirst ? S : -S;
        // A swap made from inside the token's transferFrom, in the middle of the PoolManager's settle, replaces the
        // currency the PoolManager was told to expect: the settle no longer matches what was paid, and the whole call
        // fails, as the stranger's own.
        bytes32 before = _light();
        vm.prank(mallory);
        evil.arm(address(owner), swapIn, false, true);
        vm.prank(mallory);
        vm.expectRevert(IPoolManager.CurrencyNotSettled.selector);
        book.place(k2, lower, evilFirst, 1e18);
        assertEq(_light(), before, "a failed place changed the book");
        assertEq(_inPool(key, true, S) > 0 ? 1 : 0, 1, "the victim's ask went");
        vm.prank(mallory);
        evil.arm(address(0), "", false, false);
        vm.prank(mallory);
        book.place(k2, lower, evilFirst, 1e18);

        vm.prank(mallory);
        evil.arm(address(owner), swapIn, true, false);
        vm.prank(mallory);
        book.cancel(k2, lower, evilFirst);
        assertTrue(evil.tripped() && evil.trapOk(), "the hostile token's swap from inside its transfer failed");
        assertEq(_inPool(key, true, S), 0, "setup: the hostile token's swap did not fill the victim's ask");
        _balanceFor(Currency.wrap(address(evil)));
        _balanceFor(currency0);
        _balanceFor(currency1);

        (, uint256 owed) = lens.limitOwed(hook, id, true, S, 0, alice);
        uint256 a1 = _bal(currency1, alice);
        vm.prank(alice);
        book.take(key, S, true, 0);
        assertEq(_bal(currency1, alice) - a1, owed, "the victim was paid other than what the book says");
        uint256 shares = hook.balanceOf(lp, uint256(PoolId.unwrap(id)));
        vm.prank(lp);
        hook.withdraw(key, shares, 0, 0, lp);
        assertEq(hook.balanceOf(lp, uint256(PoolId.unwrap(id))), 0, "the LP of the victim pool could not exit");
        vm.prank(bob);
        book.cancel(key, -2 * S, false);
        _balanceFor(Currency.wrap(address(evil)));
        _balanceFor(currency0);
        _balanceFor(currency1);
    }
}

/// @notice The CoW mode's waiting orders against a pool of the same hook built on a hostile token that re-enters from
///         its own transfers. Every test names what must never happen.
contract StrangerBooksCowHostileTest is StrangerBooksCowBase {
    using PoolIdLibrary for PoolKey;

    StrangerBooksEvilToken internal evil;
    StrangerBooksOwner internal owner;
    PoolKey internal k2;
    bool internal evilFirst;

    /// @dev Opens a pool of the hook on a hostile token, with the stranger as its curator and its only provider.
    function _openHostile() internal {
        evil = new StrangerBooksEvilToken();
        evilFirst = address(evil) < Currency.unwrap(currency1);
        k2 = PoolKey({
            currency0: evilFirst ? Currency.wrap(address(evil)) : currency1,
            currency1: evilFirst ? currency1 : Currency.wrap(address(evil)),
            fee: FEE,
            tickSpacing: S,
            hooks: IHooks(address(hook))
        });
        evil.mint(mallory, FUNDS);
        MockERC20(Currency.unwrap(currency1)).mint(mallory, FUNDS);
        vm.startPrank(mallory);
        evil.approve(address(swapRouter), type(uint256).max);
        evil.approve(address(hook), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(hook), type(uint256).max);
        Access0x1V4Hook.Rules memory r = _rules();
        r.curator = mallory;
        hook.openPool(k2, r, _bounds());
        hook.deposit(k2, LIQ, type(uint256).max, type(uint256).max);
        vm.stopPrank();
        pools.push(k2);
        owner = new StrangerBooksOwner(manager);
        MockERC20(Currency.unwrap(currency1)).mint(address(owner), 1e24);
        owner.approve(Currency.unwrap(currency1), address(manager));
    }

    function _swapInOnVictimPool() internal view returns (bytes memory) {
        return abi.encodeCall(StrangerBooksOwner.swapInside, (key, false, -1e17, MAX_PRICE_LIMIT));
    }

    function _hostileWait() internal view returns (bytes memory wait, SwapParams memory sp) {
        wait = lens.waitData(mallory, 50, evilFirst ? int24(-600) : int24(600));
        sp = SwapParams(evilFirst, -1e17, evilFirst ? MIN_PRICE_LIMIT : MAX_PRICE_LIMIT);
    }

    /// @notice A stranger opens a pool of the same hook on a hostile token whose transferFrom and transfer swap on the
    ///         victims' pool from inside the PoolManager's lock. From inside the settle of a waiting swap the call fails
    ///         as the stranger's own (the PoolManager's expected currency is replaced); from inside the payout of an
    ///         order exit a swap on the victims' pool is never matched against the victims' waits. The victims' order
    ///         is untouched, is paid exactly, and across both pools every claim is idle plus held.
    function test_stranger_S13_aHostileTokensPoolNeverChangesAnotherPoolsWaitsOrExits() public {
        uint256 victim = _wait(alice, true, 1e17, 50, 0);
        _openHostile();
        (bytes memory wait, SwapParams memory sp) = _hostileWait();

        bytes32 before = _digest();
        vm.prank(mallory);
        evil.arm(address(owner), _swapInOnVictimPool(), false, true);
        vm.prank(mallory);
        vm.expectRevert(IPoolManager.CurrencyNotSettled.selector);
        swapRouter.swap(k2, sp, _settings(), wait);
        assertEq(_digest(), before, "a failed wait changed the book");

        vm.prank(mallory);
        evil.arm(address(0), "", false, false);
        uint256 own = lens.nextOrderId(hook);
        vm.prank(mallory);
        swapRouter.swap(k2, sp, _settings(), wait);
        assertEq(lens.order(hook, own).owner, mallory, "setup: the hostile pool's wait was not recorded");

        _exitThroughTheTrap(own, victim);
        _assertAllClaims();

        uint256 a0 = _bal(currency0, alice);
        (uint256 unsold,) = lens.owedTo(hook, victim);
        _exit(alice, key, victim, false);
        assertEq(_bal(currency0, alice) - a0, unsold, "the victim was not paid what its order held");
        uint256 shares = hook.balanceOf(lp, uint256(PoolId.unwrap(id)));
        vm.prank(lp);
        hook.withdraw(key, shares, 0, 0, lp);
        assertEq(hook.balanceOf(lp, uint256(PoolId.unwrap(id))), 0, "the LP of the victim pool could not exit");
        _assertAllClaims();
    }

    function _exitThroughTheTrap(uint256 own, uint256 victim) internal {
        (uint256 unsold,) = lens.owedTo(hook, victim);
        vm.prank(mallory);
        evil.arm(address(owner), _swapInOnVictimPool(), true, false);
        _exit(mallory, k2, own, false);
        assertTrue(evil.tripped() && evil.trapOk(), "the hostile token's swap from inside its transfer failed");
        (uint256 unsold2, uint256 proceeds2) = lens.owedTo(hook, victim);
        assertEq(unsold2, unsold, "a swap from inside a payout was matched against the victim's wait");
        assertEq(proceeds2, 0, "the victim's wait was filled by a swap from inside a payout");
    }

    function _assertAllClaims() internal view {
        _assertClaims(Currency.wrap(address(evil)));
        _assertClaims(currency0);
        _assertClaims(currency1);
    }
}
