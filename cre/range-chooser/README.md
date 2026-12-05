# Range chooser (Chainlink CRE, `handlerInTee`)

State: **ACTIVE since 2026-12-01 20:17:10 UTC** on Chainlink CRE's private registry, DON family zone-a, a cron every 10 minutes
(`cre workflow activate` printed "Status: Active"). Workflow `mandate-range-chooser`, ID
`0099d00567fef1043c63241a0bf9c529589e1634df9a4e0dcc5ec48eddf45d4c`, owner `0x8b01…5682`; binary hash
`5e544b7cd0b40935a8d9785eca3d67fbdf88669c61c45d3af132a66c7b2a2b64`, config hash
`f3b8a34406a54163a59c07c7d8fcb879b578aeb875c18dce2068ba88a786699a` (all three printed by `cre workflow deploy range-chooser -T
production-settings` at 20:16 UTC, from hook commit `bb7c3b7`; `cre workflow hash range-chooser -T production-settings` in this
checkout prints the same). The binary hash depends on the folder the build runs in: the same source built in another folder hashed
`94ee1c5a…0862`. The strategy is the vault secret `RANGE_STRATEGY`; its value is kept in AWS Parameter Store at
`/mandate/prod/range_strategy` (SecureString), not in any file. The desks it writes to are live: RangeDesk
0x914f69453AC6e3644FBC62D1D0D6e7467c08a40F on Ethereum and on Base (verified on Sourcify and Etherscan/Basescan), with the desk
pools `0x8407…4f34` (Ethereum) and `0x1eff…46d0` (Base), spacing 20, both opened 2026-11-30.

Read from the platform after the switch-on:

- The first run of this build, execution `4e7a5935a214084d9eea3a6056b7f4fbab045466d94e6f8a1ca2208c013ec136`: 20:20:02 to 20:20:15 UTC,
  status SUCCESS, 13 seconds (`cre execution status`).
- Its log (`cre execution logs`), the same two lines from each node: "ethereum: current width 1200: hold (poolPriceOff: 100 ticks
  from Chainlink's, the hook allows 10)" and "base: current width 1200: hold (poolPriceOff: 132 ticks from Chainlink's, the hook
  allows 10)". Nothing was written. The desk pools are untraded, so each run holds until a pool's price is back within 10 ticks of
  Chainlink's.
- **Its first writes**, 2026-12-01: execution `ad00fcdf…bee5` (23:00:01 UTC) chose 640 on Base
  (tx `0x075f716165b20fe8925dd8cddb68d871ad994b684f24eeea42dcf5e17d1f2ed2`, block 64878195) and execution `b4e4768e…4498`
  (23:10:01 UTC) chose 600 (tx `0xc73e21a9efe9527c2f30e939067450b4af604e2d89d61593b8b8a2049add0ac3`, block 64881192). In both,
  RangeDesk logged `Chosen`, the hook logged `Moved`, and the forwarder's log carries the execution ID. Read back on 2026-12-05.

The first build (ID `00839367587577bf344080d372ee8b1cf1080005fe847fdad89b5fac9056211e`, binary `2b2797ac…d63d`, deployed
2026-12-01 02:13:52 UTC) had none of the holds. 36 of its runs failed between 09:32 and 17:22 UTC (finish times, `cre execution list
mandate-range-chooser`; the failure notices themselves were not read). The lead session paused it with `cre workflow pause
range-chooser -T production-settings` from the owner's signed-in CLI; that command returned at about 17:46 UTC by the lead's own
clock, and a later `cre workflow get` read Status PAUSED and "last executed 17:42:34 UTC". This build replaced it (the deploy
printed "This will update the existing workflow").

## What it is for

A Mandate pool's curator chooses how wide its range is. `RangeDesk` (`src/helpers/RangeDesk.sol`) is a curator contract that hands
that choice to two others: Arrakis's live executor (read from Arrakis's manager on every call) and this workflow, whose report
reaches the desk through the chain's CRE forwarder. The desk approves exactly the width it is sending, in the same call, over
ERC-1271. The hook still decides everything else: the width must sit inside the bounds fixed when the pool opened, the range is
placed around Chainlink's price, one move per block, and every provider can leave at any time. Nobody who chooses can take a coin.

For Uniswap: a pool whose range follows the market keeps its liquidity where swaps trade, so the pool quotes deeper and routes more
often; a pool left at an opening width either sits idle (too wide) or falls out of range (too narrow).

## What the workflow does every ten minutes

This is what the deployed build does on each cron run. Each run reads every
pool in `targets` fresh from the chain and keeps nothing from the run before. Each network is decided on its own: a hold or a
failed read on Ethereum never stops Base, and the reverse. A hold is a successful run that writes nothing and logs one reason
from a fixed list of seven: `cooldown`, `spike`, `steady`, `noPrice`, `poolPriceOff`, `fewRounds`, `shortHistory`. The
decision is the same whoever starts the run and whatever order the pools are listed in, and a pool its desk curates is one
more entry in `targets` in the config (sent with a deploy), not a code change.

## It follows Arrakis's published rules

Arrakis's own strategy numbers and code are private. What it publishes is the rule set of its Flagship strategy
(docs.arrakis.finance, a copy is kept in the toolkit at `knowledge/arrakis/docs/flagship.md`) and the limits its contracts put on
every rebalance (`ArrakisStandardManager`: a cooldown period, a maximum deviation against an oracle, a maximum slippage). The
workflow follows each rule as closely as one Mandate range allows; every number is a vault secret:

| Arrakis Flagship (published) | This workflow (`chooser.ts`, `plan`) | Secret setting |
|---|---|---|
| A cooldown period between rebalances (manager setting) | 1 COOLDOWN: no move until `cooldownBlocks` blocks after the range last moved (`bookOf(id).movedBlock`) | `cooldownBlocks` |
| Every rebalance checked against a TWAP, so short spikes move nothing | 2 SPIKE: no move while Chainlink's newest answer sits more than `spikeBps` from the mean of the window | `spikeBps` |
| Wider as volatility rises, tighter as it calms; responds to sustained shifts, not bursts | 3 WIDTH: width from how far the price travelled over a long and a short window; it changes only when both windows agree on the direction | `rounds`, `shortRounds`, `multiplierBps`, `minChangeTicks` |
| Rebalances when the price moves beyond a threshold | 4 RE-CENTRE: the same width placed again around Chainlink's price once that price is `recentreBps` of the half width from the centre (Mandate itself re-centres only when the price leaves the range) | `recentreBps` |
| Oracle deviation check on every rebalance | the hook: a signed move reverts `PoolPriceOff` when the pool's own price is more than its base fee in pips / 50 ticks from Chainlink's; this source holds first (`poolPriceOff`, below) | none (read on chain) |
| Rebalances when inventory drifts from its target ratio | no step: Mandate places the range by what the pool holds, so a one-coin pool is placed on its own side by the hook | none |
| Up to three ranges (base, mid, bootstrapping) | not possible: a Mandate pool has one range | none |

The run also holds, before the rule runs and whatever the strategy is, on two things the hook would refuse, so nothing is
written:

| Hold | When | Read from |
|---|---|---|
| `noPrice` | the hook's price source gives no live price: older than the pool's `maxAge`, from the future, outside v4's prices, a revert, or more gas than the 150000 the hook gives it (`Price.read`, `Price.READ_GAS`) | `settingsOf(id).source`, `.maxAge` |
| `poolPriceOff` | the pool's own tick is more than `gap` ticks from Chainlink's tick, and the pool has liquidity at its price (`Curation._near` in a signed move); `gap` = the pool's `feeBase` / 50 for a fee-curve key, `key.fee` / 50 otherwise (`Curation._moveGap`), rounded down; Chainlink's tick is the price source's answer through `TickMath.getTickAtSqrtPrice`, bit for bit | the PoolManager's slot0 and liquidity (`extsload`, as `StateLibrary` reads them), `settingsOf(id).feeBase` |

A pool with no liquidity at its price is first set to Chainlink's price by the hook (`Curation._reset`), so it does not hold. A
pool that holds one coin skips the hook's check; the workflow does not know that before writing and holds anyway (a hold is
safe; a refused write is a failed execution). Two more holds come after the rounds are read. `fewRounds`: the feed's aggregator
holds fewer than two answers (a feed upgrade starts a new aggregator with one), so there is nothing to measure whatever the
strategy is. `shortHistory`: the history is shorter than the strategy's long window, because the aggregator is young or because
the node refused a round in the middle; the rule never runs on a cut history.

The price is asked with a gas limit of 150000 (`Price.READ_GAS`) plus what the node charges before the call runs (21000 and the
call data), so the price source runs with exactly the gas the hook gives it. A source that needs more runs out of gas and holds
`noPrice`. The workflow's read is never cheaper than the hook's (every slot it touches is cold, and in the hook's transaction
some may be warm), so it can hold where the hook would read a price, and never the other way round.

Every hold logs one line, `<network>: current width <n>: hold (<reason>)`, sometimes with a public detail after the reason
(the tick distance, the node's error code). It never logs a width the strategy would have chosen.

## When a read fails

Chainlink's platform counts a run that throws as a failed execution. A run throws only when the workflow itself cannot tell what
is true; where the hook would answer "no move" by itself, the run holds that network, logs only its reason, and writes nothing.
A throw on one network does not stop the other; the run then fails naming the network and the read (`rpc refused a read
(bookOf)`).

| Read (in the order asked) | An error means | Why |
|---|---|---|
| `eth_chainId`, `eth_blockNumber` | throw | the node answers nothing it can be trusted for; an answer from another chain throws too |
| feed `aggregator()` | throw | the config's own feed; without it the newest round cannot be asked |
| hook `bookOf`, `settingsOf`, `poolManager` | throw | views of our hook that never revert (an unknown pool reads as zeros); an error is the node's, and the current range, the bounds, the curator, the price source and the PoolManager are unknown |
| price source `price(currency0, currency1)`, asked with the hook's gas | hold `noPrice` | `Price.read` never reverts: a source that reverts or runs out of gas is "no price" to the hook, and the hook refuses a move without one. Any node error on this read holds too (a rate limit, a dropped connection): the node cannot be told apart from the source, so the log carries the JSON-RPC error code (3 for a revert; -32000 for an out of gas and for many of the node's own faults, so the code narrows the cause but does not always name it). A node that always errs on this read holds every run and never fails the run |
| PoolManager `extsload` (slot0, liquidity) | throw (after a `noPrice` hold) | `extsload` never reverts; without the pool's price the workflow cannot tell whether the hook would refuse |
| aggregator `latestRoundData()` | throw (after a `noPrice` or `poolPriceOff` hold) | the rule has nothing to measure; once a hold is decided it is not needed |
| aggregator `getRoundData` (the 23 before) | the end of the history | an aggregator holds only its own phase's rounds, and a node error ends the history the same way; under two answers the network holds `fewRounds`, and under the strategy's long window it holds `shortHistory` |
| the first or second batch not a list (a node's rate limit or a refused batch) | throw | no read answered (`rpc did not answer every call`) |
| the batch of older rounds not a list (the largest batch, and the one a public node throttles first) | hold `shortHistory` | the history could not be read; the next run asks again. Measured 2026-12-01: `https://mainnet.base.org` answered one batch of 23 and refused the next two (21 errors -32007, then HTTP 429), while `https://base-rpc.publicnode.com` answered six of six, so the Base target reads the second |

Not reads, and still throws: a desk that is not an address, a pool curated by another desk, bounds that are not open, a missing
or malformed vault secret (all are the config or the secret, and a hold would hide them), and a write the desk does not take.

A write counts as written only when the desk took it. Chainlink's forwarder catches a revert inside the receiver, so the
forwarder's own transaction succeeds when the desk or the hook refuses the width (the pool's price moved between the read and the
write, `AlreadyMoved`, the gas limit). `checkWrite` therefore reads the reply's receiver status: `REVERTED` fails the run with
"the desk refused the write"; a reply that carries no receiver status is read back from the hook (`bookOf`), and the run calls
it written only when the range has the chosen width, else it fails with "the desk did not take the write". On 2026-12-01 the
first build had no such check: in the run that started at 09:30:02 UTC (`cre execution events e93ad57e…ef68`) the Base write's
transaction is marked success, while the hook's rule refuses a width at that pool's distance from Chainlink's price.

## What stays private, and what does not

Private: the strategy's seven settings. They never appear in a log, in the result or in a request to a node. The node requests are
the same bytes whatever the strategy is: three batched requests (the chain id, the head block, the feed's aggregator, the pool's
book and settings, the hook's PoolManager; then the newest round, the hook's price source and the pool's slot0 and liquidity
from the PoolManager; then the 23 rounds before it), all asked every run that gets that far (a `noPrice` or `poolPriceOff`
hold stops before the third, whatever the strategy is). A hold
logs only its reason, never the width it would have chosen. A real run's log lines can be read by the workflow's owner account
(`cre execution logs <id>`). They carry the network, the current width, a hold's reason with its public detail, and for a move the
chosen width (which the report makes public anyway); never a strategy setting. `shortHistory` gives away only a lower bound on
the strategy's long window, and only after a feed upgrade or a node error.

Public: the width it writes and when (on chain once written, so enough moves let someone estimate the settings), the cron, the
chain reads, the source code and the binary.

## One workflow, every network with a desk

Each desk pins this workflow by its owner and name (`mandate-range-chooser`), and the private registry holds three workflows per
organisation, so one workflow serves both networks: `targets` in the config, Ethereum first, then Base. One strategy for both. Each
network is read and written on its own; one network failing does not stop the other, and the run then fails naming it. Unichain and
Robinhood Chain have neither Arrakis nor a CRE write forwarder: no desk, and the hook re-centres there by itself.

## Run it

```bash
cd cre/range-chooser && bun install && bun run typecheck && bun test chooser.test.ts && bun run sabotage
```

2026-12-01, fix round 3: typecheck clean; `bun test` 39 pass, 0 fail (394 expect calls); `bun run sabotage` 35 red, 0 not caught
(one network stopping the rest, a failure going unreported, cooldown removed, cooldown off by one, spike guard removed, width not
sustained, re-centre removed, re-centre measured from the wrong point, a secret in a log, requests that follow the secret, a stale
price that still moves, a price outside v4's that still moves, the pool-price hold removed, held at the limit instead of over it,
checked in one direction only, a typed 10 in place of the pool's fee, a gap of fee / 25, a pool with no liquidity held,
Chainlink's tick by the float estimate alone, the pool's tick read unsigned, the limit always from the base fee on a fixed-fee
key, a refused price read failing the run, a refused read holding instead of failing, the `fewRounds` hold removed, a batch that
is not a list unnamed, the price read with no gas cap, the cap without the node's own charge, the rule run on a cut history, the
node's error code dropped from a hold, a hold ending the run for the other networks, a run reusing the last run's answer, a hold
that logs nothing, a decision that follows the trigger, every network asking about the first pool, the networks hard-coded to
two). The tests named (a) to (e) in `chooser.test.ts` show the five promises under "What the workflow does every ten minutes".

Simulation against the live Ethereum and Base pools, read-only (CRE CLI v1.42.0, SDK 1.23.0), from `cre/`. The settings below are
a test example only; the production strategy is different and is written nowhere in this repository:

```bash
MANDATE_RANGE_STRATEGY='{"rounds":24,"shortRounds":6,"multiplierBps":30000,"minChangeTicks":10,"cooldownBlocks":1800,"spikeBps":200,"recentreBps":5000}' \
  cre workflow simulate range-chooser -T local-simulation --non-interactive --trigger-index 0
```

2026-11-30 20:42 UTC: exit 0; "ethereum: current width 1200, chosen 790: move (width)" and "base: current width 1200, chosen 600:
move (width)"; both reports built and not written. Searched for in the whole simulator output: no setting as an ABI word or a
name; `30000` only inside the banner and runs of zeros in hex.

2026-12-01, about 17:59 UTC (the simulator prints the Mac's local time as 12:59:36Z): exit 0; "ethereum: current width 1200: hold
(pool price off: 23 ticks from Chainlink's, the hook allows 10)" and "base: current width 1200: hold (pool price off: 30 ticks from
Chainlink's, the hook allows 10)"; nothing built, nothing written. (The log now reads `hold (poolPriceOff: …)`.) The simulation config reads the two older live pools (spacing
10, curated by the deployer), not the desk pools.

## 2026-12-01: writes the hook would refuse

What happened: the workflow ran in the enclave every 10 minutes from its deploy and wrote its chosen width to both desks. The
desk pools are new and nobody trades them, so each pool's own price stayed where it opened while Chainlink's moved: on 2026-12-01
the Base desk pool sat about 160 ticks from Chainlink's price and Ethereum's about 107, and the hook allows 10 (both pools' base
fee is 500 pips; 500 / 50 = 10), so the hook's rule refuses a width there (`PoolPriceOff`). 36 runs failed between 09:32 and
17:22 UTC, and Chainlink's product manager wrote to us. One of them read on the platform (`cre execution status` and `events
e93ad57e4e08195b95663ab404ba6f8223f2028bfa734217ae662da713d7ef68`, started 09:30:02 UTC): the Ethereum write got no quorum of
responses in two minutes ("context deadline exceeded"), the Base write's transaction is marked success, and the run then ended at
its own time limit after 2.6 minutes. The lead session then paused the workflow from the owner's signed-in CLI (the note at the
top).

What changed: before the rule runs, the workflow reads the pool's slot0 and liquidity from the PoolManager and the pool's
`feeBase` from the hook, turns the hook's own Chainlink price into a tick exactly as the hook does, and holds with "pool price
off" when the hook would refuse. A price source answer outside v4's prices, or a price source that reverts or needs more than the
hook's 150000 gas, holds as `noPrice`, as `Price.read` does; a feed with one answer holds as `fewRounds`; a history shorter than
the strategy's long window holds as `shortHistory`; any other read error fails the run naming the read ("When a read fails",
above). The requests stay the same bytes whatever the strategy is, and a hold still logs only its reason. Read with the
production config (the desk pools) at about 17:59 UTC from the first version of this change (before the read-error holds; not
read again since), no report built: "ethereum: current width 1200: hold (pool price off: 128
ticks from Chainlink's, the hook allows 10)", "base: current width 1200: hold (pool price off: 120 ticks from Chainlink's, the
hook allows 10)".

This is the build that runs now: its hashes, its switch-on time and its first run are at the top of this file. After the read-error
holds were added, the write check ("A write counts as written only when the desk took it", above) and the hold for a throttled
history read followed the same day, and Base's node changed to `https://base-rpc.publicnode.com`.

Still not proven:
- That a write passing these holds lands. The hook can still refuse what the workflow does not read before writing: on a pool
  with no liquidity at its price, a limit order or outside position in the way of the hook's one-unit price reset (`_reset`,
  `PoolPriceOff`; on chain, not read by the workflow), a second move in the block the write lands in (`AlreadyMoved`), the
  600000 gas limit, and a pool price that moves between the read and the write.
- While the desk pools are not traded, their price does not come back to Chainlink's, so the workflow holds on both every
  run: holding stops the failed writes, it does not move the ranges.
- A hold on a one-coin pool the hook would have moved (the hook skips the price check there; the workflow does not).

## What is not proven

- A real run's own record (`cre execution list mandate-range-chooser -T production-settings`) is the proof that it ran in the
  enclave; until it shows one, nothing here says it did. The width each desk pool holds is read on chain with `bookOf`.
- The desk's own tests (`test/RangeDesk.t.sol`, 16 pass) and the fork tests on Ethereum and Base (`test/fork/Arrakis.fork.t.sol`,
  Arrakis's live executor choosing a desk pool's width) cover the contract; this folder covers the workflow.
- A live pool keeps its curator: the pools open today on Ethereum (`0x3690…8fba`) and Base (`0x3821…ebe9`) are curated by the
  deployer, not a desk. A desk pool is a new pool (spacing 20), opened through the desk by its opener.
- `cre workflow list` lags the registry: on 2026-12-01 it still listed the two staging workflows deleted on 2026-11-30 and not this
  one, while `cre workflow get range-chooser -T production-settings` showed it Active.
