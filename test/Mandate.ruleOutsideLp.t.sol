// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {Fixture} from "./utils/Fixture.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {SwapParams, ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";

/// The rule for a pool that holds both coins, when the market has left its range but the pool does NOT float: an
/// ungated pool takes an outside provider's position, and a stranger's full-range position is active at every price.
/// Must never happen: (1) a range left away from the price because the pool still has liquidity at it; (2) a range moved
/// at a Chainlink price older than the pool's limit. Driven from the outside: open, join, settle, v4's own test routers
/// for the stranger's position and the swaps, and the book's view.
contract MandateRuleOutsideLpTest is Fixture {
    address swapper = makeAddr("swapper");
    PoolModifyLiquidityTest lp;

    function setUp() public override {
        super.setUp();
        lp = new PoolModifyLiquidityTest(manager);
        _fund(alice);
        _fundSwapper(swapper);
        _fund(stranger);
        vm.startPrank(stranger);
        token0.approve(address(lp), type(uint256).max);
        token1.approve(address(lp), type(uint256).max);
        vm.stopPrank();
    }

    /// As S9 (test/Mandate.review5.t.sol): range -600..600 (spacing 60), a first deposit, a fee in each coin collected
    /// into idle by SETTLE UP, so the pool holds both coins whatever the price does next; then a stranger's full-range
    /// position. The market then goes to Chainlink's tick 690, a whole grid step past the range.
    function _twoCoinsAStrangerAndTheMarketAt690() internal {
        _open();
        _join(alice, 1e18);
        _feesInBothCoins(1e17);
        hook.settle(key);
        vm.prank(stranger);
        lp.modifyLiquidity(
            key, ModifyLiquidityParams(TickMath.minUsableTick(SPACING), TickMath.maxUsableTick(SPACING), 1e15, 0), ""
        );
        _chainlinkAt(690);
        _arbitrage(swapper);
        (, int24 tick) = _poolPrice();
        assertEq(tick, 690, "control: the pool's price is Chainlink's");
        assertGt(StateLibrary.getLiquidity(manager, id), 0, "control: the pool does not float");
        Store.Book memory b = hook.bookOf(id);
        assertEq(b.lower, -600, "control: the range is where it was opened");
        assertEq(b.upper, 600, "control: the range is where it was opened");
        assertGt(b.idle0, 0, "control: the pool holds token0");
        assertGt(b.idle1, 0, "control: the pool holds token1");
    }

    /// The first swap of a new block, one unit, its limit one step past the pool's price: it only asks the rule.
    function _nudge() internal returns (Vm.Log[] memory logs) {
        vm.roll(block.number + 1);
        (uint160 p,) = _poolPrice();
        vm.recordLogs();
        vm.prank(swapper);
        router.swap(key, SwapParams({zeroForOne: true, amountSpecified: -1, sqrtPriceLimitX96: p - 1}), _plain(), "");
        logs = vm.getRecordedLogs();
    }

    /// The hook's RecentreSkipped events for this pool: how many, and the last one's reason.
    function _skipped(Vm.Log[] memory logs) internal view returns (uint256 n, bytes4 reason) {
        bytes32 topic = keccak256("RecentreSkipped(bytes32,bytes4)");
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(hook) && logs[i].topics[0] == topic && logs[i].topics[1] == PoolId.unwrap(id)) {
                ++n;
                reason = abi.decode(logs[i].data, (bytes4));
            }
        }
    }

    function test_rule_aPoolThatDoesNotFloat_isMovedNextToChainlinksPrice() public {
        _twoCoinsAStrangerAndTheMarketAt690();
        (uint256 skipped,) = _skipped(_nudge());
        assertEq(skipped, 0, "the move was skipped");
        Store.Book memory b = hook.bookOf(id);
        // MUST NEVER HAPPEN: liquidity at the price that is not the pool's own keeps the range away from it
        assertTrue(b.lower != -600 || b.upper != 600, "the rule left the range a grid step from the price");
        assertTrue(b.lower <= 660 && b.upper >= 660, "the range is not next to the price");
    }

    /// The same pool an hour and a second later, Chainlink's price now older than the pool's limit (3600 s): the rule is
    /// due by the pool's own price but needs Chainlink's to place the range, so it is refused for that, says why, and the
    /// swap goes on. The test above is the control: with the price fresh the same pool is moved.
    function test_rule_aPoolThatDoesNotFloat_isNotMovedAtAStalePrice() public {
        _twoCoinsAStrangerAndTheMarketAt690();
        vm.warp(block.timestamp + 3601);
        (uint256 skipped, bytes4 reason) = _skipped(_nudge());
        assertEq(skipped, 1, "the rule was not asked once");
        assertEq(reason, IMandate.NoPrice.selector, "the move was not refused for its stale price");
        Store.Book memory b = hook.bookOf(id);
        // MUST NEVER HAPPEN: a range moved at a Chainlink price older than the pool's limit
        assertEq(b.lower, -600, "the range moved at a stale price");
        assertEq(b.upper, 600, "the range moved at a stale price");
    }
}
