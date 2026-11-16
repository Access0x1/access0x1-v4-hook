// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {Compass} from "../src/libraries/Compass.sol";
import {FeeBook} from "../src/libraries/FeeBook.sol";
import {SettablePrice, RevertingPrice} from "./mocks/PriceSources.sol";

/// OPEN: its NEEDS refuse, its DOES happen, its NEVER holds (02 section 4).
contract MandateOpenTest is Fixture {
    using PoolIdLibrary for PoolKey;

    function _openWith(Store.Settings memory s, int24 width) internal {
        vm.prank(s.curator);
        hook.open(key, s, width);
    }

    function _refuse(Store.Settings memory s, int24 width, bytes4 why) internal {
        vm.prank(s.curator);
        vm.expectRevert(why);
        hook.open(key, s, width);
    }

    // ---- DOES ----

    function test_open_savesTheSettingsForEver() public {
        _open();
        Store.Settings memory s = hook.settingsOf(id);
        assertEq(abi.encode(s), abi.encode(_settings()));
    }

    function test_open_startsThePoolAtChainlinksPrice() public {
        source.set(uint160(PRICE_ONE * 3 / 2), NOW);
        _open();
        (uint160 sqrtP,) = _poolPrice();
        assertEq(sqrtP, uint160(PRICE_ONE * 3 / 2));
    }

    function test_open_placesTheFirstRangeAroundThatPrice_insideTheLimits() public {
        _open();
        Store.Book memory b = hook.bookOf(id);
        assertEq(b.lower, -600);
        assertEq(b.upper, 600);
        assertEq(b.marks.hwm, FeeBook.ONE);
        assertEq(b.marks.clawBase, FeeBook.ONE);
        assertEq(b.marks.clawTop, FeeBook.ONE);
    }

    function test_open_tellsPoolOpened() public {
        vm.expectEmit(address(hook));
        emit IMandate.PoolOpened(id, curator, address(source), PRICE_ONE, -600, 600);
        _open();
    }

    function testFuzz_open_anyLivePriceOpensAtExactlyThatPrice_withTheTickInsideTheRange(uint160 sqrtP) public {
        // prices from 1e-12 to 1e12: far from the ends of v4's tick range
        sqrtP = uint160(bound(sqrtP, PRICE_ONE / 1e6, uint256(PRICE_ONE) * 1e6));
        source.set(sqrtP, NOW);
        _open();
        (uint160 poolSqrtP, int24 tick) = _poolPrice();
        assertEq(poolSqrtP, sqrtP);
        Store.Book memory b = hook.bookOf(id);
        assertLe(b.lower, tick);
        assertGt(b.upper, tick);
        assertEq(b.upper - b.lower, 1200);
    }

    // ---- NEEDS ----

    function test_open_byAnyoneButTheCurator_reverts() public {
        vm.prank(stranger);
        vm.expectRevert(IMandate.NotCurator.selector);
        hook.open(key, _settings(), 1200);
    }

    function test_open_twice_reverts_andTheFirstOpenerKeepsItsRules() public {
        _open();
        Store.Settings memory other = _settings();
        other.curator = stranger;
        other.feeCapBps = 0;
        _refuse(other, 1200, IMandate.AlreadyOpen.selector);
        assertEq(hook.settingsOf(id).curator, curator);
        assertEq(hook.settingsOf(id).feeCapBps, 2000);
    }

    function test_open_aFeeCapAbove20Percent_reverts() public {
        Store.Settings memory s = _settings();
        s.feeCapBps = 2001;
        _refuse(s, 1200, IMandate.FeeCapTooHigh.selector);
    }

    function test_open_aFeeThatVestsInUnderADay_reverts_unlessThereIsNoFee() public {
        Store.Settings memory s = _settings();
        s.vestPeriod = 1 days - 1;
        _refuse(s, 1200, IMandate.VestTooShort.selector);
        s.feeCapBps = 0;
        s.vestPeriod = 0;
        _openWith(s, 1200);
    }

    function test_open_aMaxAgeOfZero_reverts() public {
        Store.Settings memory s = _settings();
        s.maxAge = 0;
        _refuse(s, 1200, IMandate.BadMaxAge.selector);
    }

    function test_open_aMaxAgeAboveThreeDays_reverts() public {
        Store.Settings memory s = _settings();
        s.maxAge = 259_201;
        _refuse(s, 1200, IMandate.BadMaxAge.selector);
        s.maxAge = 259_200;
        source.set(PRICE_ONE, NOW);
        _openWith(s, 1200);
    }

    function test_open_aCapacityNoLargerThanTheLockedShares_reverts() public {
        Store.Settings memory s = _settings();
        s.capacity = 1000;
        _refuse(s, 1200, IMandate.BadCapacity.selector);
    }

    function test_open_limitsThatMakeNoSense_revert() public {
        Store.Settings memory s = _settings();
        s.widthMin = 6060;
        _refuse(s, 1200, Compass.BadBounds.selector);
    }

    function test_open_aFirstRangeOutsideTheLimits_reverts() public {
        _refuse(_settings(), 540, IMandate.OutOfBounds.selector);
        _refuse(_settings(), 6060, IMandate.OutOfBounds.selector);
        _refuse(_settings(), 1201, IMandate.OutOfBounds.selector);
    }

    /// 08 part B: a pool may not name a price source of its own (a fake price would pay its curator).
    function test_open_aSourceOffTheApprovedList_reverts() public {
        SettablePrice fake = new SettablePrice();
        fake.set(PRICE_ONE, NOW);
        Store.Settings memory s = _settings();
        s.source = address(fake);
        _refuse(s, 1200, IMandate.SourceNotApproved.selector);
    }

    function test_open_withAStalePrice_reverts() public {
        source.set(PRICE_ONE, NOW - 3601);
        _refuse(_settings(), 1200, IMandate.NoPrice.selector);
    }

    function test_open_withADeadApprovedSource_reverts() public {
        address dead = address(new RevertingPrice());
        sources.approve(dead);
        Store.Settings memory s = _settings();
        s.source = dead;
        _refuse(s, 1200, IMandate.NoPrice.selector);
    }

    function test_open_aPoolOfAnotherHook_reverts() public {
        PoolKey memory other = key;
        other.hooks = IHooks(address(0));
        vm.prank(curator);
        vm.expectRevert(IMandate.WrongHook.selector);
        hook.open(other, _settings(), 1200);
    }

    function test_open_aPoolWithNativeEth_reverts() public {
        PoolKey memory native = key;
        native.currency0 = Currency.wrap(address(0));
        vm.prank(curator);
        vm.expectRevert(IMandate.NativeNotSupported.selector);
        hook.open(native, _settings(), 1200);
    }

    function test_open_aChangingFeePool_reverts() public {
        PoolKey memory dynamicKey = _keyWith(LPFeeLibrary.DYNAMIC_FEE_FLAG, SPACING);
        vm.prank(curator);
        vm.expectRevert(IMandate.BadCurve.selector); // a changing-fee pool must bring a curve
        hook.open(dynamicKey, _settings(), 1200);
    }

    // ---- NEVER ----

    /// 09 pattern 2: a pool can exist on this hook only if OPEN created it.
    function test_initialize_straightOnThePoolManager_reverts() public {
        vm.expectRevert(
            abi.encodeWithSelector(
                CustomRevert.WrappedError.selector,
                address(hook),
                IHooks.beforeInitialize.selector,
                abi.encodeWithSelector(IMandate.NotThroughOpen.selector),
                abi.encodeWithSelector(Hooks.HookCallFailed.selector)
            )
        );
        manager.initialize(key, PRICE_ONE);
    }

    /// A stranger cannot call the PoolManager's callback on the hook.
    function test_beforeInitialize_calledByAStranger_reverts() public {
        vm.prank(stranger);
        vm.expectRevert(bytes4(keccak256("NotPoolManager()")));
        hook.beforeInitialize(address(hook), key, PRICE_ONE);
    }
}
