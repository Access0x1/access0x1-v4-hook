# AGENTS.md: Access0x1 Curated Pools

The capstone app of Access0x1V4Hook (the hook repo is `..`). Read `README.md` first.

## Structure

```
src/app/            routes only: layout, the six pages (the brief is static and reads no chain), not-found
src/components/     Shell (header, wallet, the block every screen reads at), the chart, the five screens, useEarnings (the live loop)
src/lib/            kit.ts (addresses, pool key, switches), chain.ts (reads, logs, wallet), ticks.ts, intent.ts, format.ts,
                    earnings.ts (the Earnings number logic, pure), earnings-read.ts (its reads and event cache)
src/abi/            forge inspect output of the hook repo (see README for what the lens file leaves out)
scripts/            check-digest.mjs: the page's EIP-712 digest against lens.digest on the live chain
```

## Rules

- Import with the `@/` alias (`@/lib/kit`).
- Reads go through the lens, pinned to one block, and the screen names that block. Never call a lens function whose
  selector is not in the deployed lens.
- The price is Chainlink's only. Never add a TWAP, an EMA or a pool-price fallback.
- The exit is visible on every screen: the header's "Withdraw my money" link and the withdraw panel first on `/money`.
- The wallet is the injected provider through viem's `custom` transport. No wallet SDK, no sign-in SDK.
- Every chain read goes through chain.ts's one Anon-RPC client; `src/lib/transport.test.ts` fails if any other file builds a client, opens a
  transport or calls `fetch`. The Earnings screen reads only and never writes. Its readers take the client they are given.
- Earnings numbers: each rule in `earnings.ts` names the contract rule it copies; change one only with the contract's source open, and keep
  `earnings.fork.test.ts` (the numbers against the real contracts on an anvil fork) green: it is what ties them to the hook.
- Testnet only (chain 1301). Every button says what it does; every number has its unit and source.
- Done = `npm run lint`, `npm run typecheck`, `npm test` and `npm run build` exit 0, `npm run check:digest` exits 0, and, after any change to
  `earnings*.ts`, `npm run test:fork` (needs anvil and `forge build` in the repository root).
