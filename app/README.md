# Access0x1 Curated Pools

The capstone app of Access0x1V4Hook: four screens on the live Unichain Sepolia kit (chain 1301). Testnet only.

| Screen | Route | What it shows or does |
|---|---|---|
| Pool | `/` | The managed range on a tick axis, Chainlink's price now, how far the bounds let an edge go, the past ranges from the `Moved` logs, value against holding (`lens.ratio`), holdings, value and capacity, the rules. |
| Curators | `/curators` | Every curator from the `PoolOpened` logs of both hooks, with the sums `lens.record` makes (pools, moves, signed moves, priced pools, pools above holding, average value/hold). |
| Deposit and withdraw | `/money` | Withdraw first (always visible, and linked from every screen's header as "Withdraw my money"), with a "To my bank" seam; deposit with a USDC approval. |
| Sign a range | `/sign` | The curator's EIP-712 range: checked against the pool's bounds, its digest compared with `lens.digest`, signed in the wallet, and sent with `hook.execute` by any wallet. |

Every number names its unit and the call and block it was read at. Before a pool opens, each screen says so and shows
what the chain already answers: the block, the hook's and lens's code, Chainlink's ETH/USDC answer from the price source.

## Run it

```sh
npm ci
npm run dev            # http://localhost:3000, stop it with Ctrl-C
npm run build          # production build
npm start              # serve the build (next start), stop it with Ctrl-C
npm run lint
npm run check:digest   # read-only: the page's EIP-712 digest against lens.digest on the live chain (exit 0 = all match)
```

Node 20.9 or later. The wallet is the browser's injected provider (MetaMask) through viem's `custom` transport; there is
no other wallet or sign-in library. The page asks the wallet to switch to (or add) Unichain Sepolia before it sends.

## Env switches

The seams are constants in `src/lib/kit.ts` (`switches`), each off, turned on by a commit. The app has no env files and reads nothing from the environment: addresses come from the repo's deployment record; keys live in the owner's keystore and Parameter Store, never near the app.

| Switch | Off means |
|---|---|
| `privyPayouts` | "To my bank" shows the no-custody paths only (an exchange deposit address, a hosted off-ramp link) |
| `offRampUrl` | the panel explains instead of opening a link |
| `graphUrl` | the Curators screen reads PoolOpened logs and the lens directly |
| `world` | a gated pool says it takes direct deposits only |

## Where the facts come from

- Addresses: `../deployments/1301.json`, copied into `src/lib/kit.ts`. Deploy blocks from each deploy receipt
  (`../deployments/1301.deploy.json` transactions, read 2026-11-05): hook 67,078,289, CoW hook 67,078,292.
- Pool key: `../config.toml` `[1301]` (ETH/USDC, `pool_fee = 500`, `pool_tick_spacing = 10`), USDC
  `0x31d0220469e10c4E71834a79b1f276d740d3768F` from `../feeds/1301.json`. Pool id
  `0x527d30a4fdb7ea6ae83b217d0154857a75178f1fa8b06e2174da07df2cb055bc`.
- ABIs: `forge inspect Access0x1V4Hook abi --json`, `forge inspect Access0x1V4Lens abi --json` and the `referencePrice`
  entry of `forge inspect ChainlinkReferencePrice abi --json`, in `src/abi/`. The lens file leaves out `record`, `cost`
  and `sharesFor`: they were added to the lens source after the kit was deployed (commit b70b453) and their selectors are
  not in the deployed lens's bytecode, so the Curators screen adds up the per-pool reads itself, the same way `record` does.
- EIP-712: domain and types from `../src/Access0x1Intents.sol` (name `Access0x1V4Hook`, version `1`, chain id, the hook's
  address; `RangeIntent(bytes32 poolId,int24 tickLower,int24 tickUpper,uint256 nonce,uint256 deadline)`).
- Tick math: `src/lib/ticks.ts` is an exact bigint port of v4-core `TickMath.getSqrtPriceAtTick`, and the range check is
  `CuratorMath.inBounds`.

## Limits, said plainly

- Chainlink's tick history is not stored on chain, so the chart shows the price now, not a price line. The bars above the
  range are the pool's past ranges from its `Moved` logs.
- Logs are read 1,000 blocks per request (the RPC's limit), four requests at a time, from the deploy blocks. The scan
  grows with the chain; a subgraph will replace it.
- Deposit and the intent signer act on the kit's own pool key only. Another pool's key cannot be rebuilt from its
  `PoolOpened` log (the log carries the id), so other pools are listed, not acted on.
- A first deposit's cost cannot be read from the deployed lens (`cost` is not on it): the depositor sets the most ETH and
  USDC to pay, and the hook refunds unused ETH in the same transaction.

Made from the owner's Next.js template (`~/Desktop/nextjstemplate/my-app`, commit 738e512, `npm run create-app`), with
the sign-in, database, Stripe, blog and release tooling removed: this app has none of them.
