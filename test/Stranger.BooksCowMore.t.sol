// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {
    StrangerBooksCowBase,
    StrangerBooksOwner,
    StrangerBooksEvilToken,
    StrangerBooksCalls
} from "test/utils/StrangerBooks.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1CoW} from "src/Access0x1CoW.sol";
import {IAccess0x1Book} from "src/interfaces/IAccess0x1Book.sol";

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
