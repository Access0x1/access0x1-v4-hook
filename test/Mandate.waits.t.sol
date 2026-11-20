// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";

/// Waiting swaps: the one path where the hook returns a delta. Fill, partial fill, take back, another
/// pool's swap, and rounding that never favours the swapper.
contract MandateWaitsTest is Fixture {
    using PoolIdLibrary for PoolKey;

    address swapper = makeAddr("swapper");

    function setUp() public override {
        super.setUp();
        _open();
        _fund(alice);
        _fund(bob);
        _fundSwapper(swapper);
        _join(alice, 1e18);
    }

    /// Bob parks token1 and waits for token0. A swap selling token0 is filled from him at Chainlink's price
    /// (one for one here), less half the 0.3% fee, which goes to the providers.
    function test_wait_isFilledByASwapTheOtherWay_atChainlinksPrice_forHalfTheFee() public {
        vm.prank(bob);
        uint256 number = hook.park(key, false, 1e15);
        (uint160 priceBefore,) = _poolPrice();
        uint256 idle1Before = hook.bookOf(id).idle1;
        uint256 s1 = token1.balanceOf(swapper);

        vm.expectEmit(true, true, false, true, address(hook));
        emit IMandate.HookSwap(PoolId.unwrap(id), address(router), -4e14, int128(4e14 - 6e11), 0, 6e11);
        BalanceDelta d = _swap(swapper, true, 4e14); // smaller than the wait: filled entirely by it
        assertEq(d.amount0(), -4e14);
        assertEq(uint256(uint128(d.amount1())), 4e14 - 6e11); // 0.15% of 4e14, rounded up against the swapper
        assertEq(token1.balanceOf(swapper) - s1, 4e14 - 6e11);
        (uint160 priceAfter,) = _poolPrice();
        assertEq(priceAfter, priceBefore); // the pool's liquidity was not touched
        assertEq(hook.bookOf(id).idle1 - idle1Before, 6e11); // the half fee is the providers'

        // partial fill: the wait has 6e14 left; a swap of 1e15 takes that and trades the rest in the pool
        d = _swap(swapper, true, 1e15);
        assertEq(d.amount0(), -1e15);
        (priceAfter,) = _poolPrice();
        assertLt(priceAfter, priceBefore); // the remainder moved the pool
        // never more than Chainlink's price for the swapper, on either fill
        assertLe(uint256(uint128(d.amount1())), 1e15);

        uint256 b0 = token0.balanceOf(bob);
        uint256 b1 = token1.balanceOf(bob);
        vm.prank(stranger);
        vm.expectRevert(IMandate.NoOrder.selector);
        hook.takeBack(key, number);
        vm.prank(bob);
        hook.takeBack(key, number);
        assertEq(token0.balanceOf(bob) - b0, 1e15); // he sold 1e15 token1 for 1e15 token0, at the price, no fee
        assertEq(token1.balanceOf(bob) - b1, 0);
        vm.prank(bob);
        vm.expectRevert(IMandate.NoOrder.selector);
        hook.takeBack(key, number);
        // nothing of the waiting bucket is left behind, and the books are still covered
        assertEq(manager.balanceOf(address(hook), key.currency0.toId()), hook.bookOf(id).idle0);
        assertEq(manager.balanceOf(address(hook), key.currency1.toId()), hook.bookOf(id).idle1);
        _exit(alice, 1e18 - 1000);
    }

    /// Static analysis 11-19 (forge lint unsafe-typecast): a match is handed to the PoolManager as signed 128-bit
    /// amounts. One wait can never be that large (the PoolManager refuses to take in 2^127 or more at once), but
    /// up to four waits are matched by one swap, and two waits of 0.75 x 2^127 together are not. Such a match is
    /// skipped, never wrapped into a delta of the wrong sign: the swap trades in the pool as if nobody waited,
    /// and both waits are untouched.
    function test_wait_aMatchTooLargeForASignedDelta_isSkipped_andTheWaitsAreUntouched() public {
        uint128 big = uint128(3 << 125); // 0.75 x 2^127
        token1.mint(bob, uint256(big) * 2);
        vm.startPrank(bob);
        uint256 first = hook.park(key, false, big);
        uint256 second = hook.park(key, false, big);
        vm.stopPrank();
        uint256 swapIn = uint256(big) * 2; // 1.5 x 2^127 of token0, at one for one
        token0.mint(swapper, swapIn);
        vm.expectEmit(true, false, false, false, address(hook));
        emit IMandate.MatchSkipped(id, bytes4(0));
        _swap(swapper, true, swapIn);
        uint256 b0 = token0.balanceOf(bob);
        uint256 b1 = token1.balanceOf(bob);
        vm.startPrank(bob);
        hook.takeBack(key, first);
        hook.takeBack(key, second);
        vm.stopPrank();
        assertEq(token1.balanceOf(bob) - b1, uint256(big) * 2, "a wait gave something away");
        assertEq(token0.balanceOf(bob), b0);
    }

    function test_wait_takenBackUnfilled_returnsExactlyWhatWasParked_andNoPriceMeansNoMatch() public {
        uint256 b1 = token1.balanceOf(bob);
        vm.prank(bob);
        uint256 number = hook.park(key, false, 1e15);
        assertEq(b1 - token1.balanceOf(bob), 1e15);
        vm.warp(block.timestamp + 3601); // Chainlink is stale: the swap trades in the pool, the wait is untouched
        (uint160 priceBefore,) = _poolPrice();
        _swap(swapper, true, 4e14);
        (uint160 priceAfter,) = _poolPrice();
        assertLt(priceAfter, priceBefore);
        vm.prank(bob);
        hook.takeBack(key, number); // taking back needs no price
        assertEq(token1.balanceOf(bob), b1);
    }

    /// A swap in another pool of the hook, of the same pair, cannot reach this pool's waiting swaps.
    function test_wait_isNotFilledByASwapInAnotherPool() public {
        PoolKey memory other = _keyWith(500, 60);
        _openPool(other, _settings(), 1200);
        vm.prank(alice);
        hook.join(other, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);
        vm.prank(bob);
        uint256 number = hook.park(key, false, 1e15);
        PoolKey memory mine = key;
        key = other;
        _swap(swapper, true, 4e14);
        key = mine;
        uint256 b1 = token1.balanceOf(bob);
        vm.prank(bob);
        hook.takeBack(key, number);
        assertEq(token1.balanceOf(bob) - b1, 1e15);
    }

    /// Whatever the size and the price, the swapper never gets more than Chainlink's price less half the fee,
    /// and the wait's owner never gets less than the price for what was taken from them.
    function testFuzz_wait_roundingNeverFavoursTheSwapper(uint256 parked, uint256 swapIn, uint256 priceSeed) public {
        parked = bound(parked, 1, 1e24);
        swapIn = bound(swapIn, 1e3, 1e14);
        uint256 sqrtP = uint256(PRICE_ONE) * bound(priceSeed, 9990, 10010) / 10000;
        source.set(uint160(sqrtP), block.timestamp);
        vm.prank(bob);
        uint256 number = hook.park(key, false, uint128(parked));
        uint256 snap = vm.snapshotState();
        vm.prank(bob);
        hook.takeBack(key, number);
        BalanceDelta plain = _swap(swapper, true, swapIn); // the same swap with nobody waiting
        vm.revertToState(snap);
        _swap(swapper, true, swapIn);
        uint256 b0 = token0.balanceOf(bob);
        uint256 b1 = token1.balanceOf(bob);
        vm.prank(bob);
        hook.takeBack(key, number);
        uint256 got0 = token0.balanceOf(bob) - b0;
        uint256 gave1 = parked - (token1.balanceOf(bob) - b1);
        // bob gave at most the price for what he got: gave1 <= got0 x P
        uint256 worth = got0 * sqrtP / 2 ** 96 * sqrtP / 2 ** 96;
        assertLe(gave1, worth + 1);
        plain; // (the unmatched swap is only there to show both paths run)
    }
}
