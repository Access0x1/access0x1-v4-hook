// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {PoolMath} from "../src/libraries/PoolMath.sol";
import {Review2Base} from "./Mandate.review2.t.sol";

/// Fix round S13 (plan 16, part I): the third cold read's one medium finding (M1, decision D15: the one-coin measure is
/// taken at CHAINLINK's price, never the pool's), a test for each of the four changed lines no test held, and a test
/// settling each of the three suspicions. Every test drives the hook only from the outside: OPEN, JOIN, steer, place,
/// park, SETTLE UP, the book's view and swaps through v4's own test routers.
abstract contract Review3Base is Review2Base {
    using PoolIdLibrary for PoolKey;

    /// The first swap of a new block: one unit down, its limit one step below the pool's price (the reviewer's nudge).
    function _nudgeDown() internal {
        vm.roll(block.number + 1);
        (uint160 p,) = _poolPrice();
        vm.prank(swapper);
        router.swap(key, SwapParams({zeroForOne: true, amountSpecified: -1, sqrtPriceLimitX96: p - 1}), _plain(), "");
    }

    /// The providers' coin is in the range: it holds liquidity, and what stays idle is at most one grid step's worth of
    /// the range, both valued at CHAINLINK's price (D15), plus v4's rounding.
    function _assertHeld(string memory where) internal view {
        Store.Book memory b = hook.bookOf(id);
        uint160 r = source.sqrtPriceX96();
        assertGt(_rangeLiquidity(), 0, string.concat(where, ": no range"));
        // MUST NEVER HAPPEN: after a stranger's free push the providers' value sits idle, out of the range
        assertLe(
            _value(r, b.idle0, b.idle1),
            _step(r, key.tickSpacing) + _rounding(r),
            string.concat(where, ": more than a grid step's worth idle at Chainlink's price")
        );
    }

    /// The promise of D15 after a push: the next block's first swap places the real coin in the range, none of the 10
    /// blocks after it is skipped with PoolPriceOff, and (when `steer`) a signed width is not refused.
    function _promise(string memory where, bool steer) internal {
        vm.recordLogs();
        _nudgeDown();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        // MUST NEVER HAPPEN: a stranger's push (and dust) stops the rule
        assertFalse(_skippedWith(logs, IMandate.PoolPriceOff.selector), string.concat(where, ": the next block was skipped"));
        _assertHeld(where);
        uint256 skipped;
        for (uint256 i; i < 10; ++i) {
            vm.recordLogs();
            _nudgeDown();
            if (_skippedWith(vm.getRecordedLogs(), IMandate.PoolPriceOff.selector)) ++skipped;
        }
        // MUST NEVER HAPPEN: a later block is skipped with PoolPriceOff (review 3: 10 of 10)
        assertEq(skipped, 0, string.concat(where, ": later blocks skipped with PoolPriceOff"));
        _assertHeld(string.concat(where, ", 10 blocks on"));
        if (!steer) return;
        vm.roll(block.number + 1);
        (bool ok,) = _steer(stranger, 1800);
        // MUST NEVER HAPPEN: the curator's signed width is refused because of the stranger's push or dust
        assertTrue(ok, string.concat(where, ": the curator's steer was refused"));
        _assertHeld(string.concat(where, ", after the steer"));
    }

    /// The reviewer's scenario: a join of 1e18, `churn` round trips of fees (two), Chainlink jumps `sign` x 2,000 ticks,
    /// the market follows; a stranger moves the empty price on, away from the range, to `sign` x `pushTo` for nothing,
    /// and leaves a dust limit order at `sign` x 2,400 when `dust`.
    function _pushed(int24 sign, uint256 churn, int24 pushTo, bool dust) internal {
        _open();
        _join(alice, 1e18);
        if (churn != 0) _churn(swapper, churn, 2);
        _chainlinkAt(2000 * sign);
        vm.roll(block.number + 1);
        _arbitrage(swapper);
        vm.startPrank(stranger);
        router.swap(
            key,
            SwapParams({zeroForOne: sign < 0, amountSpecified: -1, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(pushTo * sign)}),
            _plain(),
            ""
        );
        if (dust) hook.place(key, 2400 * sign, sign < 0, 1e6);
        vm.stopPrank();
    }
}

/// ---------------------------------------------------------------- M1, D15: the measure is taken at Chainlink's price.
contract MandateReview3MeasureTest is Review3Base {
    using PoolIdLibrary for PoolKey;

    /// M1(a): pushed to 150,000 against Chainlink's 2,000. On the S12 tree the trace of token0 (the churn's fees) counted
    /// as the larger coin, the range went to 150,060..151,260 and 60,103,627,127,834,639 of token1 (all of it) sat idle.
    function test_D15_M1a_aPushTo150000_againstChainlinkAt2000_leavesTheToken1InTheRange() public {
        _pushed(1, 1e15, 150_000, false);
        _promise("push 150000", true);
        // the range is on token1's side of Chainlink's price, not at the pushed price
        assertLe(hook.bookOf(id).upper, 2000, "the range follows the pushed price");
    }

    /// M1(a) mirrored: pushed to -150,000 against Chainlink's -2,000 (review: all 60,103,615,139,652,216 token0 idle).
    function test_D15_M1a_mirror_aPushToMinus150000_againstChainlinkAtMinus2000_leavesTheToken0InTheRange() public {
        _pushed(-1, 1e15, 150_000, false);
        _promise("push -150000", true);
        assertGt(hook.bookOf(id).lower, -2000, "the range follows the pushed price");
    }

    /// M1(b): in a band of pushes the pool counted as two coins again and the dust order froze it (10 of 10 skipped).
    function test_D15_M1b_churn1e15_pushTo100000_withADustOrder_isNotFrozen() public {
        _pushed(1, 1e15, 100_000, true);
        _promise("churn 1e15, push 100000, dust", true);
    }

    function test_D15_M1b_churn3e15_pushTo100000_withADustOrder_isNotFrozen() public {
        _pushed(1, 3e15, 100_000, true);
        _promise("churn 3e15, push 100000, dust", true);
    }

    function test_D15_M1b_churn1e16_pushTo70000_withADustOrder_isNotFrozen() public {
        _pushed(1, 1e16, 70_000, true);
        _promise("churn 1e16, push 70000, dust", true);
    }

    /// Both halves of M1 at once, beyond the reviewer's band: pushed to 150,000 with the dust order in the way. A measure
    /// taken at the pool's price makes the trace worth more than a step there, so the pool would count as two coins and
    /// its reset would meet the dust; a larger coin picked at the pool's price parks the range at the pushed price.
    function test_D15_M1_pushTo150000_withADustOrder_isNeitherFrozenNorParked() public {
        _pushed(1, 1e15, 150_000, true);
        _promise("push 150000, dust", true);
    }

    /// FUZZ: a push from Chainlink's price to anywhere up to the usable tick bound, both ways (`up` mirrors the whole
    /// case; `across` pushes back toward the range and through it, which the stranger pays for), the churn's fees from
    /// nothing to 1e16 round trips, a dust order in the way or not, and two price levels: the reviewer's (same
    /// decimals) and the fixture's own pair of an 18-decimal and a 6-decimal token at equal worth (tick about
    /// +-276,300). The promise: the next block's first swap leaves at most one grid step's worth idle at Chainlink's
    /// price, no later block is skipped with PoolPriceOff, and a pushed-away pool takes a signed width.
    function testFuzz_D15_aStrangersPushNeverLeavesTheProvidersCoinIdle(
        bool up,
        bool across,
        bool decimals,
        bool dust,
        uint256 pushSeed,
        uint256 churnSeed
    ) public {
        int24 ref = _fuzzPool(up, decimals, churnSeed);
        int24 target = _fuzzPush(up, across, ref, pushSeed);
        int24 at = ref + (up ? int24(400) : int24(-400)); // a grid tick: the base and 2,400 are multiples of the spacing
        if (dust && !across && (up ? target >= at + SPACING : target < at)) {
            vm.prank(stranger);
            hook.place(key, at, !up, 1e6);
        }
        _promise("fuzz", !across);
    }

    /// The pool at the fuzz's price level, joined, churned, Chainlink 2,000 ticks on and the market following: its tick.
    function _fuzzPool(bool up, bool decimals, uint256 churnSeed) internal returns (int24 ref) {
        int24 base;
        if (decimals) {
            base = token1.decimals() > token0.decimals() ? int24(276_300) : int24(-276_300);
            source.set(TickMath.getSqrtPriceAtTick(base), block.timestamp);
        }
        _open();
        _join(alice, 1e18);
        // the same churn relative to the pool at either price level: token0 amounts scale with 1 / sqrt(price)
        // (under 1e12 at par it is skipped: at the lower level its token1 leg would round to nothing)
        uint256 c = bound(churnSeed, 0, 1e16);
        if (c >= 1e12) _churn(swapper, FullMath.mulDiv(c, Q96, TickMath.getSqrtPriceAtTick(base)), 2);
        ref = base + (up ? int24(2000) : int24(-2000));
        _chainlinkAt(ref);
        vm.roll(block.number + 1);
        _arbitrage(swapper);
    }

    /// The stranger's push from Chainlink's tick: away from the range (free), or back toward it and through it (paid).
    function _fuzzPush(bool up, bool across, int24 ref, uint256 pushSeed) internal returns (int24 target) {
        int24 low = TickMath.minUsableTick(SPACING);
        int24 high = TickMath.maxUsableTick(SPACING);
        bool higher = up != across; // the push goes up the ticks
        uint256 room = uint256(int256(higher ? high - ref : ref - low));
        int24 push = int24(int256(bound(pushSeed, 0, room)));
        target = higher ? ref + push : ref - push;
        if (push == 0) return target;
        vm.prank(stranger);
        router.swap(
            key,
            SwapParams({
                zeroForOne: !higher, amountSpecified: across ? -1e30 : -1, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(target)
            }),
            _plain(),
            ""
        );
    }
}

/// ---------------------------------------------------------------- the four changed lines no test held
contract MandateReview3LinesTest is Review3Base {
    using PoolIdLibrary for PoolKey;

    uint24 constant BASE = 500;
    uint24 constant MOVE_SLOPE = 30;

    function _feeIn(Vm.Log[] memory logs) internal view returns (uint24 fee) {
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(manager) && logs[i].topics[0] == SWAP_EVENT) {
                (,,,,, fee) = abi.decode(logs[i].data, (int128, int128, uint160, uint128, int24, uint24));
            }
        }
    }

    /// Swapping._curve, `book.moveBlock > block.number`: a chain whose block number goes back (a renumbered chain) while
    /// a move is owed. The move is forgotten and the swap goes on at the base fee.
    function test_line_curve_aBlockNumberThatGoesBack_forgetsTheMove_andTheSwapGoesOn() public {
        key = _keyWith(LPFeeLibrary.DYNAMIC_FEE_FLAG, SPACING);
        id = key.toId();
        Store.Settings memory s = _settings();
        (s.feeBase, s.feeCap, s.gapSlope, s.moveSlope, s.flow) = (BASE, 10_000, 10, MOVE_SLOPE, 1);
        _openPool(key, s, 1200);
        _join(alice, 1e21);
        vm.roll(100);
        _swap(swapper, true, 1e9);
        vm.roll(102);
        _chainlinkAt(50);
        vm.recordLogs();
        _swap(stranger, false, 1000); // the move is seen and owed from block 102
        assertEq(_feeIn(vm.getRecordedLogs()), BASE + 50 * MOVE_SLOPE, "control: the move is charged");
        vm.roll(99); // the chain's block number goes back below the block the move was seen in
        vm.recordLogs();
        // MUST NEVER HAPPEN: a swap is refused because the block number went back (an underflow in the fee)
        _swap(swapper, false, 1e15);
        assertEq(_feeIn(vm.getRecordedLogs()), BASE, "a move seen in a later-numbered block was still charged");
    }

    /// The pool's token1, the market past the range, and then Chainlink's price goes stale.
    function _oneCoinThenStale() internal {
        _open();
        _join(alice, 1e18);
        _chainlinkAt(2000);
        vm.roll(block.number + 1);
        _arbitrage(swapper);
        vm.warp(block.timestamp + 3601); // maxAge is an hour
    }

    /// Curation._due, `live == false`: with a stale price the one-coin test is not asked; the rule falls to the two-coin
    /// test, which needs the price for a floating pool, so the move is skipped with NoPrice and the swap goes on.
    function test_line_due_aStalePrice_skipsTheOneCoinTest_withNoPrice() public {
        _oneCoinThenStale();
        Store.Book memory before = hook.bookOf(id);
        vm.recordLogs();
        _nudgeUp(); // the swap goes on
        Vm.Log[] memory logs = vm.getRecordedLogs();
        // MUST NEVER HAPPEN: a range is placed by a stale price, or the rule fails for another reason than NoPrice
        assertEq(_countMoved(logs), 0, "a range was placed by a stale price");
        assertTrue(_skippedWith(logs, IMandate.NoPrice.selector), "not skipped with NoPrice");
        assertEq(hook.bookOf(id).lower, before.lower);
    }

    /// Opening.align, `lower == book.lower`: the first deposit into a range already centred on Chainlink's tick leaves
    /// the range unwritten and unsaid (no Moved event, the same ticks).
    function test_line_align_aRangeAlreadyCentred_isNotMoved_norSaidToMove() public {
        _open();
        Store.Book memory before = hook.bookOf(id);
        vm.recordLogs();
        _join(alice, 1e18);
        // MUST NEVER HAPPEN: the first deposit says the range moved when it did not
        assertEq(_countMoved(vm.getRecordedLogs()), 0, "a centred range was said to move");
        assertEq(hook.bookOf(id).lower, before.lower);
        assertEq(hook.bookOf(id).upper, before.upper);
    }

    /// Compass._side, `start >= low`: the pool holds token1 with a trace of token0 (the churn's fees) and Chainlink
    /// answers a price just above the lowest usable tick, so token1's side would start below it. The move is skipped
    /// with OutOfBounds, the range stays where it was and the swap goes on.
    function test_line_side_aPlacementBelowTheLowestUsableTick_isSkippedWithOutOfBounds() public {
        _open();
        _join(alice, 1e18);
        _churn(swapper, 1e15, 2);
        _chainlinkAt(2000);
        vm.roll(block.number + 1);
        _arbitrage(swapper);
        _chainlinkAt(TickMath.minUsableTick(SPACING) + 10);
        Store.Book memory before = hook.bookOf(id);
        vm.recordLogs();
        _nudgeUp();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        // MUST NEVER HAPPEN: a range is placed, or tried, below the ticks v4 allows
        assertEq(_countMoved(logs), 0, "a range was placed past the usable ticks");
        assertTrue(_skippedWith(logs, IMandate.OutOfBounds.selector), "skipped for another reason");
        assertEq(hook.bookOf(id).lower, before.lower);
        assertEq(hook.bookOf(id).upper, before.upper);
    }
}

/// ---------------------------------------------------------------- the three suspicions
contract MandateReview3SuspicionsTest is Review3Base {
    using PoolIdLibrary for PoolKey;

    function _curatorFeeIn(Vm.Log[] memory logs) internal view returns (uint256 minted) {
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(hook) && logs[i].topics[0] == IMandate.CuratorFee.selector) {
                (uint256 shares,) = abi.decode(logs[i].data, (uint256, uint256));
                minted += shares;
            }
        }
    }

    /// (i) Range liquidity the hook holds before the FIRST deposit, exactly where the first deposit centres the range: a
    /// waiting order's fee (idle with no shares) is placed by the rule to 780..1,980, then Chainlink moves to 1,380, whose
    /// centred range is that same 780..1,980, and the market follows into it in the same block. The first holder's value
    /// ratio must start at exactly one, and SETTLE UP must pay the curator nothing on value nobody earned.
    function test_suspicion1_liquidityHeldBeforeTheFirstDeposit_atTheCentre_isCounted_andPaysNoCuratorFee() public {
        _open();
        vm.prank(bob);
        hook.park(key, false, 1e18, 0, 0); // bob waits to sell token1
        vm.roll(block.number + 1);
        _swap(swapper, true, 1e15); // filled by bob's wait: its half fee is idle in a pool with no shares
        assertGt(hook.bookOf(id).idle1 + hook.bookOf(id).idle0, 0, "control: a fee is idle");
        vm.prank(stranger);
        router.swap(
            key, SwapParams({zeroForOne: false, amountSpecified: -1, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(3000)}), _plain(), ""
        );
        _chainlinkAt(2000);
        vm.recordLogs();
        _nudgeUp();
        assertEq(_countMoved(vm.getRecordedLogs()), 1, "control: the rule placed the idle fee");
        Store.Book memory placed = hook.bookOf(id);
        int24 centreRef = placed.lower + 600; // Compass.centre(centreRef, 1200) is exactly the placed range
        _chainlinkAt(centreRef);
        _arbitrage(swapper); // same block: the rule is not asked again
        uint128 gift = _rangeLiquidity();
        assertGt(gift, 0, "control: the range holds liquidity before anyone joined");
        (, int24 tick) = _poolPrice();
        assertEq(tick, centreRef, "control: the market is at Chainlink's price");

        _join(alice, 1e18);
        assertEq(hook.bookOf(id).lower, placed.lower, "control: the first deposit's range is the placed one");
        uint256 ratio = _ratio();
        emit log_named_uint("S1 liquidity held before the first deposit", gift);
        emit log_named_uint("S1 value ratio after the first deposit", ratio);
        // MUST NEVER HAPPEN: the first holder's ratio starts above one (Money._first: "the ratio starts at exactly one")
        assertEq(ratio, 1e18, "the first holder's ratio starts above one");
        vm.recordLogs();
        hook.settle(key);
        uint256 fee = _curatorFeeIn(vm.getRecordedLogs());
        emit log_named_uint("S1 curator fee minted by SETTLE UP (shares)", fee);
        // MUST NEVER HAPPEN: a curator fee is paid on value no curation earned (D14: what was there before is the shares')
        assertEq(fee, 0, "a curator fee was paid on liquidity held before the first deposit");
    }

    /// (ii) Compass.side reverts OutOfBounds near the tick bounds while the smaller coin is EXACTLY zero: every block's
    /// rule is skipped with OutOfBounds and every swap goes on; the pool is not stuck for good: once Chainlink's price
    /// leaves the edge, the next block places the range.
    function test_suspicion2_aOneCoinPoolAtTheTickBound_isSkippedEachBlock_theSwapsGoOn_andItMovesWhenThePriceReturns()
        public
    {
        _open();
        _join(alice, 1e18); // no churn: no trace of token0
        _chainlinkAt(2000);
        vm.roll(block.number + 1);
        _arbitrage(swapper);
        _chainlinkAt(TickMath.minUsableTick(SPACING) + 10);
        Store.Book memory before = hook.bookOf(id);
        for (uint256 i; i < 5; ++i) {
            vm.recordLogs();
            _nudgeUp(); // MUST NEVER HAPPEN: this swap is refused (it would revert the test)
            Vm.Log[] memory logs = vm.getRecordedLogs();
            assertTrue(_skippedWith(logs, IMandate.OutOfBounds.selector), "not skipped with OutOfBounds");
            assertEq(_countMoved(logs), 0);
        }
        assertEq(hook.bookOf(id).lower, before.lower);
        assertEq(hook.bookOf(id).idle0, before.idle0, "the smaller coin is not exactly zero");
        _chainlinkAt(2000);
        vm.recordLogs();
        _nudgeUp();
        // MUST NEVER HAPPEN: the pool stays unplaced for good once Chainlink's price is off the edge
        assertEq(_countMoved(vm.getRecordedLogs()), 1, "the pool is stuck after the price came back");
        _assertOneSide(true, _tickNow(), 2000, "after the price came back");
    }

    function _tickNow() internal view returns (int24 tick) {
        (, tick) = _poolPrice();
    }

    /// (iii) PoolMath.valueOf cannot overflow for amounts under 2^128 raw units at any price v4 allows: the first product
    /// is under 2^192, the result at most a0 x MAX_SQRT_PRICE^2 / 2^192 < 0.99993 x 2^256, and amount1 < 2^128 fits the
    /// rest. A coin over 2^128 raw units (3.4e38) is more than any real token's supply.
    function testFuzz_suspicion3_valueOf_neverOverflows_underTwoTo128(uint256 a0, uint256 a1, uint256 p) public pure {
        a0 = bound(a0, 0, type(uint128).max);
        a1 = bound(a1, 0, type(uint128).max);
        p = bound(p, TickMath.MIN_SQRT_PRICE, TickMath.MAX_SQRT_PRICE - 1);
        // MUST NEVER HAPPEN: valueOf reverts (it would stop the measure, the ratio and every SETTLE UP)
        uint256 v = PoolMath.valueOf(a0, a1, uint160(p));
        assertGe(v, a1);
    }

    function test_suspicion3_valueOf_atTheEdges() public pure {
        uint256 m = type(uint128).max;
        uint256 v = PoolMath.valueOf(m, m, TickMath.MAX_SQRT_PRICE - 1);
        assertGt(v, m);
        assertGe(PoolMath.valueOf(m, m, TickMath.MIN_SQRT_PRICE), m);
    }
}
