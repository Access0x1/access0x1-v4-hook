// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {MandateStats, IHookStats} from "../src/helpers/MandateStats.sol";

/// URC-3: the stats contract reports, from the outside, what the PoolManager and the token balances say.
contract MandateStatsTest is Fixture {
    using PoolIdLibrary for PoolKey;

    MandateStats stats;
    address swapper = makeAddr("swapper");
    uint256 paid0;
    uint256 paid1;

    function setUp() public override {
        super.setUp();
        stats = new MandateStats(hook);
        _open();
        _fund(alice);
        _fundSwapper(swapper);
        (paid0, paid1) = _join(alice, 1e18);
    }

    function test_hook_isTheHook() public view {
        assertEq(stats.hook(), address(hook));
    }

    function test_aPoolThatIsNotTheHooks_reverts() public {
        PoolKey memory other = key;
        other.hooks = IHooks(address(0xBEEF));
        vm.expectRevert(IMandate.UnknownPool.selector);
        stats.getReserves(other);
        PoolKey memory unopened = _keyWith(FEE, 10);
        vm.expectRevert(IMandate.UnknownPool.selector);
        stats.getEffectiveLiquidity(unopened);
    }

    function test_afterTheFirstJoin_reservesAreWhatWasPaid() public view {
        (uint256 r0, uint256 r1) = stats.getReserves(key);
        // the join rounds up against the provider; the reserves round down: at most 2 wei apart, never above
        assertLe(r0, paid0);
        assertLe(r1, paid1);
        assertApproxEqAbs(r0, paid0, 2);
        assertApproxEqAbs(r1, paid1, 2);
        (uint256 e0, uint256 e1) = stats.getEffectiveLiquidity(key);
        assertLe(e0, r0);
        assertLe(e1, r1);
    }

    function test_anExit_lowersTheReservesByWhatWasPaidOut() public {
        (uint256 before0, uint256 before1) = stats.getReserves(key);
        (uint256 out0, uint256 out1) = _exit(alice, 1e18 / 2);
        (uint256 after0, uint256 after1) = stats.getReserves(key);
        assertApproxEqAbs(before0 - after0, out0, 2);
        assertApproxEqAbs(before1 - after1, out1, 2);
    }

    /// A swap moves the range by what the swapper paid in (less the fee, which waits uncollected) and took out.
    function testFuzz_aSwap_movesTheReservesByTheSwap(bool zeroForOne, uint256 amountIn) public {
        amountIn = bound(amountIn, 1e6, 1e16);
        (uint256 b0, uint256 b1) = stats.getReserves(key);
        BalanceDelta d = _swap(swapper, zeroForOne, amountIn);
        (uint256 a0, uint256 a1) = stats.getReserves(key);
        uint256 in_ = uint256(uint128(-(zeroForOne ? d.amount0() : d.amount1())));
        uint256 out = uint256(uint128(zeroForOne ? d.amount1() : d.amount0()));
        (uint256 gotIn, uint256 gaveOut) = zeroForOne ? (a0 - b0, b1 - a1) : (a1 - b1, b0 - a0);
        assertLe(gotIn, in_);
        assertGe(gotIn + 2, in_ - in_ * FEE / 1e6 - 1);
        assertApproxEqAbs(gaveOut, out, 2);
        (uint256 e0, uint256 e1) = stats.getEffectiveLiquidity(key);
        assertLe(e0, a0);
        assertLe(e1, a1);
    }

    /// After a move, what does not fit the new range is idle: counted in the reserves (it is the providers'),
    /// not in the effective liquidity (a swap cannot take it); with one pool, the hook's claims are exactly that.
    /// Must never happen: idle money in either coin missing from the reserves, or counted as effective liquidity.
    /// The price rises out of the range: what does not fit the new range is idle in token1.
    function test_idleMoney_isInTheReserves_notInTheEffectiveLiquidity() public {
        _moveAndCompare(900, true);
        assertGt(hook.bookOf(id).idle1, 0); // the case this test is for: token1 is idle
    }

    /// The same, mirrored: the price falls out of the range and what does not fit is idle in token0
    /// (the case above leaves token0's idle at 0, so it alone could not see token0's idle left out of the reserves).
    function test_idleMoney_inToken0_isInTheReserves_notInTheEffectiveLiquidity() public {
        _moveAndCompare(-900, false);
        assertGt(hook.bookOf(id).idle0, 0); // the case this test is for: token0 is idle
    }

    /// The market leaves the range (plan 16, D2: a price inside the range no longer moves it), the rule moves it on
    /// the next block's swap and what does not fit (under a grid step, and the fees the move collected) stays idle;
    /// with one pool, the hook's claims are exactly that idle, and reserves less effective liquidity is the claims.
    function _moveAndCompare(int24 tick, bool zeroForOne) internal {
        _chainlinkAt(tick);
        _arbitrage(swapper);
        vm.roll(block.number + 1);
        _swap(swapper, zeroForOne, 1e12);
        uint256 claims0 = manager.balanceOf(address(hook), key.currency0.toId());
        uint256 claims1 = manager.balanceOf(address(hook), key.currency1.toId());
        assertGt(claims0 + claims1, 0);
        assertEq(hook.bookOf(id).idle0, claims0);
        assertEq(hook.bookOf(id).idle1, claims1);
        (uint256 r0, uint256 r1) = stats.getReserves(key);
        (uint256 e0, uint256 e1) = stats.getEffectiveLiquidity(key);
        assertEq(r0 - e0, claims0);
        assertEq(r1 - e1, claims1);
    }
}
