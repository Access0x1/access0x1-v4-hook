// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";

/// The swap fee curve: fee = min(cap, base + gap x gapSlope + move x moveSlope), read from the
/// PoolManager's own Swap event.
contract MandateFeeTest is Fixture {
    using PoolIdLibrary for PoolKey;

    address swapper = makeAddr("swapper");

    function setUp() public override {
        super.setUp();
        key = _keyWith(LPFeeLibrary.DYNAMIC_FEE_FLAG, SPACING);
        id = key.toId();
        Store.Settings memory s = _settings();
        (s.feeBase, s.feeCap, s.gapSlope, s.moveSlope) = (500, 10_000, 10, 5);
        _openPool(key, s, 1200);
        _fund(alice);
        _fundSwapper(swapper);
        _join(alice, 1e18);
    }

    function _feeOfASwap() internal returns (uint24 fee) {
        vm.recordLogs();
        _swap(swapper, true, 1e9);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].topics[0] == keccak256("Swap(bytes32,address,int128,int128,uint160,uint128,int24,uint24)")) {
                (,,,,, fee) = abi.decode(logs[i].data, (int128, int128, uint160, uint128, int24, uint24));
            }
        }
    }

    function test_fee_isBasePlusGapPlusMove_cappedAtTheCap_andTheBaseOnAStalePrice() public {
        assertEq(_feeOfASwap(), 500); // calm, on Chainlink's price
        _chainlinkAt(100); // Chainlink moves 100 ticks; the pool has not followed
        assertEq(_feeOfASwap(), 500 + 101 * 10 + 100 * 5); // the pool's tick is -1 after the first swap
        // found by review: every swap of that block pays the move, so a dust swap sent first cannot take it
        // away from the real swap behind it
        assertEq(_feeOfASwap(), 500 + 101 * 10 + 100 * 5);
        vm.roll(block.number + 1);
        assertEq(_feeOfASwap(), 500 + 101 * 10); // a new block, Chainlink has not moved again
        _chainlinkAt(5000);
        assertEq(_feeOfASwap(), 10_000); // never above the cap
        vm.warp(block.timestamp + 3601);
        assertEq(_feeOfASwap(), 500); // no live price: the base
    }

    function test_open_aCurveAboveOnePercent_orOnAFixedFeePool_reverts() public {
        Store.Settings memory s = _settings();
        (s.feeBase, s.feeCap) = (500, 10_001);
        vm.prank(curator);
        vm.expectRevert(IMandate.BadCurve.selector);
        hook.open(_keyWith(LPFeeLibrary.DYNAMIC_FEE_FLAG, 10), s, 1200);
        s.feeCap = 10_000;
        vm.prank(curator);
        vm.expectRevert(IMandate.BadCurve.selector);
        hook.open(_keyWith(500, 10), s, 1200);
    }
}
