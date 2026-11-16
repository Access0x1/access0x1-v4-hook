// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {FeeBook} from "../src/libraries/FeeBook.sol";

/// SETTLE UP: clawback, vest, fee, with real swaps earning the gain (02 section 4).
contract MandateSettleTest is Fixture {
    using PoolIdLibrary for PoolKey;

    uint256 constant SHARES = 1e18;
    /// Chainlink's price 5% up (the square root is 2.5% up): the range's loss against holding is then
    /// larger than the fees the tests earn.
    uint160 constant FAR = uint160(uint256(PRICE_ONE) * 1025 / 1000);
    /// 3% up: part of the gain is gone, not all of it.
    uint160 constant NEAR = uint160(uint256(PRICE_ONE) * 1015 / 1000);
    address swapper = makeAddr("swapper");
    address escrow;

    function setUp() public override {
        super.setUp();
        _open();
        _fund(alice);
        _fund(bob);
        _fundSwapper(swapper);
        _join(alice, SHARES);
        escrow = address(hook);
    }

    /// Swaps earn fees; the first settle turns them into a gain and mints the curator's fee.
    function _earnAndSettle() internal returns (uint256 minted, uint256 ratio) {
        _churn(swapper, 1e16, 5);
        hook.settle(key);
        minted = _shares(escrow);
        ratio = hook.bookOf(id).marks.hwm;
    }

    // ---- FEE ----

    function test_settle_withNoGain_mintsNothing() public {
        hook.settle(key);
        assertEq(_supply(), SHARES);
        assertEq(hook.bookOf(id).marks.hwm, FeeBook.ONE);
    }

    function test_settle_aGainAboveTheMark_mintsTheFeeAsUnreleasedSharesHeldByTheHook() public {
        (uint256 minted, uint256 ratio) = _earnAndSettle();
        assertGt(ratio, FeeBook.ONE);
        assertGt(minted, 0);
        Store.Book memory b = hook.bookOf(id);
        assertEq(b.marks.unvested, minted);
        assertEq(_shares(curator), 0); // nothing is released yet
        assertEq(_supply(), SHARES + minted);
        assertEq(b.marks.vestEnd, block.timestamp + 30 days);
        // worth at most the cap (20%) of the gain: minted / supply <= 0.2 x (ratio - 1) / ratio
        assertLe(minted * 10_000 * ratio, (SHARES + minted) * 2000 * (ratio - FeeBook.ONE));
        // and not far below it either: the fee is real
        assertGe(minted * 10_000 * ratio * 101 / 100, SHARES * 2000 * (ratio - FeeBook.ONE));
    }

    function test_settle_tellsCuratorFee() public {
        _churn(swapper, 1e16, 5);
        vm.expectEmit(true, false, false, false, address(hook));
        emit IMandate.CuratorFee(id, 0, 0);
        hook.settle(key);
    }

    function test_settle_twice_paysTheSameGainOnce() public {
        (uint256 minted,) = _earnAndSettle();
        hook.settle(key);
        assertEq(_shares(escrow), minted);
    }

    function test_settle_aPoolWithNoFeeCap_paysTheCuratorNothing() public {
        PoolKey memory plain = _keyWith(500, 10);
        Store.Settings memory s = _settings();
        s.feeCapBps = 0;
        s.widthMin = 100;
        s.widthMax = 1000;
        s.offsetMax = 20;
        _openPool(plain, s, 200);
        vm.prank(alice);
        hook.join(plain, SHARES, type(uint256).max, type(uint256).max, alice, block.timestamp);
        key = plain;
        id = plain.toId();
        _churn(swapper, 1e15, 5);
        hook.settle(plain);
        assertEq(_supply(), SHARES);
        assertGt(hook.bookOf(id).marks.hwm, FeeBook.ONE);
    }

    // ---- VEST ----

    function test_settle_releasesTheFeeToTheCuratorOverTheVestingLength() public {
        (uint256 minted,) = _earnAndSettle();
        vm.warp(block.timestamp + 15 days);
        source.set(PRICE_ONE, block.timestamp);
        vm.expectEmit(address(hook));
        emit IMandate.Vested(id, curator, minted / 2);
        hook.settle(key);
        assertEq(_shares(curator), minted / 2);
        vm.warp(block.timestamp + 15 days);
        source.set(PRICE_ONE, block.timestamp);
        hook.settle(key);
        assertEq(_shares(curator), minted);
        assertEq(_shares(escrow), 0);
        assertEq(hook.bookOf(id).marks.unvested, 0);
    }

    function test_settle_neverReleasesBeforeTimeHasPassed() public {
        _earnAndSettle();
        hook.settle(key);
        assertEq(_shares(curator), 0);
    }

    // ---- CLAWBACK ----

    /// Chainlink's price moves 5%: the range now holds less than doing nothing would, the gain is gone,
    /// and the unreleased fee goes back to the providers.
    function test_settle_whenTheGainGoesAway_burnsTheUnreleasedFee() public {
        (uint256 minted,) = _earnAndSettle();
        source.set(FAR, block.timestamp);
        vm.expectEmit(true, false, false, false, address(hook));
        emit IMandate.Clawback(id, 0, 0);
        hook.settle(key);
        assertEq(_shares(escrow), 0);
        assertEq(_supply(), SHARES);
        assertEq(hook.bookOf(id).marks.unvested, 0);
        assertEq(_shares(curator), 0);
        assertGt(minted, 0);
    }

    /// 02 section 4: "all of it is burned at or below the bottom, none at or above the top, in proportion between".
    function test_settle_whenPartOfTheGainGoesAway_burnsInProportion() public {
        (uint256 minted, uint256 top) = _earnAndSettle();
        source.set(NEAR, block.timestamp);
        uint256 ratio = _ratio();
        assertLt(ratio, top);
        assertGt(ratio, FeeBook.ONE);
        hook.settle(key);
        uint256 burned = minted - _shares(escrow);
        // ceil(minted x (top - ratio) / (top - 1))
        uint256 expected = (minted * (top - ratio) + (top - FeeBook.ONE) - 1) / (top - FeeBook.ONE);
        assertEq(burned, expected);
        assertEq(_supply(), SHARES + minted - burned);
        hook.settle(key); // the same fall is never charged twice
        assertEq(_shares(escrow), minted - burned);
    }

    function test_settle_whatHasVestedIsNotClawedBack() public {
        (uint256 minted,) = _earnAndSettle();
        vm.warp(block.timestamp + 15 days);
        source.set(PRICE_ONE, block.timestamp);
        hook.settle(key);
        source.set(FAR, block.timestamp);
        hook.settle(key);
        assertEq(_shares(curator), minted / 2);
        assertEq(_shares(escrow), 0);
    }

    // ---- NEEDS and NEVER ----

    function test_settle_withAStalePrice_reverts() public {
        vm.warp(NOW + 3601);
        vm.expectRevert(IMandate.NoPrice.selector);
        hook.settle(key);
    }

    function test_settle_aPoolThatWasNeverOpened_reverts() public {
        vm.expectRevert(IMandate.UnknownPool.selector);
        hook.settle(_keyWith(500, 10));
    }

    function test_settle_byAStranger_works_andTheStrangerGetsNothing() public {
        _churn(swapper, 1e16, 5);
        vm.prank(stranger);
        hook.settle(key);
        assertEq(_shares(stranger), 0);
        assertGt(_shares(escrow), 0);
    }

    /// JOIN settles first: the fee for the old gain is taken before the newcomer's money counts.
    function test_join_settlesTheOldGainBeforeTheNewcomerComesIn() public {
        _churn(swapper, 1e16, 5);
        vm.expectEmit(true, false, false, false, address(hook));
        emit IMandate.CuratorFee(id, 0, 0);
        _join(bob, SHARES);
        uint256 minted = _shares(escrow);
        assertGt(minted, 0);
        hook.settle(key); // nothing more: the join already settled, and joining made no gain
        assertEq(_shares(escrow), minted);
    }

    /// The promise "only Chainlink moves the centre", for the number that pays the curator: a swap that
    /// pushes the pool's own price, and a gift of tokens to the hook, leave the ratio where it was.
    function test_ratio_isNotMovedByASwapOrAGift() public {
        uint256 before = _ratio();
        _swap(swapper, true, 2e16); // pushes the pool's price most of the way across the range
        assertEq(_ratio(), before);
        token0.mint(address(hook), 1e30);
        token1.mint(address(manager), 1e30);
        assertEq(_ratio(), before);
        hook.settle(key);
        assertEq(hook.bookOf(id).marks.unvested, _shares(escrow));
    }

    function test_ratioOf_anUnknownPoolOrAStalePrice_isNotLive() public {
        (bool live, uint256 ratio) = hook.ratioOf(_keyWith(500, 10));
        assertFalse(live);
        assertEq(ratio, 0);
        vm.warp(NOW + 3601);
        (live,) = hook.ratioOf(key);
        assertFalse(live);
    }

    function testFuzz_settle_theFeeIsNeverAboveTheCapOfTheGain(uint256 amountIn, uint256 rounds, uint16 cap) public {
        amountIn = bound(amountIn, 1e12, 2e16);
        rounds = bound(rounds, 1, 6);
        cap = uint16(bound(cap, 0, 2000));
        PoolKey memory other = _keyWith(500, 60);
        Store.Settings memory s = _settings();
        s.feeCapBps = cap;
        _openPool(other, s, 1200);
        vm.prank(alice);
        hook.join(other, SHARES, type(uint256).max, type(uint256).max, alice, block.timestamp);
        key = other;
        id = other.toId();
        _churn(swapper, amountIn, rounds);
        hook.settle(other);
        uint256 minted = _shares(escrow);
        uint256 ratio = hook.bookOf(id).marks.hwm;
        assertGe(ratio, FeeBook.ONE);
        assertLe(minted * 10_000 * ratio, (SHARES + minted) * cap * (ratio - FeeBook.ONE));
    }
}
