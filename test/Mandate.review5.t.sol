// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {Fixture} from "./utils/Fixture.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";

/// S9 (plan 16): the rule for a pool that holds BOTH coins in earnest, from the outside. When the rule tests were
/// rewritten for D11a a pool whose tick had left its range held one coin, so the two-coin part of the rule (is the range
/// next to the tick's grid step; where a floating pool looks) was no longer reached by any test, and three sabotage rows
/// (rule-moves-a-range-that-is-still-inside, rule-next-to-the-price-above-is-due, rule-looks-at-the-pools-price-while-it-floats)
/// survived. Here the range's fees in both coins are collected into idle by SETTLE UP, so once the market leaves the range
/// the pool still holds both coins (over D11a's one-grid-step measure), and the rule takes its two-coin path.
/// Everything is driven through open, join, settle, the router's swaps and the book's view.
contract MandateReview5Test is Fixture {
    address swapper = makeAddr("swapper");

    function setUp() public override {
        super.setUp();
        _fund(alice);
        _fundSwapper(swapper);
        _fundSwapper(stranger);
    }

    /// Range -600..600 (spacing 60), a first deposit, a fee in each coin a tenth of the pool's size, and SETTLE UP,
    /// which collects the fee into idle: both coins held in earnest whatever the price does next.
    function _twoCoins() internal {
        _open();
        _join(alice, 1e18);
        _feesInBothCoins(1e17);
        hook.settle(key);
        Store.Book memory b = hook.bookOf(id);
        assertGt(b.idle0, 0, "control: idle holds token0");
        assertGt(b.idle1, 0, "control: idle holds token1");
    }

    /// The first swap of a new block, one unit, its limit one step past the pool's price: it only asks the rule.
    function _nudge(bool zeroForOne) internal {
        vm.roll(block.number + 1);
        (uint160 p,) = _poolPrice();
        vm.prank(swapper);
        router.swap(
            key, SwapParams({zeroForOne: zeroForOne, amountSpecified: -1, sqrtPriceLimitX96: zeroForOne ? p - 1 : p + 1}), _plain(), ""
        );
    }

    /// The market at Chainlink's tick `t`, just outside the range, then the next block's first swap.
    function _justOutside(int24 t, bool zeroForOne) internal {
        _twoCoins();
        _chainlinkAt(t);
        _arbitrage(swapper);
        (, int24 tick) = _poolPrice();
        assertEq(tick, t, "control: the pool's price is Chainlink's");
        _nudge(zeroForOne);
    }

    /// The pool's tick has left the range upward but sits inside the grid step that starts at the range's upper tick
    /// (630, the step 600..660): the range is next to the price, so the rule leaves it where it is.
    function test_rule_twoCoins_aRangeJustBelowThePrice_isNotMoved() public {
        _justOutside(630, true);
        Store.Book memory b = hook.bookOf(id);
        // MUST NEVER HAPPEN: a range next to the price is moved (a move each block for a price that has barely left it)
        assertEq(b.lower, -600, "the range moved");
        assertEq(b.upper, 600, "the range moved");
    }

    /// The pool's tick has left the range downward, inside the grid step just under the range's lower tick (-630, the
    /// step -660..-600): the range is next to the price above it, so the rule leaves it where it is.
    function test_rule_twoCoins_aRangeJustAboveThePrice_isNotMoved() public {
        _justOutside(-630, false);
        Store.Book memory b = hook.bookOf(id);
        // MUST NEVER HAPPEN: a range next to the price above it is moved
        assertEq(b.lower, -600, "the range moved");
        assertEq(b.upper, 600, "the range moved");
    }

    /// Control for the two above: a whole grid step further out (the tick at 690 and at -690) the rule is due and the
    /// range moves next to the price, so the two tests above stay because the range is next to it, not because the
    /// rule never runs.
    function test_rule_twoCoins_aGridStepFurtherOut_theRangeMoves() public {
        _justOutside(690, true);
        Store.Book memory b = hook.bookOf(id);
        assertTrue(b.lower != -600 || b.upper != 600, "control: the rule did not move a range a grid step from the price");
        assertTrue(b.lower <= 660 && b.upper >= 660, "the range is not next to the price");
    }

    function test_rule_twoCoins_aGridStepFurtherOutBelow_theRangeMoves() public {
        _justOutside(-690, false);
        Store.Book memory b = hook.bookOf(id);
        assertTrue(b.lower != -600 || b.upper != 600, "control: the rule did not move a range a grid step from the price");
        assertTrue(b.upper >= -720 && b.lower <= -660, "the range is not next to the price");
    }

    /// A floating pool (no liquidity at its price) is priced by anyone for nothing, so the rule judges it at
    /// Chainlink's tick, never the pool's. Chainlink at 1500; a stranger leaves the pool's price at 630, next to the
    /// range. The rule is due (Chainlink is far from the range), the hook's own swap sets the price to Chainlink's, and
    /// the range is placed next to 1500.
    function test_rule_twoCoins_aFloatingPool_isJudgedAtChainlinksTick_notThePools() public {
        _twoCoins();
        _chainlinkAt(1500);
        vm.prank(stranger);
        router.swap(
            key,
            SwapParams({zeroForOne: false, amountSpecified: -1e30, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(630)}),
            _plain(),
            ""
        );
        (, int24 pushed) = _poolPrice();
        assertEq(pushed, 630, "control: the pool's price is next to the range");
        assertEq(StateLibrary.getLiquidity(manager, id), 0, "control: the pool floats");

        _nudge(true);
        Store.Book memory b = hook.bookOf(id);
        // MUST NEVER HAPPEN: a stranger who prices a floating pool next to the range keeps the range away from Chainlink
        assertTrue(b.lower > 600, "the range was judged at the pool's tick and left where the stranger put the price");
        assertTrue(b.lower <= 1500 && b.upper >= 1440, "the range is not next to Chainlink's price");
    }
}
