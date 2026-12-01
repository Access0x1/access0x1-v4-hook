// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {FeeCurve} from "mandate/libraries/FeeCurve.sol";
import {FeeSplit} from "mandate/libraries/FeeSplit.sol";
import {PoolMath} from "mandate/libraries/PoolMath.sol";

/// @notice The controls. Each check here states something FALSE on purpose, one beside each proved check of
///         MandateMathCheck, so halmos must FAIL every one of them with a counterexample. A control that passed would mean
///         the proofs beside it prove nothing. Run: `cd halmos && halmos --contract MandateMathSabotage` (expect 0 passed).
contract MandateMathSabotage is Test {
    /// False: a fee that reaches the cap is allowed, so "always below the cap" must fail.
    function check_sabotage_fee_always_below_cap(
        uint24 base,
        uint24 cap,
        uint24 gapSlope,
        uint24 moveSlope,
        uint256 gapTicks,
        uint256 moveTicks
    ) public pure {
        vm.assume(FeeCurve.valid(base, cap));
        vm.assume(gapTicks < 2 ** 21 && moveTicks < 2 ** 21);
        assert(FeeCurve.lpFee(base, cap, gapSlope, moveSlope, gapTicks, moveTicks) < cap);
    }

    /// False: above Chainlink's price a zeroForOne swap moves toward it, and an AWAY-only pool charges it no gap.
    function check_sabotage_toward_swap_pays_away_gap(int24 spot, int24 ref) public pure {
        vm.assume(spot > ref);
        assert(FeeCurve.gap(FeeCurve.AWAY, spot, ref, true) > 0);
    }

    /// False: a list may add up to exactly 100%, so "always below 100%" must fail.
    function check_sabotage_list_always_below_whole(uint16 b0, uint16 b1, uint16 b2) public pure {
        address[] memory to = new address[](3);
        to[0] = address(0x1001);
        to[1] = address(0x1002);
        to[2] = address(0x1003);
        uint16[] memory bps = new uint16[](3);
        bps[0] = b0;
        bps[1] = b1;
        bps[2] = b2;
        if (!FeeSplit.valid(to, bps, address(0xBEEF))) return;
        assert(uint256(b0) + b1 + b2 < 10_000);
    }

    /// False: the parts and the rest add up to the fee, never to one unit more.
    function check_sabotage_split_pays_one_more(uint256 amount, uint16 b0, uint16 b1, uint16 b2) public pure {
        vm.assume(amount < 2 ** 128);
        address[] memory to = new address[](3);
        to[0] = address(0x1001);
        to[1] = address(0x1002);
        to[2] = address(0x1003);
        uint16[] memory bps = new uint16[](3);
        bps[0] = b0;
        bps[1] = b1;
        bps[2] = b2;
        vm.assume(FeeSplit.valid(to, bps, address(0xBEEF)));
        (uint256[] memory parts, uint256 rest) = FeeSplit.divide(amount, bps);
        assert(parts[0] + parts[1] + parts[2] + rest == amount + 1);
    }

    /// False: a joiner's cost rounds up and a leaver's payout rounds down, so they differ by one somewhere.
    function check_sabotage_cost_equals_payout(uint256 amount, uint256 shares, uint256 supply) public pure {
        vm.assume(amount < 2 ** 64 && supply < 2 ** 64 && supply > 0 && shares <= supply);
        assert(PoolMath.costOf(amount, shares, supply) == PoolMath.payoutOf(amount, shares, supply));
    }
}
