// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {Vm} from "forge-std/Vm.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {SwapParams, ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {Range} from "../src/libraries/Range.sol";

/// The FIRST DEPOSIT of a pool (cold review 2026-11-27, findings 2 and 3, decision D3 of plan 16): an empty pool whose
/// price was left behind by Chainlink's opens at Chainlink's price, the first range is centred there, the deposit is
/// half and half, and never dust. A later deposit is never aligned. Black-box, through the hook.
contract MandateReviewFirstTest is Fixture {
    using PoolIdLibrary for PoolKey;

    address swapper = makeAddr("swapper");
    uint256 constant MAX = type(uint256).max;
    /// ETH (18 decimals) at about 3,000 USDC (6 decimals), as in the review.
    int24 constant ETH_USDC_TICK = -196_260;
    int24 constant LIVE_SPACING = 10;
    int24 constant WIDTH = 1200;
    uint256 constant DEPOSIT = 1e16;

    function setUp() public override {
        super.setUp();
        _chainlinkAt(ETH_USDC_TICK);
        _fund(alice);
        _fund(bob);
        _fund(stranger);
        _fundSwapper(swapper);
    }

    // ---- helpers ----

    /// The settings of the pool opened on Ethereum: offset 120, widths 600 to 6,000, the fee curve.
    function _liveSettings() internal view returns (Store.Settings memory s) {
        s = _settings();
        s.vestPeriod = 1 days;
        s.maxAge = 90_000;
        s.feeBase = 500;
        s.feeCap = 10_000;
        s.gapSlope = 10;
        s.moveSlope = 20;
        s.flow = 1;
        s.receipts = 1;
        s.standing = 1;
    }

    /// Opens a live-like pool at Chainlink's price and makes it the one the helpers act on.
    function _start(int24 width) internal {
        key = _keyWith(LPFeeLibrary.DYNAMIC_FEE_FLAG, LIVE_SPACING);
        id = key.toId();
        vm.prank(curator);
        hook.open(key, _liveSettings(), width);
    }

    function _worth(uint160 sqrtP, uint256 a0, uint256 a1) internal pure returns (uint256) {
        return FullMath.mulDiv(FullMath.mulDiv(a0, sqrtP, 2 ** 96), sqrtP, 2 ** 96) + a1;
    }

    function _swapTo(address who, bool zeroForOne, uint256 amountIn, uint160 limit) internal {
        vm.prank(who);
        router.swap(
            key,
            SwapParams({zeroForOne: zeroForOne, amountSpecified: -int256(amountIn), sqrtPriceLimitX96: limit}),
            _plain(),
            ""
        );
    }

    /// Chainlink drifts while the pool sits empty, then the first deposit. Checks everything D3 promises of it.
    function _firstAfterDrift(int24 drift) internal {
        _start(WIDTH);
        int24 refTick = ETH_USDC_TICK + drift;
        _chainlinkAt(refTick);
        uint160 ref = source.sqrtPriceX96();
        vm.roll(block.number + 1);

        vm.expectEmit(address(hook));
        emit IMandate.Moved(id, refTick - WIDTH / 2, refTick + WIDTH / 2, false);
        (uint256 paid0, uint256 paid1) = _join(alice, DEPOSIT);

        (uint160 spot,) = _poolPrice();
        assertEq(spot, ref, "the pool opens at Chainlink's price");
        Store.Book memory b = hook.bookOf(id);
        assertEq(b.lower, refTick - WIDTH / 2, "the range is centred on Chainlink's tick");
        assertEq(b.upper - b.lower, WIDTH, "keeping its width");
        uint256 v0 = _worth(ref, paid0, 0);
        uint256 total = v0 + paid1;
        assertApproxEqRel(v0, total / 2, 0.01e18, "token0 is half the deposit by value");
        assertApproxEqRel(paid1, total / 2, 0.01e18, "token1 is half the deposit by value");
        assertGt(b.hold0, 0);
        assertGt(b.hold1, 0);
        assertEq(_rangeLiquidity(), DEPOSIT);

        // the next block's first swap: the rule finds the range where it belongs and leaves it in place
        vm.roll(block.number + 1);
        _swapTo(swapper, true, 1e6, spot * 9999 / 10000);
        b = hook.bookOf(id);
        assertEq(b.lower, refTick - WIDTH / 2, "never moved");
        assertEq(_rangeLiquidity(), DEPOSIT, "the same range liquidity");
        assertEq(b.idle0, 0, "nothing idle");
        assertEq(b.idle1, 0, "nothing idle");
    }

    // ---- an empty pool left behind by Chainlink opens again by itself ----

    function test_first_after300TicksOfDrift_opensAtChainlinksPrice_balanced_andAllInRange() public {
        _firstAfterDrift(300);
    }

    function test_first_after700TicksOfDriftDown_opensAtChainlinksPrice_balanced_andAllInRange() public {
        _firstAfterDrift(-700);
    }

    function test_first_after700TicksOfDriftUp_opensAtChainlinksPrice_balanced_andAllInRange() public {
        _firstAfterDrift(700);
    }

    /// No drift: the pool already stands at Chainlink's price with its range centred there. The first deposit then moves
    /// neither, and must not SAY it moved the range: the Moved log is the curator's record and the pages' history.
    function test_first_atChainlinksPrice_movesNothing_andSaysNothing() public {
        _start(WIDTH);
        Store.Book memory before = hook.bookOf(id);
        (uint160 spotBefore,) = _poolPrice();
        vm.roll(block.number + 1);
        vm.recordLogs();
        _join(alice, DEPOSIT);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics.length == 0) continue;
            // must never happen: a first deposit that moved no range is logged as a move
            assertTrue(logs[i].topics[0] != IMandate.Moved.selector, "a Moved log with nothing moved");
        }
        Store.Book memory b = hook.bookOf(id);
        assertEq(b.lower, before.lower, "the range stays");
        assertEq(b.upper, before.upper, "the range stays");
        (uint160 spot,) = _poolPrice();
        assertEq(spot, spotBefore, "the price stays");
        assertEq(_rangeLiquidity(), DEPOSIT, "all of it in the range");
    }

    /// The alignment is a swap of nothing: no coin moves but the deposit.
    function test_first_theAlignmentMovesNoCoin_onlyTheDepositArrives() public {
        _start(WIDTH);
        _chainlinkAt(ETH_USDC_TICK + 300);
        uint256 m0 = token0.balanceOf(address(manager));
        uint256 m1 = token1.balanceOf(address(manager));
        uint256 c0 = manager.balanceOf(address(hook), key.currency0.toId());
        uint256 c1 = manager.balanceOf(address(hook), key.currency1.toId());
        vm.recordLogs();
        (uint256 paid0, uint256 paid1) = _join(alice, DEPOSIT);
        Vm.Log[] memory logs = vm.getRecordedLogs();

        assertEq(token0.balanceOf(address(manager)) - m0, paid0, "the PoolManager gains only the deposit");
        assertEq(token1.balanceOf(address(manager)) - m1, paid1, "the PoolManager gains only the deposit");
        assertEq(token0.balanceOf(address(hook)), 0, "the hook keeps no token");
        assertEq(token1.balanceOf(address(hook)), 0, "the hook keeps no token");
        assertEq(manager.balanceOf(address(hook), key.currency0.toId()), c0, "no claim changes");
        assertEq(manager.balanceOf(address(hook), key.currency1.toId()), c1, "no claim changes");

        // the hook's one swap took and gave nothing
        bytes32 sig = keccak256("Swap(bytes32,address,int128,int128,uint160,uint128,int24,uint24)");
        uint256 swaps;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(manager) && logs[i].topics[0] == sig) {
                assertEq(address(uint160(uint256(logs[i].topics[2]))), address(hook));
                (int128 a0, int128 a1, uint160 p, uint128 liq,,) =
                    abi.decode(logs[i].data, (int128, int128, uint160, uint128, int24, uint24));
                assertEq(a0, 0, "the swap took nothing");
                assertEq(a1, 0, "the swap gave nothing");
                assertEq(liq, 0);
                assertEq(p, source.sqrtPriceX96());
                ++swaps;
            }
        }
        assertEq(swaps, 1, "one swap");
    }

    /// Something standing between the pool's price and Chainlink's (a waiting limit order) stops the alignment.
    function test_first_aLimitOrderInTheWay_stopsIt_andTheOrderIsUntouched() public {
        _start(WIDTH);
        int24 tick = ETH_USDC_TICK + 100;
        uint256 b0 = token0.balanceOf(bob);
        uint256 b1 = token1.balanceOf(bob);
        vm.prank(bob);
        hook.place(key, tick, true, 1e15); // sells token0 between the pool's price and Chainlink's
        uint256 paid0 = b0 - token0.balanceOf(bob);
        assertEq(token1.balanceOf(bob), b1);
        Store.Book memory before = hook.bookOf(id);
        (uint160 spotBefore,) = _poolPrice();

        _chainlinkAt(ETH_USDC_TICK + 300);
        vm.prank(alice);
        vm.expectRevert(IMandate.PoolPriceOff.selector);
        hook.join(key, DEPOSIT, MAX, MAX, alice, block.timestamp);

        (uint160 spot,) = _poolPrice();
        assertEq(spot, spotBefore, "the pool's price did not move");
        assertEq(hook.bookOf(id).lower, before.lower, "the range did not move");
        // the order is still all token0, and its owner takes it back whole
        vm.prank(bob);
        hook.cancel(key, tick, true);
        assertEq(token1.balanceOf(bob), b1, "the order was never filled");
        assertApproxEqAbs(b0 - token0.balanceOf(bob), 0, 1, "it comes back whole");
        assertLe(b0 - token0.balanceOf(bob), paid0);
    }

    /// The same, with the order standing NEAR Chainlink's price: the hook's swap would stop inside it only 50 ticks short,
    /// which a join's own price check (120 ticks) lets through. So it is the swap's own rule that must stop it: the
    /// alignment may move no coin. Without it the join would go on with a coin of the order's in the hook's hands.
    function test_first_aLimitOrderInTheWayNearChainlinksPrice_stillStopsIt_andNoCoinMoves() public {
        _start(WIDTH);
        int24 tick = ETH_USDC_TICK + 250;
        uint256 b0 = token0.balanceOf(bob);
        uint256 b1 = token1.balanceOf(bob);
        vm.prank(bob);
        hook.place(key, tick, true, 1e15); // sells token0 just under where Chainlink is about to be
        (uint160 spotBefore,) = _poolPrice();
        uint256 a0 = token0.balanceOf(alice);
        uint256 a1 = token1.balanceOf(alice);

        _chainlinkAt(ETH_USDC_TICK + 300); // the order is 50 ticks from Chainlink's price: inside a join's 120
        vm.prank(alice);
        vm.expectRevert(IMandate.PoolPriceOff.selector);
        hook.join(key, DEPOSIT, MAX, MAX, alice, block.timestamp);

        (uint160 spot,) = _poolPrice();
        assertEq(spot, spotBefore, "the pool's price did not move");
        // must never happen: the alignment trades against someone's order, or the joiner pays for it
        assertEq(token0.balanceOf(alice), a0, "the joiner paid nothing");
        assertEq(token1.balanceOf(alice), a1, "the joiner paid nothing");
        vm.prank(bob);
        hook.cancel(key, tick, true);
        assertEq(token1.balanceOf(bob), b1, "the order was never filled");
        assertApproxEqAbs(b0 - token0.balanceOf(bob), 0, 1, "it comes back whole");
    }

    /// A pool that holds liquidity of its own (someone added it outside the hook) is never swapped by the hook.
    function test_first_aPoolWithLiquidityOfItsOwn_isNeverSwapped() public {
        _start(WIDTH);
        PoolModifyLiquidityTest lp = new PoolModifyLiquidityTest(manager);
        vm.startPrank(bob);
        token0.approve(address(lp), MAX);
        token1.approve(address(lp), MAX);
        lp.modifyLiquidity(
            key,
            ModifyLiquidityParams({
                tickLower: ETH_USDC_TICK - 1000, tickUpper: ETH_USDC_TICK + 1000, liquidityDelta: 1e15, salt: 0
            }),
            ""
        );
        vm.stopPrank();
        (uint160 spotBefore,) = _poolPrice();

        // inside the move gap (500 pips / 50 = 10 ticks): a first deposit needs it there, not offsetMax (fix round D12)
        _chainlinkAt(ETH_USDC_TICK + 10);
        _join(alice, DEPOSIT);
        (uint160 spot,) = _poolPrice();
        assertEq(spot, spotBefore, "the hook never trades a pool that holds liquidity");
        assertEq(_rangeLiquidity(), DEPOSIT);

        // and far away it is refused, as before
        PoolKey memory other = _keyWith(LPFeeLibrary.DYNAMIC_FEE_FLAG, 20);
        _chainlinkAt(ETH_USDC_TICK);
        vm.prank(curator);
        hook.open(other, _liveSettings(), WIDTH);
        vm.startPrank(bob);
        lp.modifyLiquidity(
            other,
            ModifyLiquidityParams({
                tickLower: ETH_USDC_TICK - 1000, tickUpper: ETH_USDC_TICK + 1000, liquidityDelta: 1e15, salt: 0
            }),
            ""
        );
        vm.stopPrank();
        _chainlinkAt(ETH_USDC_TICK + 300);
        vm.prank(alice);
        vm.expectRevert(IMandate.PoolPriceOff.selector);
        hook.join(other, DEPOSIT, MAX, MAX, alice, block.timestamp);
    }

    // ---- never dust ----

    function test_first_a1001ShareFirstDeposit_isRefused() public {
        _start(WIDTH);
        vm.prank(stranger);
        vm.expectRevert(IMandate.BadFirstDeposit.selector);
        hook.join(key, 1001, MAX, MAX, stranger, block.timestamp);
    }

    function test_first_theSmallestAcceptedFirstDeposit_holdsAtLeastAThousandOfEachCoin() public {
        _start(WIDTH);
        Store.Book memory b = hook.bookOf(id);
        uint160 ref = source.sqrtPriceX96();
        // the least liquidity whose hold basket has 1,000 of each coin at Chainlink's price
        uint256 lo = 1001;
        uint256 hi = 1e15;
        while (lo < hi) {
            uint256 mid = (lo + hi) / 2;
            (uint256 h0, uint256 h1) = Range.amountsAt(ref, b.lower, b.upper, uint128(mid));
            if (h0 >= 1000 && h1 >= 1000) hi = mid;
            else lo = mid + 1;
        }
        assertGt(lo, 1001);
        vm.prank(stranger);
        vm.expectRevert(IMandate.BadFirstDeposit.selector);
        hook.join(key, lo - 1, MAX, MAX, stranger, block.timestamp);
        vm.prank(stranger);
        hook.join(key, lo, MAX, MAX, stranger, block.timestamp);
        b = hook.bookOf(id);
        assertGe(b.hold0, 1000);
        assertGe(b.hold1, 1000);
    }

    /// The same rule from the other side. In a pool where one unit of token0 is the dear one (the mirror price), it is the
    /// token0 half of the basket that a small deposit rounds away: one liquidity under the least accepted, the basket still
    /// holds over 1,000 of token1 and under 1,000 of token0, and it is refused all the same.
    function test_first_theSmallestAcceptedFirstDeposit_whereToken0IsTheDearCoin() public {
        _chainlinkAt(-ETH_USDC_TICK);
        _start(WIDTH);
        Store.Book memory b = hook.bookOf(id);
        uint160 ref = source.sqrtPriceX96();
        uint256 lo = 1001;
        uint256 hi = 1e15;
        while (lo < hi) {
            uint256 mid = (lo + hi) / 2;
            (uint256 h0, uint256 h1) = Range.amountsAt(ref, b.lower, b.upper, uint128(mid));
            if (h0 >= 1000 && h1 >= 1000) hi = mid;
            else lo = mid + 1;
        }
        (uint256 under0, uint256 under1) = Range.amountsAt(ref, b.lower, b.upper, uint128(lo - 1));
        assertLt(under0, 1000, "one under the least, token0 is the half that is short");
        assertGe(under1, 1000, "and token1 is not");
        vm.prank(stranger);
        // must never happen: a first deposit whose basket holds under 1,000 of token0 is taken
        vm.expectRevert(IMandate.BadFirstDeposit.selector);
        hook.join(key, lo - 1, MAX, MAX, stranger, block.timestamp);
        vm.prank(stranger);
        hook.join(key, lo, MAX, MAX, stranger, block.timestamp);
        b = hook.bookOf(id);
        assertGe(b.hold0, 1000);
        assertGe(b.hold1, 1000);
    }

    /// After an honest first deposit, a price that only falls is no gain: SETTLE UP mints the curator nothing.
    function test_first_afterAnHonestFirstDeposit_aPureFallPaysTheCuratorNothing() public {
        _start(WIDTH);
        _chainlinkAt(ETH_USDC_TICK + 300); // the empty pool drifted first
        _join(alice, DEPOSIT);
        uint256 shareId = uint256(PoolId.unwrap(id));
        _chainlinkAt(ETH_USDC_TICK + 300 - 500);
        hook.settle(key);
        assertEq(hook.bookOf(id).marks.unvested, 0, "no fee for a falling price");
        vm.warp(block.timestamp + 1 days);
        _chainlinkAt(ETH_USDC_TICK + 300 - 500);
        hook.settle(key);
        assertEq(hook.balanceOf(curator, shareId), 0, "the curator is minted no shares");
    }

    // ---- a later deposit is never aligned ----

    function test_later_aSecondJoinFarFromChainlink_isStillRefused() public {
        _start(WIDTH);
        _join(alice, DEPOSIT);
        Store.Book memory before = hook.bookOf(id);
        (uint160 spotBefore,) = _poolPrice();
        _chainlinkAt(ETH_USDC_TICK + 300);
        vm.prank(bob);
        vm.expectRevert(IMandate.PoolPriceOff.selector);
        hook.join(key, DEPOSIT, MAX, MAX, bob, block.timestamp);
        (uint160 spot,) = _poolPrice();
        assertEq(spot, spotBefore);
        assertEq(hook.bookOf(id).lower, before.lower);
    }

    function test_later_aSecondJoinNearChainlink_movesNeitherThePriceNorTheRange() public {
        _start(WIDTH);
        _join(alice, DEPOSIT);
        Store.Book memory before = hook.bookOf(id);
        (uint160 spotBefore,) = _poolPrice();
        _chainlinkAt(ETH_USDC_TICK + 50);
        _join(bob, DEPOSIT);
        (uint160 spot,) = _poolPrice();
        assertEq(spot, spotBefore, "a later deposit never trades the pool");
        assertEq(hook.bookOf(id).lower, before.lower, "nor moves the range");
        assertEq(_rangeLiquidity(), 2 * DEPOSIT);
    }

    // ---- native ETH ----

    function test_first_aNativeEthPool_afterDrift_opensAtChainlinksPrice_andRefundsTheRest() public {
        key = PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(address(token1)),
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: LIVE_SPACING,
            hooks: key.hooks
        });
        id = key.toId();
        vm.prank(curator);
        hook.open(key, _liveSettings(), WIDTH);
        int24 refTick = ETH_USDC_TICK + 300;
        _chainlinkAt(refTick);
        vm.deal(alice, 1e30);
        uint256 before = alice.balance;
        uint256 m = address(manager).balance;
        vm.prank(alice);
        (uint256 paid0, uint256 paid1) = hook.join{value: 1e30}(key, DEPOSIT, MAX, MAX, alice, block.timestamp);
        assertEq(before - alice.balance, paid0, "the rest of the ETH came back");
        assertEq(address(manager).balance - m, paid0);
        assertEq(address(hook).balance, 0, "the hook keeps no ETH");
        (uint160 spot,) = _poolPrice();
        assertEq(spot, source.sqrtPriceX96());
        assertEq(hook.bookOf(id).lower, refTick - WIDTH / 2);
        uint256 v0 = _worth(spot, paid0, 0);
        assertApproxEqRel(v0, (v0 + paid1) / 2, 0.01e18);
    }

    // ---- fuzz ----

    /// Any drift up to 2,000 ticks either way, any allowed width, any deposit: the first JOIN lands on Chainlink's
    /// price, the range is centred within one tick spacing, and the deposit is half and half by value (to 1%, plus
    /// the skew of at most one spacing that the tick grid itself forces when Chainlink's tick is off the grid).
    function testFuzz_first_landsOnChainlinksPrice_balanced(int256 drift, uint256 width, uint256 shares) public {
        drift = bound(drift, -2000, 2000);
        width = bound(width, 60, 600) * 10; // 600 to 6,000, on the grid
        shares = bound(shares, 1e14, 1e24);
        _start(int24(int256(width)));
        int24 refTick = ETH_USDC_TICK + int24(drift);
        _chainlinkAt(refTick);
        (uint256 paid0, uint256 paid1) = _join(alice, shares);

        (uint160 spot,) = _poolPrice();
        assertEq(spot, source.sqrtPriceX96(), "on Chainlink's price");
        Store.Book memory b = hook.bookOf(id);
        assertEq(int256(b.upper) - b.lower, int256(width));
        int256 centre = int256(b.lower) + int256(width) / 2;
        assertLe(centre, refTick);
        assertGt(centre, int256(refTick) - LIVE_SPACING);
        assertGe(b.hold0, 1000);
        assertGe(b.hold1, 1000);
        uint256 v0 = _worth(spot, paid0, 0);
        uint256 total = v0 + paid1;
        uint256 tolerance = 0.01e18 + 2 * uint256(int256(LIVE_SPACING)) * 1e18 / width;
        assertApproxEqRel(v0, total / 2, tolerance, "balanced");
        assertEq(_rangeLiquidity(), shares, "all of it in the range");
    }
}
