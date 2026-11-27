// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {Store} from "../src/libraries/Store.sol";

/// Finding 7 of the cold review of 2026-11-27, the fee's move term. The move term charges how far Chainlink's
/// tick moved since the pool was last swapped in, but only when that swap was at most 5 blocks back: a quiet pool's
/// first swap does not pay for a whole day of drift, so a router's quote on it shows the fee a real swap pays. Every
/// swap of a block still pays that block's move, so a dust swap sent first cannot make the real swap cheaper.
/// The fee is read from the PoolManager's own Swap event, as test/Mandate.fee.t.sol does.
contract MandateReviewFeeTest is Fixture {
    using PoolIdLibrary for PoolKey;

    uint24 constant BASE = 500;
    uint24 constant CAP = 10_000;
    uint24 constant GAP_SLOPE = 10;
    uint24 constant MOVE_SLOPE = 30;

    address swapper = makeAddr("swapper");

    /// A changing-fee pool whose gap term is paid only by a swap that moves the pool AWAY from Chainlink's price, so a
    /// swap toward it pays the base plus the move term alone.
    function setUp() public override {
        super.setUp();
        key = _keyWith(LPFeeLibrary.DYNAMIC_FEE_FLAG, SPACING);
        id = key.toId();
        Store.Settings memory s = _settings();
        (s.feeBase, s.feeCap, s.gapSlope, s.moveSlope, s.flow) = (BASE, CAP, GAP_SLOPE, MOVE_SLOPE, 1);
        _openPool(key, s, 1200);
        _fund(alice);
        _fundSwapper(swapper);
        _join(alice, 1e21);
    }

    function _feeIn(Vm.Log[] memory logs) internal view returns (uint24 fee) {
        bytes32 sig = keccak256("Swap(bytes32,address,int128,int128,uint160,uint128,int24,uint24)");
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(manager) && logs[i].topics[0] == sig) {
                (,,,,, fee) = abi.decode(logs[i].data, (int128, int128, uint160, uint128, int24, uint24));
            }
        }
    }

    function _feeOf(bool zeroForOne, uint256 amountIn) internal returns (uint24) {
        vm.recordLogs();
        _swap(swapper, zeroForOne, amountIn);
        return _feeIn(vm.getRecordedLogs());
    }

    /// A swap down (the pool's tick ends at or below Chainlink's 0), `blocks` blocks of quiet, Chainlink moves
    /// `drift` ticks up, then the fee of a swap up: toward Chainlink's price, so it pays no gap, only the move.
    function _feeAfter(uint256 blocks, int24 drift) internal returns (uint24) {
        _feeOf(true, 1e9);
        vm.roll(block.number + blocks);
        _chainlinkAt(drift);
        return _feeOf(false, 1e9);
    }

    // ---- from T6: the first swap after a quiet day paid for the whole drift of Chainlink's price ----

    function test_afterAQuietDay_theFirstSwapPaysTheBase_andTheSecondTheSame() public {
        assertEq(_feeOf(false, 1e15), BASE); // on Chainlink's price
        // a quiet day: Chainlink drifts 300 ticks, nobody swaps in this pool; its answer is fresh
        vm.warp(block.timestamp + 1 days);
        vm.roll(block.number + 7200);
        _chainlinkAt(300);
        // the first swap brings the pool to Chainlink's price (toward it: no gap)
        vm.recordLogs();
        _arbitrage(swapper);
        uint24 first = _feeIn(vm.getRecordedLogs());
        (, int24 spot) = _poolPrice();
        assertEq(spot, 300, "the pool is on Chainlink's price");
        uint24 second = _feeOf(true, 1e15); // the same block, the gap is 0
        // must never happen: the first swap after a quiet stretch pays for the whole drift
        assertTrue(first != BASE + 300 * MOVE_SLOPE, "the quiet day's drift was charged");
        assertEq(first, BASE);
        assertEq(second, first, "every swap of the block pays the same");
    }

    // ---- the move still bites when it is news ----

    function test_aMoveTwoBlocksAfterTheLastSwap_isCharged() public {
        assertEq(_feeAfter(2, 50), BASE + 50 * MOVE_SLOPE);
    }

    function test_aMoveExactlyFiveBlocksAfterTheLastSwap_isCharged() public {
        assertEq(_feeAfter(5, 50), BASE + 50 * MOVE_SLOPE);
    }

    function test_aMoveSixBlocksAfterTheLastSwap_isNotCharged() public {
        uint24 fee = _feeAfter(6, 50);
        // must never happen: a move older than 5 blocks is charged
        assertTrue(fee != BASE + 50 * MOVE_SLOPE, "a stale move was charged");
        assertEq(fee, BASE);
    }

    // ---- the dodge stays shut ----

    /// A block numbered below the one the pool was last looked at (a chain that renumbers its blocks): the swap goes
    /// through and pays no move term. A block number must never be a reason to stop a swap.
    function test_aBlockNumberThatWentBack_neverStopsASwap_andPaysNoMove() public {
        vm.roll(block.number + 100);
        _feeOf(true, 1e9);
        vm.roll(block.number - 50);
        _chainlinkAt(40);
        assertEq(_feeOf(false, 1e9), BASE);
    }

    function test_aRecentMove_aDustSwapFirst_doesNotMakeTheNextSwapOfTheBlockCheaper() public {
        _feeOf(true, 1e9);
        vm.roll(block.number + 2);
        _chainlinkAt(50);
        uint24 dust = _feeOf(false, 1000);
        uint24 real = _feeOf(false, 1e15);
        assertEq(dust, BASE + 50 * MOVE_SLOPE);
        // must never happen: the swap behind the dust swap pays less than the dust swap did
        assertGe(real, dust, "the dust swap took the move away");
        assertEq(real, BASE + 50 * MOVE_SLOPE);
    }

    // ---- fuzz: the blocks between two swaps, and the drift ----

    function testFuzz_theMoveTerm_isTheDriftWhenRecent_elseZero_neverAboveTheCap(uint256 blocks, uint256 drift)
        public
    {
        blocks = bound(blocks, 1, 50);
        drift = bound(drift, 0, 400);
        uint24 fee = _feeAfter(blocks, int24(int256(drift)));
        uint256 move = blocks <= 5 ? drift : 0;
        uint256 want = BASE + move * MOVE_SLOPE;
        if (want > CAP) want = CAP;
        // must never happen: a fee above the cap, or a move term other than the recent drift
        assertLe(fee, CAP, "above the cap");
        assertEq(fee, want);
    }
}
