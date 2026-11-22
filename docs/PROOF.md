# The proof, with the commands

Every number here was printed by the command next to it on 2026-11-21, with forge 1.8.3 and solc 0.8.38 (`cancun`, `via_ir = false`, optimizer runs 1,000,000, `bytecode_hash = "none"`, 10,000 fuzz runs, invariants 64 runs of depth 64; `foundry.toml`).

## Tests

`forge test` printed `Ran 51 test suites in 77.49s (467.83s CPU time): 528 tests passed, 0 failed, 0 skipped (528 total tests)`.

- `test/Mandate.address.t.sol` is the first test of the hook: the flags read from the address are exactly `0x28C8`, and the constructor refuses any other address.
- `test/Mandate.audit.t.sol` holds one test per finding of the cold audit of 2026-11-17 (A1 to A5; A6 and A7 are in the signed and native suites), each red on the code the audit read ([`FIXES.md`](../FIXES.md)).
- `test/Mandate.stranger.t.sol` calls every state-changing external function of the hook and of its helpers as an account with no role, no signature and no allowance; each one reverts or changes nothing that belongs to anyone else (17 tests). It found that a standing order's signed message did not carry the holder's address (fixed).
- `test/Mandate.quoter.t.sol` checks that Uniswap's own `V4Quoter` quotes every swap path to the unit of what the swap then pays: plain, exact output, a re-centre, a match with waiting swaps, a changing fee, a limit order fill, and a fuzz test over all of them.
- `test/Mandate.invariant.t.sol` runs random sequences of joins, exits, swaps, rounds of trading, settling up, Chainlink moves, arbitrage into the next block, a silent (stale) feed, share transfers and gifts, and checks after each call seven invariants: the holders' shares add up to the supply, the hook holds exactly the unreleased fee, the idle book is covered by the hook's claims, the hook holds no tokens but gifts, no exit of the sequence failed, the marks stay ordered, and every holder can leave at any price.
- The parts with focused tests and sabotage mutations but no fuzz test of their own: the signed range, the limit orders, the guard, `StockDoor`'s two-token join, `ChainlinkSource`, `PriceRelay` and the donation test. Every other part has at least one fuzz test.
- The two fork suites talk to a chain only when `UNICHAIN_SEPOLIA_RPC` or `ROBINHOOD_RPC` is set. Without it each of their tests returns at once and counts as passed, which is what the run above did. Run with the variable set, the Robinhood Chain suite passed 15 of 15 at block 119,593,279 on 2026-11-20; see [`ROBINHOOD.md`](ROBINHOOD.md).

| Suite | Tests |
|---|---|
| `test/AgentFloat.t.sol` | 33 |
| `test/Attribution.t.sol` | 1 |
| `test/ChainlinkSource.t.sol` | 4 |
| `test/Compass.t.sol` | 14 |
| `test/CuratorRecipe.t.sol` | 3 |
| `test/FeeBook.t.sol` | 19 |
| `test/FeeCurve.t.sol` | 3 |
| `test/FeeSplit.t.sol` | 7 |
| `test/Ledger.t.sol` | 14 |
| `test/Mandate.address.t.sol` | 6 |
| `test/Mandate.audit.t.sol` | 8 |
| `test/Mandate.donate.t.sol` | 4 |
| `test/Mandate.exit.t.sol` | 24 |
| `test/Mandate.fee.t.sol` | 6 |
| `test/Mandate.gas.t.sol` | 1 |
| `test/Mandate.gasShare.t.sol` | 2 |
| `test/Mandate.gate.t.sol` | 14 |
| `test/Mandate.guard.t.sol` | 2 |
| `test/Mandate.invariant.t.sol` | 1 |
| `test/Mandate.join.t.sol` | 19 |
| `test/Mandate.native.t.sol` | 11 |
| `test/Mandate.open.t.sol` | 22 |
| `test/Mandate.orders.t.sol` | 5 |
| `test/Mandate.plugins.t.sol` | 11 |
| `test/Mandate.quoter.t.sol` | 8 |
| `test/Mandate.receipts.t.sol` | 13 |
| `test/Mandate.registry.t.sol` | 7 |
| `test/Mandate.settle.t.sol` | 17 |
| `test/Mandate.share.t.sol` | 7 |
| `test/Mandate.signed.t.sol` | 3 |
| `test/Mandate.split.t.sol` | 8 |
| `test/Mandate.standing.t.sol` | 20 |
| `test/Mandate.steer.t.sol` | 12 |
| `test/Mandate.stranger.t.sol` | 17 |
| `test/Mandate.transfer.t.sol` | 6 |
| `test/Mandate.waits.t.sol` | 19 |
| `test/MandateStats.t.sol` | 6 |
| `test/PoolMath.t.sol` | 12 |
| `test/Price.t.sol` | 10 |
| `test/PriceMirror.t.sol` | 8 |
| `test/PriceRelay.t.sol` | 3 |
| `test/Range.key.t.sol` | 2 |
| `test/Stock.paused.t.sol` | 4 |
| `test/StockDoor.one.t.sol` | 11 |
| `test/StockDoor.t.sol` | 3 |
| `test/StockGate.enter.t.sol` | 31 |
| `test/StockGate.price.t.sol` | 34 |
| `test/StockLens.t.sol` | 9 |
| `test/StockShelf.t.sol` | 7 |
| `test/fork/RobinhoodChain.fork.t.sol` | 15 |
| `test/fork/UnichainSepolia.fork.t.sol` | 2 |
| **51 suites** | **528** |

## Sabotage

`script/sabotage.sh` breaks one rule at a time in `src/` and requires a failing test; a mutation that only breaks the compile does not count. It runs each mutation with 256 fuzz runs and 32 invariant runs.

- `ANCHORS_ONLY=1 bash script/sabotage.sh` counts the mutations without running a test: `sabotage: 395 red, 0 not caught or not applied`.
- Every one of the 395 has been run and was red, though not all in one run: 347 in one run on 2026-11-20 (346 red; the survivor, a token read that answers less than a word, got two tests and is red), then the 41 AgentFloat mutations (`bash script/sabotage.sh float-`), the 2 lens mutations, the 3 protocol-fee mutations (`protocol-fee`) and the 2 quoter mutations (`quote-`), each set red.
- `bash script/sabotage.sh <prefix>` runs only the mutations whose names start with the prefix.

## Static analysis

`bash script/analyze.sh` runs `forge lint`, slither and aderyn and compares every finding with `analysis/accepted.json`, where each accepted finding carries the reason it is not a defect. A new finding or an accepted one that no longer appears stops it. The same script checks the contract sizes, that the agent file `app/extend/public/mandate.agent.json` matches the build, and that [`ON-CHAIN.md`](ON-CHAIN.md) names every address of the chain record.

On 2026-11-21 it printed `analysis: 471 findings from aderyn, forge-lint, slither; 471 reviewed with a reason, 0 new, 0 stale`.

## Sizes

`python3 script/sizes.py .forge/out`, bytes of runtime code (the limit is 24,576):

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
| `AgentFloat` (helper, Robinhood Chain) | 18,852 | 5,724 |
| `MandateStats` (helper, URC-3 stats) | 5,293 | 19,283 |
| `StrategyRegistry` (helper) | 1,661 | 22,915 |
| `ChainlinkSource` (price source) | 4,408 | 20,168 |
| `PriceRelay` | 3,364 | 21,212 |
| `PriceMirrorSender` | 2,946 | 21,630 |
| `PriceMirrorReceiver` | 1,675 | 22,901 |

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

- **Arrakis, live.** Arrakis's v4 module does accept a Mandate pool (mask `0x28C8`, return-delta bit and all): `test/fork/Arrakis.fork.t.sol` passed 2 of 2 on 2026-11-21 against the live Arrakis factory, manager and `UniV4StandardModuleV2Private` on an Ethereum fork (block 26,466,916) and a Base fork (block 60,575,660), commit `e82dc68`. Run it with `ETHEREUM_RPC` and `BASE_RPC` set; without them its tests return at once. What is not checked is a vault on a live Mandate pool: there is none, because Mandate is on no main network.
- **The Mermaid diagrams** in [`HOW-IT-WORKS.md`](HOW-IT-WORKS.md) were not rendered on the build machine.
- **A clean clone** was last installed with `install-deps.sh` and tested when the suite had 192 tests, not since.
- **The CCIP mirror and the CRE relay** were tested against Chainlink's mocks and a stand-in forwarder, never a real router or forwarder.
- **Main networks.** Nothing is deployed on one. The test network deployments, each rehearsed on a fork before it was sent and source-verified in the same run, are in [`ON-CHAIN.md`](ON-CHAIN.md).

What the front end proves and does not is in `app/extend/PROVE.md`. Readings taken where the written design was silent are in [`FIXES.md`](../FIXES.md), one dated line each.
