// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {Fixture} from "./utils/Fixture.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {SafeCast} from "@uniswap/v4-core/src/libraries/SafeCast.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {StockDoor} from "../src/helpers/StockDoor.sol";

/// The findings of the cold audit of 2026-11-17 (FIXES.md), each written from the outside as
/// "this must never happen", red on the code the audit read and green after its fix.
contract MandateAuditTest is Fixture {
    address swapper = makeAddr("swapper");
    address carol = makeAddr("carol");

    function setUp() public override {
        super.setUp();
        _open();
        _fund(alice);
        _fund(bob);
        _fund(carol);
        _fundSwapper(swapper);
        _join(alice, 1e18);
    }

    /// Swaps until the pool's price is at `tick` (an exact-input swap with a price limit).
    function _swapTo(int24 tick) internal {
        (, int24 spot) = _poolPrice();
        bool zeroForOne = tick < spot;
        vm.prank(swapper);
        router.swap(
            key,
            SwapParams({
                zeroForOne: zeroForOne, amountSpecified: -int256(1e30), sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(tick)
            }),
            _plain(),
            ""
        );
    }

    /// The epoch the last order placed since `vm.recordLogs()` went into, read from its OrderPlaced event (never typed).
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

    // ---- A1: a limit order crossed by two swaps is filled ----

    function test_A1_anOrderEnteredByOneSwap_andCrossedByTheNext_isFilled() public {
        vm.recordLogs();
        vm.prank(bob);
        hook.place(key, 120, true, 1e18); // sells token0 between ticks 120 and 180
        uint256 epoch = _placedEpoch();
        _swapTo(150); // the first swap stops inside the order
        _swapTo(240); // the second carries the price all the way across it
        (, int24 tick) = _poolPrice();
        assertGe(tick, 180);
        uint256 b1 = token1.balanceOf(bob);
        vm.prank(bob);
        hook.take(key, 120, true, epoch); // filled, so it can be taken
        assertGt(token1.balanceOf(bob), b1);
    }

    function test_A1_fallingToo_anOrderEnteredByOneSwap_andCrossedByTheNext_isFilled() public {
        vm.recordLogs();
        vm.prank(bob);
        hook.place(key, -180, false, 1e18); // sells token1 between ticks -180 and -120
        uint256 epoch = _placedEpoch();
        _swapTo(-150);
        _swapTo(-240);
        uint256 b0 = token0.balanceOf(bob);
        vm.prank(bob);
        hook.take(key, -180, false, epoch);
        assertGt(token0.balanceOf(bob), b0);
    }

    // ---- A2: the fees of a shared order bucket ----

    /// The price goes into bob's order and back out, so the order's position earns swap fees. carol then
    /// places a tiny order at the same tick and cancels it: she must get back what she paid and nothing of
    /// bob's fees; bob's cancel then pays him his principal and the fees.
    function test_A2_aLateOrderAtTheSameTick_neitherSweepsNorBlocksOnTheBucketsFees() public {
        uint256 bob0 = token0.balanceOf(bob);
        uint256 bob1 = token1.balanceOf(bob);
        vm.prank(bob);
        hook.place(key, 120, true, 1e18);
        uint256 paid0 = bob0 - token0.balanceOf(bob);
        _swapTo(170);
        _swapTo(0);

        uint256 c0 = token0.balanceOf(carol);
        uint256 c1 = token1.balanceOf(carol);
        vm.startPrank(carol);
        hook.place(key, 120, true, 1e9); // must not revert on the fees waiting in the position
        hook.cancel(key, 120, true);
        vm.stopPrank();
        assertLe(token0.balanceOf(carol), c0); // at most what she paid comes back
        assertEq(token1.balanceOf(carol), c1); // none of bob's fees

        vm.prank(bob);
        hook.cancel(key, 120, true);
        assertGt(token1.balanceOf(bob), bob1); // the fees paid in token1 on the way up are his
        assertGt(paid0, 0);
        assertGe(token0.balanceOf(bob) + 2, bob0); // his token0 came back, with the fees of the way down
    }

    /// Two owners in one bucket that is then filled: each takes its own part of the fees, the hook keeps
    /// at most dust, and nobody can take twice.
    function test_A2_aFilledBucket_paysEachOwnerItsOwnFees() public {
        vm.prank(bob);
        hook.place(key, 120, true, 1e18);
        _swapTo(170);
        _swapTo(0); // fees earned while only bob was in
        vm.recordLogs();
        vm.prank(carol);
        hook.place(key, 120, true, 1e18); // same size, later, in the same bucket as bob's
        uint256 epoch = _placedEpoch();
        _swapTo(240); // fills the bucket
        uint256 b1 = token1.balanceOf(bob);
        uint256 c1 = token1.balanceOf(carol);
        vm.prank(bob);
        hook.take(key, 120, true, epoch);
        vm.prank(carol);
        hook.take(key, 120, true, epoch);
        uint256 bobGot = token1.balanceOf(bob) - b1;
        uint256 carolGot = token1.balanceOf(carol) - c1;
        assertGt(bobGot, carolGot); // bob was in for the first round trip, carol was not
        // nothing of the orders is left as a claim beyond rounding dust
        assertLe(manager.balanceOf(address(hook), key.currency1.toId()), hook.bookOf(id).idle1 + 4);
        assertLe(manager.balanceOf(address(hook), key.currency0.toId()), hook.bookOf(id).idle0 + 4);
    }

    // ---- A3: JOIN against a pushed pool price ----

    function test_A3_join_whenThePoolsPriceIsPushedFromChainlinks_isRefused() public {
        _swapTo(300); // Chainlink says tick 0; offsetMax is 120
        vm.prank(bob);
        vm.expectRevert(IMandate.PoolPriceOff.selector);
        hook.join(key, 1e18, type(uint256).max, type(uint256).max, bob, block.timestamp);
        _swapTo(60); // within the offset: joins again
        _join(bob, 1e18);
    }

    /// SWITCH binds what the exit side must give, as an exit does.
    function test_A3_switch_refusesAnExitThatGivesLessThanTheCallerNamed() public {
        PoolKey memory other = _keyWith(500, 60);
        _openPool(other, _settings(), 1200);
        vm.prank(alice);
        hook.join(other, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);
        _join(bob, 1e18);
        vm.prank(bob);
        vm.expectRevert(IMandate.Slippage.selector);
        hook.switchPool(key, other, 5e17, 1e17, 1e30, 0, block.timestamp);
        vm.prank(bob);
        hook.switchPool(key, other, 5e17, 1e17, 1, 1, block.timestamp);
        assertEq(_shares(bob), 5e17);
    }

    // ---- A4: the door never cancels a standing order ----

    function test_A4_joiningThroughTheDoor_andLeavingThroughTheHook_keepsTheStandingOrdersAlive() public {
        StockDoor door = new StockDoor(hook);
        vm.startPrank(bob);
        token0.approve(address(door), type(uint256).max);
        token1.approve(address(door), type(uint256).max);
        door.join(key, 1e18, 1e20, 1e20, bob, block.timestamp);
        uint64 epoch = hook.orderEpochOf(bob);
        hook.exit(key, 4e17, 0, 0, bob, block.timestamp); // a partial exit by his own hand
        vm.stopPrank();
        assertEq(hook.orderEpochOf(bob), epoch);
        assertEq(_shares(bob), 6e17);
        // and the door has no way out at all: shares never pass through it on the way out, so nobody's can be taken
        // (the dispatcher of a contract that has the function holds its selector as a PUSH4: it is not in the door's code)
        bytes4 sel = bytes4(keccak256("exit((address,address,uint24,int24,address),uint256,uint256,uint256,uint256)"));
        bytes memory code = address(door).code;
        for (uint256 i; i + 4 <= code.length; ++i) {
            bool same = code[i] == sel[0] && code[i + 1] == sel[1] && code[i + 2] == sel[2] && code[i + 3] == sel[3];
            assertFalse(same, "the door has an exit");
        }
    }

    // ---- A5: a wait whose `got` nears the top of uint128 ----

    /// Bob parks token1 while token1 is worth four token0, so his wait can absorb more token0 than uint128 holds.
    /// Two swaps fill his `got` to 2^128 - 2. Matching runs in a try, so an overflow there would not stop the swap:
    /// it would stop ALL matching that way, and carol's wait behind bob's would never fill again. It must fill.
    /// Must never happen: a wait one unit short of the top of uint128 makes the next swap match nothing, so the waits
    /// behind it are never filled again.
    /// The pool is first traded to Chainlink's price: since fix round D4 a wait fills only when that is no worse for
    /// the swapper than the pool, so at the pool's opening price (tick 0, above Chainlink's) the first swap matched
    /// nothing and bob's `got` only reached 2^127 - 1. The test now asserts that `got` reaches the bound.
    function test_A5_aWaitNearlyFull_neverStopsTheWaitsBehindIt() public {
        _chainlinkAt(-13863); // about a quarter of a token1 per token0
        _arbitrage(swapper); // the pool at Chainlink's price, so the waits are no worse than the pool
        (, int24 tick) = _poolPrice();
        assertEq(tick, -13863);
        token1.mint(bob, 2 ** 127);
        token1.mint(carol, 1e18);
        token0.mint(swapper, 2 ** 129);
        vm.prank(bob);
        hook.park(key, false, uint128(2 ** 127 - 1), 0, 0);
        vm.prank(carol);
        hook.park(key, false, 1e18, 0, 0);
        // bob's wait is first in line and has room for about 2^129 token0, so all that two swaps match is bob's `got`
        uint256 got = _matched(2 ** 127 - 1) + _matched(2 ** 127 - 1);
        assertEq(got, type(uint128).max - 1, "bob's got did not reach the bound: the scenario no longer tests A5");
        // bob's wait has room for 1 unit of token0, which buys no token1: it is done (dust), and all of the swap
        // fills carol's wait behind it. Without the bound, bob's room is about 2^129 and the match overflows his `got`
        assertEq(_matched(1e18), 1e18);
    }

    /// A STATED LIMIT, pinned so it cannot change unseen (ASSUMPTIONS.md, "A wait above 2^127 - 1"): a wait whose `got`
    /// passed 2^127 - 1 units cannot be taken back, because the PoolManager's burn and take cast the amount to int128
    /// and takeBack pays the whole `got` in one call. It needs 2^127 base units of one token matched into one wait.
    /// Must never happen: a wait behind it, with an ordinary amount, is held back by it.
    function test_A5_limit_aWaitPastTheInt128Top_cannotBeTakenBack_andHoldsNoOneElse() public {
        _chainlinkAt(-13863);
        _arbitrage(swapper);
        token1.mint(bob, 2 ** 127);
        token1.mint(carol, 1e18);
        token0.mint(swapper, 2 ** 129);
        vm.prank(bob);
        uint256 bobs = hook.park(key, false, uint128(2 ** 127 - 1), 0, 0);
        vm.prank(carol);
        uint256 carols = hook.park(key, false, 1e18, 0, 0);
        assertEq(_matched(2 ** 127 - 1) + _matched(2 ** 127 - 1), type(uint128).max - 1);
        assertEq(_matched(1e18), 1e18);
        vm.prank(bob);
        vm.expectRevert(SafeCast.SafeCastOverflow.selector);
        hook.takeBack(key, bobs);
        uint256 before = token0.balanceOf(carol);
        vm.prank(carol);
        hook.takeBack(key, carols);
        assertEq(token0.balanceOf(carol) - before, 1e18);
    }

    /// An exact-input token0 swap; returns how much of it the waits took, from its HookSwap event (0 without one).
    function _matched(uint256 amountIn) internal returns (uint256 matched) {
        vm.recordLogs();
        _swap(swapper, true, amountIn);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(hook) && logs[i].topics[0] == IMandate.HookSwap.selector) {
                (int128 amount0,,,) = abi.decode(logs[i].data, (int128, int128, uint128, uint128));
                matched = uint256(uint128(-amount0));
            }
        }
    }
}
