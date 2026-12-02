# Feedback for Uniswap

Thank you to the Uniswap team and the UHI11 cohort. This is what building the hook taught us about v4, written so each point can be
checked. Each point names where it comes from: a file in this repository, or our own build notes. A few points come from the course
hook we built first (boomerang-hook) or from another hook of ours (ReservHook); those say so. Where we measured no time lost, we give
no figure.

## What worked well

- **The hooklist review reads the code, not the words.** It decodes the flags from the address, fetches the verified source and checks each claim against it. When our ReservHook description (issue 10650, 2026-11-01) gave the ETH split as 20% / 20% / 60%, the reviewer recomputed it from the contract as 20 / 16 / 64 and required the fix, so we now write only what the code proves. Its deterministic steps were readable enough to re-run before filing: on 2026-11-24 `hooklist-check.py` printed 11 ok, 0 failed for the hook on Ethereum, and the issue is #12149. (from: `HOOKLIST.md`; our v4 notes, 2026-11-13)
- **The routing review's concerns were concrete.** Unbounded fees and a quote that differs from execution both became work: a 1% maximum swap fee in `FeeCurve`, and Uniswap's own `V4Quoter` as the oracle for every swap through the hook path (8 tests, a 10,000-run fuzz, two sabotages). (from: `HOOKLIST.md`; notes of the 2026-11-13 Uniswap call; our build ledger)
- **Guidestar's README and production config state the routing rules in words**: most output after gas; flow is not an input; custom accounting or a dynamic fee needs the allowed list; no trading in 60 days means no routing; a depth gate against the tenth-deepest unhooked pool. We could plan around them before sending a form. (from: notes of the 2026-11-13 Uniswap call; our v4 notes, 2026-11-13)
- **Uniswap/URCs ships its own validator.** Compiling a draft URC against pinned v4-core caught a real error (`SwapParams` lives in `types/PoolOperation.sol`). URC-2 `HookSwap` and URC-3 `IHookStats` were clear enough to implement. (from: our Hookathon form answers, 2026-11-14; `README.md`)
- **v4's own safety nets made testing cheaper.** The PoolManager skips a hook's callbacks when the hook is the caller, so "only the hook opens pools" is a one-line rule (2026-11-14). An unlock that leaves a delta open reverts `CurrencyNotSettled` (2026-10-01). Fuzzing a v4 swap is nearly free (10,000 runs in about 1 s, measured 2026-08-23). (from: our build notes for the hook; our v4 notes)
- **hookmate's `V4PoolManagerDeployer`** deploys Uniswap's official PoolManager bytecode inside tests. The hook's suite (1129 tests in 118 suites on 2026-12-01 at `56c7274`, `docs/PROOF.md`) uses no mock PoolManager, and the exact-0.8.26 pragma left our tree. (from: `README.md`; `docs/PROOF.md`; our v4 notes)
- **OpenZeppelin's `IHookEvents` is importable**, so the hook reuses the `HookSwap` shape instead of inventing events. (from: `FIXES.md`)
- **Docs readable by agents.** Appending `llms.mdx` gives a page as markdown; the TJAR docs gave exact factory, `predictJar` and `setConfig` semantics; the deployments page and the Uniswap/contracts JSON let us check PoolManager, StateView and Quoter addresses with `eth_getCode`. (from: our v4 notes; TJAR docs read 2026-10-30)
- **The Swap event and `extsload` are enough to rebuild a swap off chain.** The event's fee is the applied rate in pips and slot0 carries both the LP and the protocol fee (2026-09-11, 2026-10-02), and our pages' quote equalled the live first join to the unit. (from: our v4 notes; our build ledger)
- **The call's routing answer was specific**: allowlisting usually takes days to two weeks, most hooks are allowed, and the two named problems are unbounded fees and quote not equal to execution. It told us what to build before the form. (from: notes of the 2026-11-13 Uniswap call)
- **The callback surface is small enough to prove by sabotage**: flipping each of the 14 address bits, and calling every callback as a stranger, were both quick to write against `BaseHook`. (from: `HOOKLIST.md`)
- **`feesAccrued` arrives already worked out** in the after-liquidity callbacks (2026-10-06), and `msgSender()` on the routers we probed returned the real caller during a swap, on a Base Sepolia fork. Course hook, not the hook. (from: our v4 notes)
- **The Trading API's `/quote`** with `BEST_PRICE` and V2, V3, V4 was accepted with a priced AMM route (HTTP 200 on Sepolia and Base mainnet, 2026-10-01). (from: our v4 notes)

## Where we lost time

- **A flag/address mismatch fails silently.** We reproduced it in a drill (2026-08-23): the wrong callbacks never fire and nothing reverts. A missing returns-delta bit is the same (2026-08-21); a declared but unimplemented callback reverts every swap instead.
  Would have helped: one docs page with the 14 bits and a decoder, the silent case in bold on the first-hook guide, and a view that reports "hook set, callback not called". (from: our v4 notes; our build notes for the hook)
- **The first-hook tutorial imports `HookMiner` from `v4-periphery/src/utils`**, deleted from main on 2026-02-06 (PR #510): six broken imports on four pages. It now lives in v4-hooks-public.
  Would have helped: updated imports, and tags on v4-periphery so a doc can name a version. (from: our v4 notes)
- **The swapping guide builds `ExactInputSingleParams` with five fields**; Universal Router 2.1.2, built on a newer v4-periphery, decodes six (`minHopPriceX36`). The five-field encoding reverts in `unlockCallback` with no reason (2026-10-05, course hook).
  Would have helped: the six-field literal, the periphery commit next to each snippet, and a named error when action parameters do not decode. (from: our course hook's notes)
- **The v4-security-foundations guide imports paths that are gone** (`src/base/hooks/BaseHook.sol`, `IPoolManager.SwapParams`), and its "settlement fails without sync" is false for native currency in the quiet case. We use its checklist, not its code. (2026-09-04)
  Would have helped: imports refreshed against current core and periphery, pinned to a commit. (from: our v4 notes)
- **`CurrencySettler` settles native without `sync`**, against the PoolManager's own comment; PRs #1040 and #1044 were open when we read them on 2026-08-23; whether either has merged since is open in our notes. The hook syncs first and refunds by `call`.
  Would have helped: one of the PRs merged, and a native-pair example in the docs. (from: `FIXES.md`; our v4 notes)
- **PoolManager's exact `pragma 0.8.26`**: on an earlier hook of ours, without a `solc_version` pin forge compiled the hook at 0.8.26 in the test unit that imports PoolManager and at 0.8.30 in the script unit that deploys, and the two builds differed at 43 sites. `forge build --sizes` also failed the whole build because v4-core's PoolManager, compiled without `via_ir`, is over EIP-170 (both 2026-09-04). The hook pins 0.8.38 and deploys PoolManager's bytecode through hookmate.
  Would have helped: a relaxed or documented pragma, and a PoolManager artifact for tests. (from: our v4 notes; our build notes for the hook)
- **The hooklist reads source only from Etherscan or Blockscout**, never Sourcify alone, and lists main networks only, so no dry run on a test network (2026-11-05).
  Would have helped: the explorer per chain on the issue form, and a validate-only run. (from: `HOOKLIST.md`; our v4 notes)
- **Routing rules were in three places**: the bits in `Hooks.sol`, a support article, and the pool key's dynamic fee. A dynamic-fee, returns-delta hook such as ours (`0x28C8`) cannot be reached from the Uniswap app until allowlisted, so our form answers "routable: No".
  Would have helped: one routing-eligibility page with a decoder. (from: our v4 notes; our course hook's notes; our Hookathon form answers)
- **The routing form needs a funded pool.** The replaced first Ethereum deployment opened its pool empty on 2026-11-26 and it stays empty, and the fixed build's Ethereum pool is not open yet, so the form is unsent; whether a quote can be asked for a new hooked pool is open in our record.
  Would have helped: a published minimum seed, and what the "pool address" field must hold. (from: `HOOKLIST.md`; our filing record; our v4 notes)
- **The depth gate does not say its measure** (pool liquidity or dollars) or what earns `bypassDepthGate`, so we could not size a seed from the public files (config and README read 2026-11-13).
  Would have helped: both written in the config's README. (from: notes of the 2026-11-13 Uniswap call; our v4 notes)
- **The protocol fee for a hook that fills part of a swap itself is not stated.** A match made by the hook never trades in the pool, so we chose: no matching while the pool's protocol fee for that direction is on. It is a documented limit.
  Would have helped: the intended rule, and whether a hook may credit `protocolFeesAccrued`. (from: `README.md`, Known limits; `FIXES.md`)
- **`afterSwap` cannot take what the swapper has not paid yet**: a plain `take` fails with panic 0x11, as does burning claims without an operator. `CurrencyNotSettled` names neither currency nor amount. Found on course hooks (2026-10-01 and 2026-10-30).
  Would have helped: the currency and amount in the error, and a note on what `afterSwap` may take. (from: our v4 notes)
- **The Swap event's amounts carry the swapper's sign**, opposite to the NatSpec's wording (2026-09-11); our `HookSwap` follows the event, unchecked against URC-2's text.
  Would have helped: the NatSpec fixed and the sign stated in URC-2. (from: `FIXES.md`; our v4 notes)
- **A dynamic-fee pool starts at fee 0**, and a fee from `beforeSwap` counts only with `OVERRIDE_FEE_FLAG`; without it every swap is free and nothing reverts (2026-10-06). Found by fault injection on the course hook; the hook sets the flag.
  Would have helped: the flag named on the dynamic-fees page. (from: `HOOKLIST.md`; our course hook's notes)
- **During a PositionManager burn, `ownerOf` reverts inside `afterRemoveLiquidity`**, so a hook that asks without try/catch blocks every burn. Found by reading, on the course hook.
  Would have helped: a liquidity-callback section in the msg.sender guide. (from: our course hook's notes)
- **Re-entry through a pool token while the hook holds the unlock**: a token's `transferFrom` could swap on the hook's own pool mid-join. Our entry-point lock did not cover the swap callbacks; an attack test found it, static analysis did not. Fixed with the same transient lock (`Locked()`).
  Would have helped: a hooks-security note that the lock must cover the callbacks. (from: `HOOKLIST.md`; our build notes for the hook)
- **Test tooling hid errors**: `deployCodeTo` replaces a constructor's revert with its own string; a hook with linked libraries cannot be placed from the artifact; library events are not in the hook's ABI. (from: our v4 notes; our build notes for the hook)
- **Size and gas for a large hook.** The hook is 603 bytes under 24,576 and its Money library 26 under, at 1,000,000 optimizer runs (`script/sizes.py`, 2026-11-27, `docs/PROOF.md`). Against the guide's budget, the hook's share is 73,180 gas for a token0 sale, 53,444 for a token1 sale and 336,125 for a swap that moves the range, over the ceiling (`snapshots/mandate-share.json` at `ce7dd66`, 2026-11-27).
  Would have helped: a size and gas FAQ, and whether routing penalises a callback over the ceiling. (from: `README.md`; `docs/PROOF.md`)
- **Gas estimates were short in several places**: a wallet that shows a gas error instead of the revert; an anvil estimate short for a call nested through v4 (1,366,213 given for 1,338,758 used); `eth_simulateV1` leaving out an L2's L1 part; creation on Sepolia far above forge's simulation. Universal Router PR 527 (2026-10-23, not live when we read it) records the Amsterdam rules raising a PoolManager deploy from 5,253,854 to 37,435,950 gas.
  Would have helped: a hook deployment-and-gas page that says to use the node's estimate. (from: our build notes for the hook; our Foundry notes; notes of the 2026-11-13 Uniswap call)
- **Test pools drift.** On a test network nobody trades the price back, so joins paused (73 ticks off, limit 60, 2026-11-21), and on an earlier hook an opening price off the tick grid cost the first payer about 0.08% (2026-09-11).
  Would have helped: a "seeding a test pool" guide. (from: our build notes for the hook; our v4 notes)
- **The Trading API on test networks**: a priced route on Ethereum Sepolia, `ResourceNotFound` on Base Sepolia and Cloudflare 1010 for server clients (2026-07-25); `routingPreference: "CLASSIC"` refused, since it must be `BEST_PRICE` or `FASTEST` (2026-10-01).
  Would have helped: a per-testnet list of working routes, and keyed server access. (from: our v4 notes)
- **Moved material**: Unichain docs moved, three of twelve prerequisite links were dead (2026-10-02), the course taught that passing `sqrtPriceLimitX96` reverts (the pool fills partly), and uniswap-hooks has a tag and a branch both named v1.1.1 (2026-10-01). (from: our v4 notes)

## What we would ask for

1. One routing-eligibility page: the 14 bits and their pairing rule, the dynamic-fee case, the `0x91` byte, an address decoder, and a plain line that a dynamic-fee or returns-delta hook needs the allowlist. (from: our v4 notes; our course hook's notes)
2. The routing review's thresholds in writing: the depth measure, what `bypassDepthGate` is for, a minimum seed, and a pre-review before a pool holds liquidity. (from: `HOOKLIST.md`; notes of the 2026-11-13 Uniswap call)
3. The protocol-fee rule for a hook that settles part of a swap itself; if a fee for hooked pools is proposed, per pool or hook class, with notice and a timelock, shown as its own line in quotes. (from: `README.md`; notes of the 2026-11-13 Uniswap call)
4. On the hooklist: the explorer per chain, "Sourcify alone is not read", a validate-only or testnet run, and a search by flag mask (we pulled 5,019 entries, `hooklist.json` at `f4b5956`, to check ours). (from: `HOOKLIST.md`; our Hookathon form answers)
5. Guide snippets that name the v4-periphery commit or router version, the six-field `ExactInputSingleParams`, and a named router error for undecodable parameters. (from: our course hook's notes)
6. The first-hook tutorial and v4-security-foundations refreshed against current core and periphery, each pinned to a commit. (from: our v4 notes)
7. The `CurrencySettler` native-settle fix merged, or the PoolManager comment corrected, with a native-pair example. (from: our v4 notes)
8. `OVERRIDE_FEE_FLAG` and the zero starting fee on the dynamic-fees page; a liquidity-callback section in the msg.sender guide. (from: our course hook's notes)
9. A hooks-security note on re-entry through `unlock`, and the currency and amount in `CurrencyNotSettled`. (from: our build notes for the hook; our v4 notes)
10. The Swap event's sign wording fixed, the sign stated in URC-2, and whether routing or the app reads `HookSwap`. (from: `FIXES.md`; our v4 notes)
11. Whether a Trading API quote can be asked for a new hooked pool before allowlisting, and which routes work on each testnet. (from: our v4 notes)
12. A PoolManager test artifact and a Uniswap-maintained hook test base that shows the real revert reason. (from: our v4 notes)
13. A gas and deployment page for hooks: the Amsterdam deploy-gas change, the node's estimate, L2 data fees, and a range move over the `beforeSwap` ceiling. (from: `HOOKLIST.md`; our Foundry notes; notes of the 2026-11-13 Uniswap call)

Thank you again for the call, the readable review steps and the cohort's time.
