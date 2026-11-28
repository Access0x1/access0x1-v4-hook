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
| 8 | A pool's first range is inside its bounds; every later range keeps a width the bounds allow (the rule keeps the width, a signed width is checked by `Compass.widthAllowed`); while the pool's price is inside the range, or the range is next to it, the range never moves | `testFuzz_squeeze_noAnswerCanLeaveTheBounds`, `testFuzz_rule_theRangeIsNextToThePriceOrUnmoved`, `testFuzz_rule_whileThePriceIsInsideTheRange_theRangeNeverMoves`, `test_steer_theWidthIsBounded_andSigned` |
| 9 | Swaps alone never put the range across Chainlink's price; neither a swap nor a gift moves the value ratio | `testFuzz_rule_swapsAloneNeverPutTheRangeAcrossChainlinksPrice`, `test_ratio_isNotMovedByASwapOrAGift` |
| 10 | The curator's fee is at most the cap of the gain, never below the mark, never faster than vesting | `testFuzz_fee_isNeverAboveTheCapOfTheGain`, `testFuzz_settle_theFeeIsNeverAboveTheCapOfTheGain`, `testFuzz_vest_neverPaysFasterThanTheSchedule` |
| 11 | Fee shares minted = released + burned + still unreleased | `testFuzz_settle_conservesFeeSharesOverAnySequence` |
| 12 | A join then an exit never pays out more than was paid in; many small exits never beat one big one | `testFuzz_joinThenExit_neverProfits`, `testFuzz_manySmallExitsNeverBeatOneBigExit` (and the same in `test/PoolMath.t.sol`) |
| 13 | A join never lowers, and an exit never takes more than, the liquidity behind each share | `testFuzz_join_neverLowersTheLiquidityBehindEachShare`, `testFuzz_exit_neverTakesMoreLiquidityThanTheSharesSlice` |
| 14 | A swap fee is never above the pool's cap, and the cap never above 1% | `test_fee_isBasePlusGapPlusMove...`, `test_open_aCurveAboveOnePercent...` |
| 15 | A waiting swap's owner never gives more than Chainlink's price for what they get; a wait in front never pays the swapper less than the pool alone (3 units of rounding), never past the swap's own price limit | `testFuzz_wait_roundingNeverFavoursTheSwapper`, `testFuzz_review_aWaitInFront_neverPaysTheSwapperLessThanThePoolAlone`, `test_review_aSwapIsNeverFilledPastItsOwnPriceLimit` |
| 16 | After every move at most one grid step's worth of the pool's value sits idle, and no coin is forgotten | invariant `afterEveryMoveAtMostOneGridStepIsIdle`; `testFuzz_place_afterEveryMove_atMostOneGridStepIsIdle`, `testFuzz_place_aMoveForgetsNoCoin` |
| 17 | A pool that holds one coin always gets a range that holds it, on that coin's side of both prices, whatever price a stranger pushes the pool to | `testFuzz_place_aOneCoinPool_alwaysGetsARangeThatHoldsIt`, `testFuzz_D11_aOneCoinRangeNeverStraddlesEitherPrice`, `testFuzz_D15_aStrangersPushNeverLeavesTheProvidersCoinIdle` |
| 18 | A push of the pool's price inside the move gap (base fee / 50 ticks), a move and the trade back never pay the pusher; a move beyond the gap is refused | `testFuzz_gap_aPushInsideTheGap_aMove_andTheTradeBack_neverPayThePusher`, `testFuzz_gap_aSignedWidthBeyondTheGap_revertsPoolPriceOff` |
| 19 | The fee's move term is the drift since the pool's last swap when that swap is at most 5 blocks back, else 0, stays owed 5 blocks from the block it grew in, and is never above the cap | `testFuzz_theMoveTerm_isTheDriftWhenRecent_elseZero_neverAboveTheCap`, `test_D10_theMoveIsOwedTwoAndFiveBlocksOn_andForgottenSixBlocksOn` |
| 20 | The first deposit lands on Chainlink's price, holds at least 1,000 raw units of each coin, and moves no coin of anyone else | `testFuzz_first_landsOnChainlinksPrice_balanced`, `test_first_theSmallestAcceptedFirstDeposit_holdsAtLeastAThousandOfEachCoin`, `test_first_theAlignmentMovesNoCoin_onlyTheDepositArrives` |
| 21 | Each feed counts only within its own age limit | `testFuzz_eachFeedAgainstItsOwnLimit` |

Not covered by an invariant run: limit orders, waiting swaps, SWITCH, signed widths and the fee curve are not actions of the random sequences; rows 14, 15, 18 and 19 and their own tests are the coverage they have.

The fix round's tests (the four in-house cold reads of 2026-11-27, `docs/PROOF.md`) are in `test/Mandate.review.*.t.sol`, `test/Mandate.review2.t.sol`, `test/Mandate.review3.t.sol`, `test/Mandate.review4.t.sol` and `test/ChainlinkSource.review.t.sol`; each finding's test asserts what must hold and failed on the code the read was of.
