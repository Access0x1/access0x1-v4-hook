# Confidential payments and swaps on Ethereum

Owner, 2026-11-30: Ethereum first; our payments and swaps should be confidential.
This note says what that can mean, where the trust lies, and how a payment and a swap each move.
It covers three Chainlink CRE Confidential Workflows (`handlerInTee`):

- `a0x1-confidential-notify` lives in the Access0x1 repository, `cre/confidential-notify/`.
- `mandate-sealed-swap-runner` lives in this repository, `cre/sealed-swap-runner/`.
- `mandate-range-chooser` lives in this repository, `cre/range-chooser/`. It chooses a pool's range width with a private strategy
  for the desk pools on Ethereum and Base (section "Choosing a pool's range in private").

**State on 2026-12-01:**
- `PrivateSwap` is live on Ethereum at `0xbfCfA1D41a7117088d993a145ABcD2C6d332D433` (nonce 114, verified on Etherscan and Sourcify;
  `deployments/1.mandate.json` `privateSwap`). It emitted no log between blocks 26528000 and 26537397 (read 2026-12-01).
- Both workflows are built, tested, and simulated against a fork of Ethereum. The third, `mandate-range-chooser`, runs every ten minutes on a DON and has written two widths on Base mainnet (2026-12-01, below); it holds, and writes nothing, while a pool is further from Chainlink's price than the hook's limit.
- `Access0x1Receiver` (Access0x1 repository) is live on Ethereum at `0x85862a1845deea19b7538267a1995623dbd8f7c7` (nonce 115, block
  26528482, verified; Access0x1 commit `4930f31`).
- No run of ours has been read back as attested.

## In one line

**Confidential covers two things:**
1. **The merchant's side of a payment:** where the notice goes, the key that signs it, and the notice itself.
2. **A swap, until it runs.**

**Payment amounts stay public on chain. A swap is public once it runs.** This is not a shielded pool, and no page may say so.

## What stays private, and what is public

| | Private | Public on Ethereum |
|---|---|---|
| A payment | the merchant's webhook address, the key that signs the notice, the notice body and its signature, and the merchant's server's answer | the whole `PaymentReceived` event (merchant id, payer, coin, gross, fee, net, dollar value, order id), the audit entry written to `Access0x1Receiver`, and the forwarder's transaction |
| A swap | until the run: the pool, the direction, the amount, the limit, the recipient and the salt (only the order's hash is on chain, in `seal`) | the `Sealed(wallet, commitment)` event; once it runs, every field of the order, in the run call's calldata and in the pool's own events |
| Both | values kept inside the enclave while a run works | the workflow's source and binary, its trigger (a public log or a public cron), its chain reads and writes, its result, and anything passed out through `usingTheDons()` |

Some things leak by being public, and we name them rather than hide them:

- The node the swap workflow asks learns that someone is watching one seal id. That id is already public from the `Sealed` event.
- The merchant's server sees a connection from a Chainlink node.
- Several workflows may share one enclave today, isolated by Wasmtime. Side channels are a risk Chainlink states.

## Where the trust lies

1. **The enclave (AWS Nitro, us-west-2), and Chainlink's runtime inside it.**
   - The vault releases a secret only into an enclave whose attestation the DON checks.
   - A run completes only after DON consensus verifies that attestation.
   - We trust Chainlink's code in the enclave and AWS's hardware. We cannot inspect either.
2. **The Vault DON.**
   - It holds the secrets under threshold encryption, with keys split across a quorum of node operators.
   - A quorum that colluded could release a secret. No single node can.
3. **The owner's CRE login.**
   - `cre secrets create --secrets-auth browser` and every deploy are authorised by `cre login`.
   - Whoever holds that login can replace a secret or a workflow.
   - Nothing is signed on chain for this, and nothing costs gas.
4. **On chain, nothing is trusted to stay private.**
   - `Access0x1Receiver` accepts a report only when all three checks pass:
     - the sender is Ethereum's KeystoneForwarder `0x0b93082D9b3C7C97fAcd250082899BAcf3af3885`;
     - the workflow owner is ours, `0x8b01…5682`;
     - the workflow name is `a0x1-confidential-notify`.
   - All three checks start closed. The Access0x1 treasury Safe (2 of 3) turns them on after the deploy.
   - The rehearsal sends a wrong sender, a wrong owner and a wrong name. It refuses each one with that check's own error.
   - The forwarder address is kept per chain. The same address is a permissionless mock on Robinhood's test network.
5. **The swapper's own wallet.**
   - Only a wallet bound to a person can seal: the World ID badge issuer signs `PrivateBinding`.
   - For native ETH input, only that wallet may send the run (`WrongValue` otherwise).
   - The workflow holds no key and sends nothing. It hands back the call.

## How a payment flows on Ethereum

1. The buyer pays through `Access0x1Router` (`0xe922…6EB5`) on Ethereum. The money moves in that one transaction, exactly as it does without CRE. `PaymentReceived` is public.
2. CRE's log trigger fires on that event once it is FINALIZED. The handler runs in the enclave (`handlerInTee`).
3. In the enclave, the handler:
   - reads `MERCHANT_WEBHOOK_URL` and `MERCHANT_SIGNING_KEY` from the vault, with one batched call;
   - builds the notice;
   - signs it: `X-Access0x1-Signature: t=<time>,v1=HMAC-SHA256(key, "<time>.<body>")`;
   - POSTs it with the plain `HTTPClient`. The confidential HTTP client cannot be used inside a TEE handler.
4. Only the 224-byte audit entry crosses back out through `usingTheDons()`. It holds the merchant id, coin, gross, dollar value, order id, source chain and notice time, all of which are already public in the event.
5. The DON signs the report. The KeystoneForwarder writes it to `Access0x1Receiver.onReport`, which checks the sender, owner and name, then emits `SettlementAudited`.

The leak test (`confidential.test.ts`, 14 pass) runs the real handler and checks four places: the report bytes, the result, every log line and the request.
No secret value and no part of the webhook address appears in any of them, as text or as hex. A planted leak fails it.

## How a swap flows on Ethereum

1. A person's wallet is bound once (`bind`, signed by the World ID badge issuer).
2. The wallet seals an order: `seal(keccak256(abi.encode(chainid, privateSwap, order, salt)))`. Only the hash goes on chain.
3. The order and its salt go into the vault as `SEALED_ORDER` and `SEALED_SALT`. They are never put in a file or a config.
4. Every minute, the runner works in the enclave:
   - It computes the seal id.
   - It asks one node, in one batched request, for three things: the chain id, the head block and `seals(sealId)`. It does not pre-check `run` with `eth_call`, because that would hand the order to the RPC provider.
   - It applies `run`'s own checks: no seal, too soon, seal older than a day, past the deadline.
5. When every check passes, it returns `PrivateSwap.run(wallet, order, salt)`. From that moment the order is public, by design.
6. The wallet sends the run. For native input it must be the wallet itself. On Ethereum it goes through a private send path, never the public mempool. The run swaps through the ETH/USDC pool of the hook (hook `0x0e35…28c8`).

## Choosing a pool's range in private

`RangeDesk` (`src/helpers/RangeDesk.sol`) is the curator of a pool of the hook. It takes a width from Arrakis's live executor, or from the one
CRE workflow fixed when the desk was deployed: its owner and name are checked in the forwarder's metadata, so a new build of the same
workflow still counts and no other workflow does. The desk approves only the width it is sending, in the same call (ERC-1271). It
opens its own pools with their payout lists (the people on them are paid by the hook directly) and forwards what the curator fee
leaves it to the Safe; it keeps no coin and no share. The hook still enforces the pool's bounds, Chainlink's price and one move per
block. One workflow serves every network with a desk (Ethereum and Base; Unichain and Robinhood Chain have neither Arrakis nor a CRE
write forwarder, and the hook re-centres there by itself).

The workflow follows Arrakis Flagship's published rules: a cooldown, a guard against short spikes, a width that widens or narrows
only when a long and a short window agree, and a re-centre once the price drifts past a threshold. Arrakis's own numbers and code
are private, and these are not them (`cre/range-chooser/README.md` maps each rule).

| | Private | Public |
|---|---|---|
| A range move | the strategy's seven settings: never in a log, the result or a request (the requests are the same bytes whatever they are) | the width written and when; so enough moves let someone estimate the settings |

**Proven, 2026-11-30 (nothing was sent):**
- `test/RangeDesk.t.sol`: 16 pass, and `script/sabotage.sh` breaks the desk 10 ways, all red. Includes the CRE simulator's own
  metadata, a new build of the workflow accepted and another name or owner refused, a borrowed approval refused, the approval gone
  the moment the steer returns, and the curator's rest forwarded to the payee after real swaps.
- `test/fork/Arrakis.fork.t.sol` on Ethereum block 26532052 and Base block 64494966: Arrakis's live executor chose 600 for a
  desk-curated the hook pool. A width out of bounds was refused. The provider left with everything, and the desk held 0.
- `bash script/range-desk.sh ethereum rehearse` on an Ethereum fork at block 26532032: the desk at 0x914f…a40F from the deployer's
  live nonce, its pool opened with the live pool's lists and seeded, the pot's terms set through the Safe, then Arrakis's executor
  chose 600 and `forward` ran.
- `cre/range-chooser`: 20 tests pass and 11 sabotages are red. Its simulation, read-only against the live Ethereum and Base pools,
  built a report for each (790 and 600) with no setting anywhere in the simulator's output.

**Live, 2026-11-30 and 2026-12-01:** RangeDesk 0x914f69453AC6e3644FBC62D1D0D6e7467c08a40F on Ethereum (tx 0x6094b743…759e, block
26532092) and on Base (tx 0x212fd65b…678f, block 64501252), verified on Sourcify and Etherscan/Basescan; its pools `0x8407…4f34`
(Ethereum, blocks 26532101-26532104) and `0x1eff…46d0` (Base, blocks 64501838-64501870), spacing 20, every receipt status 1. No Arrakis vault uses it on a main network, and Arrakis's executor has chosen no width there. The
workflow `mandate-range-chooser` is on CRE's private registry since 2026-12-01 02:13:52 UTC (zone-a, every 10 minutes; the build
running now, ID `0099…5d4c`, was deployed at 20:17 UTC that day); its strategy is the vault secret `RANGE_STRATEGY`. The live pools
opened earlier (`0x3690…8fba`, `0x3821…ebe9`) keep the deployer as their curator.

**Two widths chosen on Base, 2026-12-01** (read back from the chain and from CRE on 2026-12-05):

| Run (execution ID, `cre execution list`) | Its log, from the nodes | Transaction on Base | What the chain shows |
|---|---|---|---|
| `ad00fcdfa6144001a63ee25ad9be2ad80efb0360465928b5c338db2fd257bee5`, 23:00:01 UTC, SUCCESS | "base: current width 1200, chosen 640: move (width)" | `0x075f716165b20fe8925dd8cddb68d871ad994b684f24eeea42dcf5e17d1f2ed2`, block 64878195, status 1 | RangeDesk `Chosen` 640 by Chainlink's forwarder `0xF834…4482`; the hook `Moved` the range |
| `b4e4768e37173604aca36ae27eb2dbc5437a183bc9665a15b18cca16e2354498`, 23:10:01 UTC, SUCCESS | "base: current width 640, chosen 600: move (width)" | `0xc73e21a9efe9527c2f30e939067450b4af604e2d89d61593b8b8a2049add0ac3`, block 64881192, status 1 | RangeDesk `Chosen` 600 by the same forwarder; the hook `Moved` the range |

The forwarder's own log in each transaction carries the run's execution ID, so each write is tied to its run. Nothing has been
written on Ethereum. The run of 2026-12-05 13:30 UTC held on both networks (each desk pool was more than 2000 ticks from
Chainlink's price, and the hook allows 10).

**Runs:** `mandate-range-chooser` runs every ten minutes; it holds, and writes nothing, while a pool is further from Chainlink's price than the hook's limit. Its 36 runs of 2026-12-01 (09:32 to 17:22 UTC), before the hold, failed because the hook refused the width. A run is proven only by `cre execution list mandate-range-chooser -T production-settings` showing it, and the
width read back on chain, prove it. Read on 2026-12-01, from RangeDesk's creation (Ethereum block 26532101, Base block 64501838) to Ethereum block 26535512 and
Base block 64703854: the forwarder RangeDesk names (`forwarder()`) delivered 15 reports to it on Ethereum (blocks 26534380 to 26535373,
09:30 to 12:50 UTC) and 66 on Base (blocks 64506194 to 64701186, 02:20 to 13:10 UTC), every one with `result` false, and RangeDesk
logged no `Chosen` on either: RangeDesk had set no width on chain at those blocks. The two writes in the table above came later,
from the build that replaced it.

## What was proven, 2026-11-30 (on forks of Ethereum; nothing was sent)

**`PrivateSwap`** (`bash script/private-swap.sh ethereum rehearse`):
- The deploy script runs beside the live hook. A bound wallet seals, and a block later runs a real swap through the live pool: 0.0001 ETH paid 166074 USDC units.
- The guardian blocks the person.
- The node's estimate for the creation is 2898111 gas. It used 2874133 gas on the fork, from the deployer's nonce 113.
- The verification payload recompiles to the build. A one-byte change does not.

**The sealed swap runner** (`bash cre/sealed-swap-runner/sim/ethereum-fork.sh`):
- `PrivateSwap` was created on the fork beside the live hook, and a person was bound.
- **Before the seal:** the CRE simulation said `no-seal`. Its whole output holds the amount, the deadline, the salt, the wallet and the recipient 0 times.
- **After the seal:** it said `ready` and returned the run call. That call, sent on the fork, was paid 166074 USDC units by the live pool.

**`Access0x1Receiver`** (`bash script/handoff/cre-receiver.sh ethereum rehearse`, in the Access0x1 repository):
- It was created from the deployer's nonce 114, owned by the treasury Safe, using 480233 gas.
- The Safe's batch was executed with two owners' approvals and emitted `ExecutionSuccess`.
- The right 64-byte report was recorded. A wrong sender, owner and name were each refused with their own error.

**The confidential notice** (`bash cre/sim/ethereum-fork.sh`, in the Access0x1 repository):
- A real `payNative` was made to merchant 1 of the live Ethereum router, on the fork.
- The CRE simulation on its `PaymentReceived` log delivered one signed POST. Its HMAC matched one computed outside the workflow.
- The simulator's whole output holds the webhook address, its path and the key 0 times.

## What the proof does not show

- One workflow runs on a DON: `mandate-range-chooser` (see Runs above). The simulator says "The simulator is not a real TEE".
- No execution has been read back as attested. Say "ran as a handlerInTee workflow", never "attested", until `cre execution` shows it.
- The order and the webhook are still one vault value per order and per merchant. That does not scale past the vault's 100 secrets. The scalable path is in the toolkit's `knowledge/chainlink/access0x1-confidential-design.md`: sealed blobs on chain and one vault key.
