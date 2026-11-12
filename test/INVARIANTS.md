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

## No upgrade, read from the code (owner's rule, 2026-11-05)

Nothing in the kit can be upgraded. This is read from the code at each address, not from what the source says:
- no proxy slot is set (EIP-1967 implementation, admin and beacon; EIP-1822; zeppelinos);
- no SELFDESTRUCT or CALLCODE can run;
- only the hook DELEGATECALLs, into four libraries (and the Modes library on into the CoW and Limits libraries) whose addresses are constants of their own code;
- each library's code is exactly its compiled code, and it delegates to nothing, except Modes, which delegates only to the CoW and Limits libraries.

After the deploy only two lists change: the price source can add a token (never change one's feed), and the registry's
listings change, each one 48 hours in public.

| Where | Test |
|---|---|
| The compiled kit (the hook, the six libraries, lens, strategy, registry, price source, World registry, example plug-in) | `test_noContractOfTheKitCanBeUpgraded` |
| The instrument catches a real upgradeable proxy (OpenZeppelin's ERC1967Proxy), by its slot and by its DELEGATECALL | `test_instrument_catchesARealProxy` |
| The instrument reads code, not data: SELFDESTRUCT after a JUMPDEST runs; a 0xFF in push data, or after a terminator with no JUMPDEST, does not | `test_instrument_readsCodeNotData` |
| Every live deploy: `script/deploy.sh <chain> <sender> read` (and every rehearsal and send) runs `script/no-upgrade.py` on the record's addresses and on the libraries each hook's code names | read-back line `no upgrade path`; Unichain Sepolia 11 of 11 ok at block 67,080,818; Unichain's USDC proxy fails it (control) |

Sabotaged 2026-11-05: a lens function that delegates broke `test_noContractOfTheKitCanBeUpgraded` ("lens: it
delegates"); a SELFDESTRUCT in a linked library broke it ("library: it can SELFDESTRUCT").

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
| The curator's record (`lens.record`) is the sum of its own pools' moves as the hook's `Moved` log tells them, signed moves apart, another curator's pool never counted; its ratios add up from the lens's per-pool read; a list out of order or naming a pool twice, or the zero curator, is refused; an empty pool is not judged, nor any pool without a live price | `testFuzz_recordEqualsSumOfMoves` (four pools, two curators, eight rounds of Chainlink moves, rule and signed moves by the seed), `test_record_refusesARepeatOrNoCurator` |
| All six properties hold with a plug-in attached that flips between listening, reverting, burning its gas and answering 180,000 bytes | the invariant suite (`MoodyPlugin`, `pluginMood`) |
| Born whole: the price source prices every token of its list from its first block, and refuses a list of unequal lengths, a repeated token or a bad feed; the strategy registry lists what it is given, with nothing queued, and refuses a zero strategy | `test_bornWithItsTokens`, `test_bornRefusesABadList`, `test_registry_bornWithItsList`, `test_registry_bornRefusesZero` |

Sabotaged 2026-11-05: the price source's constructor adding nothing from its list, and the same without its length
check; the registry's constructor listing nothing, and taking a zero strategy. Each named test went red.

Sabotaged 2026-11-05 (the record): signed moves not added (0 != 12), the order not checked (a repeat was taken), another
curator's pools counted (4 != 3, and a stranger had a record of 2), an empty pool judged (2 != 1). Each named test went
red.

## The two order books, under the fuzzer

Each mode's campaign runs the six properties above again, on a hook of that mode, with a handler that also uses its
orders. In both, `invariant_claimsMatchIdle` says the hook's PoolManager claims in a currency are the pools' idle amounts
plus what the orders hold, and the other mode's book holds nothing.

**CoW mode** (`test/Access0x1V4Hook.cow.invariant.t.sol`: swaps that wait, owners taking orders back, anyone closing
them, every plain swap possibly matched):

| Property | Test |
|---|---|
| A valid wait and an owner's withdrawal never revert; a close reverts only `BelowLimit` at the limit's edge, with nothing moved | `invariant_waitsAndOrderExitsNeverFail` |
| Every match and every closing sale pays the maker at least its limit, to the unit | `invariant_everyFillHonoursItsLimit` |
| Every owner leaving is paid exactly what the book owed | `invariant_ownersArePaidWhatTheyAreOwed` |
| What the orders hold covers every open order's unsold part and proceeds | `invariant_heldCoversWhatIsOwed` |
| From any state reached, every owner takes every order back at once, paid exactly, and then nothing is held | `invariant_everyOwnerCanLeaveNow` |

**Routed mode, limit orders** (`test/Access0x1V4Hook.limits.invariant.t.sol`: orders from dust to four and a half
buckets' caps, cancels while open, takes once filled, swaps of 1 to 12 spacings):

| Property | Test |
|---|---|
| No place (other than one refused `TooSmall` or `TooLarge`), cancel or take reverts, and no fill that had its full gas fails | `invariant_orderCallsNeverFail` |
| Every fill happens only once the price has passed its whole bucket, at no worse than the bucket's own price | `invariant_everyFillIsPastItsBucket_AtNoWorseThanItsPrice` |
| Every owner leaving is paid exactly what the book owed; every cancel and take moves exactly what its event says | `invariant_ownersArePaidWhatTheyAreOwed` |
| Each bucket's position is exactly its open epoch's liquidity, its bitmap bit set exactly when it holds any, each side's counts and bounds right | `invariant_bucketsAreExactlyTheirOpenEpochs` |
| What the hook holds for orders is exactly what the filled epochs keep | `invariant_heldIsExactlyWhatTheEpochsKeep` |
| From any state reached, every owner takes every order back at once, paid exactly, and then nothing is held | `invariant_everyOwnerCanLeaveNow` |
| No bucket's open epoch holds more than its cap (an eighth of a tick's most liquidity), so the fund always has half of every tick | `invariant_noBucketHoldsMoreThanItsCap` |

Sabotaged 2026-11-05: a bucket's room doubled broke `invariant_noBucketHoldsMoreThanItsCap`; a fill that leaves the
bucket's bitmap bit set broke `invariant_bucketsAreExactlyTheirOpenEpochs` and `invariant_orderCallsNeverFail`.

## On forks (`./run.sh fork`)

| Property | Test |
|---|---|
| The price read fits its gas cap, which never changes after the deploy, four times over: every pair of the list, read cold against the live Chainlink feeds, on Unichain mainnet, Unichain Sepolia, Base Sepolia and Arbitrum Sepolia | `test/fork/PriceReadGas.fork.t.sol`: `test_unichain`, `test_unichainSepolia`, `test_baseSepolia`, `test_arbitrumSepolia` |
| The measurement can tell a warm read from a cold one: the same read warmed inside the call needs far less (ETH/USDC on Unichain: 63,478 cold, 18,478 warm) | `test_unichain_instrumentSeesWarmReads` |

Sabotaged 2026-11-05: `PRICE_GAS` set back to 60,000 failed all four chains (263,228 needed with headroom on Unichain
mainnet); a probe that never warms failed the control (63,478 both ways).

## Not yet built, so not yet proven

- Shadow fees equal L x the change in fee growth inside the range (shadow mode is not built).
- A fork test against Arrakis's live contracts (open: how to reach a private vault on a fork).
