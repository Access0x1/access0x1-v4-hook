// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";

/// The fee split (M4): a pool opened with a list shares its RELEASED curator fee with the list; the curator keeps the rest;
/// a pool opened the ordinary way pays the curator the whole fee, as before.
contract MandateSplitTest is Fixture {
    using PoolIdLibrary for PoolKey;

    uint256 constant SHARES = 1e18;
    address swapper = makeAddr("swapper");
    address app = makeAddr("app");
    address treasury = makeAddr("treasury");

    function setUp() public override {
        super.setUp();
        _fund(alice);
        _fundSwapper(swapper);
    }

    function _list() internal view returns (address[] memory to, uint16[] memory bps) {
        to = new address[](2);
        bps = new uint16[](2);
        to[0] = app;
        bps[0] = 2500;
        to[1] = treasury;
        bps[1] = 1000;
    }

    function _openSplit() internal {
        (address[] memory to, uint16[] memory bps) = _list();
        vm.prank(curator);
        hook.openWith(key, _settings(), 1200, Store.Lists(to, bps, new address[](0), new uint16[](0)));
    }

    /// Earns a fee, lets half of it vest, settles; returns what was minted.
    function _earnAndVestHalf() internal returns (uint256 minted) {
        _join(alice, SHARES);
        _churn(swapper, 1e16, 5);
        hook.settle(key);
        minted = _shares(address(hook));
        vm.warp(block.timestamp + 15 days);
        source.set(PRICE_ONE, block.timestamp);
        hook.settle(key);
    }

    function test_openWith_split_storesTheListAndSaysSo() public {
        (address[] memory to, uint16[] memory bps) = _list();
        vm.expectEmit(true, false, false, true, address(hook));
        emit IMandate.SplitSet(id, to, bps);
        _openSplit();
        Store.Split memory split = hook.splitOf(id);
        assertEq(split.to.length, 2);
        assertEq(split.to[0], app);
        assertEq(split.bps[1], 1000);
    }

    function test_vest_sharesTheReleasedFeeByTheList_andTheCuratorKeepsTheRest() public {
        _openSplit();
        uint256 minted = _earnAndVestHalf();
        uint256 released = minted / 2;
        assertEq(_shares(app), released * 2500 / 10_000);
        assertEq(_shares(treasury), released * 1000 / 10_000);
        assertEq(_shares(curator), released - released * 2500 / 10_000 - released * 1000 / 10_000);
        // nothing was made or lost: the three together hold exactly what was released
        assertEq(_shares(app) + _shares(treasury) + _shares(curator), released);
    }

    function test_vest_tellsEachRecipient() public {
        _openSplit();
        _join(alice, SHARES);
        _churn(swapper, 1e16, 5);
        hook.settle(key);
        uint256 minted = _shares(address(hook));
        vm.warp(block.timestamp + 15 days);
        source.set(PRICE_ONE, block.timestamp);
        vm.expectEmit(true, true, false, true, address(hook));
        emit IMandate.Vested(id, app, (minted / 2) * 2500 / 10_000);
        hook.settle(key);
    }

    function test_vest_theWholeFeeEventuallyReaches_theListAndTheCurator_exactly() public {
        _openSplit();
        uint256 minted = _earnAndVestHalf();
        vm.warp(block.timestamp + 15 days);
        source.set(PRICE_ONE, block.timestamp);
        hook.settle(key);
        assertEq(_shares(address(hook)), 0);
        assertEq(_shares(app) + _shares(treasury) + _shares(curator), minted);
    }

    function test_open_theOrdinaryWay_paysTheCuratorTheWholeFee() public {
        _open();
        assertEq(hook.splitOf(id).to.length, 0);
        uint256 minted = _earnAndVestHalf();
        assertEq(_shares(curator), minted / 2);
        assertEq(_shares(app), 0);
    }

    function test_openWith_split_refusesBadLists_andOpensNothing() public {
        address[] memory to = new address[](1);
        uint16[] memory bps = new uint16[](1);
        vm.startPrank(curator);
        // a zero address
        bps[0] = 100;
        vm.expectRevert(IMandate.BadSplit.selector);
        hook.openWith(key, _settings(), 1200, Store.Lists(to, bps, new address[](0), new uint16[](0)));
        // the hook itself
        to[0] = address(hook);
        vm.expectRevert(IMandate.BadSplit.selector);
        hook.openWith(key, _settings(), 1200, Store.Lists(to, bps, new address[](0), new uint16[](0)));
        // a share above the whole
        to[0] = app;
        bps[0] = 10_001;
        vm.expectRevert(IMandate.BadSplit.selector);
        hook.openWith(key, _settings(), 1200, Store.Lists(to, bps, new address[](0), new uint16[](0)));
        // mismatched lengths
        vm.expectRevert(IMandate.BadSplit.selector);
        hook.openWith(key, _settings(), 1200, Store.Lists(to, new uint16[](0), new address[](0), new uint16[](0)));
        vm.stopPrank();
        assertEq(hook.settingsOf(id).curator, address(0)); // still not open
    }

    function test_openWith_split_onlyTheCuratorMayOpen_andOnlyOnce() public {
        (address[] memory to, uint16[] memory bps) = _list();
        vm.prank(alice);
        vm.expectRevert(IMandate.NotCurator.selector);
        hook.openWith(key, _settings(), 1200, Store.Lists(to, bps, new address[](0), new uint16[](0)));
        _openSplit();
        vm.prank(curator);
        vm.expectRevert(IMandate.AlreadyOpen.selector);
        hook.openWith(key, _settings(), 1200, Store.Lists(to, bps, new address[](0), new uint16[](0)));
        // the second try did not replace the list
        assertEq(hook.splitOf(id).to[0], app);
    }

    function test_clawback_isNotChangedByASplit() public {
        _openSplit();
        _join(alice, SHARES);
        _churn(swapper, 1e16, 5);
        hook.settle(key);
        uint256 minted = _shares(address(hook));
        assertGt(minted, 0);
        source.set(uint160(uint256(PRICE_ONE) * 1025 / 1000), block.timestamp);
        hook.settle(key);
        assertLt(_shares(address(hook)), minted); // the unreleased fee was burned: nobody on the list was paid it
        assertEq(_shares(app) + _shares(treasury) + _shares(curator), 0);
    }
}
