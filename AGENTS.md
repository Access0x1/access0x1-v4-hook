# AGENTS.md

For anyone reviewing this hook, a judge, a mentor, or a coding agent working on their behalf. It says what the hook
claims, where each claim lives in the code, and the one command that proves or breaks it. Read this before anything
else; `README.md` is the longer story.

## The hook in one paragraph

`Access0x1V4Hook` turns one Uniswap v4 pool into a curated liquidity fund. Providers hold ERC-6909 shares of a single
range the hook owns. The range is re-centred on **Chainlink's price only**, inside bounds fixed when the pool opens. A
curator may move it with an EIP-712 signed range, inside the same bounds. The curator is paid a performance fee that
vests and is clawed back, and no setting, strategy, registry or price can stop a withdrawal.

One hook, one address (0x28C8), two modes, the mode in each pool's settings and fixed when the pool opens (`openPool`
or `openPoolCow`): a **routed** pool, where every swap trades with the pool alone and one-tick limit orders wait in the
pool as liquidity, filled in `afterSwap` once the price has passed them (`Access0x1Limits`), never a returned delta;
and a **CoW** pool, where a swap may wait and later swaps the other way are filled from it first, at the pool's own
price for half its fee, donated to the range (`Access0x1CoW`). `Access0x1Modes` reads the pool's mode and hands each
call to its mode's library. The deploy makes the one hook.

## Rules that must never break

If a change breaks one of these, it is wrong, whatever else it improves.

1. **The pool's own price never values, centres or charges anything.** Only `IReferencePrice` (Chainlink) does. The pool's tick is
   handed to a curator's strategy (`IStrategy.range`, as `spotTick`) as information; the shipped `VolatilityStrategy` ignores it, and any
   strategy's width and offset are clamped to the pool's bounds. `test_swapsNeverMoveTheRange` pushes the pool to its limits and the range
   must not move (with the shipped strategy).
2. **Exits are never blocked.** The hook declares no remove-liquidity callback. The routed mode has no returns-delta
   bit; CoW mode's one, `beforeSwapReturnDelta`, acts on swaps only. `invariant_everyoneCanExitNow` and
   `invariant_swapsAndExitsNeverFail` hold after every random call, in both modes, and `invariant_everyOwnerCanLeaveNow`
   holds for every order too, waiting (CoW) or limit (routed). No order may take a tick the fund needs: a bucket holds
   at most an eighth of a tick's most liquidity (`invariant_noBucketHoldsMoreThanItsCap`).
3. **The address is the permissions.** The low 14 bits of the hook's address are exactly `0x28C8` (beforeInitialize,
   beforeAddLiquidity, beforeSwap, afterSwap, beforeSwapReturnDelta), and the hook has exactly those callbacks (afterSwap
   through the fallback). `test_Address_MatchesDeclaredPermissions` (in both mode suites),
   `test_RevertWhen_TheHookSitsAtAnyOtherMask` (both suites; the earlier masks 0x28C0 and 0x2888 never deploy) cover it,
   `test_fork_addressCarriesExactlyThePermissions` checks it on a real chain, and `deploy.sh read` checks the hook
   again with `cast call`. **A routed pool never returns a delta** (`testFuzz_RoutedPool_NeverReturnsADelta`), and a call
   of the other mode's order functions is refused (`test_RevertWhen_ARoutedOrderCallIsMadeOnACoWPool`,
   `test_RoutedPool_IgnoresAWait_AndHasNoOrders`).
4. **Every delta settles.** All PoolManager work happens in `unlockCallback`, which only the PoolManager can call.
   The hook's claims equal the idle amounts it records, and it holds no loose tokens: `invariant` suite.
5. **The curator stays inside the bounds.** `openPool` fixes the width, the offset from Chainlink and the oldest price
   it accepts, for ever. The rule and the curator's signed ranges pass the same check (`Access0x1Compass.allows`).
6. **A stale price stops valuation, not trading.** If the price is too old, in the future, zero or failing, swaps and
   withdrawals go on, while deposits, signed moves and checkpoints wait.
7. **Outside contracts cannot hurt a swap.** Every external read is gas-capped and accepted only at its exact expected
   size (`ExactRead`). `test_hostileStrategiesNeverBlockSwaps` and `test_blobStrategyCostsTheSwapNothing` cover it.
   The caps never change after the deploy, so the price cap (`PRICE_GAS`) must hold four times the worst cold read of
   every pair on every chain the kit deploys to: `test/fork/PriceReadGas.fork.t.sol` measures it against live feeds,
   and its own control proves it can tell a warm read from a cold one.
8. **A plug-in is told, never obeyed.** A pool's plug-in hears deposits, withdrawals, migrations and share transfers after they are done,
   with exactly `PLUGIN_GAS` and no answer read, and is never called on the swap path. `test_plugin_hostileNeverBlocks`,
   `testFuzz_plugin_fullGasOrNothing` and `test_plugin_neverOnTheSwapPath` cover it, and every invariant runs with a
   plug-in that changes its behaviour at random.
9. **A maker is never filled below its limit, and every owner is paid exactly what the book owes** (CoW mode). Matched
   or closed, every unit fetches at least its limit price; the hook's claims are always the fund's idle claims plus what
   the orders hold. `invariant_everyFillHonoursItsLimit`, `invariant_ownersArePaidWhatTheyAreOwed`,
   `invariant_claimsMatchIdle` and `test_AnLpExit_TakesNoneOfTheOrders_AndEveryOwnerIsPaidInFull` cover it.
10. **What the deploy creates is born whole.** The price source is born pricing the chain's list and the strategy
   registry born listing the strategy, both owned by `config.toml`'s owner (the Safe on a mainnet) from their first
   block: there is no moment when the deployer holds them. `test_bornWithItsTokens` and `test_registry_bornWithItsList`
   cover the contracts; `00_DeployHook` reads every claim back before it writes the record, and `deploy.sh read` again
   on the chain.

## Where to look

| File | What to read it for |
|---|---|
| `src/Access0x1V4Hook.sol` | All state, the callbacks, `openPool`, `deposit` / `withdraw` / `migrate`, `unlockCallback` (settle and take), the mode, and the fallback that hands the order calls (`IAccess0x1Book`) and the routed mode's `afterSwap` to the mode's library |
| `src/Access0x1Compass.sol` | Linked library: the Chainlink price and its age, the rule's range, the bounds check |
| `src/Access0x1Intents.sol` | Linked library: the curator's EIP-712 signed ranges (plain key, EIP-7702 delegated key, ERC-1271 Safe) |
| `src/Access0x1Plugins.sol` | Linked library: the one capped call that tells a pool's plug-in what providers did |
| `src/Access0x1CoW.sol` | Linked library, CoW mode only: waiting orders in buckets of epochs, matching on the pool's curve, closing and withdrawing, in its own ERC-7201 slot |
| `src/Access0x1Limits.sol` | Linked library, routed mode only: one-tick limit orders in buckets of epochs (after Cyfrin's LimitOrder), filled in `afterSwap` with a fixed `FILL_GAS`, bucket caps and spill over up to four buckets, cancel and take, in its own ERC-7201 slot |
| `src/interfaces/IAccess0x1Book.sol` | The order calls on the hook's address: `order` (CoW), `place` / `cancel` / `take` (routed) |
| `src/IAccess0x1Plugin.sol` | What another builder implements to build on a pool without writing a v4 hook |
| `src/examples/ProviderPoints.sol` | A plug-in to copy: points per share per second, trusting only the hook and its `balanceOf` |
| `src/ChainlinkReferencePrice.sol` | One feed per token, every pair priced, ETH-routed tokens, sequencer check on rollups |
| `src/CuratorMath.sol` | The fee, high-water mark, vesting, clawback and tick arithmetic, as pure functions |
| `src/ExactRead.sol` | The gas-capped, exact-size external read every outside call goes through |
| `src/Access0x1V4Lens.sol` | Read helper: rules, bounds, live price, state, value against holding, the digest to sign |
| `src/CuratorSplit.sol` | A curator that is a contract: opens its pools, holds the shares that vest to it, pays them to up to eight recipients by basis points (`release`, `checkpointAndRelease`, anyone), signs ranges through its owner's ERC-1271; no ETH, no arbitrary call, no upgrade |
| `src/StrategyRegistry.sol` | The Safe's list of strategies, born listing the first; a removal puts its pools in close-only |
| `test/Access0x1V4Hook.invariant.t.sol` | Eight invariants over 256 random sequences of 50 calls, routed mode |
| `test/Access0x1V4Hook.cow.t.sol` | CoW mode: permissions both ways, waits, matches, epochs, leaving, closing at the limit and at its edge, native ETH, re-entry, gas, beside the fund |
| `test/Access0x1V4Hook.cow.invariant.t.sol` | The same eight invariants again in CoW mode, plus five of its own, with orders waiting, matched, taken back and closed |
| `test/fork/` | The same life on a real chain, with nothing mocked; the Treasury Safe's own code as a pool's curator on Unichain mainnet; the price read's cold gas on every chain the kit deploys to |
| `script/00`–`05`, `script/base/` | The v4-template step scripts and what they share |
| `script/06_CoW.s.sol` | Coincidence of wants live on a CoW pool: a swap waits, a swap the other way with no hook data is filled from it, the order is taken back or closed; each step read back through the lens |
| `script/07_Limit.s.sol` | A limit order live on a routed pool: an ask placed above the price, a plain swap worked out from the pool's own liquidity that carries the price past it (sent with `run_limit_cross_gas`, since forge sizes gas from what its simulation used and a filling swap needs `FILL_GAS_NEEDED` left at afterSwap), the proceeds taken or the order cancelled; each step read back through the lens |
| `script/pool-life.sh` | A pool's life on a testnet, as a routed or a CoW pool on the one hook: check, rehearse on a fork, send, read |
| `script/deploy.sh` | The only path to a public chain: check, predict, rehearse, send, read, verify; on Unichain mainnet it also creates the two curator splits and verifies every contract in the same run |
| `script/seed-and-earn.sh` | Unichain mainnet fork only, no send mode: check, rehearse. The Safe seeds a deposit (config.toml `seed_amount0/1`, the owner's decision, never RSRV), a real v3 position is moved in, swaps run (v4 router and Universal Router), Chainlink is moved on the fork, the fee vests and the curator split pays five made-up wallets that withdraw; PASS or DIFFERENT, recorded in `results/seed-and-earn-130.txt`. A seed of S at gain g earns about fee x S x g, only past the mark and the vest; no yield is promised |
| `script/verify-local.py` | The verification a deploy will submit, judged on a fork before anything is sent: the standard JSON compiled with the pinned solc against the fork's runtime and creation input plus the constructor arguments |
| `deployments/split.example.json` | The shape of the private, gitignored `split.private.json` (the splits' recipients and shares), with made-up addresses the scripts refuse |
| `script/SafeCurator.s.sol`, `script/base/Safe.sol` | The Safe as a pool's curator: it opens the pool by a Safe transaction and signs ranges under ERC-1271; its owners' signature bytes, sorted as Safe 1.5.0 reads them; `custody`, the law that the hook holds every coin (its claims are the pool's idle plus what waits) and the Safe none of the pool's |
| `script/safe-curator.sh` | The Safe's live steps: plan, rehearse on a fork with the Safe's real code, each owner signs (no gas), one owner executes; ranges the same way |
| `script/tools-current.sh` | Every library and the compiler against its latest release, and a chain's feed list against Chainlink's directory |
| `feeds/<chainId>.json` | The checked Chainlink list per chain, written by `script/feeds/build.py` |

## Commands that prove it

Nothing needs configuring. There is no `.env` file and no environment variable, and nothing asks for a key.

```bash
./run.sh container test   # 893 tests, inside a container with no network (safest way to run code you did not write)
./run.sh test             # the same 893 tests on the host
./run.sh fork             # 23 tests on forks: a pool's life on Unichain Sepolia, the Safe as curator on Unichain mainnet (directly and through the curator split), the price read's cold gas on four chains, and a Uniswap v3 or PancakeSwap v3 position moved into a pool on Unichain and on Base
./run.sh anvil            # a plain chain: v4 from its official bytecode, scripts 00 to 04, then a cast call read-back
./run.sh demo             # a fork: the whole life of a pool, printed step by step
script/deploy.sh unichain-sepolia 0x<any address> check      # reads the live chain, sends nothing
script/deploy.sh unichain-sepolia 0x<any address> rehearse   # the full deploy on a local fork, the read-back, the pool's life
```

To test a claim, break it: change the line that enforces it and run the suite. For example, set a hook flag the address
does not carry, let `beforeSwap` read the pool's tick, or remove a bound from `allows`. The named test must fail.

## House rules for changing this repository

- **Declare only what you implement.** v4 calls exactly the callbacks the address flags, and a flagged callback the
  hook does not implement reverts every swap. A new callback means new address bits, a new mined salt, and a
  permission test that has been seen to fail first.
- **No environment variables, no `.env`.** Choices are script arguments (`--sig 'swap(bool)' false`), and checks are
  `cast call`.
- **Signing only from an encrypted Foundry keystore** (`--account`). No key goes in a file, a variable or a command
  line. Testnets, and one mainnet: `deploy.sh` knows Unichain (130) and no other. There it also needs the tools
  current, a Safe as owner, a fork rehearsal of the exact commit within the hour, a pushed version tag and a typed
  phrase; every mainnet signature is the owner's.
- **`ffi = false`.** No test may run a shell command. Read what a dependency's tests execute before running them.
- **solc 0.8.38, `via_ir = false`, optimizer 20 runs, no metadata hash.** The hook is 24,533 bytes in either mode
  against the 24,576-byte limit, 43 to spare, so measure with `forge build --sizes` after any change. New behaviour goes
  into a linked library, never into the hook.
- **Fuzz it.** Every new path that moves money gets a fuzz test over amounts or ticks.
- **Numbers in docs are measured, never estimated.** Each one names the command that produced it.

## Known limits, stated plainly

- **Backtesting is not built.** The on-chain record is what a later backtest would be checked against.
- **Sepolia cannot take the hook.** Its node prices the hook's creation at 36,205,255 gas, more than twice the
  16,777,216 cap on one transaction (EIP-7825), so `deploy.sh` refuses Sepolia. The feed list is kept for reads.
- **Robinhood Chain testnet has no Chainlink Data Feeds.** The hook deploys there, but no pool can open until Chainlink
  lists the chain.
- **Chainlink heartbeats.** Most testnet and mainnet feeds update on a 0.5% move or once a day. A pool's `maxAge` must
  be above its feeds' heartbeat, with a margin, or the pool goes stale in a quiet market.
- **A plug-in costs its pool's providers gas.** With one, a withdrawal was measured at up to 108,574 more gas (the
  plug-in's 100,000 and the call), and deposits and migrations pay the same call. A call sent with too little reverts
  whole and can be sent again with more: the exit is priced, never blocked. A plug-in that needs more than 100,000 gas fails every time, and
  `PluginFailed` says so.
- **A plug-in is told what providers do, not what the hook does.** Shares that vest to the curator inside a checkpoint
  are not told; a plug-in that needs them reads `balanceOf`. Anyone can call a plug-in directly, so it must accept
  calls only from its hook.
- **A share transfer made inside another contract's PoolManager unlock tells the plug-in there.** A plug-in that opens
  a delta of its own then fails that unlock at its end (`CurrencyNotSettled`); it takes nothing. Exits never run inside
  another unlock. Skipping the tell there would let shares move unseen, so it is told
  (`test_plugin_limitATransferInsideAnUnlock`).
- **A plug-in is fixed for the life of its pool.** There is no setter, as for every other rule; a different plug-in
  means a new pool, and providers move with `migrate`.
- **CoW mode: a close at the very edge of the limit refuses.** There the pool can take only a few units and its
  rounding can pay a unit under the limit, so the close reverts `BelowLimit`, nothing moves, and the owner can take the
  order back at any time (`test_CloseAtTheEdge_RefusesWithBelowLimit_AndTheOwnerTakesTheOrderBackWhole`).
- **CoW mode: an owner that refuses native ETH blocks only its own order**, which cannot leave until the owner can be
  paid. No other order and no provider is touched.
- **CoW mode needs Uniswap's allowlist to be routed** (a returns-delta bit); the routed mode needs nothing.
- **The curator's key is trusted inside the bounds and nowhere else.** A curator that goes rogue can move the range
  only within the limits `openPool` fixed, and cannot touch a withdrawal.
