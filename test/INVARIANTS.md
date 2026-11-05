# Invariants and the tests that prove them

Every property below is run by `forge test`. Each one was sabotaged once (the code broken on purpose) and the test
went red; the sabotage is named in the commit that added it.

## The six properties, under the fuzzer (256 runs x 50 calls, every property checked after every call)

| # | Property | Test |
|---|---|---|
| 1 | Conservation: no exit is paid more than its share of what the pool holds | `invariant_noExitPaysMoreThanItsShare`, `invariant_sharesAddUp`, `invariant_claimsMatchIdle` |
| 2 | Exit: every holder, the curator included, can take out everything, in every reachable state | `invariant_everyoneCanExitNow`, `invariant_noExitPaysMoreThanItsShare`, `invariant_swapsAndExitsNeverFail` |
| 3 | No swap reverts because of the hook | `invariant_swapsAndExitsNeverFail`, `test_hostileStrategiesNeverBlockSwaps` |
| 4 | Every move holds Chainlink's price, never on a stale price, its event says the stored range, its width in bounds | `invariant_everyMoveHoldsTheCentre`, `invariant_rangeInBounds` |
| 5 | Fee: never above the pool's rate (at most 20%) of the gain above the high-water mark | `invariant_feeNeverAboveItsShareOfTheGain`, `testFuzz_FeeNeverAboveCap` |
| 6 | No admin: the only state-changing functions are the pool's actions, the share moves and the PoolManager's calls | `test_abiSurface_noAdminFunction` |

## What each promise needs, and its test

| Promise | Test |
|---|---|
| Liquidity managed inside the pool, many LPs, ERC-6909 shares | `invariant_sharesAddUp`, `invariant_claimsMatchIdle` |
| Fee only above the peak; a lost gain is clawed back, by how far it fell | `test_noFeeWithoutGain`, `test_clawbackInLivePoolKeepsVested`, `test_clawbackIsByLevelNotByCalls` |
| A strategy change waits 48 h; a removed strategy can only close | `test_strategyChangeNeverBefore48Hours`, `test_delistedStrategyClosesPoolButExitsStayOpen` |
| Signed ranges: bad signature, old nonce, past deadline, out of bounds all refused | `test_intentRefusals`, `test_intentWrongChainRefused`, `test_intentFromSafeCurator` |
| A rogue curator cannot leave the bounds | `testFuzz_rogueCuratorNeverLeavesTheBounds` |
| A rebalance never changes a holder's balance, never takes value | `testFuzz_rebalanceNeverChangesAHoldersBalance`, `testFuzz_rebalanceNeverTakesValue` |
| Migration in one call keeps every LP whole | `test_migrateMovesSharesInOneCall`, `test_migrateLeavesOtherLpsWhole` |
| A new curator's capacity grows only with its record | `test_capacityGrowsOnlyWithFees` |
| Exits stay open with no price, a removed strategy, or a hostile one | `test_withoutAPriceSwapsAndExitsGoOnAndNothingIsValued`, `test_delistedStrategyClosesPoolButExitsStayOpen` |
| A credential gates LPs, never swaps | `test_credentialGatesLpsNotSwaps`, `test_worldHumanGatesLpsNotSwaps` |
| Others build on a pool without a hook: a plug-in hears every deposit, withdrawal, migration and share transfer, exactly | `test_plugin_hearsDepositAndWithdraw`, `test_plugin_hearsMigrateOnBothPools`, `test_plugin_hearsTransfers`, `test_plugin_isStoredAndReadByTheLens` |
| A plug-in never blocks, never costs more than its 100,000 gas and the call, and cannot be skipped by short gas | `test_plugin_hostileNeverBlocks`, `testFuzz_plugin_fullGasOrNothing` |
| A plug-in never touches a swap, never stops a transfer, takes nothing, cannot nest a told action, and its calls back in keep the books | `test_plugin_neverOnTheSwapPath`, `test_plugin_hostileNeverBlocksATransfer`, `test_plugin_cannotTakeAnything`, `test_plugin_cannotNestAToldAction`, `test_plugin_reentryKeepsTheBooks` |
| The one limit, pinned: a transfer inside another contract's unlock is told there, a plug-in that opens its own delta fails that unlock (it takes nothing), and an exit never runs inside one | `test_plugin_limitATransferInsideAnUnlock` |
| The example plug-in's points: one per share per second, they follow the shares, carry across a migration, only the hook is heard, it fits its gas, and points add up exactly whatever moves | `test_points_onePerSharePerSecond`, `test_points_followTheShares`, `test_points_carryOnAfterAMigration`, `test_points_onlyTheHookIsHeard`, `test_points_fitTheirGas`, `testFuzz_points_addUpExactly` |
| A pool with no plug-in never reaches the plug-in library; an address with no code is refused | `test_plugin_noneNeverReachesTheLibrary`, `test_plugin_mustBeAContract` |
| The lens reads what the hook does: holdings are what holders take out, volatility is the 1/8 average, a fresh deposit never reads as a gain, a stale price is refused | `test_lens_holdingsAreWhatTheHoldersTakeOut`, `test_lens_volatilityIsTheEighthAverage`, `test_lens_valuesOnlyOnALivePrice`, `test_lens_noRegistryIsNeverCloseOnly` |
| A migration into a pool with no shares yet is refused whole | `test_migrateIntoAnEmptyPoolIsRefused` |
| All six properties hold with a plug-in attached that flips between listening, reverting, burning its gas and answering 180,000 bytes | the invariant suite (`MoodyPlugin`, `pluginMood`) |
| Born whole: the price source prices every token of its list from its first block, and refuses a list of unequal lengths, a repeated token or a bad feed; the strategy registry lists what it is given, with nothing queued, and refuses a zero strategy | `test_bornWithItsTokens`, `test_bornRefusesABadList`, `test_registry_bornWithItsList`, `test_registry_bornRefusesZero` |

Sabotaged 2026-11-05: the price source's constructor adding nothing from its list, and the same without its length
check; the registry's constructor listing nothing, and taking a zero strategy. Each named test went red.

## On forks (`./run.sh fork`)

| Property | Test |
|---|---|
| The price read fits its gas cap, which never changes after the deploy, four times over: every pair of the list, read cold against the live Chainlink feeds, on Unichain mainnet, Unichain Sepolia, Base Sepolia and Arbitrum Sepolia | `test/fork/PriceReadGas.fork.t.sol`: `test_unichain`, `test_unichainSepolia`, `test_baseSepolia`, `test_arbitrumSepolia` |
| The measurement can tell a warm read from a cold one: the same read warmed inside the call needs far less (ETH/USDC on Unichain: 63,478 cold, 18,478 warm) | `test_unichain_instrumentSeesWarmReads` |

Sabotaged 2026-11-05: `PRICE_GAS` set back to 60,000 failed all four chains (263,228 needed with headroom on Unichain
mainnet); a probe that never warms failed the control (63,478 both ways).

## Not yet built, so not yet proven

- The curator's record equals the sum of its moves (the record is not built).
- Shadow fees equal L x the change in fee growth inside the range (shadow mode is not built).
- A fork test against Arrakis's live contracts (open: how to reach a private vault on a fork).
