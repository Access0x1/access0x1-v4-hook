# Access0x1V4Hook

> **This repository is the UHI11 Hookathon submission.** The older hook repositories (`uhi11v4hook`, `reversev4hook`,
> `uhi11v4hook-private`, `boomerang-hook`) are earlier work and are not part of it.

Curated liquidity inside a Uniswap v4 pool. Many liquidity providers hold ERC-6909 shares of one range that the hook
owns. A curator steers that range, but only inside limits the hook enforces around Chainlink's price, the only price the
hook uses.
The curator's record is on chain, its pay is a performance fee that vests and is clawed back if the gain goes away,
and a provider's exit is never blocked.

One hook, one address (0x28C8), two modes, and the mode is in each pool's settings, fixed when the pool opens. A **routed**
pool (`openPool`) trades every swap with the pool alone, never returning a delta, and holds one-tick limit orders as
liquidity in the pool, filled in `afterSwap` once the price has passed them. A **CoW** pool (`openPoolCow`) instead lets a
swap wait, and fills later swaps the other way from what waits before they reach the pool, at the pool's own price for
half its fee, which goes to the fund's providers. The deploy makes the one hook, with the price source, the strategy
registry and the libraries. Because the address carries the returns-delta bit, Uniswap's own routing sends swaps to the
hook only once the routing allowlist form is filed, for pools of either mode (one filing: [HOOKLIST.md](HOOKLIST.md)).
See [Limit orders](#routed-mode-limit-orders) and [CoW mode](#cow-mode-swaps-that-wait).

## Status, for a reviewer

What is true today, stated plainly. Where something is not done, it says so; the known limits are in [AGENTS.md](AGENTS.md#known-limits-stated-plainly).

- **Deployed:** the source is now ONE hook at `0x28C8` (branch `one-hook`); it has not been deployed. What is live on **Unichain Sepolia** is the earlier two-hook kit (routed `0x28C0`, CoW `0x2888`, lens, price source, registry, strategy, libraries), all contracts verified, and the deployment facts, tables and transaction records below are of that kit; addresses and transaction hashes are in `deployments/1301.json`. **Nothing is on mainnet.** The mainnet kit has been rehearsed on forks of Unichain mainnet, and the send needs the owner's signature and a Safe; it has not been sent.
- **Audit:** **no external audit.** The review is our own: unit, fuzz and invariant tests, each rule sabotaged once to prove its test fails, "stranger" tests of every state-changing external function (`test/Stranger.*`), and written findings with the test that reproduces each (`test/findings/`; where one was fixed, a `Fix.*` test holds the fix). An independent cold read of the code is planned before the deadline and has not happened.
- **What you must trust:** Chainlink's price feeds and, on rollups, its sequencer feed (a pool's `maxAge` has to sit above the feeds' heartbeat); a Safe that holds the strategy registry, with a 48-hour public wait on every change; the curator, only inside bounds fixed when the pool opens; World's verifier, only on the chains where it exists. The Tor gateway the app uses is the Anon-RPC project's demonstration gateway, with limited capacity.
- **Not built:** shadow-mode back testing, and a fork test against an Arrakis vault. Everything else in "What Uniswap asked for" below is built, with its test.
- **Licence:** all rights reserved (`UNLICENSED`) for now.
- **How to check it yourself:** `./run.sh container test` (893 tests, no network, no access to your files), then `./run.sh fork` for the fork tests.

### Who controls what

- **The hook, its libraries, the lens and the deposit, migrate and share contracts:** nobody. No owner, no upgrade, no setter for code.
- **A pool:** its curator, and any address can open a pool as its own curator (`openPool` needs only that curator's own call, a live Chainlink price for the pair, and valid bounds). A curator can sign ranges inside the bounds fixed at opening and earn a fee of at most 20% of the gain above a high-water mark. A curator cannot touch the funds and cannot block an exit.
- **The price source (`ChainlinkReferencePrice`):** owned by a Safe. It can add tokens with their Chainlink feeds; an added token can never be changed or removed. So the Safe decides which pairs this deployment can price, and with that which pools can open on it. It cannot change a price or a pool.
- **The strategy registry:** optional per pool, held by a Safe, with a 48-hour public wait on every change. A pool that names none accepts any strategy. A removal puts the pools that name it in close-only, and exits stay open.
- **Our own pools:** on Unichain Sepolia the curator is the deployer key `0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73`. On Unichain mainnet, when it is sent, the curator of each hook's pools is a `CuratorSplit` owned by the Access0x1 Treasury Safe (2 of 3), which signs ranges and passes the fee shares on to fixed recipients.

## This hook is CROPS

Censorship resistant, open source, private, secure: the Ethereum Foundation's own four words for software that nobody can switch off. Each one is a
property of this hook with a test behind it, and together they are why it is stronger than a hook that only rebalances.

- **Censorship resistant:** no admin function, nothing upgradeable, and no remove-liquidity callback, so nothing can block a provider leaving (`test_abiSurface_noAdminFunction`, `NoUpgrade.t.sol`, `invariant_everyoneCanExitNow`).
- **Open source:** it builds and runs from the repository alone, with no key, no `.env` and no RPC to configure (`./run.sh test`).
- **Private:** reads go over Tor with Anon-RPC and fail closed; a provider can join with a one-time account proven human by World ID, with no link to their main account (`app/scripts/e2e-anon.mjs`, `test_freshOwnerIsAdmittedWithNoEdgeToTheMainAccount`).
- **Secure:** six properties under the fuzzer, each broken once on purpose and caught; the range is held to bounds fixed when the pool opens; the only price is Chainlink's (`test/INVARIANTS.md`).

The app's brief page (`app/`, route `/brief`) shows the same, with what each part is for.

One honest note on the first two: on Uniswap's hooklist (5,019 hooks, read 2026-11-11), 4,284 have no remove-liquidity callbacks and are not upgradeable, so those two flags alone do not set a hook apart. What sets this one apart is that it manages one range for many providers, holds their liquidity, and still gives each of them an exit nothing can block, with a test for it.

## At a glance: what is scored, and where to see it

- **Original idea**
  - Curated liquidity inside one v4 pool: many providers hold shares of one range the hook owns, and a curator steers it only inside limits fixed when the pool opens.
  - The four ideas the hosts found no matches for, each built with a test that fails if it breaks: signed-intent rebalancing, bounded curator permissions, an on-chain curator track record, strategy migration ([what no one had built](#what-no-one-had-built-and-how-this-hook-does-it)).
  - Beyond the brief: a routed mode with limit orders and a CoW mode where a swap can wait, both on the one hook (`0x28C8`), the mode set per pool.
- **Unique execution**
  - Chainlink is the only price the hook acts on: the range is always centred on it. The pool's own tick goes to a curator's strategy as information only (the strategy this kit ships ignores it), and whatever a strategy answers is clamped to bounds fixed when the pool opens, so a swap cannot move the trigger.
  - A curator's signed move runs in its own call, never inside a trader's swap.
  - No wrapper vault: deposits and exits go in kind, straight against the pool.
  - No admin and no upgrade: the only state-changing functions are the pool's actions (`test_abiSurface_noAdminFunction`, `NoUpgrade.t.sol`).
  - Private reads: the capstone app reads the chain through Anon-RPC (Tor in the browser) and fails closed ([Privacy](#privacy-what-this-hook-can-and-cannot-hide)).
- **Impact**
  - A provider can always leave, in every state: `invariant_everyoneCanExitNow`.
  - The curator is paid only above the high-water mark, at most 20%, and the fee is clawed back if the gain goes away.
  - Measured so far, and not on mainnet: on Unichain Sepolia a CoW fill earned the providers 186,237 USDC units; in a fork rehearsal a limit order filled for 156,615 USDC units. No mainnet returns exist yet, and none are claimed.
- **Functionality**
  - 893 tests pass, 0 fail (`./run.sh container test`), plus 23 fork tests.
  - Six properties are held under the fuzzer (256 runs of 50 calls, every property checked after every call); each was sabotaged once and went red ([test/INVARIANTS.md](test/INVARIANTS.md)).
  - Live on Unichain Sepolia: the current kit, 9 transactions, all verified.
- **Presentation**
  - A three-minute video in this order: it runs itself, its curator's record is on chain, nobody can stop you leaving.
  - What is not built is said in the same table that lists what is: shadow-mode backtesting, and an Arrakis fork test.

## Quick start

Nothing to configure: no `.env` file, no environment variable, no key, no RPC. Every choice is an argument and every
check is a `cast call`.

```bash
./run.sh container test     # 893 tests inside a container: no network, no access to your files (needs Docker)
./run.sh test               # the same 893 tests on your machine (needs Foundry)
./run.sh fork               # 23 tests on forks: a pool's life on Unichain Sepolia, the Safe as curator on Unichain mainnet (directly and through the curator split), the price read's cold gas on four chains, and a Uniswap v3 or PancakeSwap v3 position moved into a pool on Unichain and on Base
./run.sh anvil              # a plain local chain: v4 deployed from its official bytecode, then scripts 00 to 04 and 07
./run.sh demo               # a local fork of Unichain Sepolia: deploy at the real PoolManager, then a pool's whole life
```

Run it in the container if you'd rather not run someone else's code on your own machine. The image is Foundry's own,
pinned by digest. It gets a copy of the repository when it's built and nothing of yours is mounted. Tests run with the
network off, no Linux capabilities and no privilege escalation, and `ffi` is off in `foundry.toml`, so no test can run
a shell command. `./run.sh container shell` opens a shell inside it, and `.devcontainer/` opens the same image in VS
Code.

The only step that signs is a deployment to a public chain: a testnet, or Unichain mainnet. It signs only from an
encrypted Foundry keystore, never from a key in a file, a variable or a command line:

```bash
cast wallet import deployer --interactive              # once; the key is typed, never echoed, stored encrypted
script/deploy.sh unichain-sepolia <address> check      # then rehearse, send, read, verify
```

See [Deploy](#deploy).

## What Uniswap asked for, in the hosts' words, and the answer

The words below are the cohort brief as the hosts read it out at the UHI11 theme workshop (Workshop 9, 3 November 2026), taken from the
recording. The answer next to each is what this hook does today, and where something is not built it says so.

**The theme.** "active management and curated liquidity ... The theme is asking you to bring that management inside of the pool
directly through hooks."

| The ask, word for word | This hook | Status |
|---|---|---|
| "vault managed or token gated hook modules that lets LPs opt into whitelisted strategies" | Each pool names a strategy from a `StrategyRegistry` that a Safe keeps; every change waits 48 hours in public. Adding liquidity can be gated on a credential (`WorldHumanRegistry`): "gate the liquidity side, not the swap side", so swaps are never gated. | built, tested |
| The three design questions: "who controls the allow list, how fast can it change and what happens to LPs already in a strategy that gets removed" | The Safe controls it. A change takes 48 hours. A removed strategy puts its pools in close-only: no new deposits, and `withdraw` and `migrate` keep working. | built, tested (`test_delistedStrategyClosesPoolButExitsStayOpen`) |
| "curated LP networks where depositors follow professional managers who direct liquidity on their behalf" | Providers hold shares in a curator's pool and follow its record. | built, tested |
| "the trust model is the whole product. If your design can't answer what happens if the manager goes rogue, it isn't really finished." | The curator is bounded at `openPool`, for the life of the pool: narrowest and widest range, how far the range may sit from Chainlink's price, how old a price may be. Nothing the curator, a setting or a price does can stop a withdrawal. | built; `invariant_rangeInBounds`, `invariant_everyoneCanExitNow` |
| "hooks that auto rebalance positions using off-chain signals or Oracle triggers" | The trigger is Chainlink, the only price the hook uses. The signal is the curator's own EIP-712 signed range (a key, an EIP-7702 account or a Safe). | built, tested |
| "your differentiator needs to be the trigger, the execution, or a curator layer on top, not just it rebalances automatically" | All three: a trigger a swap cannot move (the range is centred on Chainlink's price, never the pool's own), signed execution in its own call and never inside a trader's swap, and a curator layer (record, fee, migration). | built, tested |
| "hooks that enable performance fees back testing and strategy migration for curators" | Performance fee above a high-water mark, vested and clawed back; capacity that grows only with fees earned; `migrate` in one call. | built, tested |
| ... "back testing" ("Shadow mode back testing runs a candidate strategy against live swaps without real capital") | The on-chain record is the thing a backtest is checked against. A shadow mode is not built. | **not built** |
| "Pair automation with accountability. Auto rebalancing alone is a bot. A vault alone is a wrapper. And combine automated management with verifiable curator performance and the real exit rights for LPs." | Automation (the rule and the signed move), accountability (the record, the fee that is clawed back), exit rights (`invariant_everyoneCanExitNow`). | built, tested |
| "a genuine integration with a real curator is close to automatic differentiation" ("Arrakis, Gamma, Bunni, Charm, Gauntlet, or Steakhouse") | A fork test that an Arrakis vault can be an LP in a pool of this hook is the plan. | **not built yet** |
| The four ideas with "zero relevant matches": signed-intent rebalancing, bounded curator permissions, an on-chain curator track record, strategy version migration | All four, each with a test that fails if it breaks: see the next section. | built, tested |

**What the hosts warned against.** "avoid generic auto rebalancers": this hook does not rebalance from the pool's own price on a keeper's call.

**Beyond the brief**, each also built and tested: a routed mode (limit orders held as liquidity in the pool, no delta ever returned) and a CoW mode
where a swap can wait and later swaps fill it before reaching the pool (half the pool's fee, to the providers), on one hook
address (`0x28C8`), chosen per pool when it opens; `Access0x1Migrate` to bring in a position from a Uniswap v3 or PancakeSwap v3 pool;
`Access0x1Deposits` to deposit any token; a share that is also an ERC-20; and a curator split that pays several wallets from one fee.

## What it solves

UHI11's theme is liquidity management inside the pool. The cohort's brief set out five problems as a chain, each one
causing the next. Here is what this hook does about each:

| The problem | What this hook does |
|---|---|
| **Passive positions drift out of range** and quietly stop earning. | The range follows Chainlink's price. When that price has moved more than `minMove`, the first swap of a block re-centres the range, and the pool's strategy sets its width. Nobody has to notice or act. |
| **So capital goes to managers outside Uniswap**: wrapper vaults that add a layer of trust and gas. | The management is the hook. Providers hold ERC-6909 shares of one range the hook owns, with no wrapper vault and no keeper. Deposits and withdrawals are in kind, straight against the pool. |
| **Nothing shows a manager's record** before you follow them. | Every pool keeps its record on chain: fees earned, range moves (by the rule and by the curator), value against simply holding the tokens, and the high-water mark. `Access0x1V4Lens` reads it all in one call. |
| **Rebalances come from keepers on schedules**, which are easy to front-run. | The rule runs inside `beforeSwap`, on Chainlink's price only. The pool's own price never centres the range, so a swap, a flash loan or a run of swaps cannot trigger, steer or time a move: a fuzz test pushes the pool as far as it goes and the range never moves. A curator's own move is a signed range that anyone submits in a separate call, never inside a trader's swap. |
| **Each vault rebuilds curator pay** and strategy changes from scratch. | One standard in the hook, the same for every pool: a performance fee of at most 20% above a high-water mark, vested over time and clawed back if the gain goes away; capacity that grows only with fees really earned; a strategy list kept by a Safe; and `migrate` to move shares to another pool in one call. |

Against the four prompts Uniswap set for the theme:

1. **Whitelisted strategies and token-gated modules.** Each pool names its strategy from a `StrategyRegistry` that a
   Safe keeps. Removing a strategy puts its pools in close-only, and their providers can still leave. Adding liquidity
   can be gated on a credential registry, for example `WorldHumanRegistry` (one proven human, one account). Swaps are
   never gated.
2. **Curated LP networks.** Providers follow a curator by holding shares in that curator's pool. The question that
   decides it: what happens if the curator goes rogue? The hook bounds the curator for the life of the pool, fixed at
   `openPool`: narrowest and widest range, the furthest the range may sit from Chainlink's price, and the oldest price
   it may use. A curator can do nothing outside those bounds, and no curator, setting or price can stop a withdrawal.
3. **Auto-rebalancing on off-chain signals or oracle triggers.** The trigger is Chainlink. The signal is the curator's
   EIP-712 signed range, from its own key, an EIP-7702 account or a Safe (ERC-1271). The rule is the fallback, and both
   stay inside the same bounds.
4. **Performance fees, backtesting and strategy migration.** The fee, vesting, clawback and capacity are built, and so
   is migration. Backtesting is not built yet. The on-chain record is what a later backtest would be checked against.

## What no one had built, and how this hook does it

The cohort's brief read every one of the 759 submissions in the UHI hook directory and named four ideas that none of
them had tried. Uniswap's own contracts do not do them either: v4-core gives a pool callbacks and leaves liquidity
management to whoever writes a hook, and v4-periphery's PositionManager manages one owner's positions, never a shared
range with a manager held to limits. This hook has all four, and each one has a test you can run that fails if it
breaks:

| Not built before | How this hook does it | The test that holds it |
|---|---|---|
| **Signed-intent rebalancing** | A curator signs a range off chain (EIP-712, one nonce per pool, a deadline) and anyone submits it with `execute`, in its own call, never inside a trader's swap. The signer can be a plain key, a key carrying an EIP-7702 delegation, or a Safe (ERC-1271). | `test_intentMovesRangeInsideBounds`, `test_intentFromSafeCurator`, `test_intentFromDelegatedCurator`, `test_intentRefusals`, `test_intentWrongChainRefused` |
| **Bounded curator permissions** | `openPool` fixes, for the life of the pool, the narrowest and widest range, the furthest the range's middle may sit from Chainlink's price, and the oldest price it may use. The rule and the curator are held to the same bounds, and nothing a curator does can stop a withdrawal. | `test_intentBoundsAreAroundChainlink`, `testFuzz_InBoundsRefusesTooWideAndOffGrid`, `invariant_rangeInBounds`, `invariant_everyoneCanExitNow` |
| **An on-chain curator record** | Every pool keeps fees earned, range moves (by the rule and by the curator), value against simply holding the tokens and the high-water mark in the hook's own storage, and `Access0x1V4Lens` reads it in one call. The curator's fee is paid only on that record: at most 20% above the high-water mark, vested, and clawed back if the gain goes away. | `test_feeOnGainVestsToCurator`, `testFuzz_ClawbackBounded` |
| **Strategy migration** | `migrate` moves a provider's shares from one pool to another of the same pair in one call. A strategy removed from the Safe's `StrategyRegistry` puts its pools in close-only, so providers move or leave, and can always leave. | `test_migrateMovesSharesInOneCall`, `test_migrateRefusesOtherPair`, `test_delistedStrategyClosesPoolButExitsStayOpen` |

Two more things the hook does that the brief asked for and v4 leaves to the hook author:

- **The range is centred only on Chainlink's price.** The pool's own price never values, centres or charges
  anything (it is handed to a curator's strategy as information, which the shipped strategy ignores, and the answer is clamped to the pool's bounds), so no swap, flash loan or run of swaps can trigger, steer or time a move. `test_swapsNeverMoveTheRange`
  pushes the pool as far as it goes and the range stays put; `test_rangeFollowsChainlink` moves the feed and the range
  follows.
- **A price for every pair from one feed per token.** `ChainlinkReferencePrice` prices any two listed tokens, through
  ETH/USD when Chainlink prices a token only in ETH, with the sequencer check on rollups. On forks of Base and Ethereum
  mainnet, 31 and 58 tokens gave 465 and 1,653 priced pairs.

## What earlier designs lacked, and what this hook does instead

Beyond the four ideas above, the cohort's brief and our own reading of earlier hook projects showed designs that each stopped short. Here is what each lacked and what this hook does, with the test that holds it. Where something is not done, it says so.

| What earlier designs lacked | What this hook does instead | The test that holds it |
|---|---|---|
| Pooled-fund designs paid on spot-price profit, with no high-water mark and with vote capture | The fee is only on gain above a high-water mark measured against simply holding, at most 20%, with no vote anywhere | `invariant_feeNeverAboveItsShareOfTheGain`, `testFuzz_FeeNeverAboveCap` |
| Auction-managed pools: providers cannot choose or fire the manager | A provider chooses a curator by choosing a pool, and fires one by moving shares to another pool in one call | `test_migrateMovesSharesInOneCall`, `test_migrateLeavesOtherLpsWhole` |
| Delegated management: one provider to one manager, and an exit that can revert | One curator to many providers, and an exit that is never blocked, in every state | `invariant_everyoneCanExitNow`, `invariant_noExitPaysMoreThanItsShare` |
| Tokenized strategy shares with no curator fee, where a redeem can revert | A fee that streams as vesting shares and is clawed back if the gain goes | `testFuzz_ClawbackBounded`, `test_clawbackInLivePoolKeepsVested` |
| Auto rebalancers triggered off the pool's own price, which a swap can move | The range is centred on Chainlink's price and the pool's own price never moves it, so no swap, flash loan or sandwich can steer a move | `test_swapsNeverMoveTheRange`, `test_rangeFollowsChainlink` |
| A manager with open-ended power ("what if the manager goes rogue?") | Bounds fixed when the pool opens, for its whole life; the fuzzer tries to leave them and cannot | `testFuzz_rogueCuratorNeverLeavesTheBounds`, `invariant_rangeInBounds` |
| A strategy list that can change under providers | A Safe holds it, a change waits 48 hours in public, and a removed strategy puts its pools in close-only while exits stay open | `test_strategyChangeNeverBefore48Hours`, `test_delistedStrategyClosesPoolButExitsStayOpen` |
| Liquidity stranded on other venues | One transfer moves a Uniswap v3, PancakeSwap v3 or SushiSwap v3 position into a curated pool | `test/Access0x1Migrate.t.sol`, `test/fork/Migrate.fork.t.sol` |
| A way in that needs the right pair in the wallet | One signature, any token, swapped into the pool's pair | `test/Access0x1Deposits.t.sol` |
| Builders who want their own logic needed a new hook to audit | A plain-contract plug-in that hears deposit, withdraw, migrate and transfer and can never block an exit | `test_plugin_hostileNeverBlocks` |
| **A real integration with a curator or ALM such as Arrakis** | **Not done yet.** Arrakis's V4 module refuses pools whose hook has after-add, before-remove or after-remove callbacks; this hook has none of the three. A fork test against Arrakis's real contracts is the next step | not built |

## What it does

- **One shared range per pool.** Providers buy shares with `deposit` and sell them with `withdraw`, in kind. The first
  deposit locks a small number of shares forever, so the first depositor cannot inflate the share price.
- **Chainlink is the only price.** The hook cannot be deployed without a price source, and the pool's own price never
  values, centres or charges anything (a strategy is handed it as information; the shipped one ignores it), so no swap, flash loan or run of swaps can move what the hook
  believes. A pool opens at Chainlink's price, never at one its curator picks.
- **Any two listed tokens are a priced pair.** `ChainlinkReferencePrice` keeps one Chainlink feed per token, not per
  pair: a token's USD feed, or its ETH feed times the chain's ETH/USD feed for tokens Chainlink prices only in ETH. Its
  decimals are read from the token (native ETH has 18). Adding N tokens prices all N×(N−1)/2 pairs, so a new pool
  needs no setup of its own. Tokens are added in batches by the price source's owner, once each, and a token's feed can
  never be changed. The time reported is the oldest of the feeds used, and on a rollup there is no price while the
  sequencer is down and for an hour after it returns.
- **No price, no valuation; exits always.** When the price is older than the pool's `maxAge`, in the future, zero, or
  the source fails, swaps and withdrawals go on, the range stays where it is, and everything that values money
  (deposits, signed moves, checkpoints) waits for a live price.
- **The range follows a rule.** In `beforeSwap` the hook re-centres the range on Chainlink's price when that price has
  moved far enough (`minMove`). The width comes from a strategy contract the pool names when it opens
  (`VolatilityStrategy`: calm price, narrow range; moving price, wide range).
- **Hard bounds for the curator.** Each pool fixes at `openPool`, for ever: the narrowest and widest range, how far the
  range's middle may sit from Chainlink's price, and how old a price may be. The rule and the curator are held to the
  same bounds.
- **Signed moves.** A curator signs a range off chain (EIP-712, one nonce per pool, a deadline) and anyone may submit it
  with `execute`. The signature is accepted when it recovers to the curator's own key, including a key whose address
  carries an EIP-7702 delegation, or when a contract curator such as a Safe approves it under ERC-1271.
- **Pay for real gains only.** The curator earns a performance fee (at most 20%) on the pool's value against simply
  holding the tokens, above a high-water mark. The mark starts at the pool's first checkpoint with shares outstanding (a checkpoint
  runs on a deposit, on a withdrawal while the price is live, on a signed range and on `checkpoint()`; the first deposit into an
  empty pool has nothing to value): that first checkpoint sets the mark and charges nothing, so what the pool earned before it is
  outside the fee base. The fee vests over the pool's vesting period and unvested fee is clawed
  back when the gain disappears. Moves smaller than one part per million earn nothing and claw nothing back.
- **Capacity grows with fees earned.** A pool starts at a capacity cap and may grow only by a multiple of the fees it
  has really earned, up to a maximum.
- **Outside liquidity obeys the pool.** Liquidity added to the pool by anyone else (a vault, a router) passes through
  `beforeAddLiquidity`: an optional credential registry, asked with a gas-capped call, and close-only when the pool's
  strategy has been removed from its registry. A registry that fails or answers anything but yes counts as no.
- **Pools for proven humans.** A pool can name `WorldHumanRegistry` as its credential, so that only accounts proven
  with World ID's Orb credential add liquidity, one account per person. Anyone can also read whether a pool's curator
  is a proven human. The hook gains no code for this: it is the same gas-capped question it asks any registry.
- **Moving between pools.** `migrate` moves shares from one pool to another of the same pair in one call.
- **Nothing can stop an exit.** The hook declares no remove-liquidity callbacks, so no setting, strategy, registry or
  price can block a withdrawal. The routed mode has no returns-delta bit at all; the CoW mode's one,
  `beforeSwapReturnDelta`, acts on swaps only, and a withdrawal is no swap.
- **Limit orders, in the routed mode.** Anyone may place an order in a one-tick bucket on either side of the price;
  until the price passes it, it is depth in the pool and earns the pool's fee, and the first swap that carries the price
  past it fills it. See [Limit orders](#routed-mode-limit-orders).
- **Swaps that wait, in CoW mode.** A swap may ask to wait for a price; any later swap the other way, from any router
  and with no hook data, is filled from it first, and the fund's providers earn half the pool's fee on that flow. See
  [CoW mode](#cow-mode-swaps-that-wait).
- **Others build on it without a hook of their own.** A pool may name one plug-in when it opens. The hook tells it what
  providers did (deposits, withdrawals, migrations, share transfers), after the fact, with exactly 100,000 gas, and
  nothing the plug-in does can block, slow beyond that gas, or take anything. See [Build on it](#build-on-it-plug-ins).

## Routed mode: limit orders

One-tick limit orders, after Cyfrin's LimitOrder hook (github.com/Cyfrin/defi-uniswap-v4,
`foundry/src/solutions/LimitOrder.sol`), built into the routed hook as a linked library of its own, `Access0x1Limits`.
A routed pool returns the zero delta from `beforeSwap` whatever the swap carries (a test fuzzes it), and `afterSwap`
fills its orders; no swap needs hook data. The hook's one address (0x28C8) does carry the returns-delta bit, which the
CoW pools use, so Uniswap's own routing sends swaps to the hook only once it is allowlisted. The order calls are
`IAccess0x1Book`'s `place`, `cancel` and `take`, made on the hook's own address; the hook's fallback hands them to the
library.

- **An order is liquidity in one bucket.** `place(key, tickLower, zeroForOne, amount)` puts what the order sells into the
  bucket `[tickLower, tickLower + tickSpacing)`, wholly on its side of the price: above it to sell currency0, below it
  to sell currency1. The hook holds the position in the pool under a salt of its own per side, never the fund's. Until
  it fills, it is depth: swaps through it get a better price, and the order earns the pool's fee.
- **Placed by the amount it sells.** The order pays at most `amount` (approve the hook for an ERC-20; native ETH comes
  with the call, and the rest is refunded by `call`).
- **Filled once the price has passed the whole bucket.** After every swap, `afterSwap` looks at the side the swap moved
  the price towards. A bucket the price now stands past is all the other currency. The hook takes it out of the pool
  whole, at no worse than the bucket's own price, and keeps the proceeds as PoolManager claims, counted per currency
  (`held`) apart from the fund's idle claims. Its owners take them when they like. A price inside the bucket fills
  nothing.
- **Many orders, one bucket.** Orders in the same bucket share its open epoch. An epoch takes new orders only until it
  fills, so no order shares proceeds earned before it came. Each order owns its share of its epoch's liquidity.
- **Bounded work per swap.** The fill walks a bitmap of the buckets that hold orders, nearest first, from a bound kept
  per side (`askFloor`, `bidTop`): at most 4 buckets (`MAX_FILLS_PER_SWAP`) and 2 bitmap words with no order
  (`MAX_WORDS_SEARCHED`) per swap. What a swap leaves, the next swap fills the same way while the price is still past it.
- **The fill always has the same gas.** The fill is the hook's call to itself with exactly 1,500,000 gas (`FILL_GAS`),
  whatever the swap was sent with. A swap that cannot give it that much (1,533,809 left at `afterSwap`,
  `FILL_GAS_NEEDED`) reverts `FillOutOfGas` before anything is spent, so no gas limit a swapper picks lets a swap pass
  orders and leave them unfilled. A fill that had its full gas and failed anyway leaves the swap whole, emits
  `FillSkipped`, and its orders wait, in their open epoch, for the next swap. The most a fill was measured to cost,
  every account and slot cold, is 566,284 gas (four bids across two bitmap words, each bucket holding fees in both
  currencies); `test_TheFill_*` measures it again on every run and fails above half of `FILL_GAS`. Gas not used is not
  paid, and a swap that crosses no order never makes the call.
- **A swap that fills needs a gas limit from the node, not from the gas it used.** Measured 2026-11-05 on anvil: the
  node's `eth_estimateGas` for a swap that filled one bucket said 1,904,598, and the swap sent with exactly that limit
  filled it (status 1, one `LimitFilled`) and used 353,469. A wallet that asks the node gets a limit that fills.
  `forge script` does not ask the node: it sized the same kind of swap from its own simulation (488,572 for the whole
  script) and it reverted `FillOutOfGas` on chain. So `07_Limit` sends its filling swap with `run_limit_cross_gas`
  (3,000,000, checked above `FILL_GAS_NEEDED`); set to 1,533,810 it reverted `FillOutOfGas` again. Any tool that sizes a
  swap from the gas a simulation used, plus a margin, must do the same when the swap crosses orders.
- **Orders never crowd out the fund.** A bucket's open epoch holds at most an eighth (`BUCKET_SHARE`) of the most
  liquidity one tick can carry at the pool's spacing (`maxBucketLiquidity`). A tick is the edge of at most four buckets
  (an ask and a bid on each side of it), so orders hold at most half of any tick, and the fund always has room to take
  deposits and move its range.
- **A large order spreads.** An order more than its bucket has room for fills it to the cap and goes on into the next
  bucket away from the price, each at a better price for the order, up to four buckets (`MAX_BUCKETS_PER_ORDER`). Each
  part is an order of its own (one `LimitPlaced` each), cancelled and taken bucket by bucket. An order four buckets
  cannot hold, or one that would run past the usable ticks, reverts `TooLarge` and nothing moves.
- **Leaving.** `cancel(key, tickLower, zeroForOne)`: the owner takes its order out of the open epoch as it stands, sold
  and unsold, with its liquidity's share of the fees the epoch earned while it was in; the last order out takes everything
  the epoch kept. `take(key, tickLower, zeroForOne, epoch)`: after a fill, each owner takes its share of the proceeds and the
  fees, the last one the rest.

What it can never do, and the test that fails if it could:

| It can never | Test |
|---|---|
| Fill an order before the price has passed its whole bucket, or below the bucket's price | `test_AnAskFills_WhenASwapStopsExactlyAtItsUpperTick_AtNoWorseThanItsPrice`, `test_ABidFills_WhenASwapStopsExactlyAtItsLowerTick_AtNoWorseThanItsPrice`, `test_APriceInsideTheBucket_FillsNothing_AndTheOrderCancelsInBothCurrencies`, `testFuzz_AnyAsk_PaysAtMostItsAmount_AndFillsAtNoWorseThanItsPrice`, `testFuzz_AnyBid_PaysAtMostItsAmount_AndFillsAtNoWorseThanItsPrice`, `invariant_everyFillIsPastItsBucket_AtNoWorseThanItsPrice` |
| Take more than the amount its owner set | `test_PlaceAnAsk_PaysAtMostItsAmount_AndIsLiquidityInItsBucket`, `test_PlaceABid_PaysAtMostItsAmount_AndIsLiquidityInItsBucket`, `test_NativeEth_AnAskSellingEth_PaysWhatItOwes_AndGetsTheRestBack` |
| Give a late order proceeds earned before it came | `test_AnOrderAfterAFill_NeverSharesTheProceedsBeforeIt` |
| Pay an owner other than what the book owes | `test_TakeAfterAFill_PaysEachOwnerItsShare_AndTheLastTakesTheRest`, `invariant_ownersArePaidWhatTheyAreOwed`, `invariant_heldIsExactlyWhatTheEpochsKeep` |
| Keep an owner from leaving, from any state | `invariant_everyOwnerCanLeaveNow`, `invariant_orderCallsNeverFail` |
| Touch the fund's money, or stop a provider's exit | `test_OrdersNeverTouchTheFund_AndEveryLpExitsWithOrdersLive`, `invariant_claimsMatchIdle` |
| Fill a tick so that the fund cannot take deposits or move | `test_OrdersAtTheirCaps_LeaveTheFundHalfOfEveryTick`, `invariant_noBucketHoldsMoreThanItsCap` |
| Lose a part of a large order, or fill a far bucket before a near one | `test_AnOrderMoreThanItsBucketHolds_GoesOnIntoTheNextBuckets_AwayFromThePrice`, `testFuzz_AnyLargeOrder_FillsTheNearestBucketsFirst_EachFullBeforeTheNext` |
| Let a swapper's gas limit carry the price past an order and leave it unfilled | `test_NoGasLimit_LetsASwapThroughPastAnOrderItLeavesUnfilled`, `test_TheFillRunsWithExactlyItsFixedGas_WhateverTheSwapWasSentWith` |
| Grow a swap's work with how many orders wait | `test_OneSwapFillsAtMostFourBuckets_AndTheNextSwapFillsTheRest`, `test_OneSwapSearchesAtMostTwoEmptyWords_AndTheNextSearchesOn` |
| Revert a swap because a fill failed | `test_AFillThatFails_IsSkipped_TheSwapGoesThrough_AndTheNextSwapFills` |
| Be reached by anyone but the PoolManager, the hook and an order's owner | `test_RevertWhen_AfterSwapTheFillOrTheCallbackCome_FromAnyoneElse`, `test_RevertWhen_SomeoneElseCancels_OrTheOrderFilled_OrThereIsNone`, `test_RevertWhen_TakingAnOpenEpoch_OrTwice_OrSomeoneElses`, `test_RevertWhen_AnUnknownCallReachesTheFallback` |
| Keep a book that disagrees with the pool | `invariant_bucketsAreExactlyTheirOpenEpochs` (each bucket's position is its open epoch's liquidity, its bitmap bit set exactly when it holds any, the side's counts and bounds right) |
| Run at an address without the afterSwap bit | `test_Address_MatchesDeclaredPermissions`, `test_RevertWhen_TheRoutedBuildSitsAtAnyOtherMask`, `test_Sabotage_WithoutTheAfterSwapBit_AnOrderThePriceHasPassedNeverFills` |

The seven invariants run on top of the routed hook's eight, over 256 random sequences of 50 calls each, where the
handler also places orders of every size (from dust to four and a half buckets' caps), cancels, takes, and swaps the
price up to 12 spacings at a time. Two were sabotaged on purpose and went red: doubling a bucket's room broke
`invariant_noBucketHoldsMoreThanItsCap`, and leaving a filled bucket's bitmap bit set broke
`invariant_bucketsAreExactlyTheirOpenEpochs` and `invariant_orderCallsNeverFail`.

The limits, stated plainly:

- **Every routed swap pays for the check.** `afterSwap` runs on every swap: 10,175 gas more for a swap that crosses no
  order (212,086 against 201,911 before limit orders), most of it the PoolManager's call, the first touch of the library
  (2,600) and one storage read (2,100). A swap that crosses orders pays for their fill: 326,832 for one bucket, 529,819
  for four.
- **A swap that crosses orders needs a higher gas limit.** It must arrive at `afterSwap` with 1,533,809 gas left, though
  it uses far less; a wallet's or router's gas estimate finds that limit by itself, as the swap reverts below it.
- **Orders are not gated.** Anyone may place an order in any pool of the hook, including a pool whose liquidity is
  credential-gated and one in close-only. The credential registry and close-only govern the fund's deposits and
  liquidity added from outside the hook; v4 calls no hook for the hook's own liquidity, and an order is that.
- **A leaving order takes its share of the fees, never more.** `cancel` returns the order's principal as it stands and
  its liquidity's share of the fees earned while it was in; the last order out takes the rest
  (`test_ALeavingOrderTakesItsShareOfTheFees_AndTheLastOneOutTakesTheRest`). An earlier rule, that a leaving order
  forfeited its fees, let a stranger's one-unit order placed beside an owner's, and cancelled last, take everything the
  owner had earned; commit `ec78110` replaced it, and `testFuzz_stranger_S2_aLeavingOrderIsNeverPaidMoreThanItPaidIn`
  holds the line.
- **A skipped fill waits.** After `FillSkipped` the orders are still in their open epoch: the next swap past them fills
  them, and their owners can always cancel.
- **An owner that refuses native ETH blocks only its own order.** Orders are paid with the PoolManager's `take`; an owner
  contract that reverts on receiving ETH cannot be paid, and its order cannot leave until it can. A place whose refund
  of extra ETH fails reverts whole (`test_NativeEth_RevertWhen_TheRefundCannotBePaid`).

## CoW mode: swaps that wait

Coincidence of wants inside the pool, from UHI11's Workshop 10, built into the one hook as a linked library of its own,
`Access0x1CoW`. The mode is each pool's own: `openPoolCow` opens a CoW pool, `openPool` a routed one, and it is fixed
when the pool opens. The hook's address carries one mask, 0x28C8 (the shared 0x2880 plus `afterSwap` plus
`beforeSwapReturnDelta`); the earlier two masks (0x28C0, 0x2888) never deploy. A sixth linked library, `Access0x1Modes`,
reads the pool's mode and hands each call to the mode's library. On a routed pool the CoW library never runs, and
`order` reverts `NoSuchOrder` (no order is a routed pool's); on a CoW pool the limit orders' library never runs and
`place`, `cancel` and `take` revert `UnknownCall`; `afterSwap` on a CoW pool does nothing and answers only the PoolManager.
The hook is 24,544 bytes of runtime, 32 under the limit.

- **Asking to wait.** The hook data is exactly 96 bytes, `abi.encode(address owner, uint256 blocks, int24 limitTick)`
  (`Access0x1V4Lens.waitData` builds it), on an exact-input swap sent with a router minimum of 0. The hook keeps the
  whole input as PoolManager claims and nothing comes out now. Hook data of any other length, empty included, is an
  ordinary swap, so no router is ever refused. 96 bytes that do not make a valid wait (owner zero, no blocks, a limit
  off the tick range, exact output) revert: trading it at the market instead would trade it with no protection.
- **The limit is a price.** An order selling currency0 is never filled below its limit tick's price, one selling
  currency1 never above it, for every unit. The limit is rounded to the pool's tick spacing, always to the stricter side.
- **Filled by anyone.** Any later swap the other way, from any router or bot and with no hook data, is matched first,
  on the pool's own curve (`SwapMath.computeSwapStep` from the current price), never past the edge of the current
  tick-spacing interval and never past the taker's own price limit; the rest goes to the pool. The taker pays half the
  pool's LP fee on the matched part, donated to the range, so the fund's providers earn on flow that never touched their
  liquidity, and the price does not move. Nothing is matched once the price has moved more than 10 ticks since the
  block's first swap.
- **Many orders, one cost.** Orders with the same pool, direction and limit are summed in one bucket, a queue of
  epochs. An epoch takes new orders only until its first fill, so no order shares proceeds earned before it came. A swap
  reads at most 4 epochs and 2 empty bitmap words, so its gas does not grow with how many orders wait.
- **Leaving.** `order(key, orderId, false)`: the owner takes the order back at any time, paid exactly its unsold part
  and its proceeds. `order(key, orderId, true)`: anyone, from the order's expiry block, closes it. The unsold part is
  sold through the pool down to where one more unit, after the pool's LP and protocol fees, pays exactly the limit; the
  rest and the proceeds go to the owner, never to the closer.
- **Beside the fund.** What waits is held as the hook's PoolManager claims, counted per currency (`held`) apart from the
  fund's idle claims: the hook's claims are always the pools' idle amounts plus what the orders hold. An LP's
  withdrawal takes none of it, and a re-centre and a match share one swap.

What it can never do, and the test that fails if it could:

| It can never | Test |
|---|---|
| Fill a maker below its limit, matched or closed | `test_Maker_IsNeverFilledBelowItsLimit_AndIsFilledOnceThePriceReachesIt`, `test_CloseExpired_SellsAtOrAboveTheLimit_AndPaysOnlyTheOwner`, `invariant_everyFillHonoursItsLimit` |
| Pay an owner other than what the book owes, or pay the closer | `test_RevertWhen_SomeoneElseWithdraws_AndTheOwnerGetsExactlyWhatIsOwed`, `invariant_ownersArePaidWhatTheyAreOwed` |
| Give a late order proceeds earned before it came | `test_LateJoiner_GetsNoneOfTheProceedsEarnedBeforeIt_AndTheOldestEpochFillsFirst` |
| Let an LP's exit take an order's money | `test_AnLpExit_TakesNoneOfTheOrders_AndEveryOwnerIsPaidInFull`, `invariant_claimsMatchIdle` |
| Keep an owner from leaving, from any state | `invariant_everyOwnerCanLeaveNow`, `invariant_heldCoversWhatIsOwed` |
| Grow a swap's gas with the number of orders | `test_Gas_DoesNotGrowWithHowManyOrdersOrLimitsAreWaiting` |
| Let a closer's gas limit turn a sale into a return | `test_NoGasLimitACloserPicks_TurnsASaleIntoAReturn` |
| Run outside the hook, or be re-entered from a payout | `testFuzz_RevertWhen_TheLibraryIsCalledDirectly`, `test_AWaitingSwapOrAFundAction_SentFromInsideAPayout_IsRefused_AndThePayoutCompletes` |
| Do anything in the routed mode | `test_RoutedMode_IgnoresAWait_AndHasNoOrders` |

The limits, stated plainly:

- **A close at the very edge of the limit refuses.** There the pool can take only a few units, and its rounding (output
  down, input and fee up) can pay a unit under the limit. The close reverts `BelowLimit`, nothing moves, it can be tried
  again, and the owner can take the order back at any time. Measured on the test pool (100e18 shares): refused while
  the sqrt price stood within a relative 2.9e-11 of where the sale stops, where at most some 2.9e9 units could be sold;
  sold from there on (`test_CloseAtTheEdge_RefusesWithBelowLimit_AndTheOwnerTakesTheOrderBackWhole`). The invariant
  campaign allows exactly this refusal, and only after checking that the owner's withdrawal at that moment pays exactly
  what is owed.
- **An owner that refuses native ETH blocks only its own order.** An order is paid with the PoolManager's `take`, so an
  owner contract that reverts on receiving ETH cannot be paid, and its order cannot leave until it can. No other order,
  and no provider, is touched.
- **A match stays inside the current tick-spacing interval**, so a large taker is matched in part and the rest trades
  with the pool.
- **Routing.** Uniswap's routing sends swaps to a hook with a returns-delta bit only once the hook is allowlisted, so the
  hooklist form asks for the one hook (0x28C8), for pools of either mode. The filing, field by field, and what the review should find in the source: [HOOKLIST.md](HOOKLIST.md).

## Build on it: plug-ins

A builder who wants their own logic on a curated pool (points or rewards for providers, a loyalty tier, a register of
who provides, a payout to a referrer from their own funds) writes a plain contract, not a v4 hook: no address to mine,
no PoolManager lock, no settlement, no new hook for anyone to audit. The pool names it in `Rules.plugin` at `openPool`,
fixed for the life of the pool (0 for none), and it implements `IAccess0x1Plugin`:

| Call | When | What it is told |
|---|---|---|
| `onDeposit(id, owner, shares, amount0, amount1)` | after the deposit has settled and any ETH change is refunded | who bought how many shares, for what |
| `onWithdraw(id, owner, shares, amount0, amount1)` | after the withdrawal has paid out | who sold how many shares, for what |
| `onMigrate(from, to, owner, sharesIn, sharesOut)` | after the migration; both pools' plug-ins hear it, once if they are the same | the move |
| `onTransfer(id, from, to, shares)` | after an ERC-6909 `transfer` or `transferFrom` (by an operator or an allowance) | whose shares moved to whom |

Anyone can call a plug-in's functions directly, so a plug-in accepts calls only from its hook (`msg.sender`), and it
reads the hook's `balanceOf` rather than keeping counts of its own. Shares that vest to the curator inside a checkpoint
are not told.

The call comes from `Access0x1Plugins`, a linked library: one plain `call` with exactly `PLUGIN_GAS` (100,000) gas and
no return data copied. What a plug-in can never do, and the test that fails if it could:

| It can never | Test |
|---|---|
| Block a deposit, a withdrawal or a migration: a revert, an out-of-gas or an answer is ignored, and `PluginFailed` says so | `test_plugin_hostileNeverBlocks` |
| Cost the exit more than its gas and the call. Measured against the same exit from a pool with no plug-in: 9,059 gas more for one that reverts at once, 108,574 for one that burns all its 100,000, 85,488 for one that answers 180,000 bytes (the most its gas can buy) | `test_plugin_hostileNeverBlocks` |
| Be skipped by a caller sending just too little gas: then the whole action reverts, and the caller sends more | `testFuzz_plugin_fullGasOrNothing` |
| Touch a swap: it is never called on the swap path, which stays the hook's own callbacks | `test_plugin_neverOnTheSwapPath` |
| Take shares or tokens: it gets no tokens, no approval and no authority over anyone's shares | `test_plugin_cannotTakeAnything` |
| Break the books by calling back in: a deposit, a withdrawal or a migration tells it after the PoolManager's lock has closed, so a call back in is a whole action of its own | `test_plugin_reentryKeepsTheBooks` |
| Set off a told action from inside one: the nested action's own plug-in call never fits in 100,000 gas, so it reverts | `test_plugin_cannotNestAToldAction` |
| Stop a share transfer made outside an unlock (the one limit is below) | `test_plugin_hostileNeverBlocksATransfer` |
| Be an address with no code | `test_plugin_mustBeAContract` |
| Cost a pool that has no plug-in anything: such a pool never reaches the library | `test_plugin_noneNeverReachesTheLibrary` |

It hears exactly what happened (`test_plugin_hearsDepositAndWithdraw`, `test_plugin_hearsMigrateOnBothPools`,
`test_plugin_hearsTransfers`), and every invariant below runs with a plug-in that the fuzzer flips at random between
listening, reverting, burning its gas and answering 180,000 bytes. Each protection above was removed once on purpose and
its test went red.

**The one limit.** A share transfer has no lock of its own, so a contract can make one from inside its own PoolManager
`unlock` (a vault or router composing steps), and the plug-in is told there, while the manager is unlocked. A plug-in
that opens a PoolManager delta of its own then fails that unlock at its end (`CurrencyNotSettled`): it takes nothing,
because the delta is its own and the whole call reverts, but that composed call does not land. The same transfer made
outside an unlock lands, and an exit can never run inside another contract's unlock at all (`AlreadyUnlocked`). Not
telling the plug-in inside an unlock would let shares move unseen, which is worse: a points plug-in could then be
gamed. Proven by `test_plugin_limitATransferInsideAnUnlock`; skipping the tell only inside an unlock turns it red.

**A plug-in to copy: `src/examples/ProviderPoints.sol`.** Points for providers, one per share per second held, per
pool; nothing paid out, nothing held, an app reads `points`. It accepts only its hook, takes the hook's `balanceOf` as
the truth at every call, and fits its gas: the heaviest call, a transfer settling two accounts for the first time after
a day, measured 60,101 gas above a plug-in that does nothing. Its tests: one point per share per second, points follow
the shares and not the depositor (moving shares to a second address earns nothing twice), a migration ends the points
in one pool and starts them in the other at the same moment, nobody but the hook is heard, and a fuzz test (10,000
runs) that whatever transfers among three holders, their points add up exactly to the shares they hold times the time
elapsed.

## Shape

| Contract | Runtime size (bytes) | What it is |
|---|---:|---|
| `Access0x1V4Hook` | 24,533 | The hook, the same bytes in either mode: all state, ERC-6909 shares (named by ERC-165), its callbacks, and a fallback that hands its mode's order calls to its mode's library |
| `Access0x1Compass` | 6,192 | Linked library: the Chainlink price and its age, where the range goes (strategy, bounds) |
| `Access0x1Intents` | 1,549 | Linked library: curators' signed ranges and nonces |
| `Access0x1Plugins` | 606 | Linked library: tells a pool's plug-in what providers did, with exactly 100,000 gas |
| `Access0x1CoW` | 14,611 | Linked library: CoW mode's waiting orders, matching, closing, in its own ERC-7201 slot |
| `Access0x1Limits` | 14,698 | Linked library: the routed mode's one-tick limit orders, placing, filling in `afterSwap`, cancelling and taking, in its own ERC-7201 slot |
| `Access0x1V4Lens` | 14,214 | Read helper: rules, bounds, the live price, state, value against holding, the digest to sign, both modes' orders and what they are owed |
| `ChainlinkReferencePrice` | 4,090 | The price source: one Chainlink feed per token (USD, or ETH then ETH/USD), sequencer check on rollups; born with its chain's list |
| `WorldHumanRegistry` | 2,395 | Proven humans: World ID's Orb credential, one account per person, for pools that admit only humans |
| `VolatilityStrategy` | 545 | The first strategy |
| `StrategyRegistry` | 1,148 | A list of strategies kept by a Safe, born listing the first; removing one puts its pools in close-only |

Sizes are from `forge build --sizes` with the settings in `foundry.toml` (solc 0.8.38, optimizer 20 runs, no metadata
hash); `Access0x1Plugins`, `Access0x1CoW` and `Access0x1Limits`, which forge 1.8.3's table leaves out, from `forge
inspect ... deployedBytecode`. The five libraries carry code only. They run on the hook's storage by DELEGATECALL, so
the hook stays 32 bytes under the 24,576-byte limit, and none has state of its own, an owner or a way to change.

The hook's address must carry its permissions in its lowest 14 bits: **0x28C8**, which is `beforeInitialize`,
`beforeAddLiquidity`, `beforeSwap`, `afterSwap` and `beforeSwapReturnDelta`. The hook has exactly those callbacks:
`afterSwap` has no function of its own and reaches the pool's mode library through the fallback, which returns its
selector. Pools can be opened only through
`openPool`, never by calling the PoolManager directly.

Every call to an outside contract (strategy, price source, registry, credential registry) is gas-capped and reads
the answer only when it has exactly the expected size (`ExactRead`). A strategy that reverts, burns its gas or returns
a huge answer leaves the pool on its last good range and costs the swap nothing extra.

The caps are constants, fixed for the hook's life, so each was measured where it will run. The price read gets
300,000 gas (`Access0x1Compass.PRICE_GAS`): on a fork of Unichain mainnet, every pair of the chain's list read
cold (the first read of a transaction, each feed's proxy and aggregator untouched) needed 65,807 gas at most, ETH/USDC
63,478, and the testnets 49,523 (`test/fork/PriceReadGas.fork.t.sol`, 2026-11-05). The cap holds four times the
worst, because Chainlink can point a feed's proxy at a new aggregator and a network upgrade can reprice cold reads.
The first cap, 60,000, was found too small by the mainnet deploy rehearsal: `openPool` reverted `NoPrice`. The same
test proves it can see the difference: warmed inside the same call, ETH/USDC needs 18,478. The strategy gets
100,000 gas (`STRATEGY_GAS`), the registries 60,000 (`READ_GAS`, `CREDENTIAL_GAS`, one storage read each).

## Build and test

Requires [Foundry](https://getfoundry.sh) (tested with forge 1.8.3).

```bash
./install-deps.sh
forge build
forge test
```

`install-deps.sh` fetches forge-std, OpenZeppelin uniswap-hooks (with v4-core and v4-periphery), OpenZeppelin Contracts
5.7.0 and hookmate at fixed commits and checks every one, including the five nested libraries the build imports (v4-core,
v4-periphery, solmate, permit2 and permit2's own OpenZeppelin copy, which only the Permit2 test helpers read). `lib/` is not committed; that script is the record of what
the build uses.

There are 371 offline tests, plus 19 on forks (`./run.sh fork`): 101 for the hook, its example plug-in, the strategy
registry and the lens, 41 for the routed mode's limit orders, 35 for CoW mode, 2 for its ABI (no admin function; the fallback takes
only its mode's order calls), three invariant campaigns (eight invariants on the routed hook, fifteen on the routed hook
with limit orders, thirteen on the CoW hook; forge counts each campaign as one test), 14 for the human registry, 14 for
the Chainlink price source, 6 for the fee and bound arithmetic (`CuratorMath`), 20 for the settings in `config.toml`,
21 gas measurements, 22 for `Access0x1Deposits`, 8 for `Access0x1Migrate`, 4 for `Access0x1Share` and 3 for the no-upgrade proof.
The first 294 of them are as follows (the stranger-test and fix suites add 77 more, with their own fuzz tests); thirty-four of the earlier ones are fuzz tests, at 10,000 runs each. Among them: the price source and the strategy registry are born
with their lists, priced and listed from the first block with nothing left queued, and refuse a malformed list, a
repeated token or a zero strategy; no swap moves the range, however far or long it pushes the pool, and
Chainlink's price does; a pool opens only at Chainlink's price; with a stale, future, zero or failing price, swaps and
exits go on while deposits, signed moves and checkpoints wait; whatever any feeds or a sequencer feed answer, by either
route and with any token decimals, the price source never reverts and every price it gives is a valid pool price; a
token priced in ETH goes through ETH/USD and takes that feed's time when it is older; the permissions match the address
bits; a strategy that reverts, burns gas, returns garbage or returns 150,000 bytes cannot hurt a swap; a credential
registry that answers 2 instead of a bool counts as no; an oversized deposit reverts instead of being cut short; a
signed range from a Safe curator and from a curator whose address carries an EIP-7702 delegation; a wrong key, a wrong
chain, an expired or replayed signature are refused.

What each hot path costs is measured by `test/Gas.t.sol` into `snapshots/GasTest.json` (`forge test --mc GasTest`),
each call cold, as a user's transaction meets it (mock price source; on a live chain the Chainlink read adds its own
cost to every first swap of a block). The storage is packed so the hot paths touch few slots: a pool's bounds fit 2
slots (the price age is a `uint24` of seconds, up to 194 days), and its state 12, the first holding everything a swap
reads and a move writes (the range, the two block marks and both move counters, 30 bytes). Before the packing (e4b819c),
after it (847dcf4), and now, with limit orders in the routed mode:

| Path | Gas, e4b819c | Gas, packed | Gas, with limit orders |
|---|---:|---:|---:|
| A swap, second in its block (the hook only checks) | 147,105 | 147,105 | 157,264 |
| A swap, first in its block, range stays | 203,865 | 201,911 | 212,086 |
| A swap that re-centres the range (the pool's first move) | 459,609 | 435,717 | 445,892 |
| A swap that re-centres again (a later move) | 486,227 | 479,435 | 489,610 |
| A signed range (first; a later one) | 407,691; 293,589 | 383,790; 286,788 | 383,790; 286,788 |
| Open a pool | 346,566 | 324,866 | 324,837 |
| Deposit (the first LP; a second LP) | 456,197; 277,487 | 454,243; 275,533 | 464,980; 288,219 |
| Withdraw half | 228,391 | 228,437 | 228,415 |
| CoW mode: a swap with nothing waiting; a swap that waits; a swap filled from a wait | 228,710; 392,301; 250,975 | 226,756; 390,347; 250,975 | 226,786; 390,377; 251,005 |

The packing cost withdrawing half 46 gas more and every other path the same or less; the first re-centre, which no
longer writes a zero slot for its counters (22,100 gas for that first write), saved the most: 23,892. Limit orders add
`afterSwap` to every routed swap: 10,159 gas on the second swap of a block and 10,175 on the others, with no order
waiting. The CoW mode, which never runs them, moved by 30 gas; deposits, withdrawals and opening a pool cost 22 to 29
less.

The limit orders' own paths, measured the same way:

| Limit orders (routed mode) | Gas |
|---|---:|
| Place: the first order in its bucket | 289,105 |
| Place: an order joining its bucket's open epoch | 149,721 |
| Place: one order spread over four buckets | 721,116 |
| Cancel: the last order out | 112,888 |
| Cancel: other orders stay | 115,775 |
| A swap that fills one bucket | 326,832 |
| A swap that fills four buckets | 529,819 |
| Take a filled order | 77,516 |

Eight invariants run over 256 random sequences of 50 calls each (deposits, withdrawals, swaps both ways, new blocks,
Chainlink moving up to 3,000 ticks or going stale, checkpoints, curator-signed ranges, and the pool's plug-in changing
how it behaves), checked after every call. `test/INVARIANTS.md` maps each to what it proves:

- every share is accounted for: the LPs', the locked minimum, the curator's and the unvested add up to the supply;
- the hook's claims on the PoolManager equal the idle amounts it records, and it holds no loose tokens;
- the range is on the tick grid, inside the usable ticks, and its width inside the pool's bounds;
- no swap reverts, except when the price already sits at the protocol's edge in that direction (the PoolManager's own
  refusal, which any v4 pool gives once one side is empty), and no holder's withdrawal ever reverts;
- from any state reached, every holder can withdraw all their shares at once;
- no exit is paid more than its share of the tokens the pool holds, the curator's exit included;
- every move of the range holds Chainlink's price, never on a stale price, and its event says the range it stored;
- no performance fee is above the pool's rate of the gain above the high-water mark.

The same eight run again on the CoW hook (`test/Access0x1V4Hook.cow.invariant.t.sol`), where the handler also sends
swaps that wait, owners taking orders back and anyone closing them, and every plain swap may be matched; there the
claims equal the idle amounts plus what the orders hold. Five more hold there:

- a valid wait and an owner's withdrawal never revert, and a close reverts only `BelowLimit` at the limit's edge, with
  nothing moved and the owner's withdrawal at that moment paying exactly what is owed;
- every match and every closing sale pays the maker at least its limit, to the unit;
- every owner leaving is paid exactly what the book owed (a close: no more back than unsold, no less than the proceeds);
- what the orders hold covers every open order's unsold part and proceeds;
- from any state reached, every owner takes every order back at once, paid exactly, and then nothing is held.

Measured 2026-11-05 at 1,024 sequences of 50 calls on seeds 101, 202 and 303: all thirteen hold.

The same eight run a third time on the routed hook with limit orders (`test/Access0x1V4Hook.limits.invariant.t.sol`),
where the handler also places orders from dust to four and a half buckets' caps, cancels and takes them, and swaps the
price up to 12 spacings at a time; there too the claims equal the idle amounts plus what the orders hold. Seven more
hold there:

- no place (other than one refused `TooSmall` or `TooLarge`), cancel or take ever reverts, and no fill that had its
  full gas fails;
- every fill happens only once the price has passed its whole bucket, and pays at least the bucket's own price;
- every owner leaving is paid exactly what the book owed, and every cancel and take moves exactly what its event says;
- each bucket's position in the pool is exactly its open epoch's liquidity, its bitmap bit is set exactly when it holds
  any, and each side's counts and bounds are right;
- what the hook holds for orders is exactly what the filled epochs keep;
- from any state reached, every owner takes every order back at once, paid exactly, and then nothing is held;
- no bucket's open epoch holds more than its cap.

## Scripts, the v4-template way

The scripts follow Uniswap's [v4-template](https://github.com/uniswapfoundation/v4-template): numbered steps that share
`script/base/BaseScript.sol`. `00_DeployHook` writes what it deployed to `deployments/<chainId>.json` (a run against
anvil writes `deployments/anvil-<chainId>.json`, so a rehearsal can never pass for a real record, and a dry run writes
nothing), and every later step reads it. Every script asks the node its chain id and reads that chain's section of
`config.toml` (forge-std's `Config`: Uniswap's PoolManager, v4 router, PositionManager and Permit2 there, and the pair
the scripts open) and its list in `feeds/<chainId>.json`; adding a chain is adding a section. Native ETH is the zero
address, priced by the chain's ETH/USD feed, and is never wrapped: the default pair is ETH/USDC. Nothing is read from
the environment, and the few choices are arguments.

| Step | What it does | Choices |
|---|---|---|
| `00_DeployHook` | Deploys the Chainlink price source born pricing native ETH and the chain's checked list, mines a salt for 0x28C8 and deploys the one hook through the CREATE2 deployer (`hook` in the record), then the lens, the strategy, and the strategy registry born listing it. The price source and the registry belong to `config.toml`'s `owner` from their first block (the Safe on a mainnet; the sender where none is set). Before it writes the record it reads every claim back for the hook: the bits, the PoolManager and the price source; then the price source's owner, every token's feed, the registry's Safe and listing. On a plain anvil node, which has no v4, it first deploys the PoolManager and router from their official bytecode | none |
| `AddTokens` | Registers native ETH and the chain's checked list with the price source, in batches; for a price source born before its list grew, or deployed before the price source was born with one (Unichain Sepolia's); sent by the owner, so on a mainnet it is a Safe transaction; safe to run again | none |
| `01_OpenPoolAndDeposit` | Opens a curated pool at Chainlink's price, the sender as curator, as a routed pool on the hook, and deposits a tenth of the sender's balances; the record keeps the pool's fee, which the later steps use. On a plain anvil node it makes two test tokens and stand-in feeds | `--sig 'open(bool)' true` for a CoW pool (fee `pool_fee_cow`); `--sig 'openPair(string,string)' LINK USDC` (default: the chain's `pair` in `config.toml`, ETH/USDC) |
| `02_Deposit` | Buys shares with a tenth of the sender's balances | none |
| `03_Swap` | Swaps a hundredth of the sender's input token through Uniswap's v4 router | `--sig 'swap(bool)' false` for the other way |
| `04_Withdraw` | Sells half the sender's shares, in kind | `--sig 'sell(uint256)' 10000` for all |
| `05_Rebalance` | The curator signs a new range (EIP-712, the pool's next nonce, a deadline), centred on Chainlink's price at the other of two widths, checked against the pool's bounds before signing, and submits it through `execute` | none |
| `06_CoW` | Coincidence of wants on a CoW pool, through the chain's own v4 router, one transaction a step: `wait()` sells a tenth of the sender's token0 with the 96 bytes of hook data that make it wait (300 blocks, a limit 120 ticks under the pool's price; the hook keeps the input, nothing comes out yet); `cross()` sells token1 the other way, half the order's value at the pool's price, with no hook data, and stops unless the order's proceeds grew; `takeBack()` pays the order back to its owner as it stands, and the hook's waiting claims fall by exactly that; `close()` lets anyone close it from its expiry block. Each acts on the latest order | `--sig 'wait()'`, `'cross()'`, `'takeBack()'`, `'close()'`; the recorded pool must be on the CoW hook |
| `07_Limit` | A limit order on a routed pool, through the chain's own v4 router, one transaction a step: `place()` puts a hundredth of the sender's token0 (`run_limit_bps`) in the one-tick bucket two spacings above the price's bucket (`run_limit_spacings`; native ETH goes with the call, the rest is refunded; a part per bucket if it spills) and writes `deployments/<chainId>-limit.json`; `cross()` sells token1 with no hook data, worked out from the pool's own liquidity, spacing by spacing, with its fee, to carry the price to the middle of the spacing above the order, and stops unless every part filled; `take()` pays each filled part, and the hook's order claims fall by exactly that; `cancel()` takes back each part still waiting. Each reads back through the lens | `--sig 'place()'`, `'cross()'`, `'take()'`, `'cancel()'`; the recorded pool must be on the routed hook |
| `SafeCurator` | The Safe as curator (the chain's `curator` in `config.toml`): `planOpen` (the Safe transaction and the hash the Safe itself computes), `rehearseOpen` (a fork: its owners approve the hash on chain, impersonated, and the sender executes), `open` (live: the other owners' signatures over that hash, plus the sender's own approval as the executor, sorted, checked by the Safe before anything is sent); `planIntent`, `rehearseIntent` and `intent` for a range (the hook's EIP-712 digest, then the Safe's message hash over it); `custody` (reads only: the hook holds every coin of the pool, its claims equal the idle plus what waits in CoW mode, the Safe's coins and shares) | `(bool cow)` first: false for the routed hook, true for CoW; `script/safe-curator.sh` runs them |
| `Holdings` | Reads only: the sender's native ETH and listed tokens, valued by the same Chainlink feeds, largest first (the order to offer a person's tokens in) | `--sig 'show(address)' <address>` |
| `Demo` | anvil only: the whole life of a pool with stand-in feeds, printed step by step, as a CoW pool, with a coincidence of wants in the middle | none |

`./run.sh anvil` runs 00 to 04 on a plain local chain, once on each hook, and reads the result back with `cast call`.
Measured 2026-11-05, the same on both hooks: the first deposit paid 99,000 and 90,134.384812624424655976 test tokens
for its shares, the two swaps moved the tick to -28 and back to 0, and selling every share returned
187,960.886898289531472929 and 171,628.100871211135927086. Measured again the same day with limit orders in the routed
mode, to the unit the same; both runtimes 24,533 bytes, the routed hook carries 0x28C0 (its address ends `e8c0`: the
two bits above the 14 are free), the CoW hook 0x2888, both bound to the same PoolManager. Then `07_Limit` on the routed
hook: an ask of 9,999.974149119724529721 token0 in the bucket [120, 180) at tick 0; the cross sold
10,182.482296370427837281 token1 and ended on tick 210, its target; the bucket filled with 10,181.641716923729865930
token1, `take()` paid exactly that and removed the record; a second ask in [300, 360) was cancelled whole.

`./run.sh demo` forks Unichain Sepolia, deploys at Uniswap's own PoolManager there, and runs `Demo.s.sol`: two stand-in
Chainlink feeds for its test tokens, a pool opened at their price, a deposit, four trades over four blocks (the range
does not move), one feed dropped by 10% (the next block's first swap re-centres the range on the new price), a range
the curator signed and another account submitted, and a withdrawal of half, printing the range, the pool's tick,
Chainlink's tick, the liquidity, the holdings, the value against holding and the fees after each step. It runs on the
CoW hook, and in the middle a coincidence of wants: a trader's swap of 10 token0 waits 20 blocks, the next block a swap
the other way with no hook data (5 token1) is filled from it and gets 4.968234907927145963 token0, and the trader takes
the order back: 7.768625336912677019 token0 unsold and 2.239789657780482862 token1 of proceeds, exactly what the book
owed, leaving nothing held (measured 2026-11-05).

`./run.sh fork` runs `test/fork/` with nothing mocked. Against a Unichain Sepolia fork, with the official PoolManager
and v4 router, Chainlink's live ETH/USD and USDC/USD feeds and the chain's own WETH and USDC, it checks the address
bits, a pool's whole life (open at Chainlink's price, deposit, swap through Uniswap's router, withdraw every share),
and fuzzes the deposit budget. Against forks of Unichain mainnet and the three testnets the kit deploys to, it builds
the price source as the deploy does and measures every pair's price read cold against its gas cap (above), with the
control that proves it sees a warm read. It is its own Foundry profile (`FOUNDRY_PROFILE=fork`), so the offline suite
never needs a network.

Against a Unichain mainnet fork, `SafeCurator.fork.t.sol` (9 tests) makes the Treasury Safe's curatorship real on its
own code: the test asserts that the Treasury Safe's proxy and the chain's Safe 1.5.0 singleton, proxy factory and
fallback handler carry the code hashes it expects, then creates a fresh Safe through that factory, three owners and two
to sign, and opens a pool with it. A Safe transaction calls `openPool`, since only a pool's curator may open it. One
owner alone is refused (`GS020`), unsorted signatures are refused (`GS026`) and then pass sorted, and a stranger's key
is caught before anything is sent. The Safe then signs a range through its own fallback handler under ERC-1271; one
owner's key alone, and the opening's signature reused for a range, are both refused `BadSignature`. A fuzzed life
(any deposit, any swap, either way) checks custody after every step: the Safe holds no ETH and no USDC, the hook holds
none outside the PoolManager, its ERC-6909 claims there equal the pool's idle, its own shares are the curator's
unvested fee, and an LP's exit pays that LP exactly while leaving the Safe's shares as they were. Two sabotages, each
caught: the signature sort reversed (six tests failed `GS026`), and a withdrawal paid to the curator instead of the LP
(the fuzzed life failed, the LP's ETH gone elsewhere).

Both `run.sh` targets pick a free port, refuse a node that is not anvil on the expected chain, and remove their run
records on exit.

### Settings: every value in `config.toml`, none in code

Every number a pool opens or runs with is a setting in `config.toml`, in each chain's `[<chainId>.uint]`,
`[<chainId>.address]` and `[<chainId>.bytes32]` tables, read once by `_readKit` in `script/base/BaseScript.sol`
(Cyfrin's HelperConfig, done with forge-std's `Config`). A missing key stops the script with its name
(`config.toml: chain 130 has no pool_fee`); a value outside its range, or a set that does not fit together, stops
with the rule it breaks, before anything is simulated or sent. The values today, the same on every chain unless the row says:

| Setting | Value | What it is |
|---|---|---|
| `pool_fee`, `pool_tick_spacing` | 3000, 60; on Unichain (130) and Unichain Sepolia (1301) 500, 10 | The pool key's LP fee (pips; 3000 = 0.30%, 500 = 0.05%) and tick spacing. Unichain opens at 0.05%: of the ETH/USDC pools there, the 0.05% one pays the most (2,226.674289 USDC for 1 ETH against 2,213.186230 at 0.30%, block 63,173,013), and a 0.30% pool cannot be the best price |
| `pool_min_move` | 60 | Rules: a re-centre must move an edge by at least this many ticks |
| `pool_fee_bps` | 1000 | Rules: the curator's performance fee, 10%, at most the hook's `MAX_FEE_BPS` (2000), read from the deployed hook |
| `pool_vest_seconds` | 604800 | Rules: fee shares vest over 7 days |
| `pool_cap_start`, `pool_cap_max` | 2^126 - 1, 2^127 - 1 | Rules: capacity in token1 value; at these values it does not bind |
| `pool_credential`, `pool_credential_id`, `pool_plugin` | 0, 0, 0 | Rules: no LP gate, no plug-in (an address set here must have code on the chain) |
| `pool_width_min`, `pool_width_max`, `pool_offset_max` | 600, 6000, 300 | Bounds: the range's width in ticks, and how far its centre may sit from Chainlink's |
| `pool_price_age_margin` | 3600 | Bounds: a price may be this many seconds older than its feed's heartbeat |
| `pool_stand_in_price_age` | 3600 | Bounds, plain anvil and the demo only: the stand-in feeds' age limit |
| `strategy_base`, `strategy_k` | 600, 2 | The VolatilityStrategy the deploy makes: base width and slope |
| `run_deposit_bps`, `run_swap_bps`, `run_withdraw_bps`, `run_cow_wait_bps` | 1000, 100, 5000, 1000 | The scripts' amounts, in parts of 10,000 of what the sender holds |
| `run_share_margin_bps` | 100 | Shares asked for 1% under the estimate, so a deposit never asks for more than it pays for |
| `run_swap_deadline`, `run_intent_deadline` | 300, 600 | Seconds a swap and a signed range stay valid |
| `run_safe_deadline` | 86400 | Seconds the curator Safe's owners have to sign and send a planned range (a day) |
| `run_cow_wait_blocks`, `run_cow_limit_below` | 300, 120 | `06_CoW`: how long a wait lasts and how far under the price its limit sits, in ticks |
| `run_limit_bps`, `run_limit_spacings` | 100, 2 | `07_Limit`: the ask's part of token0, and how many spacings above the price's bucket it sits (checked so the order and its cross fit in `pool_width_min` less `pool_offset_max`) |
| `run_limit_cross_gas` | 3,000,000 | `07_Limit`: the filling swap's gas limit, checked above `FILL_GAS_NEEDED` (forge would size it from the gas used, too low) |
| `run_rebalance_narrow`, `run_rebalance_wide` | 600, 1200 | `05_Rebalance` alternates between these widths |
| `run_gas_reserve`, `run_token_batch` | 0.002 ETH, 25 | ETH kept for gas when sizing amounts; tokens per `addTokens` call |

Two chains carry settings of their own, for the runs that make their own tokens and prices:

| Chain | Setting | Value | What it is |
|---|---|---|---|
| 31337 | `standin_mint`, `standin_feed_answer` | 10^24, 2000e8 | Plain anvil's test pair: each token minted to the sender, and both stand-in USD feeds' answer (8 decimals, $2,000.00) |
| 1301 | `demo_mint` | 10^24 | `Demo.s.sol`: each test token minted to the LP and to the trader |
| 1301 | `demo_feed_answer`, `demo_feed_moved` | 2000e8, 1800e8 | Both stand-in feeds at the start (the pair opens at tick 0); token0's feed after it moves, a 10% fall |
| 1301 | `demo_deposit_shares` | 10^21 | The shares the LP buys |
| 1301 | `demo_trade_rounds`, `demo_trade_in` | 4, 20e18 | Swaps back and forth, one per block, each this size |
| 1301 | `demo_nudge_in` | 1e15 | The small swap after the feed moves, which lets the range follow Chainlink |
| 1301 | `demo_wait_in`, `demo_wait_blocks`, `demo_match_in` | 10e18, 20, 5e18 | CoW mode: the token0 a waiting swap sells and for how many blocks; the token1 the swap the other way sells, filled from the wait |
| 1301 | `demo_block_seconds`, `demo_withdraw_bps` | 2, 5000 | Seconds per simulated block; the part of the LP's shares withdrawn at the end (half) |
| 1301 | `demo_intent_lower`, `demo_intent_upper` (in `[1301.int]`) | -2400, 0 | The range the curator signs, in ticks |

The hook's own limits are constants in the hook, not settings, because they are its safety: `MIN_SHARES` 1000,
`MAX_FEE_BPS` 2000, `CAPACITY_GROWTH` 10, `RATIO_DEADBAND` 1e12, the gas each outside call may use (credential 60,000,
strategy 100,000, registry read 60,000, price 300,000, plug-in 100,000), CoW mode's 96-byte wait, 4 slots per swap, 2
bitmap words searched, 10 ticks of deviation and half the LP fee for a match; the price source's 3,600-second
sequencer grace and the registry's 48-hour delay. The header of `config.toml` lists them with the settings, so the
whole picture is in one file.

`test/Config.t.sol` reads every chain's settings and opens a pool with them on a real hook and PoolManager; each
check, broken on purpose, stops with its own message; and the Unichain mainnet values are pinned, because they are the
calldata the Safe signs. The Safe's fork test builds its opening from the same helper.

## Deploy

`script/deploy.sh <chain> <sender> <step>` is the only path to a public chain: the testnets below, and one mainnet,
Unichain (130). It runs the house sequence: predict, then send, then prove.

| Step | What it does |
|---|---|
| `check` | Chain id, nonce (latest and pending), a dry run against the live chain, the node's own gas estimate for every transaction against the limit forge will send (node + a fifth must fit), and the balance against the worst case. On the mainnet also: every library and the compiler at its latest release (`script/tools-current.sh`, which also rebuilds the chain's feed list from Chainlink's directory and needs it byte for byte the same), `config.toml`'s owner a Safe (code, threshold, owners, version) and not the sender, and an Etherscan key present |
| `rehearse` | The same deploy on a local fork of the chain at its latest block with the sender impersonated, every receipt status 1, then the same read-back the live run ends with, then the pool's life (`01` to `05`: open the config's pair and deposit, deposit again, swap, withdraw, the curator's rebalance), once as each mode of pool; on a routed pool the swap is followed by `07_Limit` `place`, `cross` and `take` (an ask above the price, a plain swap that carries the price past it and fills it, its owner takes the proceeds), on a CoW pool by `06_CoW` `wait`, `cross` and `takeBack` (a swap waits, a swap the other way with no hook data is filled from it, its owner takes it back). On a chain whose `config.toml` names a `curator` (Unichain mainnet: the Treasury Safe) it is the Safe's life instead: the Safe opens the pool (`SafeCurator rehearseOpen`), an LP that is nobody's (an address made from a hash, with no key) runs `01` to `04` (with `07_Limit` on the routed hook and `06_CoW` on the CoW hook), and the Safe signs the next range in place of `05`; `SafeCurator custody` runs before the opening and after every step (the hook's claims must be the pool's idle plus what its orders hold, CoW waits or limit orders), and the Safe's coins must not move. Forge's RPC cache is off for every fork run (`FOUNDRY_NO_STORAGE_CACHING`): it is keyed by chain id and block number, the fork keeps the chain's id, and after the fork went back to its snapshot a second life read an owner's balance from it (measured 2026-11-05). A pass on a clean tree is stamped with the commit, the sender, its nonce and every address the deploy will create; fork records never touch the folders a live run reads |
| `send` | A real terminal only, with no record for the chain yet and a clean tree; the stamp's commit, sender and nonce must match and be under an hour old, with nothing pending; on the mainnet a version tag at this commit that origin holds, and a phrase typed in full instead of `SEND`. It runs `check` again, signs from the Foundry keystore named by the fourth argument (default `deployer`; `send` first refuses, before any prompt, a name that `cast wallet list` does not show, and lists the ones it does), writes the record, reads back, compares every address with the rehearsal's, and runs `verify`; DEPLOYED is printed only after all three. Where a split file is named, the stamp must say `verified local` and carry the file's hash, and the split's recipients and shares are printed before the phrase. A read-back or verification that fails stops with the command that resumes it |
| `predict` | The addresses the next deploy creates from the sender's nonce now, the curator split among them, against `config.toml`'s `curator`: MATCH, or DIFFERENT with the line to write. Reads only |
| `read` | `cast call` on the chain: code at every address, the permission bits of the hook (0x28C8), the PoolManager against `config.toml`, the hook's `poolManager()` and `referencePrice()`, the price source's owner (on the mainnet, a Safe), sequencer and ETH/USD feeds and every token's feed, the registry's Safe and its listing of the strategy, and each curator split (code, the address `config.toml` names, its hook, its owner the Safe, no transfer pending, the recipients and shares of the private file); ends in PASS or DIFFERENT |
| `verify` | Every contract the deploy created (the six libraries, the price source, the hook, the lens, the strategy, the registry, the curator splits), submitted to Sourcify and, where Etherscan lists the chain, Etherscan, from the commit the record names (a clean worktree of it when the tree has moved on), then each asked of both; ends in VERIFIED or NOT ALL VERIFIED. The Etherscan key is read from a file into forge's environment only: never a command line, never printed |

Unichain mainnet, every chain Uniswap deploys v4 on as a testnet, and Robinhood Chain's testnet, measured 2026-11-05
with `rehearse` at `4f69576` (both hooks): 10 transactions, all status 1, 20,174,812 to 20,432,396 gas in all; every
read-back line ok (18 on Robinhood testnet, 22 or 23 on the testnets, 27 on Unichain mainnet); and the pool's life,
`01` to `05`, on each hook from the same snapshot of the fork, wherever a pair can open, with the same numbers on both
(on Unichain mainnet: 1,513,895,601,888,550 shares opened, the swap to tick -199138, the range after the rebalance
-199740 to -198540). Earlier the same day, on the kit with one hook, six sabotages were each caught by their own
guard: an owner that is not a Safe and an owner that is the sender (by `check`), two tokens born with each other's
feeds and a price source and registry born to the sender (by `00_DeployHook`'s read-back, and with that switched off,
by `deploy.sh`'s).

| Chain | PoolManager | Chainlink (tokens priced) | Deploy |
|---|---|---|---|
| Unichain (130), mainnet | Uniswap's (`0x1F98400000000000000000000000000000000004`) | ETH/USD, sequencer uptime, and a feed for each of cbBTC, LINK, UNI, USDC, WBTC, WETH: 21 pairs | ready, for the owner's signature: `check` READY against the live chain at block 63,156,494 (every tool CURRENT; 10 transactions, worst case 0.000180870396319744 ETH at twice the day's gas price, the sender holding 0.000468598772847967), `rehearse` PASS at block 63,156,176 with the pool's whole life on both hooks; the price source and registry belong to the Safe `0xF025EC0bB828dbFD896c22142a323dD8606F9A91` (Safe 1.5.0, 2 of 3). The same Safe is the first pool's curator (owner's decision, 2026-11-05): `rehearse` PASS at block 63,163,202 with the Safe's life on both hooks, the same numbers on each. The Safe opened the pool (its nonce 5 to 6, two of its three owners approving on the fork), a keyless LP deposited twice (1,550,091,897,291,771 shares, then 1,396,632,728,924,392), swapped to tick -199181 and sold 1,473,362,313,107,581 shares, and the Safe signed the range -199800 to -198600. After every step the hook held every coin of the pool, and the Safe held 0 ETH and 0 USDC. With the CoW life on the CoW hook, `rehearse` PASS at block 63,164,370 (the tree at `9701506` plus this commit's scripts): after the swap, order 1 waited 803,522,176,179,184,468 wei of ETH (limit tick -199260, pool tick -199181); a swap the other way with no hook data crossed in 899,705,533 USDC units, the taker got 399,285,420,782,978,572 wei, and the order matched 126,015,694,433,353,114 and earned 282,772,350; its owner took back 677,506,481,745,831,354 wei and 282,772,350 units, the hook's waiting claims fell by exactly that, to 0 and 0. Custody counted the waiting orders after each step, and the Safe still held 0 and 0 |
| Unichain Sepolia (1301) | Uniswap's | ETH/USD, USDC/USD (WETH, USDC) | **live**, the 0x28C0 kit, sent by the owner on 2026-11-05 at commit `b70b453`, blocks 67,078,281 to 67,078,298: 9 transactions (nonces 140 to 148), all status 1, 23,328,346 gas in all (the fork rehearsal said the same), 0.000011664196409862 ETH by the sender's balance before and after. Routed hook with limit orders `0xFD1600C94658C1cBe3DDba293aafbb01b2A8E8C0`, CoW hook `0x5b6960Fa2DCfAbB8ff0692C02Bc0642e8A0da888`, price source `0xF6e45bC345E05FEA3D53c1d14Ce4D10785aa7cf8`, registry `0xE204E9Efb9745400C7792068381c928077Cc7b66`, lens `0x82f7126f657A9FF55FE1607D9e2BA0E027470A41`, strategy `0xeB8e14d976daBb6B951B18bA352E5bb49bA32364`; new libraries `Access0x1CoW` `0x22Fa81c51bC424b526cD78dC4E03790819b6E620`, `Access0x1Limits` `0x6537041e8E6e1468481f47c775aac202136C3D5C`, `Access0x1Compass` `0x7baFc57d7bcc5A7aeAe390528AFdf3AdF44BF223`; `Access0x1Intents` and `Access0x1Plugins` were already at their CREATE2 addresses and were reused. Every address as rehearsed, `read` 22 of 22 ok, all 9 contracts verified on Sourcify (match) and Etherscan (solc 0.8.38). The routed and CoW pools opened on 2026-11-06 are under "Live on Unichain Sepolia" below. The two-hook kit sent at `edd1bd1` (routed `0xDd4394E73DdFcE27e3da4b53a9226523Dad22880`, CoW `0x146A616860803110E00962b7dbB2c2D4b9e12888`, the CoW demo ran on it at `1a5ddec`) stays on chain, used by nothing here; its records are at commit `88dda71`. The routed-only kit before it (hook `0x18b2E0b2dd9A572eb798a3710C891C07C13De880`) has its records at `3393b33` |
| Base Sepolia (84532) | Uniswap's | ETH/USD, USDC/USD, LINK/USD (WETH, USDC, LINK) | ready |
| Arbitrum Sepolia (421614) | Uniswap's | ETH/USD at a 120 s heartbeat, USDC/USD (WETH, USDC) | ready |
| Robinhood Chain testnet (46630) | the same runtime as Uniswap's Robinhood mainnet PoolManager, at the same address; not on Uniswap's page | none: Chainlink has no Data Feeds on 46630 | the hook deploys; no pool can open until Chainlink lists the chain |
| Sepolia (11155111) | Uniswap's | ETH/USD, USDC/USD, LINK/USD | refused: the hook's creation costs 36,205,255 gas on Sepolia, over the 16,777,216 cap on one transaction (EIP-7825) |

### The Safe as curator

A pool on a chain whose `config.toml` names a `curator` is opened by that Safe and steered by it. On Unichain mainnet
that is the Treasury Safe (2 of 3). The hook holds every coin of the pool, as its range and its ERC-6909 claims in the
PoolManager. The Safe holds none of them, and neither does the deployer. The Safe's pay is fee shares of the pool,
held by the hook until they vest. `01_OpenPoolAndDeposit` refuses to open such a pool for anyone else, and only
deposits once it is open. `script/safe-curator.sh <chain> <sender> <routed|cow> <step>` runs the Safe's steps, with
the same predict, then sign, then send, then prove:

| Step | What it does |
|---|---|
| `plan` | The Safe transaction that calls `openPool` (to the hook, or to the split with `rules.curator` = the split where `config.toml` names a `split_file`; value 0, a call), and the hash the Safe itself computes for it at its current nonce |
| `rehearse` | A fork at the latest block, run on the Safe's own code: its owners approve the hash on the fork, the sender executes, then the Safe signs the next range. Custody is read before and after each step. A pass is stamped with the commit, the Safe's nonce and the hash |
| `sign <keystore>` | An owner signs the stamped hash with his own keystore: no transaction, no gas (`cast wallet sign --no-hash`). Prints the signature and the owner it recovers to |
| `open <keystore> <signature>` | The sender, an owner with gas, executes. Its own approval counts as one owner (v = 1, as the executor) and the signature passed in as the other; both are sorted as the Safe reads them. Before the phrase: a fork rehearsal with that very signature, and the node's gas estimate against forge's limit. Then the send, every receipt by hash, the Safe's nonce up by one, and `read` |
| `plan-range`, `sign-range <keystore>`, `range <keystore> <signature>...` | A range the Safe signs: the next range on Chainlink's price, held to the pool's bounds; the Safe's message hash over the hook's EIP-712 digest; one signature per owner, as many as the threshold; anyone submits, after a fork rehearsal with those signatures |
| `read` | The pool, its hook and curator, the Safe's coins and shares, the hook's unvested fee, and custody; through a split also the split's shares, and `SafeCurator splitCheck`: the pool's curator is the split, the split's owner is the Safe, and it pays exactly the private file |

Nothing is sent until the Safe has checked the signatures itself (`checkSignatures`, the same check `execTransaction`
makes). A signature is not a secret, and each keystore asks for its own password.

Every mode was run end to end on 2026-11-05 against a stand-in for Unichain mainnet. The stand-in was a fork of chain
130 behind a pass-through that answers like a live node, so each script read `deployments/130.json` as it would live.
On it, the kit was deployed, and a fresh Safe 1.5.0 was made from the Treasury Safe's own factory, singleton and
handler, owned by three throwaway keys, 2 of 3. Its prompts were driven on a real terminal and every send refused at the
phrase or SEND. The same transaction was then sent the way the script sends it, so each next mode met real state. 48
checks were made: the argument, keystore, terminal, clean-tree and stamp refusals; a stranger's signature, the sender's
own signature, a sender who is not an owner, and a sender with no ETH; an opening on a stale stamp; for a range, one
signature, the same owner twice, the opening's signature, and a range that already landed; and the full open and range
paths with their fork rehearsal and the node's gas. The run found three defects before any live use, all fixed:
- forge read a negative tick (`-199800`) as a flag, so no range could be signed on ETH/USDC (arguments now go after
  `--`);
- cast 1.8.3 prints a receipt's status as `true`, so a landed opening would have been reported as failed;
- a sender with no ETH failed inside forge instead of being told.

### Which chain, and why

- **Unichain Sepolia** is the default. It is Uniswap's own chain, and the fork tests (`./run.sh fork`) and the demo run
  against its live PoolManager, router and Chainlink feeds.
- **Base Sepolia** has the most feeds of the testnets (ETH, USDC and LINK), so it is the one where a pool of two
  non-dollar tokens can open. The Access0x1 router is live on Base mainnet (`0xe92244e3368561faf21648146511DeDE3a475EB5`).
- **Arbitrum Sepolia** has the fastest ETH/USD feed measured (a 120-second heartbeat), so a pool there can set a
  much smaller `maxAge` than a once-a-day feed allows.
- **Robinhood Chain testnet** shows the rule holding where Chainlink is absent: the hook deploys, and no pool can open,
  because the hook takes no price but Chainlink's.
- **Sepolia** is refused for gas, as the table says.
- **Arc (5042), for the dollar.** Arc's own coin is USDC: gas is paid in dollars, and a pool's USDC side is the chain's
  money, not a bridged token. Uniswap's PoolManager is on Arc and its test network (`0x8366a39CC670B4001A1121B8F6A443A643e40951`,
  checked with `cast code` on both, 2026-10-12), and a whole hook deployment there (Access0x1's PayHook, 2026-10-12)
  cost about 0.19 USDC. What holds this hook back is the price: Chainlink lists 25 USD feeds on Arc, none of them yet for a
  token on Uniswap's default list (`feeds/5042.json`), and Arc's test network has no USDC/USD feed. Arc is the
  chain to open pools on once Chainlink prices its tokens; until then the hook would deploy and refuse every pool,
  as on Robinhood Chain.

After a deploy, run a pool's life with the same keystore through `script/pool-life.sh`, on either hook. `routed` opens
the config's pair and deposits (registering any token the price source does not price yet, in the same run), swaps,
runs a limit order (`07_Limit` place, cross, take: an ask above the price, filled by a plain swap past it, its proceeds
taken), and rebalances. `cow` does the same on the CoW hook, and after the swap runs the coincidence of wants: a swap waits, a
swap the other way with no hook data is filled from it, and the order is taken back (`06_CoW`). Every transaction
goes out at twice forge's gas estimate, the rehearsal's records stay in `broadcast/rehearsal` and `cache/rehearsal`,
and `send` refuses unless the keystore named as its last argument exists (default `deployer`; `cast wallet list` shows what this machine has) and this exact commit, with a clean tree, passed a rehearsal in the last hour:

```bash
forge script script/Holdings.s.sol --rpc-url unichain-sepolia --sig 'show(address)' <address>
script/pool-life.sh unichain-sepolia <address> cow rehearse
script/pool-life.sh unichain-sepolia <address> cow send <keystore>
```

### Live on Unichain Sepolia: the routed pool's life

On 2026-11-06 the owner signed `script/pool-life.sh unichain-sepolia <address> routed send` at commit `64cb193`: eight transactions, nonces 149 to 156, every one status 1. The rehearsal on a fork of the chain, run minutes before, had printed the same pool id and, after the rebalance, the same range. The lens reads that range back from the chain: lower -199770, upper -198570, one move, and it was an intent move (the curator's signed range). `deployments/1301.pool-life.routed.json` holds every hash, block and receipt figure, read back from the node. The run wrote `deployments/1301.json` too; the CoW life below moved its pointer to the CoW hook, so the routed life stays recorded in its own file.

The pool is `0x527d30a4fdb7ea6ae83b217d0154857a75178f1fa8b06e2174da07df2cb055bc`: native ETH and USDC `0x31d0…768F`, fee 500 (0.05%), tick spacing 10, on the routed hook `0xFD16…E8C0`.

| Step | Transaction | Block | What it did |
|---|---|---|---|
| 01 open | [`0x7545…feb5`](https://unichain-sepolia.blockscout.com/tx/0x754575cc15c5dd61ce3175fac417385c82e2882f0214501546d3e1d60bdffeb5) | 67115295 | `openPool`: the pool above, on the routed hook |
| 01 approve | [`0xfcd9…844b`](https://unichain-sepolia.blockscout.com/tx/0xfcd9281fb338949d2682d7aaa88c27a8fa42d609d90d4c810a93a9f24e82844b) | 67115295 | `approve` on USDC: the hook as spender, the maximum amount |
| 01 deposit | [`0xdda9…6dee`](https://unichain-sepolia.blockscout.com/tx/0xdda9e7764152bb341c5c91e1d76c74ba955cbc0b9de121e0002244e857026dee) | 67115295 | `deposit`, ETH sent with the call |
| 03 swap | [`0x96f5…9027`](https://unichain-sepolia.blockscout.com/tx/0x96f5a167a1995c8627a496fbce23d0a6f67810ead4ef1ca619f05b1148ca9027) | 67115320 | native ETH in, through the swap router |
| 07 place | [`0x3973…767e`](https://unichain-sepolia.blockscout.com/tx/0x3973e8547c311cb48293f144d3fd7f82161dc1004bc784808fb580c9e93d767e) | 67115338 | `place`: a limit order in a one-tick bucket above the price, ETH sent with the call |
| 07 cross | [`0x8fcf…7071`](https://unichain-sepolia.blockscout.com/tx/0x8fcffafec23577b3ed1b6c4900624c27dbeaf2c59de4127c6db4dde3f8d77071) | 67115385 | a plain swap, no hook data, that carries the price past the order; the hook fills it in `afterSwap` |
| 07 take | [`0xd1cb…c68c`](https://unichain-sepolia.blockscout.com/tx/0xd1cb080acc14156118c26a7ff5fc05aca85355a47bb8b6fd81bcab219bf1c68c) | 67115405 | `take`: the order's owner takes the proceeds |
| 05 rebalance | [`0x5aaf…2a80`](https://unichain-sepolia.blockscout.com/tx/0x5aaf3303286cad072f5d7862b7517327b9c6e628d19a5dec66d7bead51142a80) | 67115421 | `execute`: the range the curator signed |

### Live on Unichain Sepolia: the CoW pool's life

The owner then signed `script/pool-life.sh unichain-sepolia <address> cow send` at commit `09322f9`: eight transactions, nonces 157 to 164, every one status 1. The rehearsal on a fork, run minutes before, had printed the same pool id, the same deposit (1,113,810,397,953 shares for 701,680,498,749,043 wei and 1,569,590 USDC units) and, after the rebalance, the same range. The lens reads that range back (lower -199770, upper -198570, one move, an intent move), reads nothing held by the hook in ETH or in USDC, and the one order it ever held is gone. `deployments/1301.pool-life.cow.json` holds every hash, block and receipt figure, the hook's events decoded from the receipts, and the lens reads, from the node.

The pool is `0xaddeacdae2c1015bcd53a00373a4da6e662a666013f260d14602f8db65952fa1`: native ETH and USDC `0x31d0…768F`, fee 500 (0.05%), tick spacing 10, on the CoW hook `0x5b69…a888`. The waiting order (id 1) offered 632,156,274,180,713 wei at limit tick -199340; the swap the other way matched 11,785,897,049,064 wei of it for 26,303 USDC units; the owner took back the other 620,370,377,131,649 wei and the 26,303 USDC units.

| Step | Transaction | Block | What it did |
|---|---|---|---|
| 01 open | [`0xd4e2…c027`](https://unichain-sepolia.blockscout.com/tx/0xd4e2cdf597af11797a62b6e80c376e1d562ed3471f6ea0a39270c88a6666c027) | 67117940 | `openPool`: the pool above, on the CoW hook |
| 01 approve | [`0x38a5…6888`](https://unichain-sepolia.blockscout.com/tx/0x38a5b706a2b8ece34cdf9884fb037d75a5768dbb6db6530066fda873a3b06888) | 67117940 | `approve` on USDC: the CoW hook as spender, the maximum amount |
| 01 deposit | [`0xba1a…cc5d`](https://unichain-sepolia.blockscout.com/tx/0xba1ae7e59b4f8347153f69063fd3b80355f2d68ff71e8dc55c9a029dcd59cc5d) | 67117940 | `deposit`, ETH sent with the call |
| 03 swap | [`0x4cac…14d8`](https://unichain-sepolia.blockscout.com/tx/0x4cacd5845a06b37dea73309ffd00ce9d8326c60abfd1b92d6c5c0e6d783714d8) | 67117955 | native ETH in, through the swap router |
| 06 wait | [`0x94dd…e7c4`](https://unichain-sepolia.blockscout.com/tx/0x94dd2276d2f27abf097c59327dfc498caa4a9f174572070ac821d5908c23e7c4) | 67117971 | a swap that waits: it sells ETH with 96 bytes of hook data, and the hook holds the order |
| 06 cross | [`0xc825…cc9f`](https://unichain-sepolia.blockscout.com/tx/0xc825d05af482410842c00022ff463e2fc23f677b1c7a7fe784ed31029e7ccc9f) | 67117986 | the swap the other way, no hook data; it fills part of the waiting order |
| 06 takeBack | [`0xa46a…9564`](https://unichain-sepolia.blockscout.com/tx/0xa46a409d6678473b62391c862dcee09e747fef00071faf6e59849c84ddad9564) | 67118000 | `order` with `sell` false: the order's owner takes back what is left |
| 05 rebalance | [`0x059f…22f6`](https://unichain-sepolia.blockscout.com/tx/0x059f7fa6f28c92704248740b798c51741a51c29a3ce6277093de8d1e399e22f6) | 67118017 | `execute`: the range the curator signed |

## Chainlink feeds for every chain

`feeds/<chainId>.json` lists, for each Uniswap v4 chain, every token on the Uniswap default token list that Chainlink
prices, with the feed to register it with. `script/feeds/build.py` writes the lists from Chainlink's data feeds
directory and the token list, fetched fresh, and then checks every entry on its own chain. An entry is kept only when
the feed answers the expected description (`"LINK / USD"`), the directory's decimals and a positive price, and the
token answers the listed symbol and decimals. Anything that fails is written under `refused` with the reason, never
registered: a feed renamed after its token (FXS for FRAX, MATIC for POL), a capped feed, a bridged token whose
symbol is garbled.

```bash
python3 -I script/feeds/build.py          # every chain; or name chain ids
```

Measured 2026-11-03: of 1,946 listed tokens on the 18 chains Chainlink serves, 263 have a checked feed (16 of them
priced in ETH, through ETH/USD). Zora and World Chain have no Chainlink feeds; MegaETH, Arc and HyperEVM have feeds
but no tokens on the list yet.

| Chain | Listed | Priced | Chain | Listed | Priced |
|---|---:|---:|---|---:|---:|
| Ethereum | 484 | 58 | Avalanche C-Chain | 58 | 18 |
| Unichain | 308 | 6 | BNB Chain | 169 | 21 |
| OP Mainnet | 68 | 26 | Celo | 7 | 4 |
| Base | 195 | 31 | Monad | 6 | 5 |
| Arbitrum One | 227 | 49 | Tempo | 4 | 2 |
| Polygon | 197 | 29 | Robinhood Chain | 206 | 3 |
| X Layer | 3 | 2 | MegaETH, Arc, HyperEVM | 0 | 0 |
| Ink | 10 | 6 | Soneium | 4 | 3 |

To register a chain's list with a deployed price source, as its owner:

```bash
forge script script/AddTokens.s.sol --rpc-url <chain> --broadcast --account <keystore name>
```

`AddTokens.s.sol` uses the price source in the chain's deployment record. It refuses a list made for another chain and a price source whose ETH/USD feed is not the list's, skips
tokens already added with the same feed (so a stopped run can be run again), and stops before sending anything if a
token was added with a different feed. `00_DeployHook` takes the chain's sequencer uptime feed and ETH/USD feed from the
same list. On forks of Base and Ethereum mainnet, the lists registered 31 and 58 tokens and every one of the 465 and
1,653 pairs among them had a price; Base's WETH/USDC read 2,287.8462 against Chainlink's ETH/USD at 2,287.32 (USDC's
own feed just under $1).

Most of these feeds update on a 0.5% move or once a day (a heartbeat of 86,400 seconds), so a pair's price can be
almost a day old in a quiet market; on the Ethereum fork one answer was 86,241 seconds old. Give each pool a `maxAge`
above its feeds' heartbeat, with a margin: at exactly the heartbeat, a late update makes the pool stale.

## Proven humans (World ID)

`WorldHumanRegistry` records that an account belongs to a unique person, from a World ID 4.0 Proof of Human: the
credential a person gets by verifying at an Orb. It stores one thing per account, the time until which it counts, and
nothing about the person.

- **Only the Orb credential.** World's verifier takes the credential type as an input; the registry always asks for
  Proof of Human (issuer schema 1). A selfie-based Proof of Presence, which does not prove uniqueness, is refused.
- **A proof belongs to one account.** The proof's signal is the account, and the registry computes it itself. A proof
  made for one account cannot be used for another, so anyone may submit it and copying it gains nothing.
- **One person, one account at a time.** World gives a person the same nullifier for the same action, and the
  registry uses each nullifier once. The action is yearly (`<action>-<year number>`, the year number being
  `block.timestamp / 365 days`), and a proof counts until the end of its year or until the credential expires,
  whichever is first. A person proves again each year.
- **No owner and nothing to change.** The verifier is World's own upgradeable proxy, which World moves to new proof
  versions; the registry stays as deployed.

World's verifier exists on two chains, checked on chain 2026-11-03:

| Chain | World ID 4.0 verifier | Uniswap v4 PoolManager |
|---|---|---|
| World Chain (480) | `0x00000000009E00F9FE82CfeeBB4556686da094d7` | `0xb1860D529182ac3BC1F51Fa2ABd56662b7D13f33` |
| Arc (5042) | `0x304E14e4dC0508C0927e3b307a2C18422C07E394` | `0x8366a39CC670B4001A1121B8F6A443A643e40951` |

Both answered the registry's exact call: a garbage proof is refused with `InvalidMerkleRoot()`. On World Chain, an
action that is not reduced into the proof's field is refused earlier with `InvalidAction()`, and the registry's
reduced action gets past that check. A pool that admits only humans therefore lives on World Chain or Arc. On Arc, USDC
is the gas token, Chainlink's ETH/USD feed and its Data Streams verifier are deployed, and World ID is verified on the
same chain as the pool.

Tests cover each rule with a stand-in verifier that accepts a proof only for the exact inputs it was issued with. A
proof for another account, a Proof of Presence, a replayed or second-account nullifier, last year's or next year's
action, an expired credential, another credential id: each is refused. Each of eight rule-breaks in the registry was
caught by a failing test. A hook test opens a pool gated on the registry, where an unproven LP is refused, a proven LP
deposits and swaps are never asked.

To deploy the registry, with the relying-party id from World's Developer Portal and the action's base text:

```bash
forge script script/DeployWorldHumanRegistry.s.sol --sig 'run(uint64,string)' <rpId> human \
  --rpc-url <chain> --broadcast --account deployer --verify --verifier sourcify
```

## Privacy: what this hook can and cannot hide

A public chain shows the pool, the ticks, the sizes and the times, and this hook hides none of it: a limit order is
liquidity at a tick the block it is placed. What can be made hard to do is **linking** a position to a person, to the
person's other accounts, or to what the person looks at.

- **A swapper's input changes nothing.** The pool trades with itself at Chainlink's price, so there is no swapper
  data for the hook to read or to leak.
- **A one-time owner, with no link to your main account.** The hook knows an LP, or an order's owner, only by address,
  and a gated pool asks only whether that address holds the credential. With `WorldHumanRegistry` the person proves a
  brand-new account (the proof's signal binds that account), anyone may relay the proof, and the new account
  deposits, places orders and exits. Nothing in the relaying transaction names the person's main account, and the same
  person cannot credential a second account in the same year. `test_freshOwnerIsAdmittedWithNoEdgeToTheMainAccount`
  proves each of these. The limits: that one account is the person's pseudonym for the year, so its own positions
  are linkable to each other; and how the new account is funded is the weak link (a withdrawal from an exchange
  straight to it undoes the unlinking), so fund it through a private route.
- **Reads that do not tell a provider who is looking.** The capstone app in `app/` reads the chain through
  [Anon-RPC](https://ethereum.github.io/anon-rpc/) (Tor in the browser), so the RPC provider sees a Tor exit and
  not the visitor. A read that cannot go through it fails; it never falls back to a direct request. Going direct is
  the visitor's own button, and the page says so while it is on. The app serves the harness's sandbox page from its
  own origin under its own narrow policy, and names the three hosts it needs. Writes go through the visitor's wallet.
  The Tor gateway the app uses today is the Anon-RPC project's demonstration gateway, with limited capacity: run
  your own before relying on it. The official Unichain Sepolia RPC timed out at Tor exits on every request we tried
  (2026-11-09), so the app reads through two providers that answered in under a second.
  Checked 2026-11-11: 79 app tests, lint, typecheck and build pass, and 8 checks in real Chromium (`app/scripts/e2e-anon.mjs`)
  pass: the page reached "private", read Unichain Sepolia block 67,582,539 through Tor, and made no request to a read RPC itself;
  with the bootstrap blocked it failed closed, said nothing was read, and still made no direct request.
- **What is not hidden:** amounts, timing, the fact that a pool exists, and any address that is funded from a source
  you can be linked to.

## The way in, the way back, and the share as an ERC-20

Three immutable contracts around the hook, none needed for an exit (withdraw is always on the hook), none with a role:

| Contract | What it does | Proof |
|---|---|---|
| `src/Access0x1Deposits.sol` | One signature in. An ERC-20 comes by a standing Permit2 allowance (set once by a signature carried in the first deposit) or a plain approval (a contract, or a wallet batch); native ETH is the call's value. `depositThrough` pays with any token Uniswap swaps, through Access0x1's own swap executor (the contract ClickReserv and Colmado pay through), which is fixed at deployment (`executor`) and the only address it will call (`NotTheExecutor` for any other: this contract is the spender of standing allowances, so a caller who could name the target could move other people's tokens), the outputs checked here against what the shares cost; `depositAny` does the same on named v4 pools. The cost is exact to the wei after a checkpoint (`lens.cost`). Nothing stays in the contract. | `test/Access0x1Deposits.t.sol`: 22 tests, the fuzz tests at 10,000 runs; a first deposit is two signatures, a second is one, native ETH is one; the theft of a standing allowance, through Permit2 and through a plain approval, is refused (`test_attack_*`, sabotaged: red on the old check) |
| `src/Access0x1Migrate.sol` | Liquidity comes back to Uniswap. A Uniswap v3, PancakeSwap v3 or SushiSwap v3 position NFT (one position-manager ABI) is moved into a curated pool in one `safeTransferFrom`: principal and fees out, WETH to ETH where the pool holds ETH, the most shares the amounts buy (`lens.sharesFor`), the dust back, the NFT burned; `minShares` and a deadline protect the holder. | `test/Access0x1Migrate.t.sol`: 8 tests, the fuzz at 10,000 runs; `test/fork/Migrate.fork.t.sol`: a real position minted on PancakeSwap v3 (Base) and on Uniswap v3 (Unichain), moved on a fork of each chain |
| `src/Access0x1Share.sol` | One pool's shares as an ERC-20, one for one with the hook's ERC-6909 shares, for CCIP cross-chain tokens, wallets and lending. A rebalance never changes a balance. | `test/Access0x1Share.t.sol`: 4 tests |

The lens gained `cost(shares)` (what a deposit takes, to the wei, right after a checkpoint), `sharesFor(amount0, amount1)`
(the most shares two amounts buy, exact by search) and `record(curator, ids)` (a curator's record across its pools, the
sum of the hook's own counters). The lens live on Unichain Sepolia (its address is in `deployments/1301.json`) was deployed before these three: its code has `state` and `holdings` but not `cost`, `sharesFor` or `record`, so the app reads only what it has, and a lens with them comes with the next kit. The Ledger clear-signing descriptor of the range intent is `erc7730/eip712-Access0x1V4Hook.json`
(lint clean with Ledger's `erc7730` tool), so a hardware wallet shows the pool, the range and the deadline, not hex.

The public record is a subgraph (`subgraph/`, The Graph, both hooks on Unichain Sepolia from block 67,078,281; `graph build`
green, 5 matchstick tests; the deploy is the owner's Studio key), and the capstone app is `app/` (Next.js, viem and the
injected wallet only; the screens: pool, curators, earnings, deposit, sign, and a brief page that sets out what Uniswap asked for, CROPS, and what each part is for, to a provider and to a developer who adds an app; `npm run build` green).

## Why a provider would come

Every line is a behaviour a test holds. None is a yield promise: the record is on chain, so look at it instead.

| What a provider gets | The test that holds it |
|---|---|
| The range follows Chainlink's price, so the position is re-centred by the pool itself and does not drift out of range and stop earning. No keeper and no wrapper vault sits between the provider and the pool. | `test/Access0x1V4Hook.t.sol` (range intents and `recentre`), `test/Fix.Oracle.t.sol` |
| The curator is paid only in vesting pool shares, only for gains above a high-water mark, and the unvested part is burned when the gain disappears. The record is on chain. | `test_feeOnGainVestsToCurator`, `test_clawbackInLivePoolKeepsVested`, `test_clawbackIsByLevelNotByCalls`; the record in `lens.record` |
| An exit can never be blocked and never needs the price. | `withdraw` is always on the hook; `test_share_exitIsStillTheHooks` |
| Liquidity comes back to Uniswap from other venues in one signature: a Uniswap v3, PancakeSwap v3 or SushiSwap v3 position moves into a curated pool. | `test/Access0x1Migrate.t.sol`; `test/fork/Migrate.fork.t.sol` on real positions |
| Any token Uniswap swaps can be deposited. | `test/Access0x1Deposits.t.sol` (`test_depositAny_paysWithAnotherTokenThroughUniswapPools`) |
| The share is an ERC-20 for wallets, lending and CCIP, one for one with the ERC-6909 share. | `test/Access0x1Share.t.sol` |
| Limit orders rest as depth that earns; in CoW mode half the pool fee on matched flow goes to the providers. | `test/Access0x1V4Hook.limits.t.sol`, `test/Access0x1V4Hook.cow.t.sol` |

What this hook does NOT do: it does not borrow or route liquidity from other pools while swapping. A pool's depth is what its providers deposit. Liquidity from other pools arrives only by providers moving it in (the migrate door). The curator fee is zero without deposits and zero without gains.

### Seed and earn, rehearsed

`script/seed-and-earn.sh` (modes `check` and `rehearse`; neither can sign or broadcast) runs on a fork of Unichain: the kit is deployed, the Safe opens the pool through its curator split, seeds it through the public `deposit`, a real in-range Uniswap v3 position is moved in through `Access0x1Migrate`, swaps are filled, a fee is crystallised and vested, and the split pays five wallets. The committed result is `results/seed-and-earn-130.txt` (PASS on a fork of block 63,500,174, with five made-up recipients; the real wallets are in a private file that is never committed). The seed amounts in `config.toml` are the owner's decision, never advice.

A split recipient must be a wallet that can hold and withdraw ERC-6909 shares: an EOA or a Safe. Never list another curator split as a recipient: it cannot pass shares on, so those shares would be stuck. The parser (`_parseSplit`) refuses a contract that answers `split()` like a curator split does (`test_aCuratorSplitAsRecipientIsRefused`, sabotaged: red without the check); a Safe or any wallet passes.

## Choosing a curator

The curator is one address, set when the pool is opened, and it cannot be replaced: the pool's rules are fixed for ever. It signs ranges inside the bounds, earns the performance fee, and can never stop a withdrawal.

- **Do not use a single personal wallet as curator.** If that key is lost, or its holder dies, the pool keeps working (it re-centres on Chainlink's price and every provider can still exit), but the curator's signed moves stop and its vesting fee goes to an address nobody controls.
- **Use a Safe.** The hook accepts a curator that signs through ERC-1271, so the curator can be a Safe whose signers include co-managers or heirs. Succession then happens inside the Safe (an owner is replaced) and the pool never changes. Pick the threshold so that one lost or coerced key can neither act alone nor lock the others out.
- **Say who the curator is.** Providers choose a pool by its curator, and the first address to open a pool key owns it, so check `lens.rules` for the curator before depositing.

### The curator split: one curator, up to eight payees

The hook pays its curator in pool shares, as the performance fee vests, and has no split of its own. `src/CuratorSplit.sol`
is a curator that is a contract: it holds what vests to it and pays it on to up to eight recipients by basis points, with
no manual step and no change to the hook.

- **It must exist before the pool.** The curator is fixed when a pool opens and the hook takes a pool's rules only from
  their curator, so the split opens the pool itself: its owner calls `split.openPool(key, rules, bounds)` with
  `rules.curator` = the split (a Safe transaction when the owner is a Safe).
- **Who may do what.** `setSplit(recipients, bps)` and `openPool` are the owner's (two-step ownership; it cannot be
  renounced). `release(poolId)` and `checkpointAndRelease(key)` are anyone's: the second crystallises the fee, vests
  what is due and pays it, in one call. The money can only go to the current recipients.
- **The rules.** 1 to 8 recipients; none the zero address, the split or the hook; no duplicate, no zero share; the
  shares sum to exactly 10,000. The split in force at the moment of a release applies to the whole balance released (to
  pay the old split first, release in the same Safe transaction before `setSplit`). Recipient i gets
  floor(balance x bps / 10,000) and the first recipient also gets what the floors leave, so the payouts sum to the
  balance exactly. A zero balance is a no-op (no revert, no event). Shares anyone sends to the split are paid out by the
  same rule.
- **Signed ranges.** `isValidSignature` approves a hash exactly when the owner does: a Safe owner is asked through its
  own ERC-1271 about the same hash, so its owners sign the SafeMessage of the hook's digest exactly as for a pool the
  Safe curates directly. A plain owner key signs the digest itself.
- **What it never does.** No ETH, no arbitrary call, no delegatecall, no upgrade, no selfdestruct, no withdrawal of
  pool coins. Recipients turn their shares into tokens with the hook's own `withdraw`, which is never blocked. The only
  sweep is the owner's `rescue` of an ERC-20 sent by mistake, never the shares. One split serves one hook address.
- **What it does not add.** The split moves the curator's fee; it does not create one. The fee is zero without
  deposits and zero without a gain above the high-water mark, and the first checkpoint after the first deposit only
  sets that mark. Shares that vested in the hook stay there until a checkpoint runs (anyone may send one).

| Measured (`forge test --mc GasTest`, `snapshots/GasTest.json`) | Gas |
|---|---:|
| `release` to five recipients who hold none yet | 190,710 |
| `checkpointAndRelease`, a fully vested fee to five | 293,731 |

Runtime size 6,896 bytes (`forge build --sizes`), 17,680 under the limit. Tests: `test/CuratorSplit.t.sol` (every
function and refusal, a fuzz that payouts sum to the balance for any valid list and balance, the whole life on the real
hook: open, deposit, earn, vest, pay five, each withdraws for tokens; a clawback that leaves nothing to pay; ranges
signed through the split), `test/CuratorSplit.invariant.t.sol` (shares leave only by a release, only to the recipients
in force), and `test/fork/CuratorSplit.fork.t.sol` (a Safe on Safe's own deployed code opens the pool through the split
and its signed range runs). Each guard was broken once on purpose and its tests failed: the sum check, the owner check,
the remainder rule, the re-entry guard and the ERC-1271 forward.

#### Deploying the split with the kit

On Unichain mainnet `00_DeployHook` creates two splits after the registry, one per hook (routed and CoW), each owned
by `config.toml`'s owner (the Treasury Safe). Their payees are the owner's private data and never enter this repository:

- **The private file.** `[130.string] split_file` names `deployments/split.private.json`, which `.gitignore` keeps out
  of git; `deployments/split.example.json` shows its shape with made-up addresses. The scripts refuse a file with no
  list, fewer than 1 or more than 8 recipients, a recipient that is not an address, the zero address, the deployer, an
  address from the example or one whose 40 hex digits are all the same, a duplicate, a zero share, a share over 10,000,
  or shares that do not sum to 10,000 (`test/SplitFile.t.sol`, 16 tests). Testnets name no file and keep a plain
  curator.
- **The address is known before the file is.** Both splits are created by CREATE, so their addresses depend only on the
  sender's nonce: `deploy.sh unichain <sender> predict` prints them, and they are written into `config.toml` as
  `curator` and `curator_cow`, the curators the pools open with. `00_DeployHook` refuses, before anything is sent, a
  deploy whose next two addresses are not those (the sender's nonce moved: run `predict` again and commit). At sender
  nonce 40 they are `0xB2764d719364B4ABC8BF22ef1015E95545aB963c` and `0x994011fF20DF033FB35E67FEdFb17F647Bf66635`
  (nonces 51 and 52, after the eleven transactions before them).
- **The Safe opens through the split.** `safe-curator.sh` builds the Safe transaction to `split.openPool` with
  `rules.curator` = the split, and prints the split's recipients and shares before the phrase. `read` ends in
  `SafeCurator splitCheck`.
- **Verified in the same run (Law 7).** `rehearse` runs the verification on the fork before it stamps: each contract's
  standard JSON input (what `forge verify-contract` submits) is compiled with the pinned solc by
  `script/verify-local.py`, the runtime on the fork must equal it (immutables masked) and the creation input must be the
  compiled code followed by exactly the constructor arguments the live step passes; a difference stops the rehearsal
  unstamped. `send` then reads back, compares, and submits to Sourcify and Etherscan (V2, chain 130), and prints
  DEPLOYED only after every contract is verified; otherwise it prints the `verify` command that resumes.
- **A keyed fork.** A fork of Unichain mainnet needs an archive node. `FORK_RPC_URL`, set in the one process's
  environment, is taken by `deploy.sh` for the fork's upstream only (through the `fork-upstream` alias in
  `foundry.toml`, so the URL is never on a command line) and is cleared before anything else runs.

Measured on 2026-11-09 with `rehearse` at `8b13944` from a clean worktree, on a fork of Unichain mainnet at block
63,498,170 (sender nonce 40), a made-up five-way file in place of the private one: REHEARSAL PASS, 13 transactions, all status 1, 28,634,236 gas in all; every read-back line ok, the two splits
included; LOCAL VERIFIED: 13 contracts (each split with its 512 bytes of arguments); the Safe opened both pools through
their splits (its nonce 5 to 6, two of three owners approving) and signed a range through the split (-200310 to
-199110); the Safe held 0 and 0 throughout, and `splitCheck` was ok on both hooks. On a fork of Unichain Sepolia at block
67,394,247, which names no split: REHEARSAL PASS, 8 transactions, 21,151,439 gas, LOCAL VERIFIED: 8 contracts. Each new guard was broken
once: the placeholder, zero, deployer, duplicate and sum checks (their tests failed); `curator` and `curator_cow`
swapped in `config.toml` (the deploy refused before sending); the file's shares swapped and a recipient replaced after
the deploy (`splitCheck` refused); the split's constructor arguments encoded wrongly (local verification failed and the
rehearsal was not stamped).

## Hookathon fork statement

This repository is the UHI11 Hookathon entry. The entry's window starts at the tag `hookathon-start` (to be set on
2026-11-16) and ends at the submitted commit, which the submission names. Reused code, with its source commit, is
listed here when the tag is set; nothing is reused from another entry. Part of the code is written inside the window,
shown by the history between the two commits.

## Licence

All rights reserved (`UNLICENSED`).
