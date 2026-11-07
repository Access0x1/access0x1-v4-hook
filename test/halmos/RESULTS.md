# Symbolic checks (halmos): what is proved, what is not

Run from the repo root with `forge build --ast --force` first (halmos reads the AST), then
`halmos --contract <Contract> --function <check> --solver-timeout-assertion 20s --solver-timeout-branching 5s`.
A check is proved for ALL inputs inside its stated domain only when it says PASS. A TIMEOUT is not a proof and is not a failure:
the solver could not decide the exact multiply-and-divide arithmetic in the time given. The same properties are covered by the
10,000-run fuzz tests; none of the TIMEOUT rows is claimed anywhere as proved. Measured 2026-11-06, halmos with the yices solver.

| Contract | Check | Result |
|---|---|---|
| CompassBoundsHalmos | check_live_onlyFreshInRangePrices | PASS |
| CompassBoundsHalmos | check_live_refusesStaleFutureOutOfRange | PASS |
| CompassBoundsHalmos | check_gap_isAbsoluteDifference | PASS |
| CompassBoundsHalmos | check_allows_isTheBoundsCheck | PASS |
| CompassBoundsHalmos | check_observe_neverAboveLargestMove | TIMEOUT (71 s) |
| CuratorTicksHalmos | check_floorTo_roundsDownOntoGrid | PASS (2.4 s, spacings 1, 8, 60 separately) |
| CuratorTicksHalmos | check_floorTo_feeTierWindows | PASS (38 min) |
| CuratorTicksHalmos | check_usableTicks_everySpacing_1 | PASS (2.3 h) |
| CuratorTicksHalmos | manual_usableTicks_everySpacing_2 to 4 | not run: each takes hours, run by hand |
| CuratorTicksHalmos | check_inBounds_neverReverts | PASS |
| CuratorTicksHalmos | check_inBounds_yes_gridUsableCentreWidth | PASS |
| CuratorTicksHalmos | check_inBounds_yes_middleNearCentre | PASS |
| CuratorTicksHalmos | manual_inBounds_yes_endsNearCentre | TIMEOUT, so renamed manual_ |
| CuratorTicksHalmos | check_place_passesInBounds | PASS (51 min), away from the price edges |
| CuratorTicksHalmos | check_place_alwaysInsideUsableTicks | PASS (3.5 min), price inside the usable ticks |
| CuratorFeeHalmos | check_fee_zeroWithoutGainOrRate | PASS |
| CuratorFeeHalmos | check_fee_capForEverySupply, check_fee_capAndMonotoneInGain, check_fee_capAndMonotoneInRate | not finished in 5 min |
| CuratorFeeHalmos | check_fee_monotoneInSupply | TIMEOUT |
| CuratorClawVestHalmos | check_clamp_insideAndIdempotent, check_clampSigned_inside, check_vesting_endpoints | PASS |
| CuratorClawVestHalmos | check_clawback_edgeBranches, _middle_freeUnvested, _freeRatio, check_vesting_neverMoreThanTotal | TIMEOUT |
| CuratorClawVestHalmos | check_vesting_splitNeverBeatsWaiting | not finished in 5 min |
| CuratorFeeFullWidthHalmos | check_fullWidth_feeCap, check_fullWidth_clawbackBounded | TIMEOUT |

Edge finding HALMOS-1 (Info): with the price in the last partial spacing at either end of the tick range, the rule's own range
can be empty or refused by the curator bounds check. Found by this tool, recorded in `test/findings/HALMOS-1.t.sol.txt`; the
checks above are stated for prices inside the usable ticks. No real market sits at those prices.
