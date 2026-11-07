// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {CuratorMath} from "src/CuratorMath.sol";

/// @notice The fee cap and the clawback bound stated for ALL inputs at once. Halmos 0.3.3 with its default solver (yices)
///         does NOT decide these: measured 2026-11-06, every one of them times out (60 to 300 s), even with every input
///         limited to 8 bits, because `FullMath.mulDiv` divides by a value that is itself symbolic. They are kept so a
///         stronger solver (or a later Halmos) can be pointed at them, and are NOT part of the default run:
///         `halmos --contract CuratorFeeFullWidthHalmos --solver-timeout-assertion 300s`. The same properties are proved
///         one free input at a time in CuratorFee.halmos.t.sol and CuratorClawVest.halmos.t.sol.
contract CuratorFeeFullWidthHalmos is Test {
    /// @notice fee * BPS * ratio <= supply * feeBps * (ratio - hwm) for supply, ratio, mark below 2^64, rate up to the cap.
    function check_fullWidth_feeCap(uint64 supply, uint64 ratio, uint64 hwm, uint16 feeBps) public pure {
        vm.assume(feeBps <= 2000 && ratio > 0 && hwm < ratio);
        uint256 fee = CuratorMath.feeShares(supply, ratio, hwm, feeBps);
        assert(fee * CuratorMath.BPS * ratio <= uint256(supply) * feeBps * (ratio - hwm));
    }

    /// @notice The clawback is at most what is unvested, for every amount, ratio, mark and peak below 2^64.
    function check_fullWidth_clawbackBounded(uint64 unvested, uint64 ratio, uint64 base, uint64 level) public pure {
        assert(CuratorMath.clawback(unvested, ratio, base, level) <= unvested);
    }
}
