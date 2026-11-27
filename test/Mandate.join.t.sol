// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {stdError} from "forge-std/StdError.sol";
import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {ImmutableState} from "@uniswap/v4-periphery/src/base/ImmutableState.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {FeeBook} from "../src/libraries/FeeBook.sol";

/// JOIN: its NEEDS refuse, its DOES happen, its NEVER holds.
contract MandateJoinTest is Fixture {
    using PoolIdLibrary for PoolKey;

    uint256 constant SHARES = 1e18;
    uint256 shareId;

    function setUp() public override {
        super.setUp();
        _open();
        _fund(alice);
        _fund(bob);
        shareId = uint256(PoolId.unwrap(id));
    }

    // ---- DOES ----

    function test_join_theFirstDepositLocksAThousandSharesForEver() public {
        _join(alice, SHARES);
        assertEq(_shares(alice), SHARES - 1000);
        assertEq(_shares(address(0)), 1000);
        assertEq(_supply(), SHARES);
    }

    function test_join_theMoneyGoesIntoTheRange_andTheHookKeepsNoTokens() public {
        uint256 before0 = token0.balanceOf(alice);
        uint256 before1 = token1.balanceOf(alice);
        (uint256 paid0, uint256 paid1) = _join(alice, SHARES);
        assertGt(paid0, 0);
        assertGt(paid1, 0);
        assertEq(before0 - token0.balanceOf(alice), paid0);
        assertEq(before1 - token1.balanceOf(alice), paid1);
        assertEq(token0.balanceOf(address(manager)), paid0);
        assertEq(token1.balanceOf(address(manager)), paid1);
        assertEq(token0.balanceOf(address(hook)), 0);
        assertEq(token1.balanceOf(address(hook)), 0);
        assertEq(_rangeLiquidity(), SHARES);
    }

    function test_join_theFirstDepositStartsTheHoldBasketAndARatioOfOne() public {
        (uint256 paid0, uint256 paid1) = _join(alice, SHARES);
        Store.Book memory b = hook.bookOf(id);
        // the pool sits at Chainlink's price, so the basket is what was paid, less the rounding v4 kept
        assertApproxEqAbs(b.hold0, paid0, 1);
        assertApproxEqAbs(b.hold1, paid1, 1);
        assertEq(b.marks.hwm, FeeBook.ONE);
    }

    function test_join_tellsJoined_andTheShareEventNamesThePayerNotThePoolManager() public {
        vm.expectEmit(true, true, true, false, address(hook));
        emit IMandate.Transfer(alice, address(0), address(0), shareId, 1000);
        vm.expectEmit(address(hook));
        emit IMandate.Transfer(alice, address(0), alice, shareId, SHARES - 1000);
        vm.expectEmit(true, true, true, false, address(hook));
        emit IMandate.Joined(id, alice, alice, SHARES, 0, 0);
        _join(alice, SHARES);
    }

    function test_join_aSecondDepositOfTheSameSharesPaysTheSame_roundedUp() public {
        (uint256 a0, uint256 a1) = _join(alice, SHARES);
        (uint256 b0, uint256 b1) = _join(bob, SHARES);
        assertGe(b0, a0);
        assertGe(b1, a1);
        assertLe(b0, a0 + 2);
        assertLe(b1, a1 + 2);
        assertEq(_shares(bob), SHARES); // only the first deposit locks shares
        assertEq(_rangeLiquidity(), 2 * SHARES);
    }

    function test_join_theSharesMayGoToAnotherAccount() public {
        vm.prank(alice);
        hook.join(key, SHARES, type(uint256).max, type(uint256).max, bob, block.timestamp);
        assertEq(_shares(bob), SHARES - 1000);
        assertEq(_shares(alice), 0);
    }

    function test_join_leavesTheMarksAlone() public {
        _join(alice, SHARES);
        _join(bob, 7e17 + 3);
        Store.Book memory b = hook.bookOf(id);
        assertApproxEqAbs(b.marks.hwm, FeeBook.ONE, 10);
        assertEq(b.marks.unvested, 0);
    }

    // ---- NEEDS ----

    function test_join_aPoolThatWasNeverOpened_reverts() public {
        PoolKey memory other = _keyWith(500, 10);
        vm.prank(alice);
        vm.expectRevert(IMandate.UnknownPool.selector);
        hook.join(other, SHARES, type(uint256).max, type(uint256).max, alice, block.timestamp);
    }

    function test_join_afterTheDeadline_reverts() public {
        vm.prank(alice);
        vm.expectRevert(IMandate.Expired.selector);
        hook.join(key, SHARES, type(uint256).max, type(uint256).max, alice, block.timestamp - 1);
    }

    function test_join_withAStalePrice_reverts() public {
        vm.warp(NOW + 3601);
        vm.prank(alice);
        vm.expectRevert(IMandate.NoPrice.selector);
        hook.join(key, SHARES, type(uint256).max, type(uint256).max, alice, block.timestamp);
    }

    function test_join_toTheZeroAddress_reverts() public {
        vm.prank(alice);
        vm.expectRevert(IMandate.BadRecipient.selector);
        hook.join(key, SHARES, type(uint256).max, type(uint256).max, address(0), block.timestamp);
    }

    function test_join_aFirstDepositOfOnlyTheLockedShares_reverts() public {
        vm.prank(alice);
        vm.expectRevert(IMandate.BadFirstDeposit.selector);
        hook.join(key, 1000, type(uint256).max, type(uint256).max, alice, block.timestamp);
    }

    function test_join_zeroShares_reverts_aShareIsNeverFree() public {
        _join(alice, SHARES);
        vm.prank(bob);
        vm.expectRevert(IMandate.NothingPaid.selector);
        hook.join(key, 0, type(uint256).max, type(uint256).max, bob, block.timestamp);
    }

    function test_join_oneShareCostsAtLeastOneWeiOfEachToken() public {
        _join(alice, SHARES);
        (uint256 paid0, uint256 paid1) = _join(bob, 1);
        assertGe(paid0, 1);
        assertGe(paid1, 1);
    }

    function test_join_aboveTheCapacity_reverts() public {
        PoolKey memory small = _keyWith(500, 10);
        Store.Settings memory s = _settings();
        // a first deposit holds at least 1,000 of each coin (plan 16, D3): 400,000 liquidity in 200 ticks holds about 1,995
        s.capacity = 500_000;
        s.widthMin = 100;
        s.widthMax = 1000;
        s.offsetMax = 20;
        _openPool(small, s, 200);
        vm.prank(alice);
        hook.join(small, 400_000, type(uint256).max, type(uint256).max, alice, block.timestamp);
        vm.prank(alice);
        vm.expectRevert(IMandate.OverCapacity.selector);
        hook.join(small, 100_001, type(uint256).max, type(uint256).max, alice, block.timestamp);
        vm.prank(alice);
        hook.join(small, 100_000, type(uint256).max, type(uint256).max, alice, block.timestamp);
    }

    // ---- NEVER ----

    function test_join_neverTakesMoreThanTheMaximum() public {
        (uint256 paid0, uint256 paid1) = _join(alice, SHARES);
        vm.prank(bob);
        vm.expectRevert(IMandate.Slippage.selector);
        hook.join(key, SHARES, paid0 - 1, type(uint256).max, bob, block.timestamp);
        vm.prank(bob);
        vm.expectRevert(IMandate.Slippage.selector);
        hook.join(key, SHARES, type(uint256).max, paid1 - 1, bob, block.timestamp);
        vm.prank(bob);
        hook.join(key, SHARES, paid0 + 2, paid1 + 2, bob, block.timestamp);
    }

    /// The payer is always the caller: a stranger cannot join with tokens someone else approved.
    function test_join_aStrangerCannotSpendAnApprovalGivenToTheHook() public {
        _join(alice, SHARES);
        vm.prank(stranger);
        vm.expectRevert(stdError.arithmeticError); // the token's own refusal: the stranger approved nothing
        hook.join(key, SHARES, type(uint256).max, type(uint256).max, stranger, block.timestamp);
        assertEq(_shares(stranger), 0);
    }

    function test_unlockCallback_byAStranger_reverts() public {
        vm.prank(stranger);
        vm.expectRevert(ImmutableState.NotPoolManager.selector);
        hook.unlockCallback(abi.encode(uint8(1), ""));
    }

    function testFuzz_join_whatIsTakenIsWhatIsReported_andNeverAboveTheMaximum(
        uint256 first,
        uint256 shares,
        uint256 max0,
        uint256 max1
    ) public {
        // the least first deposit holds 1,000 of each coin (plan 16, D3): about 33,800 liquidity in 1,200 ticks at one for one
        first = bound(first, 1e5, 1e27);
        shares = bound(shares, 1, 1e27);
        _join(alice, first);
        uint256 before0 = token0.balanceOf(bob);
        uint256 before1 = token1.balanceOf(bob);
        vm.prank(bob);
        try hook.join(key, shares, max0, max1, bob, block.timestamp) returns (uint256 paid0, uint256 paid1) {
            assertLe(paid0, max0);
            assertLe(paid1, max1);
            assertEq(before0 - token0.balanceOf(bob), paid0);
            assertEq(before1 - token1.balanceOf(bob), paid1);
            assertEq(_shares(bob), shares);
            assertGt(paid0 + paid1, 0);
        } catch (bytes memory why) {
            assertEq(bytes4(why), IMandate.Slippage.selector);
            assertEq(_shares(bob), 0);
        }
    }
}
