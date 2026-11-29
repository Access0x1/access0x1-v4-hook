# The proof, with the commands

Every number here was printed by the command next to it on 2026-11-27 at hook commit `ce7dd66` (branch `s9`, `src/` and `test/` as on main `ce7dd66`), unless a line says otherwise, with forge 1.8.3 and solc 0.8.38 (`cancun`, `via_ir = false`, optimizer runs 1,000,000, `bytecode_hash = "none"`, 10,000 fuzz runs, invariants 64 runs of depth 64; `foundry.toml`). Each run went to a file under the machine's one-heavy-job lock.

## Tests

On 2026-11-29, at `afacc09` with this slice's two tests (`test/MandateStats.t.sol` gained the mirror case that leaves token0 idle, and `test/Mandate.audit.t.sol` gained the stated limit of a wait above 2^127 - 1 units), `FOUNDRY_FUZZ_SEED=0x2911 forge test` printed `Ran 97 test suites in 246.04s (1757.29s CPU time): 930 tests passed, 0 failed, 0 skipped (930 total tests)`. The day before, at `ce7dd66` with that slice's tests, the suite held 928 and printed 928 passed (`forge test --fuzz-seed 0x31055ea5fe82595e6102962d78967bf5a7c3ecdb55655dd00ac2f5e13d819a35`, 287.85 s).

On 2026-11-27, at `ce7dd66` itself, the suite was run with two fuzz seeds: `--fuzz-seed 0x31055ea5…9a35` printed `Ran 96 test suites in 266.83s (2008.66s CPU time): 922 tests passed, 0 failed, 0 skipped` and `--fuzz-seed 0x9b2e6c41d07a35f88e1c5ab3d64f02e7c19a8b5d3e7f60124c8d9ab0e5f3172d` printed `Ran 96 test suites in 279.69s (1906.82s CPU time): 922 tests passed, 0 failed, 0 skipped`.

After each run, `git status --short snapshots` printed nothing: the gas snapshots the runs wrote are the committed ones.

- `test/Mandate.address.t.sol` is the first test of the hook: the flags read from the address are exactly `0x28C8` (beforeInitialize, beforeAddLiquidity, beforeSwap, afterSwap and beforeSwapReturnDelta: the five callbacks the hook implements, and only those), and the constructor refuses any other address.
- `test/Mandate.audit.t.sol` holds one test per finding of the in-house cold read of 2026-11-17 (A1 to A5; A6 and A7 are in the signed and native suites), each red on the code that read was of ([`FIXES.md`](../FIXES.md)).
- `test/Mandate.review.*.t.sol`, `test/ChainlinkSource.review.t.sol`, `test/Mandate.review2.t.sol`, `test/Mandate.review3.t.sol` and `test/Mandate.review4.t.sol` hold the tests of the four cold reads of 2026-11-27 (below): each finding has a test that was red on the code the read was of.
- `test/Mandate.stranger.t.sol` calls every state-changing external function of the hook and of its helpers as an account with no role, no signature and no allowance; each one reverts or changes nothing that belongs to anyone else (17 tests).
- `test/Mandate.quoter.t.sol` (gate G-F4) checks that Uniswap's own `V4Quoter` quotes every swap path to the unit of what the swap then pays: plain, exact output, a swap that moves the range, a match with waiting swaps, a changing fee, a limit order fill, a swap larger than the range (refused as for any v4 pool), and a fuzz test over all of them. At `ce7dd66` all 8 passed, the fuzz test with 10,000 runs.
- `test/Mandate.invariant.t.sol` runs random sequences of joins, exits, swaps, rounds of trading, settling up, Chainlink moves, arbitrage into the next block, a silent (stale) feed, share transfers and gifts, and checks after each call eight invariants: the holders' shares add up to the supply, the hook holds exactly the unreleased fee, the idle book is covered by the hook's claims, the hook holds no tokens but gifts, no exit of the sequence failed, the marks stay ordered, every holder can leave at any price, and after every move at most one grid step's worth is idle. At `ce7dd66` it printed `MandateInvariantTest invariants (runs: 64, calls: 4096, reverts: 0)` and all 8 passed.
- The seven fork suites in `test/fork/` talk to a chain only when their variables are set: Arrakis, Draw and FloorToDollars need `ETHEREUM_RPC` and `BASE_RPC`; HumanCheck needs `WORLD_RPC` and `BASE_RPC`; RobinhoodChain needs `ROBINHOOD_RPC`; UnichainSepolia and PrivateSwap need `UNICHAIN_SEPOLIA_RPC`. Without them each of their tests returns at once and counts as passed, which is what the runs above did. Run with the variables set: the Robinhood Chain suite passed 15 of 15 at block 119,593,279 on 2026-11-20 (see [`ROBINHOOD.md`](ROBINHOOD.md)), not run against this build. On 2026-11-29 at hook commit `69491d2` (`src/` the same as at this build), `ETHEREUM_RPC=https://ethereum-rpc.publicnode.com BASE_RPC=https://mainnet.base.org forge test --match-path test/fork/<suite> -vv` printed, for the Arrakis suite, `2 tests passed, 0 failed, 0 skipped (2 total tests)`, forked at Ethereum block 26521487 and Base block 63859212 (it first passed 2 of 2 on 2026-11-21 at `e82dc68`, Ethereum block 26,466,916, Base block 60,575,660); and for the FloorToDollars suite (NFTX) `2 tests passed, 0 failed, 0 skipped (2 total tests)`, forked at Ethereum block 26521487 and Base block 63859236. What each proves is in the README, "Proven on forks of the live networks".

The tests per file, from the run of 2026-11-28:

| File | Tests |
|---|---|
| `test/AgentFloat.t.sol` | 85 |
| `test/Attribution.t.sol` | 1 |
| `test/ChainlinkSource.edges.t.sol` | 6 |
| `test/ChainlinkSource.review.t.sol` | 8 |
| `test/ChainlinkSource.t.sol` | 4 |
| `test/Compass.place.t.sol` | 6 |
| `test/Compass.t.sol` | 14 |
| `test/CuratorRecipe.t.sol` | 3 |
| `test/EthereumDraw.t.sol` | 15 |
| `test/FeeBook.t.sol` | 19 |
| `test/FeeCurve.t.sol` | 3 |
| `test/FeeSplit.t.sol` | 7 |
| `test/FloatBook.outOfRange.t.sol` | 4 |
| `test/FloorToDollars.t.sol` | 21 |
| `test/HumanCheck.t.sol` | 9 |
| `test/HumanRebate.edges.t.sol` | 8 |
| `test/HumanRebate.t.sol` | 21 (in 2 suites) |
| `test/KitPool.t.sol` | 8 |
| `test/Ledger.t.sol` | 14 |
| `test/Mandate.address.t.sol` | 6 |
| `test/Mandate.audit.t.sol` | 9 |
| `test/Mandate.donate.t.sol` | 4 |
| `test/Mandate.edges.t.sol` | 7 |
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
| `test/Mandate.orders.fuzz.t.sol` | 3 |
| `test/Mandate.orders.t.sol` | 7 |
| `test/Mandate.plugins.t.sol` | 11 |
| `test/Mandate.quoter.t.sol` | 8 |
| `test/Mandate.receipts.t.sol` | 15 |
| `test/Mandate.registry.t.sol` | 8 |
| `test/Mandate.review.fee.t.sol` | 7 |
| `test/Mandate.review.first.t.sol` | 16 |
| `test/Mandate.review.gap.t.sol` | 7 |
| `test/Mandate.review.place.t.sol` | 14 |
| `test/Mandate.review.waits.t.sol` | 8 |
| `test/Mandate.review2.t.sol` | 27 (in 6 suites) |
| `test/Mandate.review3.t.sol` | 15 (in 3 suites) |
| `test/Mandate.review4.t.sol` | 2 |
| `test/Mandate.review5.t.sol` | 5 |
| `test/Mandate.settle.t.sol` | 17 |
| `test/Mandate.share.t.sol` | 8 |
| `test/Mandate.signed.t.sol` | 3 |
| `test/Mandate.split.t.sol` | 8 |
| `test/Mandate.standing.t.sol` | 20 |
| `test/Mandate.steer.t.sol` | 14 |
| `test/Mandate.stranger.t.sol` | 17 |
| `test/Mandate.transfer.t.sol` | 6 |
| `test/Mandate.waits.t.sol` | 19 |
| `test/MandateStats.t.sol` | 7 |
| `test/PoolMath.t.sol` | 12 |
| `test/PotLists.t.sol` | 9 (in 2 suites) |
| `test/Price.t.sol` | 10 |
| `test/PriceMirror.t.sol` | 8 |
| `test/PriceRelay.edges.t.sol` | 3 |
| `test/PriceRelay.t.sol` | 3 |
| `test/PrivateSwap.edges.t.sol` | 14 (in 2 suites) |
| `test/PrivateSwap.t.sol` | 24 (in 2 suites) |
| `test/Range.key.t.sol` | 2 |
| `test/Stock.paused.t.sol` | 4 |
| `test/StockDoor.one.t.sol` | 13 |
| `test/StockDoor.t.sol` | 3 |
| `test/StockGate.enter.t.sol` | 41 |
| `test/StockGate.price.t.sol` | 36 |
| `test/StockLens.t.sol` | 10 |
| `test/StockShelf.t.sol` | 9 |
| `test/TestBadges.t.sol` | 5 |
| `test/TipJar.edges.t.sol` | 10 |
| `test/TipJar.t.sol` | 24 (in 2 suites) |
| `test/fork/Arrakis.fork.t.sol` | 2 |
| `test/fork/Draw.fork.t.sol` | 2 |
| `test/fork/FloorToDollars.fork.t.sol` | 2 |
| `test/fork/HumanCheck.fork.t.sol` | 2 |
| `test/fork/PrivateSwap.fork.t.sol` | 1 |
| `test/fork/RobinhoodChain.fork.t.sol` | 15 |
| `test/fork/UnichainSepolia.fork.t.sol` | 2 |
| `test/measure/Earnings.t.sol` | 7 |
| **85 files, 97 suites** | **930** |

## Coverage

`FORGE_SNAPSHOT_EMIT=false bash script/coverage.sh` runs `forge coverage --report lcov` over every test but the fork suites and sums the files under `src/`. At `ce7dd66`, with the 922 tests of 2026-11-27, it printed `coverage of src/: lines 2,847 of 2,848, branches 695 of 706, functions 424 of 424`. The one line no test runs is `src/libraries/Orders.sol:76` (`else revert IMandate.BadAction();`), a refusal the hook's own dispatch cannot reach. The 11 branches no test took, from `.forge/lcov.info`: early returns in `FloatBook.sol` (line 100, `shares == 0`; line 291, `amountIn == 0`), `HumanRebate.sol` (line 183, a dynamic-fee key) and `StockDoor.sol` (line 132, `shares == type(uint256).max`); the re-entry refusals in `HumanRebate.sol` (line 115, `Locked`) and `StockGate.sol` (line 189, `Busy`); the action refusals no dispatch reaches in `Money.sol` (line 221), `Orders.sol` (line 75, the branch into line 76) and `Waits.sol` (line 91); and two branches of the rule for a pool of both coins, both added in the fix round, in `Curation.sol` (line 268, the pool's tick has left the range but the range is next to the tick's grid step: not due; line 269, a due pool that does not float). Those two had no test since the rule tests were rewritten for D11a; `test/Mandate.review5.t.sol` (S9, after this coverage run) now drives a pool that holds both coins through both, and coverage was not run again after it. Afterwards `git status --short snapshots` printed nothing.

## Sabotage

`script/sabotage.sh` breaks one rule at a time in `src/` and requires a failing test; a mutation that only breaks the compile does not count. It runs each mutation with 256 fuzz runs and 32 invariant runs, and puts `src/` back after each.

- `ANCHORS_ONLY=1 bash script/sabotage.sh` (every row applied to `src/`, no test run) printed `sabotage: 709 red, 0 not caught or not applied` on 2026-11-29 at `afacc09` with this slice's tests (and the same on 2026-11-28 at `ce7dd66`).
- The rows of the fix round were run by name on 2026-11-28, one `bash script/sabotage.sh <prefix>` per prefix (the filter is a substring of the name): `rule-` 9 red and 2 not caught, `place-` 5 red, `gap-` 7 red, `move-` 15 red, `steer-` 6 red, `first-` 16 red and 1 not caught, `r2` 18 red, `r3` 7 red, `r4` 5 red. Before that, the three rows of the two-coin rule that a first whole run found not caught (`rule-moves-a-range-that-is-still-inside`, `rule-next-to-the-price-above-is-due`, `rule-looks-at-the-pools-price-while-it-floats`) were each run red by name against the new `test/Mandate.review5.t.sol`, which they now name. Of the three not caught in the prefix runs: `edge-rule-moves-a-signed-range-again` was then run red by name after `test/Mandate.edges.t.sol` was made to reach the due case (Chainlink falling below a one-coin pool's price in the block of a signed move); `edge-rule-tick-edge-unchecked` deletes `Compass.place`'s check that the candidates fit the ticks v4 allows, and is not caught because v4 refuses the same placement (`modifyLiquidity` with a tick out of bounds) inside the rule's try, so the move is skipped either way; `first-a-swap-that-moved-coin-is-kept` is known not caught (`FIXES.md`).
- The whole run in one go, on 2026-11-29 at `afacc09` (`bash script/sabotage.sh`, 1 hour 19 minutes, 256 fuzz runs and 32 invariant runs per row), printed `sabotage: 705 red, 4 not caught or not applied`. The four: `edge-rule-tick-edge-unchecked` and `first-a-swap-that-moved-coin-is-kept`, the two named above as not caught; and two that the fix round had left without a test that reaches them, `stats-idle-left-out` (the stats helper's token0 idle: since the hook places the range by what the pool holds, the one scenario left only token1 idle) and `audit-a5-got-unbounded` (the bound on a wait's `got`: since fix round D4 a wait fills only when that is no worse for the swapper than the pool, the scenario's first swap matched nothing and `got` stopped at 2^127 - 1). Both tests were repaired the same day, with no change under `src/`: the stats suite holds a case for each coin's idle, and the A5 test first trades the pool to Chainlink's price and asserts that `got` reaches `type(uint128).max - 1` before its last swap. Each row was then run by name: `sabotage: 1 red, 0 not caught or not applied`, twice. So of the 709 rows, 707 are caught and the 2 named above are not. Before the fix round the figure was `sabotage: 633 red, 0 not caught or not applied` (`ANCHORS_ONLY=1`, 2026-11-27, `142c7cf`), every row run red at some time though not in one run.

`bash script/sabotage.sh <prefix>` runs only the mutations whose names start with the prefix.

## Static analysis

`bash script/analyze.sh` runs `forge lint`, slither and aderyn and compares every finding with `analysis/accepted.json`, where each accepted finding carries the reason it is not a defect. A new finding or an accepted one that no longer appears stops it. On 2026-11-28 at `ce7dd66`, after this slice reviewed the fix round's findings, it printed `analysis: 720 findings from aderyn, forge-lint, slither; 720 reviewed with a reason, 0 new, 0 stale`. Before that review it printed `673 reviewed with a reason, 47 new, 17 stale`: the 17 were entries for lines the round removed (the earlier `steer(key, lower, upper, …)`, `uint48` blocks, the earlier `recentre` call) and are gone from `analysis/accepted.json`; the 47 were the same kinds on the new lines (13 forge-lint unsafe-typecast, 10 slither unused-return, 8 reentrancy-events, 5 boolean-cst, 2 incorrect-equality, 3 literal rules, and one each of timestamp, block-timestamp, cyclomatic-complexity, unused-return, uninitialized-local and unchecked-return), each now accepted with its reason; none was a fault.

## Sizes

`python3 script/sizes.py .forge/out`, bytes of runtime code (the limit is 24,576), at `ce7dd66` (2026-11-27, and the same to the byte on 2026-11-28) (gate G-F3: every contract under the limit; largest runtime 24,550, passed):

| Contract | Runtime bytes | Under the limit by |
|---|---|---|
| `Mandate` (the hook) | 23,973 | 603 |
| `Curation` (library) | 24,227 | 349 |
| `Money` (library) | 24,550 | 26 |
| `Opening` (library) | 20,357 | 4,219 |
| `Waits` (library) | 11,514 | 13,062 |
| `Orders` (library) | 11,997 | 12,579 |
| `Swapping` (library) | 8,769 | 15,807 |
| `ChainlinkSource` (price source) | 5,100 | 19,476 |
| `StockDoor` (helper) | 11,913 | 12,663 |
| `StockGate` (helper, Robinhood Chain) | 22,370 | 2,206 |
| `StockLens` (helper, read-only) | 7,148 | 17,428 |
| `StockShelf` (helper) | 5,569 | 19,007 |
| `AgentFloat` (helper, Robinhood Chain) | 24,261 | 315 |
| `FloatBook` (library linked into AgentFloat) | 13,073 | 11,503 |
| `MandateStats` (helper, URC-3 stats) | 5,308 | 19,268 |
| `StrategyRegistry` (helper) | 1,661 | 22,915 |
| `PriceRelay` | 3,364 | 21,212 |
| `PriceMirrorSender` | 2,946 | 21,630 |
| `PriceMirrorReceiver` | 1,675 | 22,901 |
| `HumanCheck` (helper) | 1,096 | 23,480 |
| `HumanRebate` (helper) | 15,592 | 8,984 |
| `TipJar` (helper) | 12,826 | 11,750 |
| `FloorToDollars` (helper) | 7,050 | 17,526 |
| `PrivateSwap` (helper) | 13,058 | 11,518 |

`Money`, `AgentFloat`, `Curation` and the hook are the closest to the limit.

## Gas

`forge test --match-contract MandateGasTest --isolate` writes `snapshots/mandate.json`, one number per path a person pays for, each call its own transaction (`test/Mandate.gas.t.sol`). `bash script/gas.sh 1000000` built at foundry.toml's setting and printed the same table to the unit on 2026-11-28 (`swap_zeroForOne 213,907`, `swap_oneForZero 188,843`, `swap_recentre 488,254`).

| Path | Gas |
|---|---|
| `open` (the curator starts a pool) | 278,438 |
| `join`, the first deposit (it makes the range) | 453,945 |
| `join`, a later deposit | 253,894 |
| a swap, token0 for token1 (the first of its block: the rule asks and leaves the range) | 213,907 |
| a swap, token1 for token0 (a later swap of the block) | 188,843 |
| a swap that moves the range (the first of a block, after Chainlink moved 900 ticks and the market followed it out of the range) | 488,254 |
| `park` (a waiting swap) | 236,549 |
| a swap filled entirely by a waiting swap (the hook's delta) | 233,194 |
| `takeBack` | 102,261 |
| `place` (a limit order) | 231,151 |
| `cancel` | 113,599 |
| `exit` | 381,500 |

A range move is paid by the swap that triggers it: 488,254 against 213,907 for a first swap of a block that leaves the range alone. It happens at most once per block, and only when the pool's tick has left the range. Before the fix round (2026-11-24) the first two swaps cost 218,960 and 198,424 and a move 460,817; the ordinary swaps are cheaper now, the move costs more because it places the range by what the pool holds.

### The hook's own share of a swap

`forge test --match-contract MandateGasShareTest --isolate` writes `snapshots/mandate-share.json` (`test/Mandate.gasShare.t.sol`). It sends the same swap (same direction, same size, same price, the same ticks holding exactly the same liquidity) once through a pool with no hook and once through a Mandate pool, and the difference is the hook's share. Uniswap's guidance: `beforeSwap` a target of 50,000 and a ceiling of 150,000, `afterSwap` 30,000 and 100,000; together 80,000 and 250,000.

| Swap | No hook | Mandate | The hook's share |
|---|---|---|---|
| a token0 sale, the first of its block | 140,723 | 213,903 | 73,180 |
| a token1 sale, a later swap of the block | 135,399 | 188,843 | 53,444 |
| filled entirely by a waiting swap (the hook's returned delta) | 123,643 | 233,194 | 109,551 |
| the first of a block after Chainlink moved 900 ticks and the market left the range (a move) | 165,910 | 502,035 | 336,125 |

The two ordinary swaps are inside the guide's combined target (73,180 and 53,444 against 80,000), the waiting-swap fill is inside the combined ceiling, and the test fails if any of the first three passes the 250,000 ceiling. The move is over the ceiling; it happens at most once per block per pool, and the swap that triggers it pays for it.

## The four cold reads of 2026-11-27

Each read was in-house: a reviewer who had not written the code read it cold, at one commit, and reported findings by severity. Every finding got a test that was red on the code the read was of, and the fix or the words that say why it is not changed ([`FIXES.md`](../FIXES.md), one dated line per reading; [`ASSUMPTIONS.md`](../ASSUMPTIONS.md) for what is not changed). An earlier in-house cold read of 2026-11-17 (A1 to A7) is held by `test/Mandate.audit.t.sol`.

| Read | Of commit | High | Medium | Low | Where it was answered |
|---|---|---|---|---|---|
| first | `2d46345`, the first Ethereum deployment's build (2026-11-24, since replaced; [`ON-CHAIN.md`](ON-CHAIN.md)) | 2 | 4 | 3 | fixed in S2 to S8 (D1 to D9): `e07a3f4` waiting orders, `3b3a3ec` the move term, `249c08f` the first deposit, `cb1a0c2` placement by holdings and the reset, `77a3c71` the move gap, `0334c4a` per-feed age limits, `ce7dd66` the kits open and deposit in one run |
| second | `77a3c71` | 0 | 3 | 4 | fixed in S11 on `1e5c1b3` (D10 to D14, D11a); R2-6 and R2-7 not changed, said in `ASSUMPTIONS.md` |
| third | `1e5c1b3` | 0 | 1 | 0 | fixed in S13 on `4e8da1f` (D15: the one-coin measure at Chainlink's price); four lines no test held got tests; of three suspicions one was real and is fixed |
| fourth | `4e8da1f` | 0 | 0 | 1 | code not changed; the words, and a test that each caller passes Chainlink's price, in S15 on `c9242fe`. Gate G-F5 passed |

What the fix round changed, in the hook's own terms: the range is placed by what the pool holds, and only when the pool's tick has left it (a grid step from the tick); a floating pool is first reset to Chainlink's price by the hook's own one-unit swap; a move needs the pool's price within the move gap of Chainlink's (the base fee in pips / 50: 10 ticks at 500 pips); the fee's move term is owed for 5 blocks; the curator signs a width (EIP-712 `Width`), never ticks; each feed has its own age limit (`addCoin(coin, aggregator, ageLimit)`); a first deposit needs at least 1,000 raw units of each coin and the pool's price within the move gap; OPEN refuses a base fee under 50 pips; the one-coin measure is taken at Chainlink's price.

## Not checked here, and not proven

- **Arrakis and NFTX, live.** Both are proven on forks only (Tests, above): Arrakis's v4 module accepts a Mandate pool (mask `0x28C8`, return-delta bit and all), and `FloorToDollars` sells an NFTX floor token for dollars through a Mandate pool. What is not checked is an Arrakis vault or a floor sale on a live Mandate pool: there is none; on Ethereum the fixed build's hook is live and its pool follows a day later ([`ON-CHAIN.md`](ON-CHAIN.md)).
- **The Mermaid diagrams** in [`HOW-IT-WORKS.md`](HOW-IT-WORKS.md) were not rendered on the build machine.
- **A clean clone** was last installed with `install-deps.sh` and tested when the suite had 192 tests, not since.
- **The CCIP mirror and the CRE relay** were tested against Chainlink's mocks and a stand-in forwarder, never a real router or forwarder.
- **Main networks.** Ethereum and Robinhood Chain. Ethereum: the fixed build's stage 1 (the hook `0xBd5A8F88C5e55A84b030c4D14EA21DF4Da1CA8C8`, its price source, libraries, stats, pot, tip jar and floor helper; 13 transactions at nonces 78 to 90, blocks 26516234 to 26516252, all status 1, 2026-11-28; Sourcify 12 of 12 match; `hooklist-check` 11 ok, 0 failed). Its stage 2 (the ETH/USDC pool and its first deposit, in one run) follows about a day later, because the price source counts a coin one day after it is listed; the rehearsed pool id is `0xa622ac6ec3d1bb6af09a0a253846f32ee2a918d48d1d532f87c584b733c646c8` (rehearsed, not live). World ID's payback and the draw are not set up yet on this kit. Robinhood Chain: the fixed build's kit (the hook `0x5B9B08C8971D36683a28c740780b77B9D826e8c8`, the door, the gate owned by the Safe with NVDA, TSLA, USDG, ETH and WETH on their Chainlink feeds, the stats helper, the pot, the tip jar, StockLens, StockShelf, AgentFloat and the linked libraries; 26 transactions at nonces 0 to 25, blocks 125414348 to 125414800, all status 1, 2026-11-28; Sourcify 16 of 16 match; Blockscout 9 of 16 verified on 2026-11-29, the hook not yet, being verified). Its NVDA/USDG and TSLA/USDG pools and their first deposits are not sent: they follow at least a day later, on a weekday while the stock feeds print; their run passed on a fork (`deployments/4663.rehearsal.json`, rehearsed, not live). Base, Unichain, Ink and Arc are rehearsed on forks and not sent. Every deployment, each rehearsed on a fork before it was sent and source-verified in the same run, is in [`ON-CHAIN.md`](ON-CHAIN.md).

- **What the design assumes.** [`ASSUMPTIONS.md`](../ASSUMPTIONS.md) says, per function, what each one takes as given and what is not changed: the second read's R2-6 and R2-7, the fourth read's L1 (after Chainlink has moved D ticks since the range was last placed, a free push can make the bound on what stays idle grow by 1.0001^(D/2); it stays a bound and no principal moves), a one-coin pool at the edge of the usable ticks, and OPEN and JOIN being two transactions in every kit.
- **What a provider earns.** [`EARNINGS.md`](EARNINGS.md) was run again at this build: with the fee curve on, Mandate's range never moved in the two main runs (every due move skipped with `PoolPriceOff`, 137 of 137 and 231 of 231: the reset of a floating two-coin pool is refused when the asking swap's limit is at or short of Chainlink's price, which every arbitrage swap's is), with a 1-unit swap past Chainlink's price opening each stream block it moved 367 times with 0 skipped, and with the fee fixed at the plain fee it ended below every plain position, so no earnings advantage is claimed for this build. The measure's provider-fee row counted the events of undone moves; the test is fixed (S9).
- **The old builds on chain.** The first Ethereum deployment (2026-11-24, the build the first cold read of 2026-11-27 faulted) is replaced by the fixed build's kit of 2026-11-28 ([`ON-CHAIN.md`](ON-CHAIN.md), "Ethereum, replaced"). The earlier Unichain Sepolia test deployment, also from before the fix round, is replaced by the fixed build's test kit of 2026-11-28 ([`ON-CHAIN.md`](ON-CHAIN.md), "Unichain Sepolia, replaced"). Nothing here is proven of the old builds.

What the front end proves and does not is in `app/extend/PROVE.md`. Readings taken where the written design was silent are in [`FIXES.md`](../FIXES.md), one dated line each.
