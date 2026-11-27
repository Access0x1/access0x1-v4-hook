// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {Fixture} from "./utils/Fixture.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

/// Limit orders under fuzzing: any sizes, any tick on either side of the price. Two owners share one bucket that a
/// swap carries the price across; a third order rests one spacing further on and is never touched. The money is
/// conserved (each owner pays exactly what its liquidity needs, the fill is exactly what that liquidity turns into,
/// the takes split it to the last wei of rounding, the resting order comes back whole) and nobody takes what is not
/// theirs. Every epoch is read from the events, never typed.
contract MandateOrdersFuzzTest is Fixture {
    address swapper = makeAddr("swapper");
    address carol = makeAddr("carol");
    address dave = makeAddr("dave");

    function setUp() public override {
        super.setUp();
        _open();
        _fund(alice);
        _fund(bob);
        _fund(carol);
        _fund(dave);
        _fundSwapper(swapper);
        _join(alice, 1e18);
    }

    struct Case {
        int24 tick; // the shared bucket's lower tick
        int24 restTick; // the resting order's lower tick
        bool zeroForOne; // the orders sell token0 (above the price) or token1 (below it)
        uint128 lb;
        uint128 lc;
        uint128 ld;
        MockERC20 sold; // the token the orders pay in
        MockERC20 bought; // the token a fill turns them into
        uint256 epoch;
        uint256 restEpoch;
        uint256 paidD; // what the resting order cost
        uint256 filledBought; // what the fill turned the shared bucket into
        uint256 outB; // bob's part, from his OrderTaken
        uint256 outC; // carol's part, from hers
        uint256 feeB; // what bob was paid beside his part: his share of the fees the bucket earned
        uint256 feeC;
    }

    /// The epoch the last order placed since `vm.recordLogs()` went into, read from its OrderPlaced event.
    function _placedEpoch() internal view returns (uint256 epoch) {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bool found;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(hook) && logs[i].topics[0] == IMandate.OrderPlaced.selector) {
                (,, epoch,) = abi.decode(logs[i].data, (int24, bool, uint256, uint128));
                found = true;
            }
        }
        assertTrue(found, "no OrderPlaced event");
    }

    /// What `liquidity` one spacing wide at `lower` holds of the token it sells, rounded as the PoolManager rounds.
    function _amountOf(Case memory c, int24 lower, uint128 liquidity, bool roundUp) internal pure returns (uint256) {
        uint160 a = TickMath.getSqrtPriceAtTick(lower);
        uint160 b = TickMath.getSqrtPriceAtTick(lower + SPACING);
        return c.zeroForOne
            ? SqrtPriceMath.getAmount0Delta(a, b, liquidity, roundUp)
            : SqrtPriceMath.getAmount1Delta(a, b, liquidity, roundUp);
    }

    /// What `liquidity` turns into once the price has crossed the whole spacing, rounded down (a removal).
    function _filledOf(Case memory c, uint128 liquidity) internal pure returns (uint256) {
        uint160 a = TickMath.getSqrtPriceAtTick(c.tick);
        uint160 b = TickMath.getSqrtPriceAtTick(c.tick + SPACING);
        return c.zeroForOne
            ? SqrtPriceMath.getAmount1Delta(a, b, liquidity, false)
            : SqrtPriceMath.getAmount0Delta(a, b, liquidity, false);
    }

    function _orderLiquidity(int24 lower, bool zeroForOne) internal view returns (uint128) {
        bytes32 slot = keccak256(abi.encode(id, lower, zeroForOne));
        return StateLibrary.getPositionLiquidity(
            manager, id, keccak256(abi.encodePacked(address(hook), lower, lower + SPACING, slot))
        );
    }

    /// Places `liquidity` for `who` and checks what it cost: exactly the liquidity's amount, in the sold token only.
    function _place(Case memory c, address who, int24 lower, uint128 liquidity) internal returns (uint256 epoch) {
        uint256 s = c.sold.balanceOf(who);
        uint256 o = c.bought.balanceOf(who);
        vm.recordLogs();
        vm.prank(who);
        hook.place(key, lower, c.zeroForOne, liquidity);
        epoch = _placedEpoch();
        assertEq(s - c.sold.balanceOf(who), _amountOf(c, lower, liquidity, true), "paid other than the liquidity needs");
        assertEq(c.bought.balanceOf(who), o, "an order is one-sided");
    }

    /// The hook's claims at the PoolManager, less what the providers' books say is theirs: what the orders left.
    function _orderDust() internal view returns (uint256 d0, uint256 d1) {
        uint256 c0 = manager.balanceOf(address(hook), key.currency0.toId());
        uint256 c1 = manager.balanceOf(address(hook), key.currency1.toId());
        uint256 i0 = hook.bookOf(id).idle0;
        uint256 i1 = hook.bookOf(id).idle1;
        assertGe(c0, i0, "the providers' token0 is short");
        assertGe(c1, i1, "the providers' token1 is short");
        return (c0 - i0, c1 - i1);
    }

    function _swapAcross(Case memory c) internal returns (uint256 filled0, uint256 filled1, bool restFilled) {
        // the price rises across an order that sells token0, falls across one that sells token1, and stops short of
        // the resting order
        uint160 limit = c.zeroForOne
            ? TickMath.getSqrtPriceAtTick(c.tick + SPACING + 1)
            : TickMath.getSqrtPriceAtTick(c.tick - 1);
        vm.recordLogs();
        vm.prank(swapper);
        router.swap(
            key, SwapParams({zeroForOne: !c.zeroForOne, amountSpecified: -1e30, sqrtPriceLimitX96: limit}), _plain(), ""
        );
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bool found;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(hook)) continue;
            assertTrue(logs[i].topics[0] != IMandate.FillSkipped.selector, "a fill was skipped");
            if (logs[i].topics[0] != IMandate.OrderFilled.selector) continue;
            (int24 t, bool z, uint256 e, uint256 a0, uint256 a1) =
                abi.decode(logs[i].data, (int24, bool, uint256, uint256, uint256));
            if (t == c.tick && z == c.zeroForOne) {
                assertEq(e, c.epoch, "another bucket was filled");
                (filled0, filled1, found) = (a0, a1, true);
            }
            if (t == c.restTick) restFilled = true;
        }
        assertTrue(found, "the crossed bucket was not filled");
    }

    function _taken() internal view returns (uint256 out0, uint256 out1) {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bool found;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(hook) && logs[i].topics[0] == IMandate.OrderTaken.selector) {
                // the owner is indexed: the data is tick, zeroForOne, epoch, then the two parts of the fill (the fees
                // the order earned are paid beside it and are not in these two)
                (,,, out0, out1) = abi.decode(logs[i].data, (int24, bool, uint256, uint256, uint256));
                found = true;
            }
        }
        assertTrue(found, "no OrderTaken event");
    }

    /// Place, cross, fill, take back, for any sizes and any tick within the walk of one swap, either direction.
    function testFuzz_orders_placeCrossFillTake_conserveTheMoney_andPayOnlyTheirOwners(
        uint128 lb,
        uint128 lc,
        uint128 ld,
        uint8 steps,
        bool zeroForOne
    ) public {
        Case memory c;
        // from 1: the smallest orders are where a part or a fee rounds to 0 or 1 wei
        c.lb = uint128(bound(lb, 1, 1e22));
        c.lc = uint128(bound(lc, 1, 1e22));
        c.ld = uint128(bound(ld, 1, 1e22));
        int24 n = int24(int256(bound(steps, 1, 30))); // the walk fills at most 32 spacings per swap: n + 1 here
        c.zeroForOne = zeroForOne;
        c.tick = zeroForOne ? n * SPACING : -n * SPACING;
        c.restTick = zeroForOne ? c.tick + 2 * SPACING : c.tick - 2 * SPACING;
        (c.sold, c.bought) = zeroForOne ? (token0, token1) : (token1, token0);

        _in(c);
        _crossAndFill(c);
        _nobodyTakesAnothersPart(c);
        _bobTakesHisOwn(c);
        _aStrangerAsksForCarols(c);
        // conservation of the fill: the two parts are the whole, less at most one wei of rounding down
        assertLe(c.outB + c.outC, c.filledBought);
        assertLe(c.filledBought - c.outB - c.outC, 1);
        _feesSplitByLiquidity(c);
        _onceEach(c);
        _theRestingOrderComesBack(c);

        // what the orders leave behind is rounding only, and the hook holds no token. Per currency: at most 1 wei from
        // splitting the fill, and at most 1 wei per payout of the bucket's fee counter (two takers), so at most 3
        (uint256 d0, uint256 d1) = _orderDust();
        assertLe(d0, 3, "order money left in the hook (token0)");
        assertLe(d1, 3, "order money left in the hook (token1)");
        assertEq(token0.balanceOf(address(hook)) + token1.balanceOf(address(hook)), 0, "the hook holds no token");
    }

    /// In: two owners in one bucket, a third resting one spacing further on; nobody else cancels or takes before the fill.
    function _in(Case memory c) internal {
        c.epoch = _place(c, bob, c.tick, c.lb);
        assertEq(_place(c, carol, c.tick, c.lc), c.epoch, "two owners at one tick share a bucket");
        c.restEpoch = _place(c, dave, c.restTick, c.ld);
        c.paidD = _amountOf(c, c.restTick, c.ld, true);
        assertEq(_orderLiquidity(c.tick, c.zeroForOne), uint256(c.lb) + c.lc);
        assertEq(token0.balanceOf(address(hook)) + token1.balanceOf(address(hook)), 0, "the hook holds no token");
        vm.prank(stranger);
        vm.expectRevert(IMandate.NoOrder.selector);
        hook.cancel(key, c.tick, c.zeroForOne);
        vm.prank(bob);
        vm.expectRevert(IMandate.NoOrder.selector); // not filled yet
        hook.take(key, c.tick, c.zeroForOne, c.epoch);
    }

    function _crossAndFill(Case memory c) internal {
        (uint256 f0, uint256 f1, bool restFilled) = _swapAcross(c);
        assertFalse(restFilled, "the resting order was filled");
        (uint256 filledSold, uint256 filledBought) = c.zeroForOne ? (f0, f1) : (f1, f0);
        assertEq(filledSold, 0, "a crossed order keeps none of the token it sold");
        assertEq(filledBought, _filledOf(c, c.lb + c.lc), "the fill is what the bucket's liquidity turns into");
        c.filledBought = filledBought;
        assertEq(_orderLiquidity(c.tick, c.zeroForOne), 0, "the filled liquidity left the pool");
        assertEq(_orderLiquidity(c.restTick, c.zeroForOne), c.ld, "the resting order is untouched");
    }

    function _nobodyTakesAnothersPart(Case memory c) internal {
        vm.prank(stranger);
        vm.expectRevert(IMandate.NoOrder.selector);
        hook.take(key, c.tick, c.zeroForOne, c.epoch);
        vm.prank(alice); // a provider, not an owner of this bucket
        vm.expectRevert(IMandate.NoOrder.selector);
        hook.take(key, c.tick, c.zeroForOne, c.epoch);
        vm.prank(dave); // an owner, but of a bucket the swap never crossed
        vm.expectRevert(IMandate.NoOrder.selector);
        hook.take(key, c.restTick, c.zeroForOne, c.restEpoch);
        vm.prank(bob); // a filled order is taken, no longer cancelled
        vm.expectRevert(IMandate.NoOrder.selector);
        hook.cancel(key, c.tick, c.zeroForOne);
    }

    function _bobTakesHisOwn(Case memory c) internal {
        uint256 bobSold = c.sold.balanceOf(bob);
        uint256 bobBought = c.bought.balanceOf(bob);
        vm.recordLogs();
        vm.prank(bob);
        hook.take(key, c.tick, c.zeroForOne, c.epoch);
        (uint256 b0, uint256 b1) = _taken();
        c.outB = c.zeroForOne ? b1 : b0;
        assertEq(c.zeroForOne ? b0 : b1, 0, "a part of the sold token was paid out");
        assertEq(c.outB, c.filledBought * c.lb / (uint256(c.lb) + c.lc), "bob's part is his share of the fill");
        assertGe(c.bought.balanceOf(bob) - bobBought, c.outB, "bob was paid less than his part");
        c.feeB = c.bought.balanceOf(bob) - bobBought - c.outB;
        assertEq(c.sold.balanceOf(bob), bobSold, "the sold token came back");
    }

    function _aStrangerAsksForCarols(Case memory c) internal {
        uint256 carolBought = c.bought.balanceOf(carol);
        uint256 s0 = token0.balanceOf(stranger);
        uint256 s1 = token1.balanceOf(stranger);
        vm.recordLogs();
        vm.prank(stranger);
        hook.takeFor(key, c.tick, c.zeroForOne, c.epoch, carol);
        (uint256 k0, uint256 k1) = _taken();
        c.outC = c.zeroForOne ? k1 : k0;
        assertEq(c.outC, c.filledBought * c.lc / (uint256(c.lb) + c.lc), "carol's part is her share of the fill");
        assertGe(c.bought.balanceOf(carol) - carolBought, c.outC, "carol was paid less than her part");
        c.feeC = c.bought.balanceOf(carol) - carolBought - c.outC;
        assertEq(token0.balanceOf(stranger), s0, "the caller of takeFor was paid");
        assertEq(token1.balanceOf(stranger), s1, "the caller of takeFor was paid");
    }

    /// Both owners were in the bucket from before the first swap, so each is owed the same fee per unit of liquidity:
    /// feeB / lb = feeC / lc, each rounded down once. A payout that took the other owner's fees fails this. The swap pays
    /// its fee in the token it brings, which is the token the orders buy, so the fees are all in that token.
    function _feesSplitByLiquidity(Case memory c) internal pure {
        uint256 most = c.lb > c.lc ? c.lb : c.lc;
        assertApproxEqAbs(c.feeB * c.lc, c.feeC * c.lb, most, "the fees were not split by liquidity");
    }

    function _onceEach(Case memory c) internal {
        vm.prank(bob);
        vm.expectRevert(IMandate.NoOrder.selector);
        hook.take(key, c.tick, c.zeroForOne, c.epoch);
        vm.prank(stranger);
        vm.expectRevert(IMandate.NoOrder.selector);
        hook.takeFor(key, c.tick, c.zeroForOne, c.epoch, carol);
    }

    /// The resting order comes back to its owner only, whole but for rounding.
    function _theRestingOrderComesBack(Case memory c) internal {
        vm.prank(bob);
        vm.expectRevert(IMandate.NoOrder.selector); // bob has nothing there
        hook.cancel(key, c.restTick, c.zeroForOne);
        uint256 dSold = c.sold.balanceOf(dave);
        vm.prank(dave);
        hook.cancel(key, c.restTick, c.zeroForOne);
        uint256 back = c.sold.balanceOf(dave) - dSold;
        // paid rounded up, returned rounded down: never more, and at most 2 wei less (two roundings in getAmount0Delta)
        assertLe(back, c.paidD, "the resting order paid back more than it took");
        assertLe(c.paidD - back, 2, "the resting order lost more than rounding");
        assertEq(_orderLiquidity(c.restTick, c.zeroForOne), 0);
    }

    // ---- an order the price only enters, then a cancel or a second swap (2026-11-27) ----

    /// Two owners in one bucket; a swap stops at a random price strictly inside the order's spacing. Then either each
    /// owner cancels where it stands (and gets exactly what its liquidity holds at that price, the sold token to the
    /// wei, never more of it than it paid, plus its fee share), or a second swap finishes the crossing (audit A1) and
    /// the order fills whole, exactly as if one swap had crossed it.
    function testFuzz_orders_enteredNotCrossed_cancelPaysThePosition_orASecondSwapFillsItWhole(
        uint128 lb,
        uint128 lc,
        uint8 steps,
        uint16 into,
        bool zeroForOne,
        bool finish
    ) public {
        Case memory c;
        c.lb = uint128(bound(lb, 1, 1e22));
        c.lc = uint128(bound(lc, 1, 1e22));
        int24 n = int24(int256(bound(steps, 1, 30)));
        c.zeroForOne = zeroForOne;
        c.tick = zeroForOne ? n * SPACING : -n * SPACING;
        c.restTick = zeroForOne ? c.tick + 4 * SPACING : c.tick - 4 * SPACING; // no order there
        (c.sold, c.bought) = zeroForOne ? (token0, token1) : (token1, token0);
        c.epoch = _place(c, bob, c.tick, c.lb);
        assertEq(_place(c, carol, c.tick, c.lc), c.epoch, "two owners at one tick share a bucket");

        uint160 inside = _enter(c, bound(into, 1, 999));
        if (finish) {
            _crossAndFill(c);
            _nobodyTakesAnothersPart(c);
            _bobTakesHisOwn(c);
            _aStrangerAsksForCarols(c);
            assertLe(c.outB + c.outC, c.filledBought);
            assertLe(c.filledBought - c.outB - c.outC, 1);
            _onceEach(c);
        } else {
            vm.prank(stranger);
            vm.expectRevert(IMandate.NoOrder.selector);
            hook.cancel(key, c.tick, c.zeroForOne);
            c.feeB = _cancelWhereItStands(c, bob, c.lb, inside);
            c.feeC = _cancelWhereItStands(c, carol, c.lc, inside);
            assertEq(_orderLiquidity(c.tick, c.zeroForOne), 0, "liquidity stayed after both cancelled");
            vm.prank(bob);
            vm.expectRevert(IMandate.NoOrder.selector); // never filled: nothing to take
            hook.take(key, c.tick, c.zeroForOne, c.epoch);
            vm.prank(bob);
            vm.expectRevert(IMandate.NoOrder.selector); // once
            hook.cancel(key, c.tick, c.zeroForOne);
        }
        _feesSplitByLiquidity(c);
        (uint256 d0, uint256 d1) = _orderDust();
        assertLe(d0, 3, "order money left in the hook (token0)");
        assertLe(d1, 3, "order money left in the hook (token1)");
        assertEq(token0.balanceOf(address(hook)) + token1.balanceOf(address(hook)), 0, "the hook holds no token");
    }

    /// A swap toward the order that stops at `permille` of the way through its spacing, and fills nothing.
    function _enter(Case memory c, uint256 permille) internal returns (uint160 inside) {
        uint160 a = TickMath.getSqrtPriceAtTick(c.tick);
        uint160 b = TickMath.getSqrtPriceAtTick(c.tick + SPACING);
        inside = a + uint160(uint256(b - a) * permille / 1000);
        vm.recordLogs();
        vm.prank(swapper);
        router.swap(
            key, SwapParams({zeroForOne: !c.zeroForOne, amountSpecified: -1e30, sqrtPriceLimitX96: inside}), _plain(), ""
        );
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(hook)) {
                assertTrue(logs[i].topics[0] != IMandate.OrderFilled.selector, "an order the price only entered was filled");
            }
        }
        (uint160 p,,,) = StateLibrary.getSlot0(manager, id);
        assertEq(p, inside, "the swap did not stop inside the order");
        assertEq(_orderLiquidity(c.tick, c.zeroForOne), uint256(c.lb) + c.lc, "an entered order lost liquidity");
    }

    /// `who` cancels at the price `p` inside the order: it gets the sold token its liquidity still holds there, to the
    /// wei (rounded down, as a removal), and at least the bought token its liquidity turned into; the rest of the bought
    /// token is its fee share, returned.
    function _cancelWhereItStands(Case memory c, address who, uint128 liquidity, uint160 p) internal returns (uint256 fee) {
        uint160 a = TickMath.getSqrtPriceAtTick(c.tick);
        uint160 b = TickMath.getSqrtPriceAtTick(c.tick + SPACING);
        (uint256 soldHeld, uint256 boughtHeld) = c.zeroForOne
            ? (SqrtPriceMath.getAmount0Delta(p, b, liquidity, false), SqrtPriceMath.getAmount1Delta(a, p, liquidity, false))
            : (SqrtPriceMath.getAmount1Delta(a, p, liquidity, false), SqrtPriceMath.getAmount0Delta(p, b, liquidity, false));
        uint256 paid = _amountOf(c, c.tick, liquidity, true);
        uint256 s = c.sold.balanceOf(who);
        uint256 o = c.bought.balanceOf(who);
        vm.prank(who);
        hook.cancel(key, c.tick, c.zeroForOne);
        uint256 soldBack = c.sold.balanceOf(who) - s;
        uint256 boughtBack = c.bought.balanceOf(who) - o;
        assertEq(soldBack, soldHeld, "the sold token back is not what the position holds at this price");
        assertLe(soldBack, paid, "more of the sold token came back than was paid");
        assertGe(boughtBack, boughtHeld, "less of the bought token came back than the position holds");
        fee = boughtBack - boughtHeld;
    }

    /// A place that breaks a rule (a tick off the grid, no liquidity, the near side of the price) is refused with
    /// BadOrder, and nothing moves: the caller's coins, the hook's claims, the pool's liquidity.
    function testFuzz_orders_aBadPlace_isRefused_andMovesNothing(
        uint8 spacings,
        uint8 offset,
        uint128 liquidity,
        uint8 kind,
        bool zeroForOne
    ) public {
        int24 k = int24(int256(bound(spacings, 1, 30)));
        uint128 l = uint128(bound(liquidity, 1, 1e22));
        int24 tick;
        kind = kind % 3;
        if (kind == 0) {
            // off the grid, on the far side
            int24 r = int24(int256(bound(offset, 1, uint256(int256(SPACING)) - 1)));
            tick = (zeroForOne ? k : -k - 1) * SPACING + r;
        } else if (kind == 1) {
            // on the grid, on the far side, no liquidity
            tick = zeroForOne ? k * SPACING : -k * SPACING;
            l = 0;
        } else {
            // on the grid, on the near side (the price is at tick 0)
            tick = zeroForOne ? (1 - k) * SPACING : (k - 1) * SPACING;
        }
        (, int24 spot,,) = StateLibrary.getSlot0(manager, id);
        assertEq(spot, 0, "the price is not where this test assumes");
        uint256[6] memory before = _everything();
        vm.prank(bob);
        vm.expectRevert(IMandate.BadOrder.selector);
        hook.place(key, tick, zeroForOne, l);
        uint256[6] memory afterwards = _everything();
        for (uint256 i; i < 6; ++i) {
            assertEq(afterwards[i], before[i], "a refused place moved something");
        }
    }

    function _everything() internal view returns (uint256[6] memory v) {
        v[0] = token0.balanceOf(bob);
        v[1] = token1.balanceOf(bob);
        v[2] = manager.balanceOf(address(hook), key.currency0.toId());
        v[3] = manager.balanceOf(address(hook), key.currency1.toId());
        v[4] = StateLibrary.getLiquidity(manager, id);
        v[5] = token0.balanceOf(address(manager)) + token1.balanceOf(address(manager));
    }
}
