// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console} from "forge-std/console.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {Sizes} from "./utils/Sizes.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {Range} from "../src/libraries/Range.sol";

/// The size edges the three readers named that the matrix does not already reach, each its own test, named for what it
/// proves. Numbers a page needs are printed (-vv).
contract MandateSizesEdgesTest is Sizes {
    function setUp() public override {
        super.setUp();
    }

    // ------------------------------------------------------------------ the first deposit

    function test_firstDeposit_refusesDustAndTheUint128Edge_byName_andLocksAThousand() public {
        _setUpKind(0);
        uint256 m = _minFirst();
        console.log("least first deposit (shares) on ETH18/USDC6 at 3000, width 1200:", m);
        uint256[4] memory bad = [uint256(1000), 1001, m - 1, uint256(type(uint128).max) + 1];
        for (uint256 i; i < bad.length; ++i) {
            vm.prank(alice);
            vm.expectRevert(IMandate.BadFirstDeposit.selector);
            hook.join(key, bad[i], type(uint256).max, type(uint256).max, alice, block.timestamp);
        }
        // above the capacity: refused by name, nothing moves
        vm.prank(alice);
        vm.expectRevert(IMandate.OverCapacity.selector);
        hook.join(key, CAPACITY + 1, type(uint256).max, type(uint256).max, alice, block.timestamp);
        _join(alice, m);
        assertEq(_shares(alice), m - 1000);
        assertEq(_shares(address(0)), 1000);
    }

    /// A first deposit far above v4's per-tick limit on a pool opened with the largest capacity a uint128 allows: v4
    /// refuses it, not the hook (the live pools' capacity of 1e30 refuses it by name long before).
    function test_firstDeposit_aboveV4sPerTickLimit_isRefusedByV4_onAPoolWithoutACapacity() public {
        _setUpKindCap(2, type(uint128).max);
        vm.prank(alice);
        try hook.join(key, 1e34, type(uint256).max, type(uint256).max, alice, block.timestamp) {
            fail("a deposit past v4's per-tick limit went through");
        } catch (bytes memory why) {
            console.log("1e34 shares first deposit refused with selector:");
            console.logBytes4(bytes4(why));
            assertFalse(_named(why), "expected v4's own refusal");
        }
        assertEq(_supply(), 0);
    }

    // ------------------------------------------------------------------ capacity

    /// The curator's fee shares are minted with no capacity check: a pool filled to its capacity can sit above it,
    /// so every join is refused by name until someone leaves; exits are never blocked.
    function test_capacity_aFeeCanPushSupplyOverIt_joinsWaitByName_exitsWork() public {
        _setUpKindCap(2, 1e9);
        _join(alice, 1e9);
        assertEq(_supply(), 1e9);
        _feesInBothCoins(1e8); // the range earns: the ratio rises
        vm.roll(block.number + 1);
        _settleNow();
        uint256 supply = _supply();
        console.log("capacity 1e9, supply after the curator's fee:", supply);
        assertGt(supply, 1e9, "the fee did not push supply over the capacity");
        vm.prank(bob);
        vm.expectRevert(IMandate.OverCapacity.selector);
        hook.join(key, 1, type(uint256).max, type(uint256).max, bob, block.timestamp);
        _exitChecked(alice, _shares(alice) / 2);
        _join(bob, 1); // room again after an exit
    }

    // ------------------------------------------------------------------ the pool drained to its locked shares

    /// Reader 3's derived case, run: on an ETH/USDC-like pool every provider leaves, the 1,000 locked shares stay, and
    /// the hold basket's USDC side rounds to 0. Then a new provider joins and Chainlink moves. Compare the curator's fee
    /// with the same steps on a pool that was never drained.
    function test_FINDING_drainedToLockedShares_aPriceMoveAlonePaysTheCurator() public {
        _setUpKind(0);
        uint256 size = _minFirst() * 1e6;
        _join(alice, size);
        uint256 snap = vm.snapshotState();

        // A: drained, then rejoined
        _exit(alice, _shares(alice));
        Store.Book memory b = hook.bookOf(id);
        console.log("after the drain: supply, hold0, hold1:", _supply(), b.hold0, b.hold1);
        bool hold0Gone = b.hold0 == 0;
        assertTrue(b.hold0 == 0 || b.hold1 == 0, "neither side of the basket rounded to zero");
        (uint256 p0, uint256 p1) = _join(bob, size);
        console.log("rejoin of the same size paid token0, token1:", p0, p1);
        (uint256 mintedA, uint256 lossA) = _moveSettleExit(hold0Gone, p0, p1);

        // B: the same pool, never drained
        vm.revertToState(snap);
        (p0, p1) = _join(bob, size);
        (uint256 mintedB, uint256 lossB) = _moveSettleExit(hold0Gone, p0, p1);

        console.log("curator fee shares, drained pool:", mintedA);
        console.log("curator fee shares, never drained:", mintedB);
        console.log("new provider's loss at Chainlink's price (raw token1), drained:", lossA);
        console.log("new provider's loss at Chainlink's price (raw token1), never drained:", lossB);
        // FINDING (kept as a reproduction): the drained pool's basket lost one coin, so a price move alone reads as a gain
        // and pays the curator; the never-drained pool pays nothing for the same steps. A hook that kept the basket's
        // split through the drain would turn this test red.
        assertGt(mintedA, mintedB, "the drained pool no longer pays the curator on the price's direction");
        assertGt(lossA, lossB, "the new provider no longer loses more in the drained pool");
    }

    /// Chainlink moves 100 ticks in the direction that raises the value of the coin the basket lost, an arbitrageur
    /// brings the pool along, SETTLE UP runs, the vest ends and the new provider leaves.
    function _moveSettleExit(bool hold0Gone, uint256 p0, uint256 p1) internal returns (uint256 minted, uint256 loss) {
        uint256 escrowBefore = _shares(address(hook));
        int24 to = _refTick() + (hold0Gone ? int24(100) : int24(-100));
        vm.roll(block.number + 1);
        _chainlinkAt(to);
        _arbitrage(swapper);
        vm.roll(block.number + 1);
        _settleNow();
        minted = _shares(address(hook)) - escrowBefore;
        (uint256 o0, uint256 o1) = _exit(bob, _shares(bob));
        // against simply holding what was paid, both at the new price
        uint256 v1 = _value(o0, o1);
        uint256 heldNow = _value(p0, p1);
        loss = heldNow > v1 ? heldNow - v1 : 0;
    }

    // ------------------------------------------------------------------ a donation and the smallest purchase

    /// After a large donation one share costs more, but the joiner gets exactly the shares named, pays no more than its
    /// slice rounded up, and can never get back more than it paid. Printed: what one share costs then.
    function test_donation_raisesTheSmallestPurchase_neverTakesFromTheJoiner() public {
        _setUpKind(0);
        uint256 m = _minFirst();
        _join(alice, m);
        (uint256 a0, uint256 a1) = _join(bob, 1);
        console.log("one share before the donation costs token0, token1:", a0, a1);
        _exit(bob, 1);
        _feesInBothCoins(1e24);
        vm.roll(block.number + 1);
        (uint256 p0, uint256 p1) = _join(bob, 1);
        console.log("after a donation of 1e24 raw of each coin, one share costs:", p0, p1);
        assertEq(_shares(bob), 1);
        (uint256 o0, uint256 o1) = _exit(bob, 1);
        assertLe(o0, p0);
        assertLe(o1, p1);
        _settleNow();
        _exitAllChecked(alice);
        _assertSolvent();
    }

    // ------------------------------------------------------------------ a pushed price

    /// A whale pushes the pool past offsetMax (120 ticks): new money is refused by name, every exit still works and
    /// pays in kind at the pushed price. Inside offsetMax a fish joins.
    function test_pushedPastOffsetMax_joinRefusedByName_exitsPayInKind_insideItJoinsWork() public {
        _setUpKind(0);
        _join(alice, _minFirst() * 1e6);
        int24 ref = _refTick();
        _swapChecked(swapper, true, false, 1e36, TickMath.getSqrtPriceAtTick(ref - 150));
        vm.prank(bob);
        vm.expectRevert(IMandate.PoolPriceOff.selector);
        hook.join(key, 1e6, type(uint256).max, type(uint256).max, bob, block.timestamp);
        _settleNow();
        _exitChecked(alice, _shares(alice) / 3);
        _swapChecked(swapper, false, false, 1e36, TickMath.getSqrtPriceAtTick(ref - 100));
        _join(bob, 1);
        _join(bob, 1e9);
        _settleNow();
        _exitAllChecked(bob);
        _exitAllChecked(alice);
    }

    // ------------------------------------------------------------------ the fee cap

    /// Chainlink jumps 5,000 ticks: the gap and the move terms add up far past the cap; every swap, either way, pays
    /// exactly the 1% cap and never more.
    function test_fee_aHugeGapAndMove_payExactlyTheCap() public {
        _setUpKind(0);
        _join(alice, _minFirst() * 1e6);
        _swapChecked(swapper, true, false, 1e9, 0);
        vm.roll(block.number + 1);
        _chainlinkAt(_refTick() + 5000);
        (,, uint24 away) = _swapChecked(swapper, true, false, 1e12, 0);
        (,, uint24 toward) = _swapChecked(swapper, false, false, 1e3, 0);
        assertEq(away, FEE_CAP);
        assertEq(toward, FEE_CAP);
    }

    // ------------------------------------------------------------------ the price's age

    function test_staleness_atTheEdgeOfMaxAge_joinsStop_exitsAndSwapsGoOn() public {
        _setUpKind(0);
        _join(alice, _minFirst() * 1e6);
        source.set(sqrtRef, block.timestamp);
        vm.warp(block.timestamp + LIVE_MAX_AGE);
        _join(bob, 1e9); // at exactly maxAge the price is live
        vm.warp(block.timestamp + 1);
        vm.prank(bob);
        vm.expectRevert(IMandate.NoPrice.selector);
        hook.join(key, 1e9, type(uint256).max, type(uint256).max, bob, block.timestamp);
        vm.roll(block.number + 1);
        (,, uint24 fee) = _swapChecked(swapper, true, false, 1e12, 0);
        assertEq(fee, 500, "a stale price charges the base fee");
        _exit(bob, _shares(bob));
        _exit(alice, _shares(alice));
    }

    // ------------------------------------------------------------------ a dust exit

    /// An exit worth under one raw unit of a coin pays 0 of it and burns the shares; the holder's own minimum is the
    /// guard. Printed: how many shares it takes to get 1 raw unit of each coin back.
    function test_dustExit_paysNothingOfACoin_unlessTheMinimumIsSet() public {
        _setUpKind(0);
        _join(alice, _minFirst() * 1e6);
        Store.Book memory b = hook.bookOf(id);
        (uint160 spot,) = _poolPrice();
        uint128 k0 = 1;
        uint128 k1 = 1;
        while (true) {
            (uint256 a0,) = Range.amountsAt(spot, b.lower, b.upper, k0);
            if (a0 >= 1) break;
            k0 = k0 * 2;
        }
        while (true) {
            (, uint256 a1) = Range.amountsAt(spot, b.lower, b.upper, k1);
            if (a1 >= 1) break;
            k1 = k1 * 2;
        }
        console.log("shares that pay at least 1 raw (within 2x), token0, token1:", k0, k1);
        uint256 dust = (k0 > k1 ? k1 : k0) / 4 + 1;
        vm.prank(alice);
        vm.expectRevert(IMandate.Slippage.selector);
        hook.exit(key, dust, k0 > k1 ? 1 : 0, k0 > k1 ? 0 : 1, alice, block.timestamp);
        uint256 before = _shares(alice);
        (uint256 o0, uint256 o1) = _exit(alice, dust);
        console.log("exit of dust shares paid:", dust, o0, o1);
        assertEq(_shares(alice), before - dust);
    }
}
