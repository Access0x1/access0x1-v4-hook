// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {HookTestBase} from "test/utils/HookTestBase.sol";
import {MockReference} from "test/utils/MockReference.sol";
import {StrangerBooksOwner, StrangerBooksCalls, StrangerBooksRoutedBase} from "test/utils/StrangerBooks.sol";
import {V4PoolManagerDeployer} from "hookmate/artifacts/V4PoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {Position} from "@uniswap/v4-core/src/libraries/Position.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {Pool} from "@uniswap/v4-core/src/libraries/Pool.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {Access0x1Limits} from "src/Access0x1Limits.sol";
import {Access0x1CoW} from "src/Access0x1CoW.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";
import {IAccess0x1Book} from "src/interfaces/IAccess0x1Book.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";

/// @notice The routed mode's order book (Access0x1Limits, address flags 0x28C8) as a stranger meets it: an address with
///         no order, with hostile hook data, with hostile contracts for owners and tokens, asking what it can make the
///         hook do with other people's orders, claims, approvals and swaps. Every test names what must never happen.
contract StrangerBooksRoutedTest is StrangerBooksRoutedBase {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    // ── S4: who may call what ────────────────────────────────────────────────────────────────

    /// @notice A stranger calling the hook's callbacks, the fill, or the unlock callback directly gets a revert, never a
    ///         state change: only the PoolManager may drive the hook, and only the hook may fill.
    function test_stranger_S4_everyCallbackRevertsForAStranger() public {
        bytes32 before = _digest(key);
        SwapParams memory sp = SwapParams({zeroForOne: false, amountSpecified: -1, sqrtPriceLimitX96: MAX_PRICE_LIMIT});
        vm.startPrank(mallory);
        vm.expectRevert(Access0x1V4Hook.NotPoolManager.selector);
        hook.beforeSwap(mallory, key, sp, "");
        vm.expectRevert(Access0x1V4Hook.NotPoolManager.selector);
        hook.beforeInitialize(address(hook), key, 1);
        vm.expectRevert(Access0x1V4Hook.NotPoolManager.selector);
        IUnlockCallback(address(hook)).unlockCallback(abi.encode(uint8(4), key, ""));
        vm.expectRevert(Access0x1Limits.NotPoolManager.selector);
        IHooks(address(hook)).afterSwap(mallory, key, sp, BalanceDelta.wrap(0), "");
        (bool ok, bytes memory ret) =
            address(hook).call(abi.encodeWithSelector(Access0x1Limits.FILL, key, true, int24(1000)));
        assertFalse(ok, "the fill answered a stranger");
        assertEq(bytes4(ret), Access0x1Limits.NotSelf.selector, "refused, but not as not the hook itself");
        vm.stopPrank();
        assertEq(_digest(key), before, "a refused call changed the book");
    }

    /// @notice A PoolManager the stranger deployed themselves cannot open a pool on the hook or drive its callbacks: the
    ///         hook answers only the one PoolManager it was built with.
    function test_stranger_S4_aForeignPoolManagerCannotDriveTheHook() public {
        IPoolManager foreign = IPoolManager(V4PoolManagerDeployer.deploy(mallory));
        PoolKey memory k = key;
        k.fee = 100;
        vm.prank(mallory);
        vm.expectRevert(
            _wrapped(IHooks.beforeInitialize.selector, abi.encodeWithSelector(Access0x1V4Hook.NotPoolManager.selector))
        );
        foreign.initialize(k, TickMath.getSqrtPriceAtTick(0));

        SwapParams memory sp = SwapParams({zeroForOne: false, amountSpecified: -1, sqrtPriceLimitX96: MAX_PRICE_LIMIT});
        vm.startPrank(address(foreign));
        vm.expectRevert(Access0x1V4Hook.NotPoolManager.selector);
        hook.beforeSwap(mallory, key, sp, "");
        vm.expectRevert(Access0x1Limits.NotPoolManager.selector);
        IHooks(address(hook)).afterSwap(mallory, key, sp, BalanceDelta.wrap(0), "");
        vm.expectRevert(Access0x1V4Hook.NotPoolManager.selector);
        IUnlockCallback(address(hook)).unlockCallback(abi.encode(uint8(4), key, ""));
        vm.stopPrank();
    }

    /// @notice Any selector the hook does not know, the CoW mode's `order`, and calldata too short for a selector, all
    ///         revert in the routed mode and change nothing; so does any ETH sent with a call that is not a place.
    function testFuzz_stranger_S4_unknownSelectorsRevert(bytes4 selector, bytes calldata rest, uint256 value) public {
        vm.assume(selector != IAccess0x1Book.place.selector && selector != IAccess0x1Book.cancel.selector);
        vm.assume(selector != IAccess0x1Book.take.selector && selector != Access0x1Limits.FILL);
        vm.assume(selector != IHooks.afterSwap.selector && selector != IUnlockCallback.unlockCallback.selector);
        vm.assume(selector != IHooks.beforeSwap.selector && selector != IHooks.beforeInitialize.selector);
        vm.assume(selector != IHooks.beforeAddLiquidity.selector && selector != hook.recentre.selector);
        vm.assume(!_isHookFunction(selector));
        value = bound(value, 0, 1 ether);
        bytes32 before = _light();
        vm.prank(mallory);
        (bool ok, bytes memory ret) = address(hook).call{value: value}(abi.encodePacked(selector, rest));
        assertFalse(ok, "an unknown selector answered");
        bytes4 expected = value == 0 ? Access0x1Limits.UnknownCall.selector : Access0x1Limits.NoEther.selector;
        assertEq(bytes4(ret), expected, "refused, but not as documented");
        assertEq(_light(), before, "a refused call changed the book");
        assertEq(address(hook).balance, 0, "the hook kept ETH sent to an unknown call");
    }

    /// @dev A selector of one of the hook's own functions never reaches the order library. Told apart by calling it with
    ///      no value: the library answers any unknown selector with UnknownCall, a function of the hook in its own way.
    function _isHookFunction(bytes4 selector) internal returns (bool) {
        uint256 snap = vm.snapshotState();
        (bool ok, bytes memory ret) = address(hook).call(abi.encodePacked(selector));
        vm.revertToState(snap);
        return ok || bytes4(ret) != Access0x1Limits.UnknownCall.selector;
    }

    /// @notice The CoW mode's `order` on the routed hook, with and without ETH, and the three routed calls with ETH that
    ///         is not theirs to take, are refused; calldata of one to three bytes reverts.
    function test_stranger_S4_otherModesSelectorAndShortDataAreRefused() public {
        bytes32 before = _digest(key);
        vm.startPrank(mallory);
        // The CoW order call on a routed pool reaches the CoW library, which finds no such order for this key.
        vm.expectRevert(Access0x1CoW.NoSuchOrder.selector);
        book.order(key, 1, false);
        vm.expectRevert(Access0x1CoW.NoSuchOrder.selector);
        book.order(key, 1, true);
        (bool ok, bytes memory ret) = address(hook).call{value: 1}(StrangerBooksCalls.order(key, 1, true));
        assertFalse(ok, "the CoW order call took ETH on the routed hook");
        assertEq(bytes4(ret), Access0x1CoW.NoEther.selector, "refused, but not for the ETH");
        for (uint256 n = 1; n <= 3; n++) {
            (ok,) = address(hook).call(new bytes(n));
            assertFalse(ok, "calldata shorter than a selector answered");
        }
        // Empty calldata and no value is the plain receive: it does nothing.
        (ok,) = address(hook).call("");
        assertTrue(ok, "the receive refused an empty call");
        vm.stopPrank();
        assertEq(_digest(key), before, "a refused call changed the book");
    }

    // ── S1: whose order is whose ─────────────────────────────────────────────────────────────

    /// @notice An address with no order cannot cancel or take anyone's: on every bucket, side and epoch near the price
    ///         the call reverts, and the book, the pool and the stranger's balances are exactly as they were. After a
    ///         fill the stranger still takes nothing, and the owner is paid exactly what the lens says it is owed.
    function test_stranger_S1_aStrangerWithNoOrderCannotCancelOrTakeAnyones() public {
        _put(alice, S, true, 1e18);
        _put(alice, 2 * S, true, 1e18);
        _put(bob, -2 * S, false, 1e18);
        uint256 m0 = _bal(currency0, mallory);
        uint256 m1 = _bal(currency1, mallory);
        bytes32 before = _digest(key);
        _strangerTriesEverything(Access0x1Limits.NotFilled.selector);
        assertEq(_digest(key), before, "a refused call changed the book");

        _swapTo(false, _sqrt(3 * S)); // fills both asks
        _swapTo(true, _sqrt(-3 * S)); // fills the bid
        assertEq(_inPool(key, true, S) + _inPool(key, true, 2 * S) + _inPool(key, false, -2 * S), 0, "setup: no fill");
        before = _digest(key);
        // Epoch 0 of the three filled buckets belongs to its owner; everywhere else it is still not filled.
        vm.startPrank(mallory);
        int24[3] memory lowers = [S, 2 * S, -2 * S];
        for (uint256 i; i < 3; i++) {
            vm.expectRevert(Access0x1Limits.NothingToTake.selector);
            book.take(key, lowers[i], i < 2, 0);
        }
        vm.stopPrank();
        assertEq(_digest(key), before, "a refused take changed the book");
        assertEq(_bal(currency0, mallory), m0, "the stranger gained currency0");
        assertEq(_bal(currency1, mallory), m1, "the stranger gained currency1");

        (, uint256 owed) = lens.limitOwed(hook, id, true, S, 0, alice);
        uint256 a1 = _bal(currency1, alice);
        vm.prank(alice);
        book.take(key, S, true, 0);
        assertEq(_bal(currency1, alice) - a1, owed, "the owner was paid other than what it is owed");
        _booksBalance();
    }

    function _strangerTriesEverything(bytes4 takeError) internal {
        vm.startPrank(mallory);
        for (int24 t = -4; t <= 4; t++) {
            for (uint256 s; s < 2; s++) {
                vm.expectRevert(Access0x1Limits.NothingToCancel.selector);
                book.cancel(key, t * S, s == 0);
                for (uint64 e; e < 3; e++) {
                    (bool ok, bytes memory ret) = address(hook).call(StrangerBooksCalls.take(key, t * S, s == 0, e));
                    assertFalse(ok, "a stranger took");
                    assertEq(bytes4(ret), takeError, "refused, but not as documented");
                }
            }
        }
        vm.stopPrank();
    }

    /// @notice Taking an epoch that is not filled reverts for everyone, its owner included, for the open epoch, the next
    ///         one and the largest epoch number; an epoch number beyond 64 bits does not decode. Nothing moves. After the
    ///         fill the owner takes once, and the epoch that opened behind it is still not filled.
    function test_stranger_S1_takingAnEpochThatIsNotFilledRevertsForEveryone() public {
        _put(alice, S, true, 1e18);
        bytes32 before = _digest(key);
        uint64[3] memory epochs = [uint64(0), 1, type(uint64).max];
        address[2] memory who = [alice, mallory];
        for (uint256 i; i < 3; i++) {
            for (uint256 w; w < 2; w++) {
                vm.prank(who[w]);
                vm.expectRevert(Access0x1Limits.NotFilled.selector);
                book.take(key, S, true, epochs[i]);
            }
        }
        (bool ok,) = address(hook)
            .call(abi.encodeWithSelector(IAccess0x1Book.take.selector, key, S, true, uint256(type(uint64).max) + 1));
        assertFalse(ok, "an epoch number beyond 64 bits was accepted");
        assertEq(_digest(key), before, "a refused take changed the book");
        _swapTo(false, _sqrt(3 * S));
        vm.prank(alice);
        book.take(key, S, true, 0);
        vm.prank(alice);
        vm.expectRevert(Access0x1Limits.NotFilled.selector);
        book.take(key, S, true, 1);
        _booksBalance();
    }

    /// @notice A stranger with an order of its own in the same epoch leaves with its own share and no more: cancelling
    ///         pays at most what it paid and never touches the other order, and after a fill each takes its part
    ///         rounded down, the last one the remainder, together exactly what the epoch held.
    function test_stranger_S1_anOrderBesideAVictimsTakesOnlyItsOwnShare() public {
        _put(alice, S, true, 3e18);
        uint256 paid = _put(mallory, S, true, 1e18);
        uint128 aliceSize = lens.limitSize(hook, id, true, S, 0, alice);
        uint128 malSize = lens.limitSize(hook, id, true, S, 0, mallory);
        assertEq(uint256(_inPool(key, true, S)), uint256(aliceSize) + malSize, "the bucket is not the two orders");

        uint256 snap = vm.snapshotState();
        uint256 c0 = _bal(currency0, mallory);
        vm.prank(mallory);
        book.cancel(key, S, true);
        assertLe(_bal(currency0, mallory) - c0, paid, "the cancel paid more than the order paid in");
        assertEq(
            lens.limitSize(hook, id, true, S, 0, alice), aliceSize, "a stranger's cancel touched the victim's order"
        );
        assertEq(_inPool(key, true, S), aliceSize, "the victim's liquidity is not what is left");
        vm.revertToState(snap);

        _swapTo(false, _sqrt(3 * S));
        Access0x1Limits.Epoch memory e = lens.limitEpoch(hook, id, true, S, 0);
        uint256 shareMal = uint256(e.out) * malSize / e.liquidity;
        uint256 shareAlice = uint256(e.out) * aliceSize / e.liquidity;
        uint256 m1 = _bal(currency1, mallory);
        vm.prank(mallory);
        book.take(key, S, true, 0);
        assertEq(_bal(currency1, mallory) - m1, shareMal, "the stranger took other than its share, rounded down");
        uint256 a1 = _bal(currency1, alice);
        vm.prank(alice);
        book.take(key, S, true, 0);
        uint256 aliceGot = _bal(currency1, alice) - a1;
        assertGe(aliceGot, shareAlice, "the victim got less than its share");
        assertEq(aliceGot + shareMal, e.out, "together they did not take exactly what the epoch held");
        assertEq(lens.limitHeld(hook, currency1), 0, "the book holds a remainder");
        _booksBalance();
    }

    // ── S10: ordering and fees ───────────────────────────────────────────────────────────────

    /// @notice An order that joins an epoch after swaps have earned it fees and leaves at once is paid no more than it put
    ///         in, and takes none of the fees: the fees stay with the orders that were there when they were earned.
    function test_stranger_S10_joiningAnEpochWithFeesAndLeavingAtOncePaysNoMoreThanWasPutIn() public {
        _put(alice, S, true, 1e18);
        for (uint256 i; i < 3; i++) {
            _swapTo(false, _sqrt(100));
            _swapTo(true, _sqrt(30));
        }
        uint256 paid = _put(mallory, S, true, 1e18);
        Access0x1Limits.Epoch memory kept = lens.limitEpoch(hook, id, true, S, 0);
        assertGt(uint256(kept.back) + kept.out, 0, "setup: the bucket earned no fees before the stranger joined");
        uint256 c0 = _bal(currency0, mallory);
        uint256 c1 = _bal(currency1, mallory);
        vm.prank(mallory);
        book.cancel(key, S, true);
        assertLe(_bal(currency0, mallory) - c0, paid, "joining and leaving paid the joiner more than it put in");
        assertEq(_bal(currency1, mallory), c1, "joining and leaving paid the joiner currency1");
        assertEq(lens.limitEpoch(hook, id, true, S, 0).back, kept.back, "the leaver took fees that were not its own");
        _booksBalance();
    }
}

/// @notice The routed order book's value, place arguments and swaps as a stranger meets them: what a stranger's orders,
///         amounts and hook data can make others pay, receive or lose. Every test names what must never happen.
contract StrangerBooksRoutedMoreTest is StrangerBooksRoutedBase {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    // ── S2: value ────────────────────────────────────────────────────────────────────────────

    /// forge-config: default.fuzz.runs = 1000
    /// @notice Three owners in one bucket, a fill, everyone takes: together they take exactly what the epoch held (no
    ///         more than the book has), none of the first two takes more than its share rounded down, and the
    ///         stranger, whichever takes last, gets the remainder and not a unit more than its share plus the rounding.
    function testFuzz_stranger_S2_everyTakerGetsAtMostItsShare_theBookNeverPaysMore(
        uint256 a,
        uint256 b,
        uint256 c,
        uint8 bucket,
        bool strangerLast
    ) public {
        int24 lower = S * int24(uint24(bound(bucket, 1, 6)));
        _put(alice, lower, true, bound(a, 1e9, 1e22));
        _put(bob, lower, true, bound(b, 1e9, 1e22));
        _put(mallory, lower, true, bound(c, 1e9, 1e22));
        _swapTo(false, _sqrt(lower + 2 * S));
        assertEq(_inPool(key, true, lower), 0, "setup: the bucket did not fill");
        uint256 heldBefore = lens.limitHeld(hook, currency1);
        uint256 heldBack = lens.limitHeld(hook, currency0);
        address[3] memory order = strangerLast ? [alice, bob, mallory] : [mallory, alice, bob];
        uint256 taken1;
        uint256 taken0;
        for (uint256 i; i < 3; i++) {
            uint256 b1 = _bal(currency1, order[i]);
            uint256 b0 = _bal(currency0, order[i]);
            (uint256 o0, uint256 o1) = lens.limitOwed(hook, id, true, lower, 0, order[i]);
            vm.prank(order[i]);
            book.take(key, lower, true, 0);
            assertEq(_bal(currency1, order[i]) - b1, o1, "paid other than the lens says, currency1");
            assertEq(_bal(currency0, order[i]) - b0, o0, "paid other than the lens says, currency0");
            taken1 += o1;
            taken0 += o0;
        }
        assertEq(taken1, heldBefore, "the owners did not take exactly what the book held in currency1");
        assertEq(taken0, heldBack, "the owners did not take exactly what the book held in currency0");
        assertEq(lens.limitHeld(hook, currency1) + lens.limitHeld(hook, currency0), 0, "the book holds a remainder");
        _booksBalance();
    }

    /// forge-config: default.fuzz.runs = 1000
    /// @notice Hook data of any content or length never changes what a swap gets, or what fills, in the routed mode:
    ///         the same swap with the stranger's bytes and with none ends at the same price with the same amounts and
    ///         the same book. No hook data can lower a fee or buy at a better price.
    function testFuzz_stranger_S2_hookDataNeverChangesASwapOrAFill(
        bytes calldata data,
        bool zeroForOne,
        uint256 amountIn
    ) public {
        amountIn = bound(amountIn, 1, 1e24);
        _put(alice, S, true, 1e18);
        _put(bob, -2 * S, false, 1e18);
        vm.roll(block.number + 1);
        uint256 snap = vm.snapshotState();
        BalanceDelta withData = _swapWith(zeroForOne, amountIn, data);
        (uint160 p1, int24 t1,,) = manager.getSlot0(id);
        bytes32 book1 = _light();
        uint128 left1 = _inPool(key, true, S) + _inPool(key, false, -2 * S);
        vm.revertToState(snap);
        BalanceDelta without = _swapWith(zeroForOne, amountIn, "");
        (uint160 p2, int24 t2,,) = manager.getSlot0(id);
        assertEq(BalanceDelta.unwrap(withData), BalanceDelta.unwrap(without), "hook data changed what the swap got");
        assertEq(p1, p2, "hook data changed the price the swap ended at");
        assertEq(t1, t2, "hook data changed the tick");
        assertEq(book1, _light(), "hook data changed what filled");
        assertEq(left1, _inPool(key, true, S) + _inPool(key, false, -2 * S), "hook data changed which orders filled");
    }

    function _swapWith(bool zeroForOne, uint256 amountIn, bytes memory data) internal returns (BalanceDelta) {
        return swapRouter.swap(
            key,
            // A test amount far below 2^255.
            // forge-lint: disable-next-line(unsafe-typecast)
            SwapParams(zeroForOne, -int256(amountIn), zeroForOne ? MIN_PRICE_LIMIT : MAX_PRICE_LIMIT),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            data
        );
    }

    /// forge-config: default.fuzz.runs = 1000
    /// @notice A second order in a bucket that has been swapped through, when it leaves while the first order stays,
    ///         is paid no more than it put in, in currency0, and nothing in currency1: rounding and fees never favour
    ///         the order that leaves.
    function testFuzz_stranger_S2_aLeavingOrderIsNeverPaidMoreThanItPaidIn(
        uint256 first,
        uint256 second,
        uint8 bucket,
        uint8 trips
    ) public {
        int24 lower = S * int24(uint24(bound(bucket, 1, 6)));
        _put(alice, lower, true, bound(first, 1e9, 1e22));
        for (uint256 i; i < bound(trips, 0, 2); i++) {
            _swapTo(false, _sqrt(lower + S / 2));
            _swapTo(true, _sqrt(0));
        }
        uint256 paid = _put(mallory, lower, true, bound(second, 1e9, 1e22));
        uint256 c0 = _bal(currency0, mallory);
        uint256 c1 = _bal(currency1, mallory);
        vm.prank(mallory);
        book.cancel(key, lower, true);
        assertLe(_bal(currency0, mallory) - c0, paid, "the leaving order was paid more than it paid in");
        assertEq(
            _bal(currency1, mallory), c1, "the leaving order was paid currency1 for an order the price never passed"
        );
        _booksBalance();
    }

    // ── place: every argument a stranger chooses ─────────────────────────────────────────────

    /// @notice Each bad place a stranger can send reverts with its documented error and leaves the book, the pool and
    ///         every balance as they were: a zero amount, amounts beyond 128 bits and beyond four buckets, a
    ///         tick off the grid, out of range, on the wrong side of the price, a pool that is not open, a pool of
    ///         another hook, and ETH sent for an order that does not sell it.
    function test_stranger_S7_everyBadPlaceRevertsAndLeavesNothing() public {
        bytes32 before = _digest(key);
        uint256 m0 = _bal(currency0, mallory);
        uint256 m1 = _bal(currency1, mallory);
        uint256 ethBefore = mallory.balance;
        int24 top = TickMath.maxUsableTick(S);
        int24 bottom = TickMath.minUsableTick(S);
        PoolKey memory closed = key;
        closed.fee = 500;
        PoolKey memory foreign = key;
        foreign.hooks = IHooks(address(0xbeef));
        vm.startPrank(mallory);
        _expectPlace(key, S, true, 0, 0, Access0x1Limits.TooSmall.selector);
        _expectPlace(key, S, true, uint256(type(uint128).max) + 1, 0, Access0x1Limits.TooLarge.selector);
        _expectPlace(key, S, true, type(uint256).max, 0, Access0x1Limits.TooLarge.selector);
        _expectPlace(key, S, true, type(uint128).max, 0, Access0x1Limits.TooLarge.selector);
        _expectPlace(key, S + 1, true, 1e18, 0, Access0x1Limits.BadTick.selector);
        _expectPlace(key, -1, false, 1e18, 0, Access0x1Limits.BadTick.selector);
        _expectPlace(key, top, true, 1e18, 0, Access0x1Limits.BadTick.selector);
        _expectPlace(key, bottom - S, false, 1e18, 0, Access0x1Limits.BadTick.selector);
        _expectPlace(key, type(int24).max, true, 1e18, 0, Access0x1Limits.BadTick.selector);
        _expectPlace(key, type(int24).min, false, 1e18, 0, Access0x1Limits.BadTick.selector);
        // The price stands inside [0, 60): an ask must lie wholly above it, a bid wholly below.
        _expectPlace(key, 0, true, 1e18, 0, Access0x1Limits.WrongSide.selector);
        _expectPlace(key, -S, true, 1e18, 0, Access0x1Limits.WrongSide.selector);
        _expectPlace(key, S, false, 1e18, 0, Access0x1Limits.WrongSide.selector);
        _expectPlace(key, 0, false, 1e18, 0, Access0x1Limits.WrongSide.selector);
        _expectPlace(closed, S, true, 1e18, 0, Access0x1Limits.UnknownPool.selector);
        _expectPlace(foreign, S, true, 1e18, 0, Access0x1Limits.NotThisHook.selector);
        _expectPlace(key, S, true, 1e18, 1, Access0x1Limits.NoEther.selector);
        _expectPlace(key, -2 * S, false, 1e18, 1, Access0x1Limits.NoEther.selector);
        vm.stopPrank();
        assertEq(_digest(key), before, "a refused place changed the book");
        assertEq(_bal(currency0, mallory), m0, "a refused place took currency0");
        assertEq(_bal(currency1, mallory), m1, "a refused place took currency1");
        assertEq(mallory.balance, ethBefore, "a refused place took ETH");
        _booksBalance();
    }

    function _expectPlace(PoolKey memory k, int24 lower, bool asks, uint256 amount, uint256 value, bytes4 why)
        internal
    {
        (bool ok, bytes memory ret) = address(hook).call{value: value}(StrangerBooksCalls.place(k, lower, asks, amount));
        assertFalse(ok, "a bad place went through");
        assertEq(bytes4(ret), why, "refused, but not as documented");
    }

    /// @notice Whatever a stranger sends to place, nothing is ever pulled from anyone but the stranger: the funded
    ///         accounts that approved the hook keep every token, and a place that goes through pays at most its amount,
    ///         in the currency it sells, and leaves nothing loose in the hook.
    function testFuzz_stranger_S5_placePullsOnlyFromTheCaller(int24 tick, bool asks, uint256 amount, uint256 value)
        public
    {
        // Half the draws on the grid near the price, half anywhere.
        tick = tick % 2 == 0 ? S * int24(bound(int256(tick) / 2, -12, 12)) : tick;
        amount = bound(amount, 0, 1e24);
        value = bound(value, 0, 1) == 0 ? 0 : bound(value, 1, 1 ether);
        address[3] memory others = [alice, bob, lp];
        uint256[3] memory o0;
        uint256[3] memory o1;
        for (uint256 i; i < 3; i++) {
            o0[i] = _bal(currency0, others[i]);
            o1[i] = _bal(currency1, others[i]);
        }
        uint256 m0 = _bal(currency0, mallory);
        uint256 m1 = _bal(currency1, mallory);
        vm.prank(mallory);
        (bool ok,) = address(hook).call{value: value}(StrangerBooksCalls.place(key, tick, asks, amount));
        for (uint256 i; i < 3; i++) {
            assertEq(_bal(currency0, others[i]), o0[i], "a place took currency0 from someone else");
            assertEq(_bal(currency1, others[i]), o1[i], "a place took currency1 from someone else");
        }
        if (ok) {
            uint256 spent = asks ? m0 - _bal(currency0, mallory) : m1 - _bal(currency1, mallory);
            assertLe(spent, amount, "a place spent more than its amount");
            assertEq(asks ? _bal(currency1, mallory) : _bal(currency0, mallory), asks ? m1 : m0, "wrong currency paid");
        } else {
            assertEq(_bal(currency0, mallory), m0, "a failed place took currency0");
            assertEq(_bal(currency1, mallory), m1, "a failed place took currency1");
        }
        assertEq(_bal(currency0, address(hook)) + _bal(currency1, address(hook)), 0, "the hook holds loose tokens");
        assertEq(address(hook).balance, 0, "the hook holds ETH");
    }

    // ── S3 and S8: exits and swaps with a stranger's orders live ─────────────────────────────

    /// @notice With a stranger's orders live in many buckets on both sides, dust and large, beside the victims' own,
    ///         every LP still withdraws everything, and every owner, the stranger and the victims, still cancels.
    function test_stranger_S3_withStrangerOrdersEverywhere_everyOwnerLeavesAndEveryLpWithdraws() public {
        for (int24 b = 1; b <= 6; b++) {
            _put(mallory, b * S, true, b % 2 == 0 ? 1 : 1e20);
            _put(mallory, -(b + 1) * S, false, b % 2 == 0 ? 1 : 1e20);
        }
        _put(alice, 2 * S, true, 1e18);
        _put(bob, -3 * S, false, 1e18);
        uint256 shares = hook.balanceOf(lp, uint256(PoolId.unwrap(id)));
        vm.prank(lp);
        hook.withdraw(key, shares, 0, 0, lp);
        assertEq(hook.balanceOf(lp, uint256(PoolId.unwrap(id))), 0, "the LP could not take everything out");
        vm.prank(alice);
        book.cancel(key, 2 * S, true);
        vm.prank(bob);
        book.cancel(key, -3 * S, false);
        vm.startPrank(mallory);
        for (int24 b = 1; b <= 6; b++) {
            book.cancel(key, b * S, true);
            book.cancel(key, -(b + 1) * S, false);
        }
        vm.stopPrank();
        assertEq(lens.limitHeld(hook, currency0) + lens.limitHeld(hook, currency1), 0, "the book holds a remainder");
        assertEq(lens.limitSides(hook, id).asks + lens.limitSides(hook, id).bids, 0, "buckets are still counted");
        _booksBalance();
    }

    /// @notice Dust orders at thirty buckets on each side never make a swap revert or run past the documented gas: each
    ///         swap that crosses them fills at most four buckets, the next swap carries on, and a victim's order among
    ///         them is filled and paid in full once the price has passed it.
    function test_stranger_S8_dustOrdersAtEveryBucketNeverBreakASwap() public {
        for (int24 b = 1; b <= 30; b++) {
            if (b != 17) _put(mallory, b * S, true, 1);
            _put(mallory, -(b + 1) * S, false, 1);
        }
        _put(alice, 17 * S, true, 1e18);
        uint256 fills;
        uint256 swaps;
        uint256 maxGas;
        while (lens.limitSides(hook, id).asks != 0 && swaps < 20) {
            uint256 left = lens.limitSides(hook, id).asks;
            uint256 g = gasleft();
            // The first swap carries the price past every bucket; each later one goes one spacing further, and still fills.
            _swap(key, false, 1e30, _sqrt(int24(uint24(32 + swaps)) * S));
            maxGas = maxGas > g - gasleft() ? maxGas : g - gasleft();
            uint256 now_ = lens.limitSides(hook, id).asks;
            assertLe(left - now_, Access0x1Limits.MAX_FILLS_PER_SWAP, "one swap filled more buckets than the cap");
            fills += left - now_;
            swaps++;
        }
        assertEq(fills, 30, "not every bucket filled");
        assertLe(maxGas, 2_500_000, "a swap over dust orders cost more than the documented fill gas allows");
        uint256 c1 = _bal(currency1, alice);
        vm.prank(alice);
        book.take(key, 17 * S, true, 0);
        assertGt(_bal(currency1, alice), c1, "the victim was not paid");
        // And the same down the bids.
        swaps = 0;
        while (lens.limitSides(hook, id).bids != 0 && swaps < 20) {
            _swap(key, true, 1e30, _sqrt(-int24(uint24(32 + swaps)) * S));
            swaps++;
        }
        assertEq(lens.limitSides(hook, id).bids, 0, "not every bid filled");
        vm.startPrank(mallory);
        for (int24 b = 1; b <= 30; b++) {
            if (b != 17) book.take(key, b * S, true, 0);
            book.take(key, -(b + 1) * S, false, 0);
        }
        vm.stopPrank();
        assertEq(lens.limitHeld(hook, currency0) + lens.limitHeld(hook, currency1), 0, "the book holds a remainder");
        _booksBalance();
    }

    /// @notice A stranger with all the funds it wants fills the four buckets that meet at the fund's own upper tick, two
    ///         asks and two bids, each to its cap: they take at most half of that tick, an LP still deposits, and swaps
    ///         still go through. No order takes a tick the fund needs.
    function test_stranger_S3_aStrangerFillingEveryBucketAtTheFundsEdgeLeavesTheFundItsRoom() public {
        int24 u = lens.state(hook, id).upper;
        uint256 cap = Access0x1Limits.maxBucketLiquidity(S);
        assertLe(4 * cap, Pool.tickSpacingToMaxLiquidityPerTick(S) / 2, "four full buckets take more than half a tick");
        MockERC20(Currency.unwrap(currency0)).mint(mallory, 1e33);
        MockERC20(Currency.unwrap(currency1)).mint(mallory, 1e33);
        // Small asks nearer the price, so the swap below fills those and leaves the full asks past the price.
        for (int24 l = u - 5 * S; l < u - S; l += S) {
            _put(mallory, l, true, 1e17);
        }
        _put(mallory, u - S, true, _amountFor(true, u - S, cap));
        _put(mallory, u, true, _amountFor(true, u, cap));
        _swap(key, false, 1e34, _sqrt(u + 2 * S));
        _put(mallory, u - S, false, _amountFor(false, u - S, cap));
        _put(mallory, u, false, _amountFor(false, u, cap));
        (uint128 gross,) = manager.getTickLiquidity(id, u);
        assertLe(
            gross - lens.liquidity(hook, id), Pool.tickSpacingToMaxLiquidityPerTick(S) / 2, "orders hold over half"
        );
        uint128 before = lens.liquidity(hook, id);
        vm.prank(lp);
        hook.deposit(key, LIQ, type(uint256).max, type(uint256).max);
        assertGt(lens.liquidity(hook, id), before, "the LP's deposit did not land");
        _swap(key, true, 1e34, _sqrt(u - 7 * S));
        _booksBalance();
    }

    function _amountFor(bool asks, int24 lower, uint256 liquidity) internal pure returns (uint256) {
        uint160 a = TickMath.getSqrtPriceAtTick(lower);
        uint160 b = TickMath.getSqrtPriceAtTick(lower + S);
        // A bucket's cap is below 2^128.
        // forge-lint: disable-next-line(unsafe-typecast)
        uint128 l = uint128(liquidity);
        return asks ? SqrtPriceMath.getAmount0Delta(a, b, l, false) : SqrtPriceMath.getAmount1Delta(a, b, l, false);
    }

    /// @notice A fill that fails (here: the PoolManager refuses the removal) leaves the swap whole and every order
    ///         where it was: the owner cancels at once with its principal, and a stranger's order beside it changes
    ///         neither; once the failure is gone the next swap fills what is left and its owner is paid in full.
    function test_stranger_S3_aSkippedFillNeverStrandsAnOrder() public {
        _put(alice, S, true, 1e18);
        _put(mallory, S, true, 1e18);
        uint128 both = _inPool(key, true, S);
        _swap(key, false, 1); // this block's re-centre, out of the way of the mock
        vm.mockCallRevert(address(manager), abi.encodeWithSelector(IPoolManager.modifyLiquidity.selector), "no");
        vm.expectEmit(address(hook));
        emit Access0x1Limits.FillSkipped(id, true, 120);
        _swapTo(false, _sqrt(120));
        vm.clearMockedCalls();
        assertEq(_tick(), 120, "the swap did not go through");
        assertEq(_inPool(key, true, S), both, "a skipped fill took the orders out");
        uint256 snap = vm.snapshotState();
        uint256 before = _bal(currency0, alice) + _bal(currency1, alice);
        vm.prank(alice);
        book.cancel(key, S, true);
        assertGt(_bal(currency0, alice) + _bal(currency1, alice), before, "no order back after a skipped fill");
        vm.revertToState(snap);

        _swap(key, false, 1);
        assertEq(_inPool(key, true, S), 0, "the next swap did not fill");
        vm.prank(alice);
        book.take(key, S, true, 0);
        vm.prank(mallory);
        book.take(key, S, true, 0);
        assertEq(lens.limitHeld(hook, currency0) + lens.limitHeld(hook, currency1), 0, "the book holds a remainder");
        _booksBalance();
    }

    /// @dev A stranger's large orders on both sides, at random distances: the fund can still take a deposit and every
    ///      share still comes out, so no order takes a tick the fund needs.
    /// forge-config: default.fuzz.runs = 300
    function testFuzz_stranger_S3_theFundDepositsAndExitsBesideAStrangersLargeOrders(
        uint256 ask,
        uint256 bid,
        uint8 askBucket,
        uint8 bidBucket
    ) public {
        _put(mallory, S * int24(uint24(bound(askBucket, 1, 6))), true, bound(ask, 1e18, 5e29));
        _put(mallory, -S * int24(uint24(bound(bidBucket, 2, 7))), false, bound(bid, 1e18, 5e29));
        vm.prank(lp);
        hook.deposit(key, LIQ, type(uint256).max, type(uint256).max);
        uint256 shares = hook.balanceOf(lp, uint256(PoolId.unwrap(id)));
        vm.prank(lp);
        hook.withdraw(key, shares, 0, 0, lp);
        assertEq(hook.balanceOf(lp, uint256(PoolId.unwrap(id))), 0, "the LP could not take everything out");
        _swap(key, false, 1e18);
        _swap(key, true, 1e18);
        _booksBalance();
    }
}

