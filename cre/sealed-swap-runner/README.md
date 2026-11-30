# Sealed swap runner (Chainlink CRE, `handlerInTee`)

State: **NOT DEPLOYED. Simulated on a local fixture and on a fork of Ethereum; `PrivateSwap` is deployed on no network yet.** Read 2026-11-29: neither `deployments/1301.mandate.json` nor
`app/deployment.json` in the main checkout has a `privateSwap` entry, and `app/extend/deployment.ts` reads the
missing entry as null. `script/private-swap.sh live` deploys it and needs ISSUER and GUARDIAN (the owner's).

## Ethereum first (2026-11-30)

`production-settings` targets Ethereum (chain 1, `config.production.json`, a cron every minute, one batched request to a public
node). `PrivateSwap` is rehearsed on a fork of Ethereum and not sent: `script/private-swap.sh ethereum rehearse` (beside the live
hook, nonce 113, 2874133 gas); `ethereum live` writes its address into the production config. Until then a run fails closed
("privateSwap is not an address"). `bash cre/sealed-swap-runner/sim/ethereum-fork.sh` simulates the workflow end to end on a fork of
Ethereum: no-seal before the seal with 0 leaks in the whole simulator output, ready after it, and the run call it returns, sent on
the fork, was paid 166074 USDC units for 0.0001 ETH by the live ETH/USDC pool. Tests: `bun test sealed.test.ts` 15 pass. What stays
private and what does not: `docs/CONFIDENTIAL.md`.

`PrivateSwap` (`src/helpers/PrivateSwap.sol`) lets a World-ID-bound wallet `seal(commitment)`, where
`commitment = keccak256(abi.encode(block.chainid, privateSwap, order, salt))`. From the next block on,
anyone holding the order and the salt may call `run(wallet, order, salt)`; until then nobody can tell the
pool, the direction, the amount, the limit or the recipient.

This workflow holds the order and the salt for the wallet: they are vault secrets (`SEALED_ORDER`,
`SEALED_SALT`) released only into the enclave. On a cron it computes the seal id in the enclave, asks one
node, in one batched request, for the chain id, the head block and `seals(sealId)`, applies `run`'s own
checks for a run in the next block (no seal, too soon, seal older than one day, past the order's deadline),
and only when all pass returns the call: `to` PrivateSwap, `data` = `run(wallet, order, salt)` (selector
`0xe4a30f3a`), `value` = `amountIn` and `from` = the wallet when the input is native ETH (PrivateSwap refuses
a native run from anyone else, `WrongValue`), else `value` 0 and anyone may send it.

## What stays hidden, and what does not

- **Before the run call:** no field of the order, no salt and no wallet appears in a log line, in the
  result, or in the request to the node. The node is asked only for `seals(sealId)`; the seal id is public
  anyway once sealed (the `Sealed(wallet, commitment)` event names both). The workflow does **not** pre-check
  `run` with `eth_call`: that would hand the whole order to an RPC provider before the run.
- **The run call itself reveals all of it, by design**, and so does this workflow's result once it says
  `ready` (PrivateSwap's own words: "Once it runs ALL of it is public: this is not a shielded pool").
  Whoever sends it, and the mempool or private relay it goes through, sees the order before it lands.
- **Not hidden by a confidential workflow at all:** the trigger (a public cron), chain reads and writes
  (they run on the Workflow DON), the workflow's result and anything that leaves the enclave, the source
  and the binary. The node asked for the seal learns that someone watches that seal. No run of ours has been
  read back as attested; the simulator says "The simulator is not a real TEE".
- CRE does not send the call: `run` is not a report receiver, and nothing here holds a key. The wallet (for
  native input) or any runner sends it, through `/tx-handoff`.

## Test first (written and run red before `sealed.ts` existed)

```bash
cd cre/sealed-swap-runner && bun install && bun test sealed.test.ts
# 2026-11-29: 13 pass, 0 fail
```

The real handler with a fake `TeeRuntime` (fake vault values) and a fake node that records every request.
For each not-ready state (no seal, too soon, seal expired, past deadline): the status is right, there is no
call, and no order field (amount and limit as decimal, hex and padded hex; deadline; recipient; pool
currency), no salt and no wallet appears in logs, result or node requests. Then: the node request does carry
the seal id; ready gives the run call, which decodes to exactly the vault order, wallet and salt (the
positive control); ERC-20 input needs no value, native input names the wallet and `value` = `amountIn`;
`commitmentOf` and `sealIdOf` equal the contract's encodings built by hand; a missing secret fails closed;
a planted leak is caught. Sabotage, 2026-11-29: adding the amount to the status log line turned it to
8 pass, 5 fail; reverted, 13 pass.

## 2026-11-29: simulation on a local fixture (CRE CLI v1.42.0, SDK 1.23.0)

`sim/fixture-rpc.ts` is a JSON-RPC fixture on 127.0.0.1:8790 that answers the three calls and records each
request. The PrivateSwap address `0x00000000000000000000000000000000005ea1ed` is a fixture, deployed
nowhere. The vault values are fake (amount 123456789012345, limit 987654321098, deadline 1999999937, a made-up
salt and wallet), set in the environment for the command only.

```bash
cd cre
(cd sealed-swap-runner && bun sim/fixture-rpc.ts /tmp/claude-502/push/crops/fixture-<state>.jsonl 1301 5000000 1795960000 <sealBlock> <sealTime> 8790 &)
MANDATE_SEALED_ORDER='<fake order JSON>' MANDATE_SEALED_SALT=<fake salt> \
  cre workflow simulate sealed-swap-runner -T local-simulation --non-interactive --trigger-index 0
```

Head 5000000 at 1795960000 in both runs. Binary hash `c159dec57e242c9620895ea2f3b91af29e0d15c9cd954cbb062cbb026ad858aa`.

- No seal (`sealBlock 0`): `[USER LOG] seal status no-seal at head 5000000`, result `{ "status": "no-seal" }`.
- Sealed in block 5000000 at 1795959900: `[USER LOG] seal status ready at head 5000000`,
  `[USER LOG] run call built (it reveals the order when sent)`, result `status: ready`, `to`
  `0x00000000000000000000000000000000005ea1ed`, `value` `"0"`, `data` `0xe4a30f3a...` carrying the wallet,
  the order and the salt.

Checked after both runs (`grep -c`): the amount, the limit and the deadline (decimal and hex), the
recipient, the pool's currency, the salt and the wallet occur 0 times in the no-seal run's whole simulator
output and 0 times in the requests the fixture received in either run. The one request was eth_chainId,
eth_getBlockByNumber and `seals(0x5e0072760687da571bad2036b6fdef44b43115a6657311e6b124a4e546a66aa8)`.
Logs: `/tmp/claude-502/push/crops/sim-sealed-noseal.log`, `sim-sealed-ready.log`, `fixture-noseal.jsonl`,
`fixture-ready.jsonl`.
