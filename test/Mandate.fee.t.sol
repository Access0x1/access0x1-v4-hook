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
        // a new block, Chainlink has not moved again: the move stays owed MOVE_BLOCKS (5) blocks from the block it was
        // seen in (fix round D10: a dust swap in that block cannot take it from the next block's swap) ...
        assertEq(_feeOfASwap(), 500 + 101 * 10 + 100 * 5);
        vm.roll(block.number + 5);
        assertEq(_feeOfASwap(), 500 + 101 * 10); // ... and six blocks on it is forgotten
        _chainlinkAt(5000);
        assertEq(_feeOfASwap(), 10_000); // never above the cap
        vm.warp(block.timestamp + 3601);
        assertEq(_feeOfASwap(), 500); // no live price: the base
    }

    /// Chainlink swings from one end of the tick range to the other, eleven times inside one block: the move term counts
    /// up to the most it can hold and stays there. It never wraps round to a small number, which would make the fee small.
    function test_fee_aMoveTooLargeToHold_saturates_neverWraps() public {
        vm.roll(block.number + 1);
        int24 far = 880_000;
        for (uint256 i; i < 11; ++i) {
            _chainlinkAt(i % 2 == 0 ? far : -far);
            _swap(swapper, i % 2 == 0, 1e9);
        }
        // 880,000 + 10 x 1,760,000 = 18,480,000 ticks, over 16,777,215
        assertEq(hook.bookOf(id).moveTicks, type(uint24).max);
        assertEq(_feeOfASwap(), 10_000);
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

    /// Opens a second changing-fee pool with the given direction, then moves Chainlink up 100 ticks so the pool
    /// sits BELOW Chainlink's price; returns the fee of a zeroForOne swap (away) and of a oneForZero swap (toward).
    function _feesWith(uint8 flow) internal returns (uint24 awayFee, uint24 towardFee) {
        Store.Settings memory s = _settings();
        (s.feeBase, s.feeCap, s.gapSlope, s.moveSlope, s.flow) = (500, 10_000, 10, 0, flow);
        key = _keyWith(LPFeeLibrary.DYNAMIC_FEE_FLAG, 20);
        id = key.toId();
        _openPool(key, s, 1200);
        _join(alice, 1e18);
        _chainlinkAt(100);
        vm.roll(block.number + 1);
        awayFee = _feeOfASwap(); // zeroForOne: the tick goes further down, away from Chainlink's
        vm.roll(block.number + 1);
        vm.recordLogs();
        _swap(swapper, false, 1e9); // oneForZero: back up, toward Chainlink's
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].topics[0] == keccak256("Swap(bytes32,address,int128,int128,uint160,uint128,int24,uint24)")) {
                (,,,,, towardFee) = abi.decode(logs[i].data, (int128, int128, uint160, uint128, int24, uint24));
            }
        }
    }

    function test_flow_awayChargesOnlyTheSwapThatMovesAway() public {
        (uint24 away, uint24 toward) = _feesWith(1);
        assertGt(away, 500);
        assertEq(toward, 500);
    }

    function test_flow_towardChargesOnlyTheSwapThatFixesIt() public {
        (uint24 away, uint24 toward) = _feesWith(2);
        assertEq(away, 500);
        assertGt(toward, 500);
    }

    function test_flow_bothChargesEverySwap() public {
        (uint24 away, uint24 toward) = _feesWith(0);
        assertGt(away, 500);
        assertGt(toward, 500);
    }

    function test_open_aBadFlow_orAFlowOnAFixedFeePool_reverts() public {
        Store.Settings memory s = _settings();
        (s.feeBase, s.feeCap, s.flow) = (500, 10_000, 3);
        vm.prank(curator);
        vm.expectRevert(IMandate.BadCurve.selector);
        hook.open(_keyWith(LPFeeLibrary.DYNAMIC_FEE_FLAG, 30), s, 1200);
        s = _settings();
        s.flow = 1;
        vm.prank(curator);
        vm.expectRevert(IMandate.BadCurve.selector);
        hook.open(_keyWith(500, 30), s, 1200);
    }
}
