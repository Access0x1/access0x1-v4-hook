// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {StrangerBooksCowBase, StrangerBooksCalls} from "test/utils/StrangerBooks.sol";
import {V4PoolManagerDeployer} from "hookmate/artifacts/V4PoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1CoW} from "src/Access0x1CoW.sol";
import {Access0x1Limits} from "src/Access0x1Limits.sol";
import {IAccess0x1Book} from "src/interfaces/IAccess0x1Book.sol";

/// @notice The CoW mode's waiting orders (Access0x1CoW, address flags 0x2888) as a stranger meets them: an address
///         with no order, with hook data of its own making, closing orders that are not its own, asking what it can
///         make the hook do with other people's waiting orders, claims and swaps. Every test names what must never
///         happen.
contract StrangerBooksCowTest is StrangerBooksCowBase {
    function _wrapped(bytes4 callback, bytes memory reason) internal view returns (bytes memory) {
        return abi.encodeWithSelector(
            CustomRevert.WrappedError.selector,
            address(hook),
            callback,
            reason,
            abi.encodeWithSelector(Hooks.HookCallFailed.selector)
        );
    }

    // ── S4: who may call what ────────────────────────────────────────────────────────────────

    /// @notice A stranger calling the hook's callbacks directly, or a PoolManager of its own making driving them, gets
    ///         a revert; afterSwap, the routed fill and the routed order calls are not this mode's and are refused
    ///         by the library; and ETH sent to any of them is refused. Nothing changes.
    function test_stranger_S4_callbacksAndOtherModesCallsRevert() public {
        _wait(alice, true, 1e17, 10, 0);
        bytes32 before = _digest();
        SwapParams memory sp = SwapParams(false, -1, MAX_PRICE_LIMIT);
        vm.startPrank(mallory);
        vm.expectRevert(Access0x1V4Hook.NotPoolManager.selector);
        hook.beforeSwap(mallory, key, sp, "");
        vm.expectRevert(Access0x1V4Hook.NotPoolManager.selector);
        hook.beforeInitialize(address(hook), key, 1);
        vm.expectRevert(Access0x1V4Hook.NotPoolManager.selector);
        IUnlockCallback(address(hook)).unlockCallback(abi.encode(uint8(4), key, ""));
        vm.expectRevert(Access0x1CoW.UnknownCall.selector);
        IHooks(address(hook)).afterSwap(mallory, key, sp, BalanceDelta.wrap(0), "");
        bytes[5] memory calls = [
            abi.encodeWithSelector(Access0x1Limits.FILL, key, true, int24(1000)),
            StrangerBooksCalls.place(key, 60, true, 1e18),
            StrangerBooksCalls.cancel(key, 60, true),
            StrangerBooksCalls.take(key, 60, true, 0),
            abi.encodeWithSelector(bytes4(0xdeadbeef), uint256(1))
        ];
        for (uint256 i; i < calls.length; i++) {
            (bool ok, bytes memory ret) = address(hook).call(calls[i]);
            assertFalse(ok, "a call of the routed mode answered in the CoW mode");
            assertEq(bytes4(ret), Access0x1CoW.UnknownCall.selector, "refused, but not as an unknown call");
            (ok, ret) = address(hook).call{value: 1}(calls[i]);
            assertFalse(ok, "a call with ETH answered");
            assertEq(bytes4(ret), Access0x1CoW.NoEther.selector, "refused, but not for the ETH");
        }
        (bool ok2, bytes memory ret2) = address(hook).call{value: 1}(StrangerBooksCalls.order(key, 1, false));
        assertFalse(ok2, "the order call took ETH");
        assertEq(bytes4(ret2), Access0x1CoW.NoEther.selector, "refused, but not for the ETH");
        for (uint256 n = 1; n <= 3; n++) {
            (ok2,) = address(hook).call(new bytes(n));
            assertFalse(ok2, "calldata shorter than a selector answered");
        }
        vm.stopPrank();

        IPoolManager foreign = IPoolManager(V4PoolManagerDeployer.deploy(mallory));
        PoolKey memory k = key;
        k.fee = 100;
        vm.prank(mallory);
        vm.expectRevert(
            _wrapped(IHooks.beforeInitialize.selector, abi.encodeWithSelector(Access0x1V4Hook.NotPoolManager.selector))
        );
        foreign.initialize(k, TickMath.getSqrtPriceAtTick(0));
        vm.prank(address(foreign));
        vm.expectRevert(Access0x1V4Hook.NotPoolManager.selector);
        hook.beforeSwap(mallory, key, sp, abi.encode(mallory, uint256(1), int24(0)));
        assertEq(_digest(), before, "a refused call changed the book");
        _assertClaims(currency0);
        _assertClaims(currency1);
    }

    /// @notice Any selector the hook does not know reverts in the CoW mode with the library's refusals, and changes
    ///         nothing.
    function testFuzz_stranger_S4_unknownSelectorsRevert(bytes4 selector, bytes calldata rest, uint256 value) public {
        vm.assume(selector != IAccess0x1Book.order.selector && selector != IUnlockCallback.unlockCallback.selector);
        vm.assume(selector != IHooks.beforeSwap.selector && selector != IHooks.beforeInitialize.selector);
        vm.assume(selector != IHooks.beforeAddLiquidity.selector && selector != hook.recentre.selector);
        vm.assume(!_isHookFunction(selector));
        value = bound(value, 0, 1 ether);
        uint256 held0 = lens.held(hook, currency0);
        uint256 c0 = _claims(currency0);
        vm.prank(mallory);
        (bool ok, bytes memory ret) = address(hook).call{value: value}(abi.encodePacked(selector, rest));
        assertFalse(ok, "an unknown selector answered");
        bytes4 expected = value == 0 ? Access0x1CoW.UnknownCall.selector : Access0x1CoW.NoEther.selector;
        assertEq(bytes4(ret), expected, "refused, but not as documented");
        assertEq(lens.held(hook, currency0), held0, "a refused call changed the book");
        assertEq(_claims(currency0), c0, "a refused call changed the claims");
        assertEq(address(hook).balance, 0, "the hook kept ETH sent to an unknown call");
    }

    function _isHookFunction(bytes4 selector) internal returns (bool) {
        uint256 snap = vm.snapshotState();
        (bool ok, bytes memory ret) = address(hook).call{value: 1}(abi.encodePacked(selector));
        vm.revertToState(snap);
        return ok || bytes4(ret) != Access0x1CoW.NoEther.selector;
    }

    // ── S1: whose waiting order is whose ─────────────────────────────────────────────────────

    /// @notice A stranger cannot take back a waiting order that is not theirs: with the right key, a wrong key, a wrong
    ///         id, and every other order's id. Each call reverts and the book is exactly as it was; the owner then
    ///         takes back exactly what it put in.
    function test_stranger_S1_aStrangerCannotTakeBackSomeonesWaitingOrder() public {
        uint256 a = _wait(alice, true, 1e17, 10, 0);
        uint256 b = _wait(bob, false, 1e17, 10, -600);
        bytes32 before = _digest();
        PoolKey memory otherFee = key;
        otherFee.fee = 500;
        PoolKey memory otherHook = key;
        otherHook.hooks = IHooks(address(0xbeef));
        vm.startPrank(mallory);
        vm.expectRevert(Access0x1CoW.NotTheOwner.selector);
        IAccess0x1Book(address(hook)).order(key, a, false);
        vm.expectRevert(Access0x1CoW.NotTheOwner.selector);
        IAccess0x1Book(address(hook)).order(key, b, false);
        vm.expectRevert(Access0x1CoW.NoSuchOrder.selector);
        IAccess0x1Book(address(hook)).order(otherFee, a, false);
        vm.expectRevert(Access0x1CoW.NoSuchOrder.selector);
        IAccess0x1Book(address(hook)).order(otherHook, a, false);
        vm.expectRevert(Access0x1CoW.NoSuchOrder.selector);
        IAccess0x1Book(address(hook)).order(key, 0, false);
        vm.expectRevert(Access0x1CoW.NoSuchOrder.selector);
        IAccess0x1Book(address(hook)).order(key, b + 1, false);
        vm.expectRevert(Access0x1CoW.NoSuchOrder.selector);
        IAccess0x1Book(address(hook)).order(key, type(uint256).max, true);
        vm.stopPrank();
        // One owner cannot take back the other's order either.
        vm.prank(alice);
        vm.expectRevert(Access0x1CoW.NotTheOwner.selector);
        IAccess0x1Book(address(hook)).order(key, b, false);
        assertEq(_digest(), before, "a refused call changed the book");

        uint256 a0 = _bal(currency0, alice);
        _exit(alice, key, a, false);
        assertEq(_bal(currency0, alice) - a0, 1e17, "the owner did not get back exactly what it put in");
        vm.expectRevert(Access0x1CoW.NoSuchOrder.selector);
        _exit(alice, key, a, false);
        _assertClaims(currency0);
        _assertClaims(currency1);
    }

    /// @notice Closing a waiting order from its expiry by a stranger: refused until the exact block, then it pays the
    ///         OWNER, at the owner's limit or better, and the stranger's balances do not move by a unit. An order the
    ///         pool cannot pay at its limit is returned whole to the owner.
    function test_stranger_S1_aStrangersCloseFromExpiryPaysTheOwnerAndTheStrangerGainsNothing() public {
        uint256 sold = _wait(alice, true, 1e17, 5, -120);
        uint256 kept = _wait(bob, true, 1e17, 5, 3000);
        vm.roll(105);
        vm.expectRevert(abi.encodeWithSelector(Access0x1CoW.NotExpired.selector, uint64(106)));
        _exit(mallory, key, sold, true);
        vm.roll(106);
        uint256 m0 = _bal(currency0, mallory);
        uint256 m1 = _bal(currency1, mallory);
        uint256 e0 = mallory.balance;
        uint256 a0 = _bal(currency0, alice);
        uint256 a1 = _bal(currency1, alice);
        _exit(mallory, key, sold, true);
        uint256 returned = _bal(currency0, alice) - a0;
        _assertAtLeastLimit(1e17 - returned, _bal(currency1, alice) - a1, true, -120, "the sale paid below the limit");
        assertGt(_bal(currency1, alice) - a1, 0, "the owner was not paid");

        // The price is far below bob's limit: the close returns the whole order to bob and sells none of it.
        uint256 b0 = _bal(currency0, bob);
        uint256 b1 = _bal(currency1, bob);
        uint160 p = _sqrtPrice();
        _exit(mallory, key, kept, true);
        assertEq(_bal(currency0, bob) - b0, 1e17, "the unsellable order was not returned whole to its owner");
        assertEq(_bal(currency1, bob), b1, "the unsellable order was sold");
        assertEq(_sqrtPrice(), p, "returning an order moved the price");

        assertEq(_bal(currency0, mallory), m0, "the closer received currency0");
        assertEq(_bal(currency1, mallory), m1, "the closer received currency1");
        assertEq(mallory.balance, e0, "the closer received ETH");
        assertEq(lens.order(hook, sold).owner, address(0), "the closed order is still recorded");
        _assertClaims(currency0);
        _assertClaims(currency1);
    }

    /// @notice A stranger who names a victim as the owner of the order its own swap creates gives the victim the order,
    ///         not the other way round: the victim takes back exactly what the stranger put in, and the stranger can
    ///         neither take it back nor close it before its expiry.
    function test_stranger_S1_namingAVictimAsOwnerGivesTheStrangerNothing() public {
        uint256 m0 = _bal(currency0, mallory);
        uint256 orderId = lens.nextOrderId(hook);
        bytes memory data = lens.waitData(alice, 5, 0);
        _swapAs(mallory, key, true, -1e17, data);
        assertEq(lens.order(hook, orderId).owner, alice, "the order is not the named owner's");
        assertEq(m0 - _bal(currency0, mallory), 1e17, "the stranger did not pay for the order");
        vm.expectRevert(Access0x1CoW.NotTheOwner.selector);
        _exit(mallory, key, orderId, false);
        vm.expectRevert(abi.encodeWithSelector(Access0x1CoW.NotExpired.selector, uint64(106)));
        _exit(mallory, key, orderId, true);
        uint256 a0 = _bal(currency0, alice);
        _exit(alice, key, orderId, false);
        assertEq(_bal(currency0, alice) - a0, 1e17, "the named owner did not get the order back whole");
        assertEq(_bal(currency0, mallory), m0 - 1e17, "the stranger got something back");
        _assertClaims(currency0);
    }
}
