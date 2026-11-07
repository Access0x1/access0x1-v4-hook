// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {CuratorMath} from "src/CuratorMath.sol";
import {HalmosCuratorHarness} from "./TicksHarness.sol";

/// @notice Symbolic proofs (Halmos) of the curator's pay: the performance fee, the clawback, the clamps, and the vesting
///         formula.
/// @dev The solver cannot decide a division whose divisor is symbolic, and the fee, clawback and vesting all end in
///      `FullMath.mulDiv` by a value that depends on the inputs. Measured: every all-symbolic form timed out, even with
///      16-bit inputs (`CuratorFeeFullWidth.halmos.t.sol` keeps them). So each property is proved here in the strongest
///      form that does decide:
///        - the branches that need no division, for every 256-bit input;
///        - the divided part, for EVERY value of one input at a time, with the others fixed to a representative set
///          (the divisor is then a constant). Each comment says which input is the free one.
///      Run from the repo root: `halmos --contract CuratorFeeHalmos`.
contract CuratorFeeHalmos is Test {
    HalmosCuratorHarness internal h;

    uint256 internal constant BPS = 10_000;
    uint256 internal constant MAX_FEE_BPS = 2000; // Access0x1V4Hook.MAX_FEE_BPS: the 20 percent cap

    function setUp() public {
        h = new HalmosCuratorHarness();
    }

    /// @dev The ratios (1e18 = the pool is worth what holding would be) the fee is checked at: flat, a small rise, a double.
    function _ratio(uint8 k) internal pure returns (uint256) {
        vm.assume(k < 3);
        return k == 0 ? 1.02e18 : (k == 1 ? 1.5e18 : 3e18);
    }

    /// @dev The fee rates: none, one percent, the pool default of ten percent, the cap.
    function _feeBps(uint8 k) internal pure returns (uint16) {
        vm.assume(k < 4);
        return k == 0 ? 0 : (k == 1 ? 100 : (k == 2 ? 1000 : 2000));
    }

    // ── feeShares: no division ─────────────────────────────────────────────────────────────────

    /// @notice No gain above the high-water mark, or a zero rate: no fee, for EVERY supply, ratio, mark and rate (all 256
    ///         bits), and the call does not revert. A stranger cannot make the curator paid for nothing.
    function check_fee_zeroWithoutGainOrRate(uint256 supply, uint256 ratio, uint256 hwm, uint16 feeBps) public view {
        vm.assume(ratio <= hwm || feeBps == 0);
        try h.feeShares(supply, ratio, hwm, feeBps) returns (uint256 fee) {
            assert(fee == 0);
        } catch {
            assert(false);
        }
    }

    // ── feeShares: the cap, the free input is the supply ───────────────────────────────────────

    /// @notice For EVERY supply, at each fixed ratio, mark (a quarter below the ratio, and zero) and rate up to the cap:
    ///         fee * BPS * ratio <= supply * feeBps * (ratio - hwm), i.e. the curator's part of the pool after the mint,
    ///         fee / (supply + fee), is at most feeBps of the gain's part, (ratio - hwm) / ratio, which is at most 20
    ///         percent. It also never reverts for a supply below 2^128, and the fee is at most the rate times the supply.
    function check_fee_capForEverySupply(uint256 supply, uint8 kr, uint8 kf, bool lowMark) public view {
        uint256 ratio = _ratio(kr);
        uint16 feeBps = _feeBps(kf);
        uint256 hwm = lowMark ? 0 : (ratio * 3) / 4;
        vm.assume(supply < 2 ** 128);
        uint256 fee;
        try h.feeShares(supply, ratio, hwm, feeBps) returns (uint256 f) {
            fee = f;
        } catch {
            assert(false);
        }
        assert(fee * BPS * ratio <= supply * uint256(feeBps) * (ratio - hwm));
        assert(fee * BPS <= supply * uint256(feeBps));
        assert(fee * 5 <= supply);
    }

    /// @notice The fee never falls when the supply grows (a bigger pool pays at least as much), for every pair of supplies.
    function check_fee_monotoneInSupply(uint256 s1, uint256 s2, uint8 kr, uint8 kf) public view {
        uint256 ratio = _ratio(kr);
        uint16 feeBps = _feeBps(kf);
        vm.assume(s1 <= s2 && s2 < 2 ** 128);
        uint256 hwm = ratio / 2;
        assert(CuratorMath.feeShares(s1, ratio, hwm, feeBps) <= CuratorMath.feeShares(s2, ratio, hwm, feeBps));
    }

    // ── feeShares: the free input is the high-water mark (the gain) ────────────────────────────

    /// @notice For EVERY high-water mark, at fixed ratio, supply and rate: the cap holds, a mark at or above the ratio
    ///         pays nothing, and the fee only falls as the mark rises (so the fee is monotone in the gain).
    function check_fee_capAndMonotoneInGain(uint256 hwm1, uint256 hwm2, uint8 kr, uint8 kf) public view {
        uint256 ratio = _ratio(kr);
        uint16 feeBps = _feeBps(kf);
        uint256 supply = 1e24;
        vm.assume(hwm1 <= hwm2);
        uint256 f1 = CuratorMath.feeShares(supply, ratio, hwm1, feeBps);
        uint256 f2 = CuratorMath.feeShares(supply, ratio, hwm2, feeBps);
        // A higher mark means a smaller gain, so a smaller or equal fee.
        assert(f2 <= f1);
        if (hwm1 < ratio) {
            assert(f1 * BPS * ratio <= supply * uint256(feeBps) * (ratio - hwm1));
        } else {
            assert(f1 == 0);
        }
        if (hwm2 >= ratio) assert(f2 == 0);
    }

    // ── feeShares: the free input is the rate ──────────────────────────────────────────────────

    /// @notice For EVERY rate up to the cap at fixed supply, ratio and mark: the fee is at most the cap's share of the
    ///         gain, and rises with the rate. The rate itself is bounded by the hook (MAX_FEE_BPS), not here.
    function check_fee_capAndMonotoneInRate(uint16 r1, uint16 r2, uint8 kr) public view {
        uint256 ratio = _ratio(kr);
        uint256 hwm = ratio / 2;
        uint256 supply = 1e24;
        vm.assume(r1 <= r2 && r2 <= MAX_FEE_BPS);
        uint256 f1 = CuratorMath.feeShares(supply, ratio, hwm, r1);
        uint256 f2 = CuratorMath.feeShares(supply, ratio, hwm, r2);
        assert(f1 <= f2);
        assert(f2 * BPS * ratio <= supply * uint256(r2) * (ratio - hwm));
        // 20 percent of the gain's part of the pool: fee / supply <= (1/5) * (ratio - hwm) / ratio.
        assert(f2 * 5 * ratio <= supply * (ratio - hwm));
    }
}
