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

/// @notice The routed mode's order book (Access0x1Limits, address flags 0x28C0) as a stranger meets it: an address with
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

    /// @dev A selector of one of the hook's own functions never reaches the order library. Told apart by sending one wei:
    ///      the library answers any unknown selector with NoEther, a function of the hook answers in its own way.
    function _isHookFunction(bytes4 selector) internal returns (bool) {
        uint256 snap = vm.snapshotState();
        (bool ok, bytes memory ret) = address(hook).call{value: 1}(abi.encodePacked(selector));
        vm.revertToState(snap);
        return ok || bytes4(ret) != Access0x1Limits.NoEther.selector;
    }

    /// @notice The CoW mode's `order` on the routed hook, with and without ETH, and the three routed calls with ETH that
    ///         is not theirs to take, are refused; calldata of one to three bytes reverts.
    function test_stranger_S4_otherModesSelectorAndShortDataAreRefused() public {
        bytes32 before = _digest(key);
        vm.startPrank(mallory);
        vm.expectRevert(Access0x1Limits.UnknownCall.selector);
        book.order(key, 1, false);
        vm.expectRevert(Access0x1Limits.UnknownCall.selector);
        book.order(key, 1, true);
        (bool ok, bytes memory ret) = address(hook).call{value: 1}(StrangerBooksCalls.order(key, 1, true));
        assertFalse(ok, "the CoW order call took ETH on the routed hook");
        assertEq(bytes4(ret), Access0x1Limits.NoEther.selector, "refused, but not for the ETH");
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
