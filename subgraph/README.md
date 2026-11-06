# Access0x1V4Hook subgraph

The Graph subgraph of Access0x1V4Hook: the public curator leaderboard and track record. It indexes the live kit on
Unichain Sepolia (chain 1301) from `../deployments/1301.json`: the routed hook (`0xFD1600C94658C1cBe3DDba293aafbb01b2A8E8C0`, 0x28C0, limit orders) and
the CoW hook (`0x5b6960Fa2DCfAbB8ff0692C02Bc0642e8A0da888`, 0x2888), both from block 67,078,281 (deploy blocks 67,078,281 to 67,078,298).
Both hooks are one contract, so both data sources use one ABI and one set of handlers.

## What it records

| Entity | From |
|---|---|
| `Pool` (curator, strategy, hook, openedAt, move counts, fees0/fees1, performance fee / clawback / vested shares, totalShares) | PoolOpened, Moved, FeesCollected, PerformanceFee, Clawback, Vested, Transfer |
| `Curator` (poolCount, moves, intentMoves) | PoolOpened, Moved |
| `Move`, `FeeCollection`, `PerformanceFee`, `Clawback`, `Vest`, `Migration`, `Deposit`, `Withdrawal` | one row per event |
| `ShareBalance` per (pool, holder) | ERC-6909 `Transfer` only (a mint is a Transfer from zero, a burn to zero), so Deposited / Withdrawn / Migrated are never counted twice |
| `CowWaiting`, `CowMatched`, `CowClosed` | Access0x1CoW events |
| `LimitPlaced`, `LimitCancelled`, `LimitFilled`, `LimitTaken` | Access0x1Limits events |

Fees are kept per pool: a pool has one token pair, so its fees mean something; a sum across pools of different pairs would not, so a Curator carries counts only.
The library events (CoW, limits, intents, plug-ins) are emitted from the hook's address but declared outside the hook, so
`scripts/abi.py` merges them into `abis/Access0x1V4Hook.json`. Not indexed on purpose: `FillSkipped`, `IntentExecuted` (its move is already a `Moved` with `byIntent`), `PluginFailed`, `Approval`, `OperatorSet`.

## Network

`subgraph.yaml` uses network `unichain-testnet`: that is The Graph networks registry id for Unichain Sepolia Testnet (caip2 eip155:1301, aliases `unichain-sepolia`, `unisepolia`), and the registry lists a Studio deploy service for it. Source: the registry JSON read 2026-11-05 (https://github.com/graphprotocol/networks-registry, `public/TheGraphNetworksRegistry.json`). UNVERIFIED: that a Studio deploy of this network is accepted today; only a deploy shows it.
`subgraph.unichain.yaml` is the mainnet manifest (network `unichain`): every address and start block is a `TODO-mainnet` placeholder until the mainnet kit exists.

## Commands

```sh
npm install              # once
npm run abi              # rewrite abis/ from the compiled source (needs forge); `python3 -I scripts/abi.py --check` verifies
npm run check            # manifest addresses / start block match ../deployments/1301.json, every event is in the ABI
npm run codegen
npm run build
npm test                 # matchstick; on first run it downloads its own binary from github.com/LimeChain/matchstick
npx graph build subgraph.unichain.yaml --output-dir build-unichain   # mainnet manifest compiles
```

## Deploying (the owner, with his own Studio deploy key)

Nothing here holds or asks for a key.

1. In Subgraph Studio (https://thegraph.com/studio) create a subgraph with the slug `access0x1-v4-hook-unichain-sepolia`. Studio shows its own deploy key on that page.
2. `npx graph auth <the deploy key from your Studio page>` (stored by graph-cli on your machine).
3. From this folder: `npm run codegen && npm run build && npm run deploy`, and give the version label when asked (for example `v0.1.0`).
   `npm run deploy` is `graph deploy --node https://api.studio.thegraph.com/deploy/ access0x1-v4-hook-unichain-sepolia`.
4. Query the Studio test endpoint it prints. Publishing to the decentralized network is a separate, paid step in Studio and is your call.

## Example query: the leaderboard

```graphql
{ curators(orderBy: moves, orderDirection: desc) { id poolCount moves intentMoves
    pools { id fees0 fees1 moves clawbackShares vestedShares totalShares } } }
```
