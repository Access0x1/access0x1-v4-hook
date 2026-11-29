# Price relay workflow (Chainlink CRE)

State: **simulated, NOT DEPLOYED.** No `PriceRelay` is deployed on any chain, so the simulation builds and
prints the report and writes nothing.

What it does: on a cron it reads a Chainlink Data Feed on the chain that has it and, in production, the
`PriceRelay` (`src/price/PriceRelay.sol`) on the chain that has none. It writes a report
`abi.encode(int256 price, uint256 timestamp)` when the heartbeat is due or the price moved by the deviation
threshold. The timestamp is the feed's own `updatedAt`. The relay accepts the report only from the chain's
forwarder and only for the workflow id and owner fixed in its constructor, so the relay is deployed AFTER
the workflow id is known.

| File | What |
|---|---|
| `main.ts` | entry point; exports only `main()` |
| `relay.ts` | the workflow: reads, `decide` (pure), the report, the write in production |
| `relay.test.ts` | the decision and the encoding (6 pass, 0 fail on 2026-11-29) |
| `workflow.yaml` | targets `local-simulation` (config `config.local-simulation.json`) and `production-settings` (`config.example.json`, every REPLACE value open) |
| `../project.yaml` | the project's targets; public RPC only |

`mode: "local-simulation"` reads the feed for real and takes the relay's last value from
`samplePreviousPrice` / `samplePreviousAt` (both `0` here: an empty relay, so the first price always writes).

## 2026-11-29: simulation against the ETH / USD feed on Ethereum mainnet (read only)

CRE CLI v1.42.0, SDK 1.23.0, RPC `https://ethereum-rpc.publicnode.com`, feed proxy
`0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419` (its `description()` answers "ETH / USD").

```bash
cd cre/price-relay && bun install && cd ..
cre workflow simulate price-relay -T local-simulation --non-interactive --trigger-index 0
```

Printed (exit 0; log at `/tmp/claude-502/push/crops/sim-relay.log`):

```
Binary hash: 73154a62e9e4e58d8b4650db3e8b665b9f2fe6cd712132269ed507d928bb75dc
[USER LOG] feed ETH / USD at 0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419: roundId=129127208515966897839 answer=165112930000 decimals=8 updatedAt=1795958915
[USER LOG] decision: write (last price 0 at 0, now 1795959963)
[USER LOG] report payload 0x00000000000000000000000000000000000000000000000000000026717f5ed0000000000000000000000000000000000000000000000000000000006b0c2883
[USER LOG] report bytes 0x01099b462daabd113c8b96a30427d764c7919b759a8f53e65a4bdb1c37088534ad000000640000000100000001111111111111111111111111111111111111111111111111111111111111111165343037656634633135aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa000100000000000000000000000000000000000000000000000000000026717f5ed0000000000000000000000000000000000000000000000000000000006b0c2883
[USER LOG] local-simulation: report built, not written (no PriceRelay is deployed)
```

Reading it: 165112930000 at 8 decimals is $1651.12930000; `updatedAt` 1795958915 is 2026-11-29 13:28:35 UTC.
The payload is those two words (`0x26717f5ed0` = 165112930000, `0x6b0c2883` = 1795958915). The report bytes
are the simulator's 109-byte metadata header (its placeholder ids, not a DON's) followed by the payload.
Cross-checked the same minute with an independent `eth_call` of `latestRoundData()` on
`https://eth.drpc.org`: roundId 129127208515966897839, answer 165112930000, updatedAt 1795958915.

## Before it could go live (none of it done)

- A target chain where CRE can write: the chain must be in `cre workflow supported-chains` (read
  2026-11-29: 58 chains for this organisation; Robinhood Chain mainnet, Arc mainnet and Unichain mainnet are
  not in it). If the target is not served, the fallback is the CCIP mirror (`src/price/PriceMirror.sol`), and
  where a feed exists on the same chain, anyone can call `poke`.
- `PriceRelay` deployed with that chain's forwarder (the KeystoneForwarder column of that list, never the
  mock), the workflow id and the owner; then every REPLACE value in `config.example.json`.
