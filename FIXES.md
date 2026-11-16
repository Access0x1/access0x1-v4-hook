# FIXES: what pass 2 decided where the pseudocode was silent

One dated line per reading: what was unclear, what the code does, where it is tested. Nothing is deleted.

- 2026-11-16 (FeeBook, clawback): the plan did not say what stops the same fall from burning twice. The window has its own top (`clawTop`): a clawback lowers it to the ratio just measured; the high-water mark never falls, so a curator is not paid again for a gain already paid. 02 section 4 says so now. Tests: `test_clawback_theSameDipIsNeverChargedTwice`, `testFuzz_clawback_isBoundedAndMonotone`.
- 2026-11-16 (FeeBook, deadband): no ratio deadband. A tiny dip burns a proportional sliver of the unreleased fee. A deadband needs measured price noise, which this pass does not have.
- 2026-11-16 (FeeBook, vest restart): a new fee restarts vesting of everything unreleased over the pool's vesting length (older fee vests slower, never faster). Test: `test_fee_aNewFeeRestartsVesting`.
