// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {FeeBook} from "../src/libraries/FeeBook.sol";

contract FeeBookTest is Test {
    uint256 constant ONE = 1e18;
    uint256 constant SUPPLY = 2000e18;
    uint256 constant CAP = 2000; // 20%
    uint256 constant VEST = 30 days;
    uint256 constant T0 = 1_800_000_000;

    function _afterOneFee() internal pure returns (FeeBook.Marks memory m, uint256 minted) {
        m = FeeBook.fresh();
        (,, minted) = FeeBook.settle(m, 1.05e18, SUPPLY, CAP, T0, VEST);
    }

    function test_fresh_startsAtARatioOfOne() public pure {
        FeeBook.Marks memory m = FeeBook.fresh();
        assertEq(m.hwm, ONE);
        assertEq(m.clawBase, ONE);
        assertEq(m.clawTop, ONE);
        assertEq(m.unvested, 0);
    }

    /// Worked example: 2,000 shares, cap 20%, ratio 1.00 -> 1.05 mints about 19.05 shares.
    function test_fee_theStoryOf02Section6() public pure {
        (FeeBook.Marks memory m, uint256 minted) = _afterOneFee();
        assertEq(minted, 19047619047619047619); // floor(2000e18 * 0.2 * 0.05 / 1.05)
        assertEq(m.hwm, 1.05e18);
        assertEq(m.unvested, minted);
        assertEq(m.clawBase, ONE);
        assertEq(m.clawTop, 1.05e18);
        assertEq(m.vestEnd, T0 + VEST);
    }

    function test_fee_noneAtOrBelowTheMark() public pure {
        FeeBook.Marks memory m = FeeBook.fresh();
        (uint256 b, uint256 r, uint256 minted) = FeeBook.settle(m, ONE, SUPPLY, CAP, T0, VEST);
        assertEq(b + r + minted, 0);
        (b, r, minted) = FeeBook.settle(m, 0.9e18, SUPPLY, CAP, T0, VEST);
        assertEq(b + r + minted, 0);
        assertEq(m.hwm, ONE); // the mark never falls
    }

    function test_fee_aSecondSettleAtTheSameRatioMintsNothing() public pure {
        (FeeBook.Marks memory m,) = _afterOneFee();
        (uint256 b, uint256 r, uint256 minted) = FeeBook.settle(m, 1.05e18, SUPPLY, CAP, T0, VEST);
        assertEq(b + r + minted, 0);
    }

    /// A gain too small to mint one share still raises the mark: dust is forgiven, never saved up.
    function test_fee_aDustGainRaisesTheMarkAndMintsNothing() public pure {
        FeeBook.Marks memory m = FeeBook.fresh();
        (,, uint256 minted) = FeeBook.settle(m, ONE + 1, 1000, CAP, T0, VEST);
        assertEq(minted, 0);
        assertEq(m.hwm, ONE + 1);
        assertEq(m.vestEnd, 0);
    }

    /// Worked example: the ratio falls from 1.05 to 1.02 and 60% of the unreleased fee is burned.
    function test_clawback_theStoryOf02Section6() public pure {
        (FeeBook.Marks memory m, uint256 minted) = _afterOneFee();
        (uint256 burned, uint256 released,) = FeeBook.settle(m, 1.02e18, SUPPLY + minted, CAP, T0, VEST);
        assertEq(released, 0);
        assertEq(burned, 11428571428571428572); // ceil(minted * 0.03 / 0.05)
        assertEq(m.unvested, minted - burned);
        assertEq(m.hwm, 1.05e18); // the mark stays: no second fee for the same gain
        assertEq(m.clawTop, 1.02e18);
    }

    function test_clawback_theSameDipIsNeverChargedTwice() public pure {
        (FeeBook.Marks memory m,) = _afterOneFee();
        FeeBook.clawback(m, 1.02e18);
        assertEq(FeeBook.clawback(m, 1.02e18), 0);
        assertEq(FeeBook.clawback(m, 1.04e18), 0);
    }

    function test_clawback_allOfItAtOrBelowTheBottom() public pure {
        (FeeBook.Marks memory m, uint256 minted) = _afterOneFee();
        assertEq(FeeBook.clawback(m, ONE), minted);
        assertEq(m.unvested, 0);
        (m, minted) = _afterOneFee();
        assertEq(FeeBook.clawback(m, 0.5e18), minted);
    }

    /// The counterexample a fuzz seed found (unvested 150,000, bottom = top = ratio = 1e27): a window of no
    /// height. A ratio exactly on it has not fallen below where the fee was earned, so nothing is burned;
    /// one unit below it, everything is.
    function test_clawback_aWindowOfNoHeight_burnsNothingOnIt_andEverythingBelowIt() public pure {
        FeeBook.Marks memory m = FeeBook.Marks(1e27, 1e27, 1e27, 150_000, 0, 0);
        assertEq(FeeBook.clawback(m, 1e27), 0);
        assertEq(m.unvested, 150_000);
        assertEq(FeeBook.clawback(m, 1e27 - 1), 150_000);
        assertEq(m.unvested, 0);
    }

    function test_clawback_noneAtOrAboveTheTop() public pure {
        (FeeBook.Marks memory m,) = _afterOneFee();
        assertEq(FeeBook.clawback(m, 1.05e18), 0);
        assertEq(FeeBook.clawback(m, 2e18), 0);
    }

    function test_vest_isLinearAndEndsAtTheEnd() public pure {
        (FeeBook.Marks memory m, uint256 minted) = _afterOneFee();
        assertEq(FeeBook.vest(m, T0), 0);
        uint256 half = FeeBook.vest(m, T0 + VEST / 2);
        assertEq(half, minted / 2);
        assertEq(FeeBook.vest(m, T0 + VEST / 2), 0); // the same second pays nothing more
        uint256 rest = FeeBook.vest(m, T0 + VEST + 1);
        assertEq(half + rest, minted);
        assertEq(m.unvested, 0);
    }

    /// What has vested is the curator's: a later fall only burns what is still unreleased.
    function test_clawback_neverTouchesWhatHasVested() public pure {
        (FeeBook.Marks memory m, uint256 minted) = _afterOneFee();
        (uint256 burned, uint256 released,) = FeeBook.settle(m, ONE, SUPPLY + minted, CAP, T0 + VEST / 2, VEST);
        // the order is clawback first, so a fall at the same moment burns everything unreleased
        assertEq(burned, minted);
        assertEq(released, 0);
        (m, minted) = _afterOneFee();
        released = FeeBook.vest(m, T0 + VEST / 2);
        burned = FeeBook.clawback(m, ONE);
        assertEq(burned, minted - released);
    }

    /// Pass 1's finding: with two unreleased fees a dip back to the level of the first must burn no more
    /// than about the second. The window keeps the base of the oldest unreleased fee.
    function test_clawback_aDipToTheFirstFeesLevelBurnsNoMoreThanTheSecondFee() public pure {
        FeeBook.Marks memory m = FeeBook.fresh();
        (,, uint256 first) = FeeBook.settle(m, 1.2e18, SUPPLY, CAP, T0, VEST);
        (,, uint256 second) = FeeBook.settle(m, 1.2001e18, SUPPLY + first, CAP, T0, VEST);
        assertGt(second, 0);
        assertEq(m.clawBase, ONE); // the second fee did not move the bottom
        uint256 burned = FeeBook.clawback(m, 1.2e18);
        assertLe(burned, second);
        assertGt(burned, 0);
    }

    function test_fee_afterEverythingVestedOpensAFreshWindow() public pure {
        (FeeBook.Marks memory m,) = _afterOneFee();
        FeeBook.vest(m, T0 + VEST);
        assertEq(m.unvested, 0);
        FeeBook.settle(m, 1.10e18, SUPPLY, CAP, T0 + VEST, VEST);
        assertEq(m.clawBase, 1.05e18);
        assertEq(m.clawTop, 1.10e18);
    }

    /// A new fee restarts the clock for everything unreleased: older fee vests slower, never faster.
    function test_fee_aNewFeeRestartsVesting() public pure {
        (FeeBook.Marks memory m,) = _afterOneFee();
        FeeBook.settle(m, 1.10e18, SUPPLY, CAP, T0 + VEST / 2, VEST);
        assertEq(m.vestLast, T0 + VEST / 2);
        assertEq(m.vestEnd, T0 + VEST / 2 + VEST);
    }

    /// The promise "the fee is never above the cap": the minted shares are worth at most cap x gain.
    function testFuzz_fee_isNeverAboveTheCapOfTheGain(uint256 supply, uint256 mark, uint256 ratio, uint256 cap)
        public
        pure
    {
        supply = bound(supply, 0, 1e36);
        mark = bound(mark, ONE, 1e27);
        ratio = bound(ratio, mark, 1e27);
        cap = bound(cap, 0, FeeBook.MAX_FEE_BPS);
        FeeBook.Marks memory m = FeeBook.fresh();
        m.hwm = mark;
        uint256 minted = FeeBook.fee(m, ratio, supply, cap, T0, VEST);
        // minted / (supply + minted) <= cap/BPS x (ratio - mark) / ratio
        assertLe(minted * FeeBook.BPS * ratio, (supply + minted) * cap * (ratio - mark));
        assertEq(m.hwm, ratio);
        if (ratio == mark || cap == 0) assertEq(minted, 0);
    }

    function testFuzz_clawback_isBoundedAndMonotone(uint256 unvested, uint256 base, uint256 top, uint256 r1, uint256 r2)
        public
        pure
    {
        unvested = bound(unvested, 0, 1e36);
        base = bound(base, ONE, 1e27);
        top = bound(top, base, 1e27);
        r1 = bound(r1, 0, 2e27);
        r2 = bound(r2, 0, r1);
        FeeBook.Marks memory a = FeeBook.Marks(top, base, top, unvested, 0, 0);
        FeeBook.Marks memory b = FeeBook.Marks(top, base, top, unvested, 0, 0);
        uint256 high = FeeBook.clawback(a, r1);
        uint256 low = FeeBook.clawback(b, r2);
        assertLe(high, unvested);
        assertLe(high, low); // a deeper fall never burns less
        if (r1 >= top) assertEq(high, 0);
        // "all at or below the bottom" needs a fall: a window of no height (top == bottom) with the ratio
        // exactly on it has not fallen, and "none at or above the top" decides
        if (r2 <= base && r2 < top) assertEq(low, unvested);
        // falling in two steps burns what one fall burns, give or take one share of rounding (never less)
        uint256 second = FeeBook.clawback(a, r2);
        assertGe(high + second, low);
        assertLe(high + second, low + 1);
    }

    function testFuzz_vest_neverPaysFasterThanTheSchedule(uint256 unvested, uint32 period, uint32 t1, uint32 t2)
        public
        pure
    {
        unvested = bound(unvested, 0, 1e36);
        period = uint32(bound(period, 1, 3650 days));
        FeeBook.Marks memory m = FeeBook.Marks(ONE, ONE, ONE, unvested, uint64(T0), uint64(T0 + period));
        uint256 first = FeeBook.vest(m, T0 + t1);
        uint256 elapsed = t1 < period ? t1 : period;
        assertLe(first * period, unvested * elapsed);
        uint256 secondPart = FeeBook.vest(m, T0 + uint256(t1) + t2);
        assertLe(first + secondPart, unvested);
        elapsed = uint256(t1) + t2 < period ? uint256(t1) + t2 : period;
        assertLe((first + secondPart) * period, unvested * elapsed);
        if (uint256(t1) + t2 >= period) assertEq(first + secondPart, unvested);
    }

    /// Over any sequence of settles: every fee share minted is released, burned or still unreleased,
    /// the mark never falls, and the window stays ordered.
    function testFuzz_settle_conservesFeeSharesOverAnySequence(uint256[8] memory ratios, uint32[8] memory waits)
        public
        pure
    {
        FeeBook.Marks memory m = FeeBook.fresh();
        uint256 supply = SUPPLY;
        uint256 time = T0;
        uint256 mintedSum;
        uint256 releasedSum;
        uint256 burnedSum;
        for (uint256 i; i < 8; ++i) {
            uint256 ratio = bound(ratios[i], 0.5e18, 3e18);
            time += bound(waits[i], 0, 60 days);
            uint256 markBefore = m.hwm;
            (uint256 burned, uint256 released, uint256 minted) = FeeBook.settle(m, ratio, supply, CAP, time, VEST);
            supply = supply - burned + minted;
            mintedSum += minted;
            releasedSum += released;
            burnedSum += burned;
            assertGe(m.hwm, markBefore);
            assertLe(m.clawBase, m.clawTop);
            assertLe(m.clawTop, m.hwm);
            if (ratio <= markBefore) assertEq(minted, 0);
            assertEq(mintedSum, releasedSum + burnedSum + m.unvested);
        }
    }
}
