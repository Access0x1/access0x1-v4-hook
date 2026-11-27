# The proof, with the commands

Every number here was printed by the command next to it on 2026-11-22 at hook commit `f3cc7aa` (unless a line says otherwise), with forge 1.8.3 and solc 0.8.38 (`cancun`, `via_ir = false`, optimizer runs 1,000,000, `bytecode_hash = "none"`, 10,000 fuzz runs, invariants 64 runs of depth 64; `foundry.toml`).

## Tests

On 2026-11-27, at commit `142c7cf`, `forge test` printed `Ran 78 test suites in 207.81s (1397.41s CPU time): 801 tests passed, 0 failed, 0 skipped (801 total tests)`. The 12 added since `08c48bb` that morning are guideline G14 for the last six helper suites: every test of `test/AgentFloat.t.sol`, `test/TipJar.edges.t.sol`, `test/PrivateSwap.edges.t.sol`, `test/HumanRebate.edges.t.sol`, `test/StockDoor.one.t.sol` and `test/StockShelf.t.sol` now ends by asserting that the helper holds nothing (no coin, no ETH, no pool share, no PoolManager claim, no open approval) or, for the jar and the pot, exactly what its own public books say, and each suite fuzzes its ERC-20 path and native ETH or proves that ETH is refused. No existing line of those suites changed, and no helper was found holding anything. Earlier that day, at commit `08c48bb`, it printed `Ran 78 test suites in 151.22s (1060.82s CPU time): 789 tests passed, 0 failed, 0 skipped (789 total tests)`. The 19 added by then: the float's worth of a leave against what the exit pays (Chainlink below the range, above it, at any price, and a price stale for the pool: `test/FloatBook.outOfRange.t.sol`), the limit-order fuzzes and the pinned epoch test, the helpers' native-ETH tests, and the six earnings runs of `test/measure/` ([`EARNINGS.md`](EARNINGS.md)).

On 2026-11-26, at commit `affb435` (`src/` and `test/` unchanged since `29a4ad6`), `forge test` printed `Ran 75 test suites in 169.03s (1040.85s CPU time): 770 tests passed, 0 failed, 0 skipped (770 total tests)`.

On 2026-11-22, at `f3cc7aa`, `forge test` printed `Ran 68 test suites in 205.16s (1155.63s CPU time): 664 tests passed, 0 failed, 0 skipped (664 total tests)`: the counts of the table below. On 2026-11-24, with the AgentFloat limits and the cold review's fixes (the table below keeps the counts of 2026-11-22 but for the AgentFloat row), `forge test` printed `Ran 75 test suites in 173.82s (1081.32s CPU time): 770 tests passed, 0 failed, 0 skipped (770 total tests)`.

- `test/Mandate.address.t.sol` is the first test of the hook: the flags read from the address are exactly `0x28C8`, and the constructor refuses any other address.
- `test/Mandate.audit.t.sol` holds one test per finding of the cold audit of 2026-11-17 (A1 to A5; A6 and A7 are in the signed and native suites), each red on the code the audit read ([`FIXES.md`](../FIXES.md)).
- `test/Mandate.stranger.t.sol` calls every state-changing external function of the hook and of its helpers as an account with no role, no signature and no allowance; each one reverts or changes nothing that belongs to anyone else (17 tests). It found that a standing order's signed message did not carry the holder's address (fixed).
- `test/Mandate.quoter.t.sol` checks that Uniswap's own `V4Quoter` quotes every swap path to the unit of what the swap then pays: plain, exact output, a re-centre, a match with waiting swaps, a changing fee, a limit order fill, and a fuzz test over all of them.
- `test/Mandate.invariant.t.sol` runs random sequences of joins, exits, swaps, rounds of trading, settling up, Chainlink moves, arbitrage into the next block, a silent (stale) feed, share transfers and gifts, and checks after each call seven invariants: the holders' shares add up to the supply, the hook holds exactly the unreleased fee, the idle book is covered by the hook's claims, the hook holds no tokens but gifts, no exit of the sequence failed, the marks stay ordered, and every holder can leave at any price.
- The parts with focused tests and sabotage mutations but no fuzz test of their own: the signed range, the limit orders, the guard, `StockDoor`'s two-token join, `ChainlinkSource`, `PriceRelay` and the donation test. Every other part has at least one fuzz test.
- The six fork suites in `test/fork/` talk to a chain only when their variables are set: Arrakis, Draw and FloorToDollars need `ETHEREUM_RPC` and `BASE_RPC`; HumanCheck needs `WORLD_RPC` and `BASE_RPC`; RobinhoodChain needs `ROBINHOOD_RPC`; UnichainSepolia needs `UNICHAIN_SEPOLIA_RPC`. Without them each of their tests returns at once and counts as passed, which is what the run above did. Run with the variable set, the Robinhood Chain suite passed 15 of 15 at block 119,593,279 on 2026-11-20 (see [`ROBINHOOD.md`](ROBINHOOD.md)), and the Arrakis suite 2 of 2 on Ethereum and Base forks on 2026-11-21 (below).

| Suite | Tests |
|---|---|
| `test/AgentFloat.t.sol` | 85 (2026-11-27; 82 on 2026-11-24) |
| `test/Attribution.t.sol` | 1 |
| `test/ChainlinkSource.edges.t.sol` | 6 |
| `test/ChainlinkSource.t.sol` | 4 |
| `test/Compass.t.sol` | 14 |
| `test/CuratorRecipe.t.sol` | 3 |
| `test/FeeBook.t.sol` | 19 |
| `test/FeeCurve.t.sol` | 3 |
| `test/FeeSplit.t.sol` | 7 |
| `test/FloorToDollars.t.sol` | 21 |
| `test/HumanCheck.t.sol` | 9 |
| `test/HumanRebate.edges.t.sol` | 8 (2026-11-27) |
| `test/HumanRebate.t.sol` | 19 |
| `test/Ledger.t.sol` | 14 |
| `test/Mandate.address.t.sol` | 6 |
| `test/Mandate.audit.t.sol` | 8 |
| `test/Mandate.donate.t.sol` | 4 |
| `test/Mandate.edges.t.sol` | 6 |
| `test/Mandate.exit.t.sol` | 24 |
| `test/Mandate.fee.t.sol` | 7 |
| `test/Mandate.gas.t.sol` | 1 |
| `test/Mandate.gasShare.t.sol` | 2 |
| `test/Mandate.gate.t.sol` | 14 |
| `test/Mandate.guard.t.sol` | 2 |
| `test/Mandate.invariant.t.sol` | 1 |
| `test/Mandate.join.t.sol` | 19 |
| `test/Mandate.native.t.sol` | 11 |
| `test/Mandate.open.t.sol` | 22 |
| `test/Mandate.orders.t.sol` | 6 |
| `test/Mandate.plugins.t.sol` | 11 |
| `test/Mandate.quoter.t.sol` | 8 |
| `test/Mandate.receipts.t.sol` | 15 |
| `test/Mandate.registry.t.sol` | 8 |
| `test/Mandate.settle.t.sol` | 17 |
| `test/Mandate.share.t.sol` | 8 |
| `test/Mandate.signed.t.sol` | 3 |
| `test/Mandate.split.t.sol` | 8 |
| `test/Mandate.standing.t.sol` | 20 |
| `test/Mandate.steer.t.sol` | 12 |
| `test/Mandate.stranger.t.sol` | 17 |
| `test/Mandate.transfer.t.sol` | 6 |
| `test/Mandate.waits.t.sol` | 19 |
| `test/MandateStats.t.sol` | 6 |
| `test/PoolMath.t.sol` | 12 |
| `test/PotLists.t.sol` | 9 |
| `test/Price.t.sol` | 10 |
| `test/PriceMirror.t.sol` | 8 |
| `test/PriceRelay.edges.t.sol` | 3 |
| `test/PriceRelay.t.sol` | 3 |
| `test/Range.key.t.sol` | 2 |
| `test/Stock.paused.t.sol` | 4 |
| `test/StockDoor.one.t.sol` | 13 (2026-11-27) |
| `test/StockDoor.t.sol` | 3 |
| `test/StockGate.enter.t.sol` | 31 |
| `test/StockGate.price.t.sol` | 36 |
| `test/StockLens.t.sol` | 10 |
| `test/StockShelf.t.sol` | 9 (2026-11-27) |
| `test/TipJar.edges.t.sol` | 10 (2026-11-27) |
| `test/TipJar.t.sol` | 24 |
| `test/fork/Arrakis.fork.t.sol` | 2 |
| `test/fork/Draw.fork.t.sol` | 2 |
| `test/fork/FloorToDollars.fork.t.sol` | 2 |
| `test/fork/HumanCheck.fork.t.sol` | 2 |
| `test/fork/RobinhoodChain.fork.t.sol` | 15 |
| `test/fork/UnichainSepolia.fork.t.sol` | 2 |
| **68 suites** | **664** |

The 68 suites are in 65 files; a file with more than one test contract is counted once here, with all its tests.

## Coverage

`bash script/coverage.sh` runs `forge coverage --report lcov` over every test but the fork suites and sums the files under `src/`. On 2026-11-27, at commit `142c7cf`, it printed `coverage of src/: lines 2,671 of 2,672, branches 652 of 661, functions 398 of 398` (under coverage, 775 tests in 71 suites passed, 0 failed); at `08c48bb` that morning it printed the same three counts with 763 tests. The one line no test runs is `src/libraries/Orders.sol:76`, a refusal that cannot be reached. Earlier the same day, at `4b13879`, it printed lines 2,659 of 2,662, branches 647 of 660 and functions 397 of 397: the two FloatBook lines unrun then (the float's valuation of a pool position when Chainlink's price is below or above the pool's range) are run by `test/FloatBook.outOfRange.t.sol` now, and that file found the fault recorded in `FIXES.md` (the rounded-up worth left out the range's uncollected fees and the clawback). On the report of commit `34c3ca2` (2026-11-22, before the AgentFloat limits were added) it printed `coverage of src/: lines 2,309 of 2,310, branches 566 of 572, functions 336 of 336`. `bash script/coverage.sh --sum <file>` sums a saved report again.

## Sabotage

`script/sabotage.sh` breaks one rule at a time in `src/` and requires a failing test; a mutation that only breaks the compile does not count. It runs each mutation with 256 fuzz runs and 32 invariant runs.

- `ANCHORS_ONLY=1 bash script/sabotage.sh` counts the mutations without running a test: `sabotage: 526 red, 0 not caught or not applied` (2026-11-22); `sabotage: 596 red, 0 not caught or not applied` (2026-11-24, with the AgentFloat limits); `sabotage: 617 red, 0 not caught or not applied` (2026-11-24, after the cold review's fixes to the limits, plan 11 G2); `sabotage: 627 red, 0 not caught or not applied` (2026-11-27, at `08c48bb`: the ten added that day, four `book-exit-` for the float's upper worth, four `order-` for the epoch and the take's rounding, one for a wei of PrivateSwap's ETH refund and one for extra ETH sent to StockGate, each run red that day); `sabotage: 633 red, 0 not caught or not applied` (2026-11-27, at `142c7cf`: six more, one unit kept or booked short in each of AgentFloat, TipJar, PrivateSwap, HumanRebate, StockDoor and StockShelf, each run red that day at the suite's own nothing-held assertion). The 91 from 526 to 617: 35 added with PrivateSwap, `enterWithPermit` and TestBadges (26 `private-`, 5 `stockgate-`, 4 `testbadges-`), each set red in the commit that added it (`35e2e73`, `5be767c`, `485ddf6`), the per-trade cap and loss stop's own, and the cold review's 21. All 87 `float-`, `edge-float-` and `book-` mutations of AgentFloat and FloatBook, the 41 of 2026-11-21 among them, ran red in one run on 2026-11-24 (`sabotage: 76 red`, then the 11 `book-`); after the cold review's fixes, every mutation whose name holds `float` or `book` ran red again, 120 in all (`bash script/sabotage.sh float`: `sabotage: 90 red, 0 not caught or not applied`; `bash script/sabotage.sh book`: `sabotage: 37 red, 0 not caught or not applied`; the filter is a substring of the name, so the two runs share 7).
- Every one of the 526 has been run and was red, though not all in one run and not all in this checkout: 372 have their red run in `.forge/sabotage/` here (the latest, the 66 `edge-` mutations of the lines coverage found unrun, at `34c3ca2`); the other 154 (`stockgate-`, `float-`, `wait-`, `shelf-`, `lens-`, `order-`, `onesided-`, `door-`) are among the 395 of 2026-11-21, each run red then (347 in one run on 2026-11-20, then the 41 `float-`, 2 lens, 3 `protocol-fee` and 2 `quote-` mutations, each set red), and their logs are not in this checkout. `bash script/sabotage.sh <prefix>` runs a set again.
- `bash script/sabotage.sh <prefix>` runs only the mutations whose names start with the prefix.

## Static analysis

`bash script/analyze.sh` runs `forge lint`, slither and aderyn and compares every finding with `analysis/accepted.json`, where each accepted finding carries the reason it is not a defect. A new finding or an accepted one that no longer appears stops it. The same script checks the contract sizes, that the agent file `app/extend/public/mandate.agent.json` matches the build, and that [`ON-CHAIN.md`](ON-CHAIN.md) names every address of the chain record.

On 2026-11-27, at commit `08c48bb` (after FloatBook's change) and again at `142c7cf` (tests only since), it printed `analysis: 690 findings from aderyn, forge-lint, slither; 690 reviewed with a reason, 0 new, 0 stale`. On 2026-11-26, at commit `affb435` (`src/` unchanged since `29a4ad6`), it printed the same line. On 2026-11-21 it printed `analysis: 609 findings from aderyn, forge-lint, slither; 609 reviewed with a reason, 0 new, 0 stale`; `script/mainnet.sh` runs it again before every rehearsal and it passed at `f3cc7aa` on 2026-11-22.

## Sizes

`python3 script/sizes.py .forge/out`, bytes of runtime code (the limit is 24,576), 2026-11-22:

| Contract | Runtime bytes | Under the limit by |
|---|---|---|
| `Mandate` (the hook) | 23,959 | 617 |
| `Opening` (library) | 14,665 | 9,911 |
| `Money` (library) | 24,208 | 368 |
| `Curation` (library) | 20,509 | 4,067 |
| `Swapping` (library) | 8,399 | 16,177 |
| `Orders` (library) | 11,997 | 12,579 |
| `Waits` (library) | 10,916 | 13,660 |
| `StockDoor` (helper) | 11,897 | 12,679 |
| `StockGate` (helper, Robinhood Chain) | 21,395 | 3,181 |
| `StockLens` (helper, read-only) | 7,142 | 17,434 |
| `StockShelf` (helper) | 5,569 | 19,007 |
| `AgentFloat` (helper, Robinhood Chain; 2026-11-24) | 24,261 | 315 |
| `FloatBook` (library linked into AgentFloat; 2026-11-27, at `08c48bb`; 11,490 before the upper-worth fix) | 13,065 | 11,511 |
| `MandateStats` (helper, URC-3 stats) | 5,293 | 19,283 |
| `StrategyRegistry` (helper) | 1,661 | 22,915 |
| `ChainlinkSource` (price source) | 4,408 | 20,168 |
| `PriceRelay` | 3,364 | 21,212 |
| `PriceMirrorSender` | 2,946 | 21,630 |
| `PriceMirrorReceiver` | 1,675 | 22,901 |
| `HumanCheck` (helper, part R) | 1,096 | 23,480 |
| `HumanRebate` (helper, part R) | 15,592 | 8,984 |
| `TipJar` (helper, part R) | 12,826 | 11,750 |
| `FloorToDollars` (helper, part R) | 7,050 | 17,526 |

`Money` and the hook are the two closest to the limit.

## Gas

`forge test --match-contract MandateGasTest --isolate` writes `snapshots/mandate.json`, one number per path a person pays for, each call its own transaction (`test/Mandate.gas.t.sol`). `bash script/gas.sh 20 1000000` measures the same paths at two optimizer settings.

| Path | Gas |
|---|---|
| `open` (the curator starts a pool) | 277,943 |
| `join`, the first deposit | 441,796 |
| `join`, a later deposit | 253,659 |
| a swap, token0 for token1 (the first of its block: the rule asks and leaves the range) | 218,960 |
| a swap, token1 for token0 (a later swap of the block) | 198,424 |
| a swap that re-centres the range (the first of a block, after Chainlink moved 300 ticks) | 460,817 |
| `park` (a waiting swap) | 236,527 |
| a swap filled entirely by a waiting swap (the hook's delta) | 232,046 |
| `takeBack` | 102,261 |
| `place` (a limit order) | 231,129 |
| `cancel` | 113,577 |
| `exit` | 381,456 |

A re-centre is paid by the swap that triggers it: 460,817 against 218,960 for a first swap of a block that leaves the range alone. It happens at most once per block, and only when the range has left its bounds.

### The hook's own share of a swap

`forge test --match-contract MandateGasShareTest --isolate` writes `snapshots/mandate-share.json` (`test/Mandate.gasShare.t.sol`). It sends the same swap (same direction, same size, same price, the same ticks holding exactly the same liquidity) once through a pool with no hook and once through a Mandate pool. The difference is what the hook's callbacks cost. Uniswap's v4 hook security guide gives `beforeSwap` a target of 50,000 gas and a hard ceiling of 150,000, and `afterSwap` 30,000 and 100,000: together a target of 80,000 and a ceiling of 250,000.

| Swap | No hook | Mandate | The hook's share |
|---|---|---|---|
| token0 for token1, the first of its block | 140,723 | 218,956 | 78,233 |
| token1 for token0, a later swap of the block | 135,399 | 198,424 | 63,025 |
| filled entirely by a waiting swap (the hook's returned delta) | 123,643 | 232,046 | 108,403 |
| the first of a block after Chainlink moved the range out of its bounds (a re-centre) | 135,287 | 498,343 | 363,056 |

An ordinary swap is inside the guide's combined target (78,233 and 63,025 against 80,000), and the test fails if any of the first three passes the 250,000 ceiling (sabotaged: with the ceiling set to 60,000 it failed `first swap of a block: inside the guide's ceiling: 78233 >= 60000`). A re-centre is over the ceiling: it removes and adds the hook's whole range inside the swap. It happens at most once per block per pool, only after Chainlink's price moved the range out of its bounds, and the swap that triggers it pays for it. A wallet or router that sizes gas from `eth_estimateGas` sees the real figure.

## Not checked here

- **Arrakis, live.** Arrakis's v4 module does accept a Mandate pool (mask `0x28C8`, return-delta bit and all): `test/fork/Arrakis.fork.t.sol` passed 2 of 2 on 2026-11-21 against the live Arrakis factory, manager and `UniV4StandardModuleV2Private` on an Ethereum fork (block 26,466,916) and a Base fork (block 60,575,660), commit `e82dc68`. Run it with `ETHEREUM_RPC` and `BASE_RPC` set; without them its tests return at once. What is not checked is a vault on a live Mandate pool: there is none; the one main-network pool, on Ethereum, opened empty on 2026-11-26 ([`ON-CHAIN.md`](ON-CHAIN.md)).
- **The Mermaid diagrams** in [`HOW-IT-WORKS.md`](HOW-IT-WORKS.md) were not rendered on the build machine.
- **A clean clone** was last installed with `install-deps.sh` and tested when the suite had 192 tests, not since.
- **The CCIP mirror and the CRE relay** were tested against Chainlink's mocks and a stand-in forwarder, never a real router or forwarder.
- **Main networks.** Ethereum only, stage 1 (the hook, its price source, libraries, stats, pot, tip jar and floor helper; 15 transactions, all status 1, 2026-11-24); stage 2 opened its ETH/USDC pool empty and set the pot's terms on 2026-11-26 (nonces 72 and 73, both status 1), and the human stage named World ID's check on the pot the same day (nonces 74 to 77). Base, Unichain, Ink, Arc and Robinhood Chain are rehearsed on forks and not sent. Every deployment, each rehearsed on a fork before it was sent and source-verified in the same run, is in [`ON-CHAIN.md`](ON-CHAIN.md).

What the front end proves and does not is in `app/extend/PROVE.md`. Readings taken where the written design was silent are in [`FIXES.md`](../FIXES.md), one dated line each.
