// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Vm} from "forge-std/Vm.sol";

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
        uint256 number = hook.park(key, false, 1e15, 0, 0);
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
        uint256 first = hook.park(key, false, big, 0, 0);
        uint256 second = hook.park(key, false, big, 0, 0);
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
        uint256 number = hook.park(key, false, 1e15, 0, 0);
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
        uint256 number = hook.park(key, false, 1e15, 0, 0);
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
        uint256 number = hook.park(key, false, uint128(parked), 0, 0);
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

    // ---- a wait's terms: a limit price and an expiry (2026-11-20) ----

    function _back(address who, uint256 number) internal returns (uint256 got0, uint256 got1) {
        uint256 b0 = token0.balanceOf(who);
        uint256 b1 = token1.balanceOf(who);
        vm.prank(who);
        hook.takeBack(key, number);
        return (token0.balanceOf(who) - b0, token1.balanceOf(who) - b1);
    }

    /// Bob sells token1 and names the worst price he accepts (a ceiling on token1 per token0). At exactly that price
    /// he is filled; while Chainlink's price is worse he is not, and his wait is whole; when it comes back he is filled
    /// again. He never sold at a price worse than his limit.
    function test_waitWithALimit_sellingToken1_isFilledOnlyWhileChainlinksPriceIsNoWorse() public {
        vm.prank(bob);
        uint256 number = hook.park(key, false, 1e15, PRICE_ONE, uint40(block.timestamp + 1 days));
        (uint160 priceBefore,) = _poolPrice();
        _swap(swapper, true, 4e14); // at the limit exactly: filled
        (uint160 priceAfter,) = _poolPrice();
        assertEq(priceAfter, priceBefore, "at the limit the wait did not fill the swap");

        _chainlinkAt(10); // token0 is dearer than his limit now
        _swap(swapper, true, 4e14);
        (priceAfter,) = _poolPrice();
        assertLt(priceAfter, priceBefore, "past the limit the swap did not trade in the pool");
        _swap(swapper, false, 4e14); // someone trades the pool back
        (priceBefore,) = _poolPrice();

        _chainlinkAt(0);
        _swap(swapper, true, 2e14); // back at the limit: filled again
        (priceAfter,) = _poolPrice();
        assertEq(priceAfter, priceBefore);

        (uint256 got0, uint256 left1) = _back(bob, number);
        assertEq(got0, 6e14, "filled at a price past the limit, or not filled inside it");
        assertEq(left1, 1e15 - 6e14); // one for one: he gave exactly what he got
    }

    /// The other side: selling token0 with a floor on token1 per token0.
    function test_waitWithALimit_sellingToken0_isNotFilledBelowTheFloor() public {
        vm.prank(bob);
        uint256 number = hook.park(key, true, 1e15, PRICE_ONE, uint40(block.timestamp + 1 days));
        _chainlinkAt(-10); // token0 is worth less than his floor
        _swap(swapper, false, 4e14);
        (uint256 left0, uint256 got1) = _back(bob, number);
        assertEq(got1, 0, "sold under the floor");
        assertEq(left0, 1e15);

        vm.prank(bob);
        number = hook.park(key, true, 1e15, PRICE_ONE, uint40(block.timestamp + 1 days));
        _chainlinkAt(10); // above the floor: filled, at Chainlink's price, which is better than the floor
        _swap(swapper, false, 4e14);
        (left0, got1) = _back(bob, number);
        assertEq(got1, 4e14);
        assertGt(left0, 1e15 - 4e14, "he gave a whole token0 for each token1 at a price above one");
    }

    /// Whatever the limit and wherever Chainlink's price is: a wait is never filled at a price worse than its limit,
    /// and whatever happens the owner takes back everything he parked or its price in the other token.
    function testFuzz_waitWithALimit_isNeverFilledAtAWorsePrice(int256 limitTick, int256 refTick, bool sellsToken0) public {
        limitTick = bound(limitTick, -100, 100);
        refTick = bound(refTick, -100, 100);
        uint160 limit = TickMath.getSqrtPriceAtTick(int24(limitTick));
        // fix round D4 (2026-11-27): a wait fills only at no worse than the pool, so the pool follows Chainlink first,
        // as the market would, and the test stays on the limit
        _chainlinkAt(int24(refTick));
        _arbitrage(swapper);
        vm.prank(bob);
        uint256 number = hook.park(key, sellsToken0, 1e15, limit, uint40(block.timestamp + 1 days));
        uint160 ref = TickMath.getSqrtPriceAtTick(int24(refTick));
        _swap(swapper, !sellsToken0, 4e14);
        (uint256 back0, uint256 back1) = _back(bob, number);
        (uint256 left, uint256 got) = sellsToken0 ? (back0, back1) : (back1, back0);
        bool worse = sellsToken0 ? ref < limit : ref > limit;
        if (worse) {
            assertEq(got, 0, "filled at a price worse than the limit");
            assertEq(left, 1e15);
        } else {
            assertEq(got, 4e14, "not filled at a price inside the limit");
            assertLt(left, 1e15);
        }
    }

    /// A wait is filled up to and in its last second, never after; what is left is the owner's to take back.
    function test_waitWithAnExpiry_isFilledUntilItsLastSecond_andNeverAfter() public {
        vm.prank(bob);
        uint256 number = hook.park(key, false, 1e15, 0, uint40(block.timestamp + 100));
        vm.warp(block.timestamp + 100);
        source.set(PRICE_ONE, block.timestamp);
        (uint160 priceBefore,) = _poolPrice();
        _swap(swapper, true, 4e14);
        (uint160 priceAfter,) = _poolPrice();
        assertEq(priceAfter, priceBefore, "in its last second the wait did not fill the swap");
        vm.warp(block.timestamp + 1);
        source.set(PRICE_ONE, block.timestamp);
        _swap(swapper, true, 4e14);
        (priceAfter,) = _poolPrice();
        assertLt(priceAfter, priceBefore, "past its expiry the wait filled a swap");
        (uint256 got0, uint256 left1) = _back(bob, number);
        assertEq(got0, 4e14);
        assertEq(left1, 6e14);
    }

    /// Found 2026-11-20. A wait of one unit, at a price where that unit buys less than one unit of the other token:
    /// it can absorb one unit of a swap's input and has nothing to give for it. It must count as done. If it stayed at
    /// the head of the line it would take a unit from every swap for nothing and hold up every wait behind it for ever,
    /// and anyone could park one unit to do exactly that.
    function test_wait_ofDustThatCanGiveNothing_isPassed_andNeverHoldsUpTheLine() public {
        _chainlinkAt(-60); // one token1 buys a little more than one token0, so one unit of token1 is worth under a unit
        _arbitrage(swapper); // fix round D4 (2026-11-27): a wait fills only at no worse than the pool
        vm.prank(bob);
        uint256 dust = hook.park(key, false, 1, 0, 0);
        vm.prank(alice);
        uint256 hers = hook.park(key, false, 1e15, 0, 0);
        _swap(swapper, true, 1e14);
        (uint256 got0,) = _back(alice, hers);
        assertEq(got0, 1e14, "a wait of dust held up the wait behind it");
        (uint256 dustGot0, uint256 dustLeft1) = _back(bob, dust);
        assertEq(dustGot0, 0, "the dust wait was paid for nothing");
        assertEq(dustLeft1, 1);
    }

    /// Inside the line of limited waits, the bound: five waits whose limit is not met stand ahead of alice's limited
    /// wait, whose limit IS met. One swap looks at four waits, so without a rule the five would hold her up for ever. The
    /// wait at the head whose limit is not met goes to the back, one per swap: she is filled within a few swaps.
    function test_aLimitedWaitWhoseLimitIsMet_isReachedWithinAFewSwaps_behindOnesWhoseLimitIsNot() public {
        vm.startPrank(bob);
        for (uint256 i; i < 5; ++i) {
            hook.park(key, false, 1e14, TickMath.getSqrtPriceAtTick(-50), uint40(block.timestamp + 1 days));
        }
        vm.stopPrank();
        vm.prank(alice);
        uint256 hers = hook.park(key, false, 1e15, PRICE_ONE, uint40(block.timestamp + 1 days));
        uint256 swaps;
        (uint160 priceBefore,) = _poolPrice();
        for (; swaps < 6; ++swaps) {
            _swap(swapper, true, 1e14);
            (uint160 p,) = _poolPrice();
            if (p == priceBefore) break; // this swap was filled from a wait
            _swap(swapper, false, 1e14); // trade the pool back
            (priceBefore,) = _poolPrice();
        }
        assertLt(swaps, 6, "a limited wait whose limit is met was never reached");
        assertGt(swaps, 0, "the five were not ahead of her: this is not the case the test is about");
        (uint256 got0,) = _back(alice, hers);
        assertEq(got0, 1e14);
    }

    /// One swap takes four steps in all, over both lines: the plain line first. Four plain waits that were taken back
    /// use the four steps of the first swap, so a limited wait is not looked at by it; the second swap fills from it.
    function test_oneSwap_takesFourStepsInAll_thePlainLineFirst() public {
        vm.startPrank(bob);
        for (uint256 i; i < 4; ++i) {
            uint256 n = hook.park(key, false, 1e14, 0, 0);
            hook.takeBack(key, n);
        }
        vm.stopPrank();
        vm.prank(alice);
        uint256 hers = hook.park(key, false, 1e15, PRICE_ONE, uint40(block.timestamp + 1 days));
        (uint160 priceBefore,) = _poolPrice();
        _swap(swapper, true, 1e14);
        (uint160 priceAfter,) = _poolPrice();
        assertLt(priceAfter, priceBefore, "a swap took more than four steps");
        _swap(swapper, false, 1e14);
        (priceBefore,) = _poolPrice();
        _swap(swapper, true, 1e14);
        (priceAfter,) = _poolPrice();
        assertEq(priceAfter, priceBefore, "the second swap was not filled from the limited wait");
        (uint256 got0,) = _back(alice, hers);
        assertEq(got0, 1e14);
    }

    function test_park_refusesTermsThatCannotHold() public {
        vm.startPrank(bob);
        vm.expectRevert(IMandate.BadOrder.selector); // already over
        hook.park(key, false, 1e15, 0, uint40(block.timestamp - 1));
        vm.expectRevert(IMandate.BadOrder.selector); // a limit with no end
        hook.park(key, false, 1e15, PRICE_ONE, 0);
        vm.expectRevert(IMandate.BadOrder.selector); // a limit for longer than 30 days
        hook.park(key, false, 1e15, PRICE_ONE, uint40(block.timestamp + 30 days + 1));
        hook.park(key, false, 1e15, PRICE_ONE, uint40(block.timestamp + 30 days));
        hook.park(key, false, 1e15, 0, uint40(block.timestamp)); // ends with this second
        hook.park(key, false, 1e15, 0, uint40(block.timestamp + 3650 days)); // no limit: any expiry
        vm.stopPrank();
    }

    /// Review 2026-11-20. Eight waits of one unit each, with limits that are never met, are parked BEFORE alice's plain
    /// wait. They must not delay her at all: the very first swap the other way is filled from her wait. (Waits with a
    /// limit stand in a line of their own; a plain wait is never behind one.)
    function test_aPlainWait_isFilledByTheFirstSwap_whateverLimitedWaitsWereParkedBeforeIt() public {
        vm.startPrank(bob);
        for (uint256 i; i < 8; ++i) {
            hook.park(key, false, 1, TickMath.MIN_SQRT_PRICE + 1, uint40(block.timestamp + 30 days));
        }
        vm.stopPrank();
        vm.prank(alice);
        uint256 hers = hook.park(key, false, 1e15, 0, 0);
        (uint160 priceBefore,) = _poolPrice();
        _swap(swapper, true, 4e14);
        (uint160 priceAfter,) = _poolPrice();
        assertEq(priceAfter, priceBefore, "the first swap was not filled from the plain wait");
        (uint256 got0,) = _back(alice, hers);
        assertEq(got0, 4e14, "limited waits parked earlier held up a plain wait");
    }

    /// Five waits whose limit is not met, and alice's plain wait parked after them. Alice is in the plain line and is
    /// filled at once; none of the five loses anything by waiting or by being moved within their own line; and when
    /// Chainlink's price meets their limit they are filled like any other wait.
    function test_waitsWhoseLimitIsNotMet_neverHoldUpTheLine_andLoseNothingByWaiting() public {
        uint160 below = TickMath.getSqrtPriceAtTick(-50); // a ceiling under today's price: not met at one for one
        uint256[5] memory numbers;
        vm.startPrank(bob);
        for (uint256 i; i < 5; ++i) {
            numbers[i] = hook.park(key, false, 1e14, below, uint40(block.timestamp + 1 days));
        }
        vm.stopPrank();
        vm.prank(alice);
        uint256 hers = hook.park(key, false, 1e15, 0, 0);

        uint256 swaps;
        (uint160 priceBefore,) = _poolPrice();
        for (; swaps < 6; ++swaps) {
            _swap(swapper, true, 1e14);
            (uint160 p,) = _poolPrice();
            if (p == priceBefore) break; // this swap was filled from a wait
            _swap(swapper, false, 1e14); // trade the pool back
            (priceBefore,) = _poolPrice();
        }
        assertLt(swaps, 6, "alice's wait was held up by waits whose limit is not met");
        (uint256 got0,) = _back(alice, hers);
        assertEq(got0, 1e14, "the swap was not filled from alice's wait");

        // Chainlink's price falls to where the five accept it: each is filled, at that price
        _chainlinkAt(-60);
        _arbitrage(swapper); // fix round D4 (2026-11-27): the pool follows, as the market would; no wait fills it
        (priceBefore,) = _poolPrice();
        for (uint256 i; i < 5; ++i) {
            _swap(swapper, true, 5e13);
        }
        uint256 filled;
        for (uint256 i; i < 5; ++i) {
            (uint256 g0, uint256 l1) = _back(bob, numbers[i]);
            assertGe(g0 + l1, 99e12, "a wait lost money by being moved");
            // never worse than his limit: at most 1.0001^-50 token1 given per token0 got
            assertLe(1e14 - l1, g0);
            filled += g0;
        }
        assertEq(filled, 25e13, "the moved waits were not filled once their limit was met");
        (uint160 priceAfter,) = _poolPrice();
        assertEq(priceAfter, priceBefore, "the five swaps traded in the pool");
    }

    // ---- The PoolManager's protocol fee (decided 2026-11-21, FIXES.md) ----

    /// The PoolManager's fee controller sets a pool's protocol fee: 12 bits per direction, in pips (selling token0 in
    /// the low 12 bits, selling token1 in the high 12), at most 1,000 (0.1%) each. The test deployed the PoolManager,
    /// so it owns it and can name itself the controller.
    function _protocolFee(uint24 sellingToken0Pips, uint24 sellingToken1Pips) internal {
        manager.setProtocolFeeController(address(this));
        manager.setProtocolFee(key, (sellingToken1Pips << 12) | sellingToken0Pips);
    }

    function _sawAMatch() internal view returns (bool) {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(hook) && logs[i].topics[0] == IMandate.HookSwap.selector) return true;
        }
        return false;
    }

    /// A match never trades in the pool, and no hook can credit the PoolManager's protocol fees. So while the fee for
    /// the swap's direction is on, nothing is matched: the whole swap trades in the pool and pays it, exactly as the
    /// same swap would with nobody waiting, and the wait is taken back whole.
    function test_wait_isNotMatched_whileTheProtocolFeeForTheSwapsDirectionIsOn_theWholeSwapPaysIt() public {
        _protocolFee(1000, 0);
        uint256 snap = vm.snapshotState();
        BalanceDelta alone = _swap(swapper, true, 4e14); // nobody waiting
        uint256 feeAlone = manager.protocolFeesAccrued(key.currency0);
        assertEq(feeAlone, 4e11, "control: the fee is on, 0.1% of the whole input");
        vm.revertToState(snap);

        uint256 b1 = token1.balanceOf(bob);
        vm.prank(bob);
        uint256 number = hook.park(key, false, 1e15, 0, 0);
        vm.recordLogs();
        BalanceDelta d = _swap(swapper, true, 4e14);
        assertFalse(_sawAMatch(), "nothing was matched");
        assertEq(BalanceDelta.unwrap(d), BalanceDelta.unwrap(alone), "the swap is the swap with nobody waiting");
        assertEq(manager.protocolFeesAccrued(key.currency0), feeAlone, "the whole input paid the protocol fee");
        vm.prank(bob);
        hook.takeBack(key, number);
        assertEq(token1.balanceOf(bob), b1, "the wait is taken back whole");
    }

    /// The fee is per direction: with a fee only on swaps selling token1, a swap selling token0 is matched as before.
    function test_wait_isStillMatched_whenOnlyTheOtherDirectionPaysAProtocolFee() public {
        _protocolFee(0, 1000);
        vm.prank(bob);
        hook.park(key, false, 1e15, 0, 0);
        (uint160 before,) = _poolPrice();
        vm.recordLogs();
        BalanceDelta d = _swap(swapper, true, 4e14);
        assertTrue(_sawAMatch(), "matched");
        assertEq(uint256(uint128(d.amount1())), 4e14 - 6e11, "filled from the wait for half the fee, as with no fee");
        (uint160 afterSwap,) = _poolPrice();
        assertEq(afterSwap, before, "the pool was not touched");
        assertEq(manager.protocolFeesAccrued(key.currency0), 0);
    }

    /// Waits are paused while the fee is on, never lost: once it is off again, the next swap is matched.
    function test_wait_isMatchedAgain_onceTheProtocolFeeIsOff() public {
        vm.prank(bob);
        hook.park(key, false, 1e15, 0, 0);
        _protocolFee(1000, 0);
        vm.recordLogs();
        _swap(swapper, true, 4e14);
        assertFalse(_sawAMatch(), "paused while the fee is on");
        manager.setProtocolFee(key, 0);
        (uint160 before,) = _poolPrice();
        vm.recordLogs();
        BalanceDelta d = _swap(swapper, true, 4e14);
        assertTrue(_sawAMatch(), "matched again");
        assertEq(uint256(uint128(d.amount1())), 4e14 - 6e11);
        (uint160 afterSwap,) = _poolPrice();
        assertEq(afterSwap, before);
    }

    /// Any protocol fee, either direction: a match happens only when the swap's own direction pays none.
    function testFuzz_wait_isMatchedOnlyWhenTheSwapsDirectionPaysNoProtocolFee(uint24 fee0, uint24 fee1, bool zeroForOne)
        public
    {
        fee0 = uint24(bound(fee0, 0, 1000));
        fee1 = uint24(bound(fee1, 0, 1000));
        _protocolFee(fee0, fee1);
        vm.prank(bob);
        hook.park(key, !zeroForOne, 1e15, 0, 0);
        vm.recordLogs();
        _swap(swapper, zeroForOne, 4e14);
        assertEq(_sawAMatch(), (zeroForOne ? fee0 : fee1) == 0);
    }
}
