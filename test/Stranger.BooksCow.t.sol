// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {
    StrangerBooksCowBase,
    StrangerBooksCalls,
    StrangerBooksOwner,
    StrangerBooksEvilToken
} from "test/utils/StrangerBooks.sol";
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
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

/// @notice The CoW mode's waiting orders (Access0x1CoW, address flags 0x28C8) as a stranger meets them: an address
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
        vm.expectRevert(Access0x1V4Hook.NotPoolManager.selector); // afterSwap on a CoW pool: only the PoolManager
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
        (bool ok, bytes memory ret) = address(hook).call(abi.encodePacked(selector));
        vm.revertToState(snap);
        return ok || bytes4(ret) != Access0x1CoW.UnknownCall.selector;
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

/// @notice The CoW mode's value, swaps and hostile counterparties as a stranger meets them: what a stranger's waits,
///         closes, hook data and contracts can make others receive, lose or wait for. Every test names what must
///         never happen.
contract StrangerBooksCowMoreTest is StrangerBooksCowBase {
    using PoolIdLibrary for PoolKey;

    Currency internal constant ETH = Currency.wrap(address(0));

    // ── S2: value ────────────────────────────────────────────────────────────────────────────

    /// @notice Whatever a waiting order's limit, size and direction, and however a stranger moves the price first, a
    ///         close by a stranger either refuses at the documented edge (BelowLimit, the order stays and its owner can
    ///         still take it back) or pays the owner at least its limit for every unit sold, and the stranger gains
    ///         nothing.
    /// forge-config: default.fuzz.runs = 2000
    function testFuzz_stranger_S2_aStrangersCloseNeverPaysTheOwnerBelowItsLimit(
        uint256 amount,
        int256 limitOff,
        bool sells0,
        uint256 preSwap,
        bool preDirection
    ) public {
        amount = bound(amount, 1e12, 5e18);
        int24 limit = int24(sells0 ? bound(limitOff, -900, 300) : bound(limitOff, -300, 900));
        uint256 orderId = _wait(alice, sells0, amount, 5, limit);
        preSwap = bound(preSwap, 0, 5e17);
        if (preSwap != 0) _take(bob, preDirection, preSwap);
        vm.roll(106);
        _closeAndCheck(orderId, amount, sells0);
    }

    function _closeAndCheck(uint256 orderId, uint256 amount, bool sells0) internal {
        int24 tick = lens.order(hook, orderId).tick;
        uint256[4] memory was =
            [_bal(currency0, alice), _bal(currency1, alice), _bal(currency0, mallory), _bal(currency1, mallory)];
        vm.prank(mallory);
        (bool ok, bytes memory ret) = address(hook).call(StrangerBooksCalls.order(key, orderId, true));
        if (!ok) {
            assertEq(bytes4(ret), Access0x1CoW.BelowLimit.selector, "a close failed for another reason");
            assertEq(lens.order(hook, orderId).owner, alice, "a refused close removed the order");
            _exit(alice, key, orderId, false);
        } else {
            uint256 back = sells0 ? _bal(currency0, alice) - was[0] : _bal(currency1, alice) - was[1];
            uint256 got = sells0 ? _bal(currency1, alice) - was[1] : _bal(currency0, alice) - was[0];
            _assertAtLeastLimit(amount - back, got, sells0, tick, "the owner was paid below its limit");
        }
        assertEq(_bal(currency0, mallory), was[2], "the closer received currency0");
        assertEq(_bal(currency1, mallory), was[3], "the closer received currency1");
        _assertClaims(currency0);
        _assertClaims(currency1);
    }

    /// @notice Hook data of exactly the length of a wait, whatever its content, never lets a stranger buy more than a
    ///         plain swap of the same size would get from the same pool and the same waiting orders: it either reverts
    ///         (a malformed wait) or pays its whole input and receives no more.
    /// forge-config: default.fuzz.runs = 2000
    function testFuzz_stranger_S2_craftedWaitDataNeverBuysMoreThanAPlainSwap(
        uint256 w0,
        uint256 w1,
        uint256 w2,
        uint8 mode,
        bool zeroForOne,
        uint256 amountIn
    ) public {
        _wait(alice, true, 5e17, 50, 0);
        _wait(bob, false, 5e17, 50, 600);
        amountIn = bound(amountIn, 1, 3e18);
        bytes memory data = mode % 4 == 0
            ? abi.encodePacked(w0, w1, w2)
            : abi.encode(
                address(uint160(bound(w0, 1, type(uint160).max))), bound(w1, 0, 60), int24(bound(int256(w2), -900, 900))
            );
        uint256 snap = vm.snapshotState();
        uint256 plain = _out(_take(mallory, zeroForOne, amountIn), zeroForOne);
        vm.revertToState(snap);
        uint256 in0 = _bal(zeroForOne ? currency0 : currency1, mallory);
        vm.prank(mallory);
        (bool ok, bytes memory ret) = address(swapRouter)
            .call(
                abi.encodeCall(
                    swapRouter.swap,
                    (
                        key,
                        // A test amount far below 2^255.
                        // forge-lint: disable-next-line(unsafe-typecast)
                        SwapParams(zeroForOne, -int256(amountIn), zeroForOne ? MIN_PRICE_LIMIT : MAX_PRICE_LIMIT),
                        _settings(),
                        data
                    )
                )
            );
        if (!ok) {
            assertEq(bytes4(ret), CustomRevertWrapped, "a crafted wait failed other than as a hook's refusal");
        } else {
            BalanceDelta d = abi.decode(ret, (BalanceDelta));
            assertLe(_out(d, zeroForOne), plain, "crafted hook data bought more than a plain swap");
            // forge-lint: disable-next-line(unsafe-typecast)
            assertEq(int256(zeroForOne ? d.amount0() : d.amount1()), -int256(amountIn), "the input was not all paid");
            assertEq(
                in0 - _bal(zeroForOne ? currency0 : currency1, mallory),
                amountIn,
                "the swapper paid other than its input"
            );
        }
        _assertClaims(currency0);
        _assertClaims(currency1);
    }

    bytes4 internal constant CustomRevertWrapped = CustomRevert.WrappedError.selector;

    /// @notice A maker is never matched below its limit, whatever a stranger does to the price first: the stranger pushes
    ///         the price down through the maker's limit and another taker then buys; whatever was sold of the maker's
    ///         order fetched at least its limit price.
    /// forge-config: default.fuzz.runs = 2000
    function testFuzz_stranger_S2_aMakerIsNeverMatchedBelowItsLimit(uint256 push, uint256 buy, uint256 pushBack)
        public
    {
        uint256 orderId = _wait(alice, true, 5e17, 50, 0);
        // The maker sells currency0 and wants at least the price of tick 0: the stranger pushes the price below it.
        _take(mallory, true, bound(push, 1e15, 6e16));
        _take(bob, false, bound(buy, 1e14, 3e16));
        _take(mallory, false, bound(pushBack, 1e3, 6e16));
        (uint256 unsold, uint256 proceeds) = lens.owedTo(hook, orderId);
        assertLe(unsold, 5e17, "the order holds more than it was given");
        _assertAtLeastLimit(5e17 - unsold, proceeds, true, 0, "the maker was matched below its limit");
        _exit(alice, key, orderId, false);
        _assertClaims(currency0);
        _assertClaims(currency1);
    }

    /// @notice A taker matched against waiting orders never buys at a price better than the pool's spot with the half
    ///         fee taken off: it gets no more than its input at the starting price, less half the pool's fee.
    /// forge-config: default.fuzz.runs = 2000
    function testFuzz_stranger_S2_aMatchedTakerNeverGetsMoreThanSpotLessHalfTheFee(uint256 makerAmt, uint256 amountIn)
        public
    {
        _wait(alice, true, bound(makerAmt, 1e12, 5e18), 50, 0);
        amountIn = bound(amountIn, 1e6, 5e18);
        uint256 p = _sqrtPrice();
        uint256 ideal = amountIn * Q96 / p * Q96 / p;
        uint256 out = _out(_take(mallory, false, amountIn), false);
        assertLe(out * 1e6, ideal * (1e6 - HALF_FEE) + 4e6, "a taker bought above the half-fee spot bound");
        _assertClaims(currency0);
        _assertClaims(currency1);
    }

    // ── S3 and S8: exits and swaps with waiting orders live ──────────────────────────────────

    /// @notice A stranger's dust waits at many limits, and a chain of dust epochs in one bucket ahead of a victim's
    ///         order, never make a swap revert or exceed the documented reads: a plain swap goes through each time, the
    ///         victim's order is matched once the swaps have passed the dust, and the victim can take it back at any
    ///         moment on the way.
    function test_stranger_S8_dustWaitsAndEpochChainsNeverBreakASwap() public {
        for (int24 t = -6; t <= 6; t++) {
            _wait(mallory, true, 1, 50, t * S);
            _wait(mallory, false, 1, 50, 600 + t * S);
        }
        // Twelve epochs in the bucket at tick 0: each is matched whole, which closes it to new orders and leaves it empty.
        for (uint256 i; i < 12; i++) {
            _wait(mallory, true, 1000, 50, 0);
            _take(bob, false, 2500);
        }
        uint256 victim = _wait(alice, true, 1e17, 50, 0);
        assertGe(lens.order(hook, victim).epoch, 12, "setup: the victim's order is not behind the dust epochs");
        uint256 maxGas;
        uint256 matched;
        for (uint256 i; i < 8 && matched == 0; i++) {
            uint256 g = gasleft();
            _take(bob, false, 1e16);
            maxGas = maxGas > g - gasleft() ? maxGas : g - gasleft();
            (uint256 unsold,) = lens.owedTo(hook, victim);
            if (unsold < 1e17) matched = i + 1;
            // The victim can leave on any swap of the way, with exactly what its order holds.
            uint256 snap = vm.snapshotState();
            (uint256 u, uint256 p) = lens.owedTo(hook, victim);
            uint256 a0 = _bal(currency0, alice);
            uint256 a1 = _bal(currency1, alice);
            _exit(alice, key, victim, false);
            assertEq(_bal(currency0, alice) - a0, u, "the victim was not paid its unsold part");
            assertEq(_bal(currency1, alice) - a1, p, "the victim was not paid its proceeds");
            vm.revertToState(snap);
        }
        assertLe(
            matched, 3, "twelve epochs ahead of the victim delayed its match by more than the four-slot read allows"
        );
        assertGt(matched, 0, "the victim's order was never reached by eight swaps");
        assertLe(maxGas, 1_500_000, "a swap over a chain of dust epochs cost more than the documented reads allow");
        _assertClaims(currency0);
        _assertClaims(currency1);
    }

    function _ethPool() internal returns (PoolKey memory ethKey) {
        ethKey = PoolKey({currency0: ETH, currency1: currency1, fee: FEE, tickSpacing: S, hooks: IHooks(address(hook))});
        _openAndFill(ethKey, 10 ether);
        swapRouter.swap(ethKey, SwapParams(false, -1e16, MAX_PRICE_LIMIT), _settings(), "");
        vm.roll(block.number + 1);
    }

    function _waitEth(address funder, address owner, PoolKey memory ethKey, uint256 amount, uint256 blocks)
        internal
        returns (uint256 orderId)
    {
        orderId = lens.nextOrderId(hook);
        bytes memory data = lens.waitData(owner, blocks, 0);
        vm.prank(funder);
        swapRouter.swap{value: amount}(ethKey, SwapParams(true, -int256(amount), MIN_PRICE_LIMIT), _settings(), data);
        assertEq(lens.order(hook, orderId).owner, owner, "no order was recorded");
    }

    /// @notice A stranger names a contract that refuses ETH as the owner of a wait in the same epoch as a victim's:
    ///         the victim's order is matched, taken back in full and paid exactly, every LP withdraws, and the refusing
    ///         owner is paid as soon as it accepts ETH. Only the refuser's own order waits.
    function test_stranger_S3_anOwnerNamedToRefuseEthStrandsOnlyItsOwnOrder() public {
        PoolKey memory ethKey = _ethPool();
        StrangerBooksOwner refuser = new StrangerBooksOwner(manager);
        refuser.setRefuse(true);
        uint256 victim = _waitEth(alice, alice, ethKey, 1e17, 50);
        uint256 stuck = _waitEth(mallory, address(refuser), ethKey, 1e17, 50);
        vm.prank(bob);
        swapRouter.swap(ethKey, SwapParams(false, -5e16, MAX_PRICE_LIMIT), _settings(), "");
        (uint256 unsold, uint256 proceeds) = lens.owedTo(hook, victim);
        assertGt(proceeds, 0, "setup: the victim's wait was not matched");
        uint256 a = alice.balance;
        uint256 a1 = _bal(currency1, alice);
        _exit(alice, ethKey, victim, false);
        assertEq(alice.balance - a, unsold, "the victim's unsold ETH");
        assertEq(_bal(currency1, alice) - a1, proceeds, "the victim's proceeds");

        vm.expectRevert();
        refuser.call(address(hook), StrangerBooksCalls.order(ethKey, stuck, false), 0);
        assertEq(lens.order(hook, stuck).owner, address(refuser), "a refused payout removed the order");
        uint256 shares = hook.balanceOf(lp, uint256(PoolId.unwrap(ethKey.toId())));
        vm.prank(lp);
        hook.withdraw(ethKey, shares, 0, 0, lp);
        assertEq(hook.balanceOf(lp, uint256(PoolId.unwrap(ethKey.toId()))), 0, "the LP could not withdraw");

        refuser.setRefuse(false);
        (uint256 u2, uint256 p2) = lens.owedTo(hook, stuck);
        refuser.call(address(hook), StrangerBooksCalls.order(ethKey, stuck, false), 0);
        assertEq(address(refuser).balance, u2, "the refuser was not paid its ETH once it accepted");
        assertEq(_bal(currency1, address(refuser)), p2, "the refuser was not paid its proceeds");
        assertEq(lens.held(hook, ETH) + lens.held(hook, currency1), 0, "the book holds a remainder");
    }

    // ── S6: re-entry from a payout ───────────────────────────────────────────────────────────

    /// @notice An owner paid ETH by the close of its own order calls back into the hook from inside the lock: the
    ///         victim's order cannot be taken or closed (the owner check, the expiry check, then the lock), its own
    ///         order is already gone, and a plain swap it makes there is never matched against the victim's wait.
    function test_stranger_S6_anOwnerPaidInsideTheLockCannotTouchTheVictimsOrderOrMatchIt() public {
        PoolKey memory ethKey = _ethPool();
        StrangerBooksOwner owner = new StrangerBooksOwner(manager);
        MockERC20(Currency.unwrap(currency1)).mint(address(owner), 1e24);
        owner.approve(Currency.unwrap(currency1), address(manager));
        uint256 victim = _waitEth(alice, alice, ethKey, 1e17, 1);
        uint256 own = _waitEth(mallory, address(owner), ethKey, 1e17, 50);
        vm.roll(block.number + 1);
        uint256 before = lens.epoch(hook, ethKey.toId(), true, 0, 0).remaining;

        StrangerBooksOwner.Step[] memory plan = new StrangerBooksOwner.Step[](4);
        plan[0] = StrangerBooksOwner.Step(address(hook), StrangerBooksCalls.order(ethKey, victim, false));
        plan[1] = StrangerBooksOwner.Step(address(hook), StrangerBooksCalls.order(ethKey, victim, true));
        plan[2] = StrangerBooksOwner.Step(address(hook), StrangerBooksCalls.order(ethKey, own, false));
        plan[3] = StrangerBooksOwner.Step(
            address(owner), abi.encodeCall(StrangerBooksOwner.swapInside, (ethKey, false, -1e17, MAX_PRICE_LIMIT))
        );
        owner.arm(plan);
        owner.call(address(hook), StrangerBooksCalls.order(ethKey, own, false), 0);

        StrangerBooksOwner.Outcome[] memory seen = owner.seen();
        assertEq(seen.length, 4, "the owner was not paid in the middle of the close");
        assertEq(bytes4(seen[0].reason), Access0x1CoW.NotTheOwner.selector, "the victim's order was not the owner's");
        assertEq(bytes4(seen[1].reason), IPoolManager.AlreadyUnlocked.selector, "a close ran inside the lock");
        assertEq(bytes4(seen[2].reason), Access0x1CoW.NoSuchOrder.selector, "the paid order was still there");
        assertTrue(seen[3].ok, "the owner's own swap from inside the lock failed");
        assertEq(lens.order(hook, victim).owner, alice, "the victim's order was touched");
        assertEq(lens.epoch(hook, ethKey.toId(), true, 0, 0).remaining, before - 1e17, "a swap in the lock was matched");
        _assertClaims(ETH);
        _assertClaims(currency1);
    }
}

