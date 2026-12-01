// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {FeeCurve} from "mandate/libraries/FeeCurve.sol";
import {FeeSplit} from "mandate/libraries/FeeSplit.sol";
import {PoolMath} from "mandate/libraries/PoolMath.sol";

/// @notice Symbolic checks (halmos): each `check_` must hold for EVERY input inside its stated bounds, not for sampled
///         inputs as a fuzz test does. The libraries are the deployed ones (`src/libraries`), compiled with the main
///         project's settings. Run: `cd halmos && halmos --loop 4`.
contract MandateMathCheck is Test {
    // ---- FeeCurve: the swap fee of a changing-fee pool

    /// The fee is never below the base and never above the pool's cap or 1%.
    function check_fee_between_base_and_cap(
        uint24 base,
        uint24 cap,
        uint24 gapSlope,
        uint24 moveSlope,
        uint256 gapTicks,
        uint256 moveTicks
    ) public pure {
        vm.assume(FeeCurve.valid(base, cap));
        vm.assume(gapTicks < 2 ** 21 && moveTicks < 2 ** 21);
        uint24 fee = FeeCurve.lpFee(base, cap, gapSlope, moveSlope, gapTicks, moveTicks);
        assert(fee >= base);
        assert(fee <= cap);
        assert(fee <= FeeCurve.MAX_SWAP_FEE);
    }

    /// A wider gap from Chainlink's price never lowers the fee.
    function check_wider_gap_never_lowers_fee(
        uint24 base,
        uint24 cap,
        uint24 gapSlope,
        uint24 moveSlope,
        uint256 g1,
        uint256 g2,
        uint256 moveTicks
    ) public pure {
        vm.assume(FeeCurve.valid(base, cap));
        vm.assume(g1 <= g2 && g2 < 2 ** 21 && moveTicks < 2 ** 21);
        uint24 low = FeeCurve.lpFee(base, cap, gapSlope, moveSlope, g1, moveTicks);
        uint24 high = FeeCurve.lpFee(base, cap, gapSlope, moveSlope, g2, moveTicks);
        assert(high >= low);
    }

    /// A swap pays the gap only in the pool's direction, and never more than the distance to Chainlink's price.
    function check_gap_only_in_its_direction(uint8 flow, int24 spot, int24 ref, bool zeroForOne) public pure {
        vm.assume(FeeCurve.validFlow(flow));
        uint256 g = FeeCurve.gap(flow, spot, ref, zeroForOne);
        uint256 d = spot > ref ? uint256(int256(spot) - int256(ref)) : uint256(int256(ref) - int256(spot));
        assert(g == 0 || g == d);
        if (spot == ref) assert(g == 0);
        bool away = spot > ref ? !zeroForOne : zeroForOne;
        if (spot != ref && flow == FeeCurve.AWAY && !away) assert(g == 0);
        if (spot != ref && flow == FeeCurve.TOWARD && away) assert(g == 0);
    }

    // ---- FeeSplit: the share list a pool names at open

    /// A list the hook accepts names no empty address and not the hook, gives every name a share, and adds to at most 100%.
    function check_accepted_list_adds_to_at_most_whole(
        address a0,
        address a1,
        address a2,
        uint16 b0,
        uint16 b1,
        uint16 b2,
        address hook
    ) public pure {
        address[] memory to = new address[](3);
        to[0] = a0;
        to[1] = a1;
        to[2] = a2;
        uint16[] memory bps = new uint16[](3);
        bps[0] = b0;
        bps[1] = b1;
        bps[2] = b2;
        if (!FeeSplit.valid(to, bps, hook)) return;
        assert(uint256(b0) + b1 + b2 <= 10_000);
        assert(b0 > 0 && b1 > 0 && b2 > 0);
        assert(a0 != address(0) && a1 != address(0) && a2 != address(0));
        assert(a0 != hook && a1 != hook && a2 != hook);
    }

    /// Dividing a fee by an accepted list never reverts and never pays out more than the fee: parts plus rest is the fee.
    function check_split_pays_exactly_the_fee(uint256 amount, uint16 b0, uint16 b1, uint16 b2) public pure {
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
        assert(parts[0] + parts[1] + parts[2] + rest == amount);
    }

    // ---- PoolMath: shares in and out of a pool

    /// A leaver is never paid more than the bucket holds.
    function check_leaver_never_paid_more_than_the_bucket(uint256 amount, uint256 shares, uint256 supply)
        public
        pure
    {
        vm.assume(amount < 2 ** 64 && supply < 2 ** 64 && supply > 0 && shares <= supply);
        assert(PoolMath.payoutOf(amount, shares, supply) <= amount);
    }

    /// A joiner pays at least what a leaver of the same shares is paid, and at most one unit more.
    function check_joiner_pays_at_least_what_a_leaver_gets(uint256 amount, uint256 shares, uint256 supply)
        public
        pure
    {
        vm.assume(amount < 2 ** 64 && supply < 2 ** 64 && supply > 0 && shares <= supply);
        uint256 cost = PoolMath.costOf(amount, shares, supply);
        uint256 paid = PoolMath.payoutOf(amount, shares, supply);
        assert(cost >= paid);
        assert(cost - paid <= 1);
    }
}
