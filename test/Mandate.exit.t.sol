// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {FeeBook} from "../src/libraries/FeeBook.sol";
import {Curation} from "../src/libraries/Curation.sol";
import {FlakyPrice} from "./mocks/PriceSources.sol";

/// The exit (LEAVE): it pays the slice in kind, and nothing can block it (02 section 4).
contract MandateExitTest is Fixture {
    using PoolIdLibrary for PoolKey;

    uint256 constant SHARES = 1e18;
    address swapper = makeAddr("swapper");
    address escrow;
    uint256 shareId;
    uint256 paid0;
    uint256 paid1;

    function setUp() public override {
        super.setUp();
        _open();
        _fund(alice);
        _fund(bob);
        _fundSwapper(swapper);
        _join(alice, SHARES);
        (paid0, paid1) = _join(bob, SHARES);
        escrow = address(hook);
        shareId = uint256(PoolId.unwrap(id));
    }

    // ---- DOES ----

    function test_exit_paysTheSliceInKind_roundedDown_andBurnsTheShares() public {
        uint256 before0 = token0.balanceOf(bob);
        uint256 before1 = token1.balanceOf(bob);
        (uint256 out0, uint256 out1) = _exit(bob, SHARES);
        assertEq(token0.balanceOf(bob) - before0, out0);
        assertEq(token1.balanceOf(bob) - before1, out1);
        assertLe(out0, paid0);
        assertLe(out1, paid1);
        assertGe(out0 + 3, paid0);
        assertGe(out1 + 3, paid1);
        assertEq(_shares(bob), 0);
        assertEq(_supply(), SHARES);
        assertEq(_rangeLiquidity(), SHARES);
    }

    function test_exit_tellsExited_andTheShareEventNamesTheOwner() public {
        vm.expectEmit(address(hook));
        emit IMandate.Transfer(bob, bob, address(0), shareId, SHARES);
        vm.expectEmit(true, true, true, false, address(hook));
        emit IMandate.Exited(id, bob, bob, SHARES, 0, 0);
        _exit(bob, SHARES);
    }

    function test_exit_theTokensMayGoToAnotherAccount() public {
        uint256 before0 = token0.balanceOf(stranger);
        vm.prank(bob);
        (uint256 out0,) = hook.exit(key, SHARES, 0, 0, stranger, block.timestamp);
        assertEq(token0.balanceOf(stranger) - before0, out0);
    }

    function test_exit_collectsTheFeesFirst_soTheLeaverGetsTheirSlice() public {
        _churn(swapper, 1e16, 5);
        vm.expectEmit(true, false, false, false, address(hook));
        emit IMandate.FeesCollected(id, 0, 0);
        (uint256 out0, uint256 out1) = _exit(bob, SHARES);
        assertGt(out0 + out1, paid0 + paid1);
    }

    function test_exit_dustSharesPayNothing_andDoNotRevert() public {
        (uint256 out0, uint256 out1) = _exit(bob, 1);
        assertEq(out0 + out1, 0);
        assertEq(_shares(bob), SHARES - 1);
    }

    // ---- NEEDS ----

    function test_exit_aPoolThatWasNeverOpened_reverts() public {
        vm.prank(bob);
        vm.expectRevert(IMandate.UnknownPool.selector);
        hook.exit(_keyWith(500, 10), SHARES, 0, 0, bob, block.timestamp);
    }

    function test_exit_afterTheDeadline_reverts() public {
        vm.prank(bob);
        vm.expectRevert(IMandate.Expired.selector);
        hook.exit(key, SHARES, 0, 0, bob, block.timestamp - 1);
    }

    function test_exit_zeroShares_reverts() public {
        vm.prank(bob);
        vm.expectRevert(IMandate.NothingPaid.selector);
        hook.exit(key, 0, 0, 0, bob, block.timestamp);
    }

    function test_exit_moreSharesThanHeld_reverts() public {
        vm.prank(bob);
        vm.expectRevert(IMandate.InsufficientBalance.selector);
        hook.exit(key, SHARES + 1, 0, 0, bob, block.timestamp);
    }

    function test_exit_byAStranger_reverts_andMovesNothing() public {
        vm.prank(stranger);
        vm.expectRevert(IMandate.InsufficientBalance.selector);
        hook.exit(key, 1, 0, 0, stranger, block.timestamp);
        assertEq(_supply(), 2 * SHARES);
    }

    function test_exit_belowTheMinimum_reverts() public {
        vm.prank(bob);
        vm.expectRevert(IMandate.Slippage.selector);
        hook.exit(key, SHARES, paid0 + 1, 0, bob, block.timestamp);
        vm.prank(bob);
        vm.expectRevert(IMandate.Slippage.selector);
        hook.exit(key, SHARES, 0, paid1 + 1, bob, block.timestamp);
    }

    // ---- NEVER: be blocked ----

    function test_exit_withAStalePrice_works_andSkipsSettleUp() public {
        _churn(swapper, 1e16, 5); // a gain is waiting
        vm.warp(NOW + 3601);
        (uint256 out0, uint256 out1) = _exit(bob, SHARES);
        assertGt(out0 + out1, 0);
        assertEq(_shares(escrow), 0); // no fee was settled: leaving never waits for a price
    }

    function test_exit_withADeadOrGasBurningSource_works() public {
        FlakyPrice flaky = new FlakyPrice();
        flaky.set(PRICE_ONE, NOW);
        sources.approve(address(flaky));
        PoolKey memory other = _keyWith(500, 60);
        Store.Settings memory s = _settings();
        s.source = address(flaky);
        _openPool(other, s, 1200);
        vm.prank(bob);
        hook.join(other, SHARES, type(uint256).max, type(uint256).max, bob, block.timestamp);

        flaky.breakIt(1);
        vm.prank(bob);
        (uint256 out0,) = hook.exit(other, SHARES / 4, 0, 0, bob, block.timestamp);
        assertGt(out0, 0);

        flaky.breakIt(2);
        uint256 gasBefore = gasleft();
        vm.prank(bob);
        (out0,) = hook.exit(other, SHARES / 4, 0, 0, bob, block.timestamp);
        assertGt(out0, 0);
        assertLt(gasBefore - gasleft(), 600_000); // the burner is cut off at the price read's gas cap
    }

    /// SETTLE UP is forced to revert (its library's code is replaced by a revert): the exit goes through,
    /// and says that it skipped it.
    function test_exit_whenSettleUpItselfReverts_works_andSaysSo() public {
        _churn(swapper, 1e16, 5);
        vm.etch(address(Curation), hex"60006000fd");
        vm.expectEmit(address(hook));
        emit IMandate.SettleSkipped(id);
        (uint256 out0, uint256 out1) = _exit(bob, SHARES);
        assertGt(out0 + out1, paid0 + paid1);
        assertEq(_shares(bob), 0);
    }

    function test_exit_theLastHolderCanLeave_andAnAlmostEmptyPoolStillJoinsAndLeaves() public {
        _exit(bob, SHARES);
        _exit(alice, SHARES - 1000);
        assertEq(_supply(), 1000); // only the locked shares are left
        _join(bob, 1);
        _exit(bob, 1);
        _join(bob, SHARES);
        (uint256 out0, uint256 out1) = _exit(bob, SHARES);
        assertGt(out0, 0);
        assertGt(out1, 0);
    }

    /// Pass 1's lesson: an exit on a stale price must not show up later as a clawback of the curator's fee.
    function test_exit_onAStalePrice_doesNotClawBackTheFeeLater() public {
        _churn(swapper, 1e16, 5);
        hook.settle(key);
        uint256 minted = _shares(escrow);
        assertGt(minted, 0);
        vm.warp(NOW + 3601);
        _exit(bob, SHARES / 3);
        source.set(PRICE_ONE, block.timestamp);
        hook.settle(key);
        // released perhaps, burned never. With no price the marks cannot be carried across the exit's
        // rounding; the hold basket is rounded down there, so the ratio can only creep up: a few raw
        // fee shares may be minted, at most one billionth of the fee (FIXES.md, 2026-11-16).
        uint256 kept = _shares(escrow) + _shares(curator);
        assertGe(kept, minted);
        assertLe((kept - minted) * 1e9, minted);
    }

    /// Nobody can skip SETTLE UP (and with it the curator's fee) by choosing how much gas to send:
    /// at every gas limit the exit either reverts or the fee was settled.
    function test_exit_cannotSkipSettleUpByStarvingItOfGas() public {
        _churn(swapper, 1e16, 5);
        uint256 worked;
        uint256 refused;
        for (uint256 gasLimit = 100_000; gasLimit <= 1_500_000; gasLimit += 20_000) {
            uint256 snap = vm.snapshotState();
            vm.prank(bob);
            try hook.exit{gas: gasLimit}(key, SHARES, 0, 0, bob, block.timestamp) {
                assertGt(_shares(escrow), 0, "an exit went through with SETTLE UP skipped");
                ++worked;
            } catch {
                ++refused;
            }
            vm.revertToState(snap);
        }
        assertGt(worked, 0);
        assertGt(refused, 0);
    }

    // ---- NEVER: leak ----

    /// 09 pattern 3b: a round trip in one transaction cannot create value from accounting alone.
    function testFuzz_joinThenExit_neverProfits(uint256 shares, uint256 swapIn, bool direction) public {
        shares = bound(shares, 1, 1e27);
        swapIn = bound(swapIn, 0, 2e16);
        if (swapIn != 0) _swap(swapper, direction, swapIn);
        (, int24 spot) = _poolPrice();
        if (spot > 120 || spot < -120) {
            // pushed beyond offsetMax from Chainlink's tick 0: JOIN is refused (plan 02 F2 A3), so no round trip exists
            vm.prank(bob);
            vm.expectRevert(IMandate.PoolPriceOff.selector);
            hook.join(key, shares, type(uint256).max, type(uint256).max, bob, block.timestamp);
            return;
        }
        (uint256 in0, uint256 in1) = _join(bob, shares);
        (uint256 out0, uint256 out1) = _exit(bob, shares);
        assertLe(out0, in0);
        assertLe(out1, in1);
    }

    /// JOIN rounds for the pool: after a join there is never less liquidity behind each share than before.
    /// (Once fee shares exist the supply is no longer the liquidity, so the division has a remainder.)
    function testFuzz_join_neverLowersTheLiquidityBehindEachShare(uint256 shares) public {
        shares = bound(shares, 1, 1e24);
        _churn(swapper, 1e16, 3);
        hook.settle(key); // mints fee shares: supply > liquidity from here on
        uint256 supplyBefore = _supply();
        uint256 liquidityBefore = _rangeLiquidity();
        assertGt(supplyBefore, liquidityBefore);
        _join(bob, shares);
        uint256 added = _rangeLiquidity() - liquidityBefore;
        assertGe(added * supplyBefore, liquidityBefore * shares);
    }

    /// The exit rounds for the pool: a leaver never takes more liquidity than their shares' slice.
    function testFuzz_exit_neverTakesMoreLiquidityThanTheSharesSlice(uint256 shares) public {
        shares = bound(shares, 1, SHARES);
        _churn(swapper, 1e16, 3);
        hook.settle(key); // mints fee shares: supply > liquidity, so the division has a remainder
        uint256 supplyBefore = _supply();
        uint256 liquidityBefore = _rangeLiquidity();
        _exit(bob, shares);
        uint256 removed = liquidityBefore - _rangeLiquidity();
        assertLe(removed * supplyBefore, liquidityBefore * shares);
    }

    /// The Bunni lesson at the hook: many small exits never beat one big exit.
    function testFuzz_manySmallExitsNeverBeatOneBigExit(uint256 shares, uint8 parts, uint256 swapIn) public {
        shares = bound(shares, 1, SHARES);
        uint256 n = bound(parts, 2, 20);
        swapIn = bound(swapIn, 0, 2e16);
        if (swapIn >= 1e9) _churn(swapper, swapIn, 1); // a swap of dust has no return leg
        uint256 snap = vm.snapshotState();
        (uint256 big0, uint256 big1) = _exit(bob, shares);
        vm.revertToState(snap);
        uint256 small0;
        uint256 small1;
        uint256 left = shares;
        for (uint256 i; i < n && left != 0; ++i) {
            uint256 part = i == n - 1 ? left : left / (n - i);
            if (part == 0) continue;
            (uint256 o0, uint256 o1) = _exit(bob, part);
            small0 += o0;
            small1 += o1;
            left -= part;
        }
        assertLe(small0, big0);
        assertLe(small1, big1);
    }

    /// 09 part H, D7: a deposit, a swap and a withdrawal in one block are allowed (exits are never blocked)
    /// and earn exactly the pro-rata slice: no more than a provider who was there all along gets per share.
    function test_sameBlock_joinSwapExit_earnsNoMoreThanItsProRataSlice() public {
        address jit = makeAddr("jit");
        _fund(jit);
        _join(jit, 2 * SHARES); // half of the pool, just before the swap
        _swap(swapper, true, 1e16);
        uint256 snap = vm.snapshotState();
        (uint256 old0, uint256 old1) = _exit(bob, SHARES); // bob was there before; he holds half as many shares
        vm.revertToState(snap);
        (uint256 out0, uint256 out1) = _exit(jit, 2 * SHARES);
        assertLe(out0, 2 * old0 + 2);
        assertLe(out1, 2 * old1 + 2);
    }

    /// Of the swap's fee, the same-block depositor gets at most the slice of its shares.
    function test_sameBlock_joinSwapExit_getsAtMostHalfTheFeeForHalfTheShares() public {
        address jit = makeAddr("jit");
        _fund(jit);
        _join(jit, 2 * SHARES);
        _swap(swapper, true, 1e16);
        _exit(jit, 2 * SHARES);
        // the whole fee of that swap (0.3% of 1e16 token0) was collected into idle by the exit; at most
        // half of it left with the depositor (a little less: the curator's fee was settled first)
        uint256 fee = uint256(1e16) * 3000 / 1e6;
        uint256 stillThere = hook.bookOf(id).idle0;
        assertGe(stillThere, fee / 2);
        assertLe(stillThere, fee / 2 + fee / 1000);
    }

    /// A gift of tokens is nobody's: it changes no payout.
    function test_exit_aGiftToTheHookOrThePoolManagerChangesNoPayout() public {
        uint256 snap = vm.snapshotState();
        (uint256 plain0, uint256 plain1) = _exit(bob, SHARES);
        vm.revertToState(snap);
        token0.mint(address(hook), 1e24);
        token1.mint(address(hook), 1e24);
        token0.mint(address(manager), 1e24);
        (uint256 out0, uint256 out1) = _exit(bob, SHARES);
        assertEq(out0, plain0);
        assertEq(out1, plain1);
    }
}
