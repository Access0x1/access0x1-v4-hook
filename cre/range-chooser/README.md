# Range chooser (Chainlink CRE, `handlerInTee`)

State: **DEPLOYED 2026-12-01 02:13:52 UTC** to Chainlink CRE's private registry, DON family zone-a, status Active, a cron every
10 minutes. Workflow `mandate-range-chooser`, ID `00839367587577bf344080d372ee8b1cf1080005fe847fdad89b5fac9056211e`, owner
`0x8b01…5682`; binary hash `2b2797ac59e82bc1a6b46eae0cd0f320a15328aa87cc4c0cd3c8ccebc627d63d`, config hash
`f55f2cdf8cd149459df3f7c677b5972c4b644ad082090f198585e4178d9f543a`. `cre workflow hash range-chooser -T production-settings` on this
folder gives the same three hashes (comments do not change the binary). The strategy is the vault secret `RANGE_STRATEGY`; its value
is kept in AWS Parameter Store at `/mandate/prod/range_strategy` (SecureString), not in any file. The desks it writes to are live:
RangeDesk 0x914f69453AC6e3644FBC62D1D0D6e7467c08a40F on Ethereum and on Base (verified on Sourcify and Etherscan/Basescan), with the
desk pools `0x8407…4f34` (Ethereum) and `0x1eff…46d0` (Base), spacing 20, both opened 2026-11-30.

## What it is for

A Mandate pool's curator chooses how wide its range is. `RangeDesk` (`src/helpers/RangeDesk.sol`) is a curator contract that hands
that choice to two others: Arrakis's live executor (read from Arrakis's manager on every call) and this workflow, whose report
reaches the desk through the chain's CRE forwarder. The desk approves exactly the width it is sending, in the same call, over
ERC-1271. The hook still decides everything else: the width must sit inside the bounds fixed when the pool opened, the range is
placed around Chainlink's price, one move per block, and every provider can leave at any time. Nobody who chooses can take a coin.

For Uniswap: a pool whose range follows the market keeps its liquidity where swaps trade, so the pool quotes deeper and routes more
often; a pool left at an opening width either sits idle (too wide) or falls out of range (too narrow).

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
| Oracle deviation check on every rebalance | the hook: a signed move first brings the pool's price near Chainlink's | none (on chain) |
| Rebalances when inventory drifts from its target ratio | no step: Mandate places the range by what the pool holds, so a one-coin pool is placed on its own side by the hook | none |
| Up to three ranges (base, mid, bootstrapping) | not possible: a Mandate pool has one range | none |

The run also holds when the hook's own price source is stale (`noPrice`): the hook would refuse the move, so nothing is written.

## What stays private, and what does not

Private: the strategy's seven settings. They never appear in a log, in the result or in a request to a node. The node requests are
the same bytes whatever the strategy is: three batched requests (the chain id, the head block, the feed's aggregator, the pool's
book and settings; then the newest round and the hook's price source; then the 23 rounds before it), all asked every run. A hold
logs only its reason, never the width it would have chosen. The simulator itself notes that user logs do not leave the enclave in a
real run.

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

2026-11-30: typecheck clean; `bun test` 20 pass, 0 fail (76 expect calls); `bun run sabotage` 11 red, 0 not caught (one network
stopping the rest, a failure going unreported, cooldown removed, cooldown off by one, spike guard removed, width not sustained,
re-centre removed, re-centre measured from the wrong point, a secret in a log, requests that follow the secret, a stale price that
still moves).

Simulation against the live Ethereum and Base pools, read-only (CRE CLI v1.42.0, SDK 1.23.0), from `cre/`. The settings below are
a test example only; the production strategy is different and is written nowhere in this repository:

```bash
MANDATE_RANGE_STRATEGY='{"rounds":24,"shortRounds":6,"multiplierBps":30000,"minChangeTicks":10,"cooldownBlocks":1800,"spikeBps":200,"recentreBps":5000}' \
  cre workflow simulate range-chooser -T local-simulation --non-interactive --trigger-index 0
```

2026-11-30 20:42 UTC: exit 0; "ethereum: current width 1200, chosen 790: move (width)" and "base: current width 1200, chosen 600:
move (width)"; both reports built and not written. Searched for in the whole simulator output: no setting as an ABI word or a
name; `30000` only inside the banner and runs of zeros in hex.

## What is not proven

- A real run's own record (`cre execution list mandate-range-chooser -T production-settings`) is the proof that it ran in the
  enclave; until it shows one, nothing here says it did. The width each desk pool holds is read on chain with `bookOf`.
- The desk's own tests (`test/RangeDesk.t.sol`, 16 pass) and the fork tests on Ethereum and Base (`test/fork/Arrakis.fork.t.sol`,
  Arrakis's live executor choosing a desk pool's width) cover the contract; this folder covers the workflow.
- A live pool keeps its curator: the pools open today on Ethereum (`0x3690…8fba`) and Base (`0x3821…ebe9`) are curated by the
  deployer, not a desk. A desk pool is a new pool (spacing 20), opened through the desk by its opener.
- `cre workflow list` lags the registry: on 2026-12-01 it still listed the two staging workflows deleted on 2026-11-30 and not this
  one, while `cre workflow get range-chooser -T production-settings` showed it Active.
