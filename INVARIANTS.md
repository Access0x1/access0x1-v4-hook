# Invariants

What must always hold, and the test that checks it. "Invariant" rows run over random sequences (`test/Mandate.invariant.t.sol`: joins, exits, swaps, trading bursts, settles, time, Chainlink moves and silences, arbitrage, transfers, gifts).

| # | Always true | Checked by |
|---|---|---|
| 1 | The shares of all holders add up to the supply | invariant `theSharesOfAllHoldersAddUpToTheSupply` |
| 2 | The hook holds exactly the curator's unreleased fee shares, no more | invariant `theHookHoldsExactlyTheUnreleasedFee` |
| 3 | A pool's idle book is covered by the hook's claims at the PoolManager | invariant `theIdleBookIsCoveredByTheHooksClaims` |
| 4 | The hook keeps no tokens of its own; a gift changes nothing | invariant `theHookHoldsNoTokensButGifts`; `test_exit_aGiftToTheHookOrThePoolManagerChangesNoPayout`; `test_ratio_isNotMovedByASwapOrAGift` |
| 5 | The fee marks stay ordered: window bottom <= window top <= high-water mark | invariant `theMarksStayOrdered` |
| 6 | No exit ever fails, with a live price or a stale one, and everyone can leave one after the other | invariants `noExitOfTheSequenceEverFailed`, `everyHolderCanLeave_withAnyPrice` |
| 7 | The address bits are the declared permissions, `0x28C8` | `test/Mandate.address.t.sol` |
| 8 | A range is inside its pool's bounds whenever it is placed or moved | `testFuzz_squeeze_noAnswerCanLeaveTheBounds`, `testFuzz_rule_theRangeIsInsideTheBoundsOrUnmoved`, `test_steer_...` |
| 9 | Only Chainlink moves the range and the ratio; swaps never do | `testFuzz_rule_swapsAloneNeverMoveTheRange`, `test_ratio_isNotMovedByASwapOrAGift` |
| 10 | The curator's fee is at most the cap of the gain, never below the mark, never faster than vesting | `testFuzz_fee_isNeverAboveTheCapOfTheGain`, `testFuzz_settle_theFeeIsNeverAboveTheCapOfTheGain`, `testFuzz_vest_neverPaysFasterThanTheSchedule` |
| 11 | Fee shares minted = released + burned + still unreleased | `testFuzz_settle_conservesFeeSharesOverAnySequence` |
| 12 | A join then an exit never pays out more than was paid in; many small exits never beat one big one | `testFuzz_joinThenExit_neverProfits`, `testFuzz_manySmallExitsNeverBeatOneBigExit` (and the same in `test/PoolMath.t.sol`) |
| 13 | A join never lowers, and an exit never takes more than, the liquidity behind each share | `testFuzz_join_neverLowersTheLiquidityBehindEachShare`, `testFuzz_exit_neverTakesMoreLiquidityThanTheSharesSlice` |
| 14 | A swap fee is never above the pool's cap, and the cap never above 1% | `test_fee_isBasePlusGapPlusMove...`, `test_open_aCurveAboveOnePercent...` |
| 15 | A waiting swap's owner never gives more than Chainlink's price for what they get | `testFuzz_wait_roundingNeverFavoursTheSwapper` |

Not covered by an invariant run: limit orders, waiting swaps, SWITCH, signed ranges and the fee curve are not actions of the random sequences; rows 14 and 15 and their own tests are the coverage they have.
