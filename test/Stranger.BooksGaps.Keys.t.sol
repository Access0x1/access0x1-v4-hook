// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {StrangerBooksRoutedBase, StrangerBooksCowBase, StrangerBooksCalls} from "test/utils/StrangerBooks.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1CoW} from "src/Access0x1CoW.sol";
import {Access0x1Limits} from "src/Access0x1Limits.sol";
import {IAccess0x1Book} from "src/interfaces/IAccess0x1Book.sol";

/// @notice The routed order calls (place, cancel, take) given keys a stranger made up or borrowed: a key that names
///         another hooks address, a key of this hook that was never opened, the key of another pool of the same hook in
///         which the caller does hold an order, and epochs that are not the caller's. Every test names what must never
///         happen and pins the exact error each call is refused with.
contract StrangerBooksGapsKeysRoutedTest is StrangerBooksRoutedBase {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    PoolKey internal keyB;

    // ── fixtures ─────────────────────────────────────────────────────────────────────────────

    /// @dev A second pool of the same hook on the same pair (another fee tier), funded and moved off tick 0 like the
    ///      first.
    function _openSecond() internal {
        keyB = PoolKey({
            currency0: currency0, currency1: currency1, fee: 500, tickSpacing: S, hooks: IHooks(address(hook))
        });
        _openAndFill(keyB, 0);
        _swap(keyB, false, 1e16);
        vm.roll(block.number + 1);
    }

    /// @dev A second, real routed hook with its own opened and funded pool: the "foreign hooks address" that holds
    ///      funds and pools of its own.
    function _foreignHook() internal returns (Access0x1V4Hook other, PoolKey memory otherKey) {
        address where = _flagAddress(ROUTED | (uint160(5) << 20));
        _place(_initcode(false), where);
        other = Access0x1V4Hook(payable(where));
        otherKey = PoolKey({
            currency0: currency0, currency1: currency1, fee: FEE, tickSpacing: S, hooks: IHooks(address(other))
        });
        vm.startPrank(lp);
        MockERC20(Currency.unwrap(currency0)).approve(where, type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(where, type(uint256).max);
        vm.stopPrank();
        vm.prank(curator);
        other.openPool(otherKey, _rules(), _bounds());
        vm.prank(lp);
        other.deposit(otherKey, LIQ, type(uint256).max, type(uint256).max);
        _swap(otherKey, false, 1e16);
        vm.roll(block.number + 1);
    }

    /// @dev Everything a refused call must leave as it was: every account's tokens and ETH, the hook's claims, and the
    ///      book of the pools in play.
    function _world(PoolKey memory a, PoolKey memory b, address extra) internal view returns (bytes32 h) {
        address[7] memory who = [alice, bob, mallory, lp, address(hook), address(manager), extra];
        for (uint256 i; i < who.length; i++) {
            (uint256 c0, uint256 c1) = _claimsOf(who[i]);
            h = keccak256(abi.encode(h, _bal(currency0, who[i]), _bal(currency1, who[i]), who[i].balance, c0, c1));
        }
        h = keccak256(abi.encode(h, _digest(a), _digest(b)));
    }

    function _claimsOf(address who) internal view returns (uint256 c0, uint256 c1) {
        return (manager.balanceOf(who, currency0.toId()), manager.balanceOf(who, currency1.toId()));
    }

    // ── foreign hooks address (S5, S13) ──────────────────────────────────────────────────────

    /// @notice A key that names another hooks address is refused by place, cancel and take with NotThisHook, whoever
    ///         the caller is, even when the same caller holds an order at that very tick and side in this hook's real
    ///         pool, and even when the named address is a real hook with an opened pool of its own. Nothing moves: no
    ///         balance of anyone, no claim, no bucket.
    function test_stranger_S5_aKeyNamingAForeignHooksAddressIsRefusedByPlaceCancelAndTake() public {
        (Access0x1V4Hook other, PoolKey memory otherKey) = _foreignHook();
        _put(alice, S, true, 1e18);
        _put(mallory, -2 * S, false, 1e18);
        address[5] memory named = [address(0), address(0xbeef), address(manager), address(other), address(mallory)];
        bytes32 before = _world(key, key, address(other));
        for (uint256 i; i < named.length; i++) {
            PoolKey memory k = key;
            k.hooks = IHooks(named[i]);
            _everyOrderCallRefuses(k, Access0x1Limits.NotThisHook.selector);
        }
        // The real foreign pool, with the foreign hook's own address in it, is refused just the same.
        _everyOrderCallRefuses(otherKey, Access0x1Limits.NotThisHook.selector);
        assertEq(_world(key, key, address(other)), before, "a refused call moved something");
        assertEq(lens.limitSize(hook, id, true, S, 0, alice) > 0 ? 1 : 0, 1, "the order was cancelled by a foreign key");
        _booksBalance();
    }

    // ── a key of this hook that was never opened (S5) ────────────────────────────────────────

    /// @notice A key that names this hook but was never opened (another fee, another tick spacing, another pair, a
    ///         native pair) is refused: place with UnknownPool, cancel with NothingToCancel, take with NotFilled, for
    ///         the callers that hold orders in the real pool at the same ticks and sides. Nothing moves, and the
    ///         refused calls open no pool and no bucket.
    function test_stranger_S5_aKeyOfThisHookThatWasNeverOpenedIsRefused() public {
        _put(alice, S, true, 1e18);
        _put(mallory, -2 * S, false, 1e18);
        PoolKey[4] memory unopened;
        for (uint256 i; i < unopened.length; i++) {
            unopened[i] = key;
        }
        unopened[0].fee = 777;
        unopened[1].tickSpacing = 10;
        unopened[2].currency1 = Currency.wrap(address(0xbeef));
        unopened[3].currency0 = Currency.wrap(address(0));
        bytes32 before = _world(key, key, address(0xbeef));
        address[2] memory callers = [alice, mallory];
        int24[2] memory lowers = [S, -2 * S];
        for (uint256 i; i < unopened.length; i++) {
            (uint160 sqrtP,,,) = manager.getSlot0(unopened[i].toId());
            assertEq(sqrtP, 0, "setup: the key is a live pool");
            for (uint256 c; c < callers.length; c++) {
                vm.startPrank(callers[c]);
                for (uint256 t; t < 2; t++) {
                    bool asks = t == 0;
                    // The refusal comes before the tick or the amount is looked at.
                    _expectOrderRefusal(
                        StrangerBooksCalls.place(unopened[i], lowers[t], asks, 1e18),
                        0,
                        Access0x1Limits.UnknownPool.selector
                    );
                    _expectOrderRefusal(
                        StrangerBooksCalls.place(unopened[i], lowers[t], asks, 1e18),
                        1 wei,
                        Access0x1Limits.UnknownPool.selector
                    );
                    _expectOrderRefusal(
                        StrangerBooksCalls.cancel(unopened[i], lowers[t], asks),
                        0,
                        Access0x1Limits.NothingToCancel.selector
                    );
                    for (uint64 e; e < 3; e++) {
                        _expectOrderRefusal(
                            StrangerBooksCalls.take(unopened[i], lowers[t], asks, e),
                            0,
                            Access0x1Limits.NotFilled.selector
                        );
                    }
                }
                vm.stopPrank();
            }
            (sqrtP,,,) = manager.getSlot0(unopened[i].toId());
            assertEq(sqrtP, 0, "a refused call initialised a pool");
        }
        assertEq(_world(key, key, address(0xbeef)), before, "a refused call moved something");
        _booksBalance();
    }

    // ── the key of another pool of the same hook (S1, S13) ───────────────────────────────────

    /// @notice A caller who holds an order in pool B, at the very tick and side where pool A holds the victims' orders,
    ///         cannot reach pool A's orders by naming either key: cancel and take with A's key are refused as if the
    ///         caller had no order (NothingToCancel, NotFilled, NothingToTake), and the same with B's key for pool A's
    ///         owners. After both pools fill, a taker who owns nothing in a pool takes nothing from it and the owner of
    ///         each pool's orders is paid exactly what the book says.
    function test_stranger_S13_theKeyOfAnotherPoolOfTheSameHookReachesNoOrderOfThisOne() public {
        _openSecond();
        _put(alice, S, true, 3e18); // pool A
        _put(bob, -2 * S, false, 3e18); // pool A
        _putIn(keyB, mallory, S, true, 2e18); // pool B, the same ticks and sides
        _putIn(keyB, mallory, -2 * S, false, 2e18);
        bytes32 before = _world(key, keyB, address(0xbeef));
        uint128 aliceSize = lens.limitSize(hook, id, true, S, 0, alice);
        uint128 bobSize = lens.limitSize(hook, id, false, -2 * S, 0, bob);
        uint128 malSize = lens.limitSize(hook, keyB.toId(), true, S, 0, mallory);
        assertGt(aliceSize, 0);
        assertGt(bobSize, 0);
        assertGt(malSize, 0);

        // Mallory has orders only in B; A's key finds nothing of hers. Alice and Bob have orders only in A.
        vm.startPrank(mallory);
        vm.expectRevert(Access0x1Limits.NothingToCancel.selector);
        book.cancel(key, S, true);
        vm.expectRevert(Access0x1Limits.NothingToCancel.selector);
        book.cancel(key, -2 * S, false);
        vm.expectRevert(Access0x1Limits.NotFilled.selector);
        book.take(key, S, true, 0);
        vm.stopPrank();
        vm.startPrank(alice);
        vm.expectRevert(Access0x1Limits.NothingToCancel.selector);
        book.cancel(keyB, S, true);
        vm.expectRevert(Access0x1Limits.NotFilled.selector);
        book.take(keyB, S, true, 0);
        vm.stopPrank();
        vm.startPrank(bob);
        vm.expectRevert(Access0x1Limits.NothingToCancel.selector);
        book.cancel(keyB, -2 * S, false);
        vm.stopPrank();
        assertEq(_world(key, keyB, address(0xbeef)), before, "a refused call moved something");

        // Fill pool A only. Pool B's orders are still live and still Mallory's alone.
        _swap(key, false, 1e27, _sqrt(3 * S));
        _swap(key, true, 1e27, _sqrt(-3 * S));
        assertEq(_inPool(key, true, S) + _inPool(key, false, -2 * S), 0, "setup: pool A did not fill");
        assertGt(_inPool(keyB, true, S), 0, "setup: pool B filled");
        before = _world(key, keyB, address(0xbeef));
        // Mallory owns nothing in A's filled epoch, and her own order in B is not a filled epoch.
        vm.startPrank(mallory);
        vm.expectRevert(Access0x1Limits.NothingToTake.selector);
        book.take(key, S, true, 0);
        vm.expectRevert(Access0x1Limits.NothingToTake.selector);
        book.take(key, -2 * S, false, 0);
        vm.expectRevert(Access0x1Limits.NotFilled.selector);
        book.take(keyB, S, true, 0);
        vm.stopPrank();
        // Alice's filled epoch 0 in A is not takeable through B's key: B's bucket is still in its first epoch.
        vm.prank(alice);
        vm.expectRevert(Access0x1Limits.NotFilled.selector);
        book.take(keyB, S, true, 0);
        assertEq(_world(key, keyB, address(0xbeef)), before, "a refused take moved something");
        assertEq(lens.limitSize(hook, keyB.toId(), true, S, 0, mallory), malSize, "pool B's order changed");

        // Fill pool B too: now Alice and Bob own nothing there, and Mallory owns nothing in A.
        _swap(keyB, false, 1e27, _sqrt(3 * S));
        _swap(keyB, true, 1e27, _sqrt(-3 * S));
        assertEq(_inPool(keyB, true, S) + _inPool(keyB, false, -2 * S), 0, "setup: pool B did not fill");
        before = _world(key, keyB, address(0xbeef));
        vm.prank(alice);
        vm.expectRevert(Access0x1Limits.NothingToTake.selector);
        book.take(keyB, S, true, 0);
        vm.prank(bob);
        vm.expectRevert(Access0x1Limits.NothingToTake.selector);
        book.take(keyB, -2 * S, false, 0);
        assertEq(_world(key, keyB, address(0xbeef)), before, "a refused take moved something");

        // Each owner takes in its own pool exactly what the book says, and the others' shares are untouched.
        (, uint256 aliceOwed) = lens.limitOwed(hook, id, true, S, 0, alice);
        uint256 a1 = _bal(currency1, alice);
        vm.prank(alice);
        book.take(key, S, true, 0);
        assertEq(_bal(currency1, alice) - a1, aliceOwed, "alice was paid other than what the book says");
        (, uint256 malOwed) = lens.limitOwed(hook, keyB.toId(), true, S, 0, mallory);
        uint256 m1 = _bal(currency1, mallory);
        vm.prank(mallory);
        book.take(keyB, S, true, 0);
        assertEq(_bal(currency1, mallory) - m1, malOwed, "mallory was paid other than what the book says");
        assertGt(lens.limitSize(hook, id, false, -2 * S, 0, bob), 0, "bob's order was touched");
        _booksBalance();
    }

    // ── epochs that are not the caller's (S1) ────────────────────────────────────────────────

    /// @notice An owner in one epoch of a bucket cannot take another epoch's share: with Alice filled in epoch 0 and
    ///         Mallory in the epoch that opened behind the fill, Mallory's take of epoch 0 is refused (NothingToTake),
    ///         Alice's take of epoch 1 is refused (NotFilled while it is open, NothingToTake once filled), a future
    ///         epoch and the largest epoch are refused (NotFilled), and a second take of one's own epoch is refused.
    ///         Every refusal leaves every balance and the book as they were, and each owner is paid exactly once.
    function test_stranger_S1_aWrongFutureOrForeignEpochTakesNothing() public {
        _put(alice, S, true, 2e18);
        _swapTo(false, _sqrt(3 * S)); // fills epoch 0
        _swapTo(true, _sqrt(-S)); // back below the bucket, so a new ask fits
        assertEq(_inPool(key, true, S), 0, "setup: the first epoch did not fill");
        _put(mallory, S, true, 1e18); // epoch 1
        (uint64 open,) = lens.limitOpenEpoch(hook, id, true, S);
        assertEq(open, 1, "setup: the new order is not in epoch 1");
        bytes32 before = _world(key, key, address(0xbeef));

        // Epoch 0 is Alice's alone; epoch 1 is open; 2 and beyond do not exist yet.
        uint64[4] memory ahead = [uint64(2), 3, 1 << 32, type(uint64).max];
        vm.startPrank(mallory);
        vm.expectRevert(Access0x1Limits.NothingToTake.selector);
        book.take(key, S, true, 0);
        vm.expectRevert(Access0x1Limits.NotFilled.selector);
        book.take(key, S, true, 1);
        for (uint256 i; i < ahead.length; i++) {
            vm.expectRevert(Access0x1Limits.NotFilled.selector);
            book.take(key, S, true, ahead[i]);
        }
        vm.stopPrank();
        vm.startPrank(alice);
        vm.expectRevert(Access0x1Limits.NotFilled.selector);
        book.take(key, S, true, 1);
        for (uint256 i; i < ahead.length; i++) {
            vm.expectRevert(Access0x1Limits.NotFilled.selector);
            book.take(key, S, true, ahead[i]);
        }
        vm.stopPrank();
        // The other side of the same tick is a different bucket: no epoch there is anyone's.
        vm.prank(alice);
        vm.expectRevert(Access0x1Limits.NotFilled.selector);
        book.take(key, S, false, 0);
        assertEq(_world(key, key, address(0xbeef)), before, "a refused take moved something");

        // Alice takes her epoch once; the second time and the other owner's try are both refused.
        (, uint256 aliceOwed) = lens.limitOwed(hook, id, true, S, 0, alice);
        assertGt(aliceOwed, 0);
        uint256 a1 = _bal(currency1, alice);
        vm.prank(alice);
        book.take(key, S, true, 0);
        assertEq(_bal(currency1, alice) - a1, aliceOwed, "alice was paid other than what the book says");
        vm.prank(alice);
        vm.expectRevert(Access0x1Limits.NothingToTake.selector);
        book.take(key, S, true, 0);
        vm.prank(mallory);
        vm.expectRevert(Access0x1Limits.NothingToTake.selector);
        book.take(key, S, true, 0);

        // Epoch 1 fills: Alice owns nothing in it, Mallory is paid exactly its share and then nothing more.
        _swapTo(false, _sqrt(3 * S));
        before = _world(key, key, address(0xbeef));
        vm.prank(alice);
        vm.expectRevert(Access0x1Limits.NothingToTake.selector);
        book.take(key, S, true, 1);
        vm.prank(mallory);
        vm.expectRevert(Access0x1Limits.NothingToTake.selector);
        book.take(key, S, true, 0);
        assertEq(_world(key, key, address(0xbeef)), before, "a refused take moved something");
        (, uint256 malOwed) = lens.limitOwed(hook, id, true, S, 1, mallory);
        uint256 m1 = _bal(currency1, mallory);
        vm.prank(mallory);
        book.take(key, S, true, 1);
        assertEq(_bal(currency1, mallory) - m1, malOwed, "mallory was paid other than what the book says");
        vm.prank(mallory);
        vm.expectRevert(Access0x1Limits.NothingToTake.selector);
        book.take(key, S, true, 1);
        assertEq(lens.limitHeld(hook, currency1), 0, "the book holds a remainder");
        _booksBalance();
    }

    function _putIn(PoolKey memory k, address who, int24 lower, bool asks, uint256 amount) internal {
        vm.prank(who);
        book.place(k, lower, asks, amount);
    }

    /// @dev place (with and without ETH), cancel and take (three epochs) by alice, mallory and a fresh address, on
    ///      the ticks and sides where orders sit, each refused with `err`.
    function _everyOrderCallRefuses(PoolKey memory k, bytes4 err) internal {
        address fresh = makeAddr("fresh");
        vm.deal(fresh, 1 ether);
        address[3] memory callers = [alice, mallory, fresh];
        int24[2] memory lowers = [S, -2 * S];
        for (uint256 c; c < callers.length; c++) {
            vm.startPrank(callers[c]);
            for (uint256 t; t < 2; t++) {
                bool asks = t == 0;
                _expectOrderRefusal(StrangerBooksCalls.place(k, lowers[t], asks, 1e18), 0, err);
                _expectOrderRefusal(StrangerBooksCalls.place(k, lowers[t], asks, 1e18), 1 wei, err);
                _expectOrderRefusal(StrangerBooksCalls.cancel(k, lowers[t], asks), 0, err);
                for (uint64 e; e < 3; e++) {
                    _expectOrderRefusal(StrangerBooksCalls.take(k, lowers[t], asks, e), 0, err);
                }
            }
            vm.stopPrank();
        }
    }

    function _expectOrderRefusal(bytes memory data, uint256 value, bytes4 err) internal {
        (bool ok, bytes memory ret) = address(hook).call{value: value}(data);
        assertFalse(ok, "an order call with a made-up key went through");
        assertEq(bytes4(ret), err, "refused, but not with the documented error");
        assertEq(ret.length, 4, "the refusal carries more than the bare error");
    }
}

/// @notice The CoW mode's `order(key, id, sell)` given the key of another pool of the same hook or a key that names
///         another hooks address: the order is found by its own pool, so a key that is not that pool's is refused with
///         NoSuchOrder, for its owner and for a stranger, before and after the expiry, and nothing moves.
contract StrangerBooksGapsKeysCowTest is StrangerBooksCowBase {
    using PoolIdLibrary for PoolKey;

    PoolKey internal keyB;

    function _openSecond() internal {
        keyB = PoolKey({
            currency0: currency0, currency1: currency1, fee: 500, tickSpacing: S, hooks: IHooks(address(hook))
        });
        _openAndFill(keyB, 0);
        _swap(keyB, false, 1e16);
        vm.roll(block.number + 1);
    }

    function _waitIn(PoolKey memory k, address who, bool sells0, uint256 amount, uint256 blocks, int24 limitTick)
        internal
        returns (uint256 orderId)
    {
        orderId = lens.nextOrderId(hook);
        bytes memory data = lens.waitData(who, blocks, limitTick);
        // amount is a test amount far below 2^255.
        // forge-lint: disable-next-line(unsafe-typecast)
        _swapAs(who, k, sells0, -int256(amount), data);
        assertEq(lens.order(hook, orderId).owner, who, "no order was recorded");
    }

    function _world() internal view returns (bytes32 h) {
        address[5] memory who = [alice, bob, mallory, lp, address(hook)];
        for (uint256 i; i < who.length; i++) {
            h = keccak256(abi.encode(h, _bal(currency0, who[i]), _bal(currency1, who[i]), who[i].balance));
        }
        h = keccak256(abi.encode(h, _digest(), _bal(currency0, address(manager)), _bal(currency1, address(manager))));
    }

    function _refuses(address who, PoolKey memory k, uint256 orderId, bool sell) internal {
        vm.prank(who);
        (bool ok, bytes memory ret) = address(hook).call(StrangerBooksCalls.order(k, orderId, sell));
        assertFalse(ok, "an order was closed with a key that is not its pool's");
        assertEq(bytes4(ret), Access0x1CoW.NoSuchOrder.selector, "refused, but not with the documented error");
        assertEq(ret.length, 4, "the refusal carries more than the bare error");
    }

    /// @notice Naming another pool's key (of the same hook) or a key with another hooks address never closes, takes
    ///         back or sells a waiting order, even for its owner and even from the expiry: every call is refused with
    ///         NoSuchOrder and no balance, claim or order moves. With the right key the owner then gets back exactly
    ///         what it put in.
    function test_stranger_S13_anotherPoolsOrForeignKeyNeverClosesAWaitingOrder() public {
        _openSecond();
        uint256 a = _wait(alice, true, 1e17, 10, 0); // pool A
        uint256 b = _wait(bob, false, 1e17, 10, -600); // pool A
        uint256 m = _waitIn(keyB, mallory, true, 1e17, 10, 0); // pool B
        PoolKey[4] memory foreign;
        for (uint256 i; i < foreign.length; i++) {
            foreign[i] = key;
        }
        foreign[0].hooks = IHooks(address(0));
        foreign[1].hooks = IHooks(address(0xbeef));
        foreign[2].hooks = IHooks(address(manager));
        foreign[3].fee = 777; // this hook's, never opened
        uint256[3] memory ids = [a, b, m];
        address[3] memory callers = [alice, bob, mallory];
        bytes32 before = _world();
        for (uint256 phase; phase < 2; phase++) {
            if (phase == 1) vm.roll(block.number + 11); // every order is past its expiry
            for (uint256 i; i < ids.length; i++) {
                for (uint256 c; c < callers.length; c++) {
                    for (uint256 s; s < 2; s++) {
                        bool sell = s == 1;
                        // The pool the order is NOT in: A's orders with B's key, B's order with A's key.
                        _refuses(callers[c], i == 2 ? key : keyB, ids[i], sell);
                        for (uint256 f; f < foreign.length; f++) {
                            _refuses(callers[c], foreign[f], ids[i], sell);
                        }
                    }
                }
            }
            assertEq(_world(), before, "a refused call moved something");
        }
        assertEq(lens.order(hook, m).owner, mallory, "the order is gone");

        uint256 m0 = _bal(currency0, mallory);
        _exit(mallory, keyB, m, false);
        assertEq(_bal(currency0, mallory) - m0, 1e17, "the owner did not get back exactly what it put in");
        uint256 a0 = _bal(currency0, alice);
        _exit(alice, key, a, false);
        assertEq(_bal(currency0, alice) - a0, 1e17, "the owner did not get back exactly what it put in");
        _assertClaims(currency0);
        _assertClaims(currency1);
    }
}
