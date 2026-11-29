# Exit runner (Chainlink CRE): signed standing exits on Mandate

State: **simulated read-only, NOT DEPLOYED.** It writes nothing and holds no key.

A Mandate holder may sign a standing order once: "exit at or below (`EXIT_BELOW`) or at or above
(`EXIT_ABOVE`) a Chainlink price, run by anyone" (`Standing.Order`, `src/libraries/Standing.sol`). Anyone
may then call `Mandate.runOrder(order, signature)` once the price is across the trigger, and is paid the
signed tip (at most 20 bps). On Robinhood Chain this is the exit `docs/ROBINHOOD.md` describes; `StockDoor`
adds nothing to it (its own comment: it has no exit of its own).

This workflow is the "anyone": on a cron, for each signed order in config, it

1. pins one block (`eth_getBlockByNumber latest`) and reads, at that block, what `Standing.check` reads:
   `settingsOf(poolId)` (curator, `standing`, `maxAge`, `source`), `orderEpochOf(owner)`, the holder's code,
   and the hook's own `orderDigest(order)` (cross-checked against the digest computed here);
2. reads the price the contract itself would use: `source.price(currency0, currency1)` with Price.read's
   gas cap (150,000) and Price.read's rules (exactly 64 bytes back, inside TickMath's range, not from the
   future, not older than the pool's `maxAge`);
3. decides each order with `decide` (`orders.ts`), in `Standing.check`'s order: wrong hook, unknown pool,
   standing off, expired, tip too high, stale epoch, wrong signer (offline EIP-712 recovery; a holder with
   code is left to the eth_call, ERC-1271), no price, not due, due;
4. for each **due** order, builds `runOrder(order, signature)` (selector `0x6676e575`) to the hook and
   checks it with `eth_call` from the keeper's address at the same block, decoding a revert to its
   `IMandate` name.

Its output is that call (`to`, `data`) and the eth_call's answer. Reads go through the HTTP capability as
batched JSON-RPC to a public node: at most four requests a run, whatever the number of orders (the
per-run limit is five, `knowledge/chainlink/cre-confidential.md`). The used-order flag has no view; the
eth_call answers it (`StaleOrder`).

## Who sends the call

**Not CRE.** Two reasons, both checked on 2026-11-29:

- CRE cannot write to Robinhood Chain mainnet. `cre workflow supported-chains` (CLI v1.42.0, this
  organisation, 58 chains) lists `robinhood-testnet` (forwarder `0x8E6E6A1f2B2D4dF503bfd67951CF28F27BF3AF19`)
  and no `robinhood-mainnet`. Chainlink's pages agree:
  `https://docs.chain.link/cre/supported-networks-ts.md` (updated 2026-11-16) and
  `https://docs.chain.link/cre/guides/workflow/using-evm-client/forwarder-directory-ts.md` (updated
  2026-09-18) list no Robinhood Chain mainnet. The SDK knows the selector (`robinhood-mainnet`,
  6180753054346818345, chain 4663); knowing a selector is not a forwarder.
- Even where CRE can write, a CRE write is `writeReport` to a contract's `onReport`; `runOrder` is not a
  report receiver, so a CRE write could only reach it through a receiver contract we have not built.

So the sender is whoever runs the keeper: any account with gas on the chain (the call is open to anyone,
and the keeper earns the order's tip). Each send is the owner's act, through `/tx-handoff`, with the
eth_call above as its pre-check.

## Tests (written and run red before `orders.ts` existed)

```bash
cd cre/exit-runner && bun install && bun test orders.test.ts
# 2026-11-29: 17 pass, 0 fail
```

Due / not due (both kinds, the trigger itself counts), expired (one second past the deadline), wrong signer
(another key, and a field changed after signing), stale epoch, unknown pool, standing off, tip above 20 bps,
every no-price case of Price.read, the contract's order of checks, wrong hook; the EIP-712 digest against
`Standing.digest` built by hand; the pool id against the live Unichain Sepolia pool; the call's selector and
round trip; revert names. Orders are signed with throwaway keys generated in the test.

## 2026-11-29: simulations against live chains (read only)

The orders are TEST orders built by `sim/make-test-orders.ts`: holders are throwaway keys generated in
memory for that run, never printed or stored, holding no shares. The keeper address is
`0x000000000000000000000000000000000000dEaD`, used only as `from` in eth_call.

**Robinhood Chain (4663)**, RPC `https://rpc.mainnet.chain.robinhood.com`, hook
`0x5B9B08C8971D36683a28c740780b77B9D826e8c8`, one order on the Mandate TSLA/USDG key (TSLA
`0x322F0929c4625eD5bAd873c95208D54E1c003b2d`, USDG `0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168`, dynamic fee,
spacing 60), the key `script/RobinhoodChain.s.sol` opens:

```bash
cd cre && cre workflow simulate exit-runner -T local-simulation --non-interactive --trigger-index 0
```
```
Binary hash: 3c883d9bbbff8a82b58ac0a5fc2e03ad342149b862cac41f6a3c6bf61b57720b
[USER LOG] chain 4663 block 125787924 timestamp 1795960221, 1 order(s)
[USER LOG] order owner=0xe2154B6CD62621419Cb17BBF26bDd1C6fdf4c2e9 pool=0x5335dcdf56ffdd8bb991f86d7ee3633a034f3c7a6d9e2f247d0e82a93c4e2a79 digest=0xba70a44375eca4760925d4f22934016c7a54035f423fb7abe1a5df814c84060a kind=1 trigger=1461446703485210103287273052203988822378723970341 price=none updatedAt=- -> unknown-pool
```
The Robinhood pools are not opened yet (the hand-off says "pools next weekday"), so the hook answers an
empty settings record and the order stops at `unknown-pool`, as `Standing.check` would (`UnknownPool`).

**Unichain Sepolia (1301)**, RPC `https://sepolia.unichain.org`, hook
`0x93cF29D3B67b89382a2E92585E3B1D10b543a8c8`, the live ETH/USDC pool
`0xc86f6ee15e0f6a9e9d47e42ac09c2059113cb4e31040ae80a2360a67d01596ae` (standing orders on, `maxAge` 172800 s,
source `0xc1a6d246C2f3a4501790EE67d6B6B6a8a81487DD`), four orders: due, not due, wrong signer, expired:

```bash
cd cre && cre workflow simulate exit-runner -T local-simulation --non-interactive --trigger-index 0 --config ./config.unichain-sepolia.json
```
```
[USER LOG] chain 1301 block 69107806 timestamp 1795960234, 4 order(s)
... digest=0x02bbad1a...c5e3bdbb kind=1 trigger=1461446703485210103287273052203988822378723970341 price=3220294428897183661293209 updatedAt=1795874267 -> due eth_call reverts InsufficientBalance()
... digest=0xd5098d99...fd299ce2 kind=1 trigger=4295128739 price=3220294428897183661293209 updatedAt=1795874267 -> not-due
... digest=0x3ea76a8c...5f50b0702 kind=1 trigger=1461446703485210103287273052203988822378723970341 price=... -> wrong-signer
... digest=0x80eac949...29bc62e5f kind=1 trigger=1461446703485210103287273052203988822378723970341 price=... -> expired
```
The due order's call: to `0x93cF29D3B67b89382a2E92585E3B1D10b543a8c8`, 612 bytes of data starting
`0x6676e575`. Its eth_call passed every check of `Standing.check` (so the hook's digest, the signature, the
epoch and the price all agreed) and reverted at the exit with `InsufficientBalance()`: the test holder has no
shares. That is the pre-check doing its job: the call would not be sent. The price is the source's
sqrtPriceX96 3220294428897183661293209 (about 1652 USDC per ETH), set 1795874267 (2026-11-28 13:57:47 UTC),
inside the pool's 172800 s.

Logs: `/tmp/claude-502/push/crops/sim-exit-4663.log`, `/tmp/claude-502/push/crops/sim-exit-1301.log`.

## Not done

- No real holder's order has been run or seen; the order list is config, filled by whoever runs it.
- Several nodes reading `latest` may see different heads; the identical-consensus read then fails that run
  and the next cron tries again. Not measured on a DON.
- Deploying it would only produce calls; a keeper that sends them is not built here.
