# Access0x1V4Hook

> **This repository is the UHI11 Hookathon submission.** The older hook repositories (`uhi11v4hook`, `reversev4hook`,
> `uhi11v4hook-private`, `boomerang-hook`) are earlier work and are not part of it.

Curated liquidity inside a Uniswap v4 pool. Many liquidity providers hold ERC-6909 shares of one range that the hook
owns. A curator steers that range, but only inside limits the hook enforces around Chainlink's price, the only price the
hook uses.
The curator's record is on chain, its pay is a performance fee that vests and is clawed back if the gain goes away,
and a provider's exit is never blocked.

## Quick start

Nothing to configure: no `.env` file, no environment variable, no key, no RPC. Every choice is an argument and every
check is a `cast call`.

```bash
./run.sh container test     # 131 tests inside a container: no network, no access to your files (needs Docker)
./run.sh test               # the same 131 tests on your machine (needs Foundry)
./run.sh fork               # 8 tests on forks: a pool's life on Unichain Sepolia, the price read's cold gas on four chains
./run.sh anvil              # a plain local chain: v4 deployed from its official bytecode, then scripts 00 to 04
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

## What it solves

UHI11's theme is liquidity management inside the pool. The cohort's brief set out five problems as a chain, each one
causing the next. Here is what this hook does about each:

| The problem | What this hook does |
|---|---|
| **Passive positions drift out of range** and quietly stop earning. | The range follows Chainlink's price. When that price has moved more than `minMove`, the first swap of a block re-centres the range, and the pool's strategy sets its width. Nobody has to notice or act. |
| **So capital goes to managers outside Uniswap**: wrapper vaults that add a layer of trust and gas. | The management is the hook. Providers hold ERC-6909 shares of one range the hook owns, with no wrapper vault and no keeper. Deposits and withdrawals are in kind, straight against the pool. |
| **Nothing shows a manager's record** before you follow them. | Every pool keeps its record on chain: fees earned, range moves (by the rule and by the curator), value against simply holding the tokens, and the high-water mark. `Access0x1V4Lens` reads it all in one call. |
| **Rebalances come from keepers on schedules**, which are easy to front-run. | The rule runs inside `beforeSwap`, on Chainlink's price only. The pool's own price is never read, so a swap, a flash loan or a run of swaps cannot trigger, steer or time a move: a fuzz test pushes the pool as far as it goes and the range never moves. A curator's own move is a signed range that anyone submits in a separate call, never inside a trader's swap. |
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

- **The range moves only on Chainlink's price.** The pool's own price is never read to value, centre or charge
  anything, so no swap, flash loan or run of swaps can trigger, steer or time a move. `test_swapsNeverMoveTheRange`
  pushes the pool as far as it goes and the range stays put; `test_rangeFollowsChainlink` moves the feed and the range
  follows.
- **A price for every pair from one feed per token.** `ChainlinkReferencePrice` prices any two listed tokens, through
  ETH/USD when Chainlink prices a token only in ETH, with the sequencer check on rollups. On forks of Base and Ethereum
  mainnet, 31 and 58 tokens gave 465 and 1,653 priced pairs.

## What it does

- **One shared range per pool.** Providers buy shares with `deposit` and sell them with `withdraw`, in kind. The first
  deposit locks a small number of shares forever, so the first depositor cannot inflate the share price.
- **Chainlink is the only price.** The hook cannot be deployed without a price source, and the pool's own price is
  never used to value, centre or charge anything, so no swap, flash loan or run of swaps can move what the hook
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
  holding the tokens, above a high-water mark. The fee vests over the pool's vesting period and unvested fee is clawed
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
- **Nothing can stop an exit.** The hook declares no remove-liquidity callbacks and no returns-delta bits, so no
  setting, strategy, registry or price can block a withdrawal.
- **Others build on it without a hook of their own.** A pool may name one plug-in when it opens. The hook tells it what
  providers did (deposits, withdrawals, migrations, share transfers), after the fact, with exactly 100,000 gas, and
  nothing the plug-in does can block, slow beyond that gas, or take anything. See [Build on it](#build-on-it-plug-ins).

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
| Touch a swap: it is never called on the swap path, which stays the hook's three callbacks | `test_plugin_neverOnTheSwapPath` |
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
| `Access0x1V4Hook` | 24,041 | The hook: all state, ERC-6909 shares (named by ERC-165), the three callbacks |
| `Access0x1Compass` | 6,215 | Linked library: the Chainlink price and its age, where the range goes (strategy, bounds) |
| `Access0x1Intents` | 1,549 | Linked library: curators' signed ranges and nonces |
| `Access0x1Plugins` | 606 | Linked library: tells a pool's plug-in what providers did, with exactly 100,000 gas |
| `Access0x1V4Lens` | 9,352 | Read helper: rules, bounds, the live price, state, value against holding, the digest to sign |
| `ChainlinkReferencePrice` | 4,090 | The price source: one Chainlink feed per token (USD, or ETH then ETH/USD), sequencer check on rollups; born with its chain's list |
| `WorldHumanRegistry` | 2,395 | Proven humans: World ID's Orb credential, one account per person, for pools that admit only humans |
| `VolatilityStrategy` | 545 | The first strategy |
| `StrategyRegistry` | 1,148 | A list of strategies kept by a Safe, born listing the first; removing one puts its pools in close-only |

Sizes are from `forge build --sizes` with the settings in `foundry.toml` (solc 0.8.38, optimizer 20 runs, no metadata
hash); `Access0x1Plugins`, which forge 1.8.3's table leaves out, from `forge inspect ... deployedBytecode`. The three
libraries carry code only. They run on the hook's storage by DELEGATECALL, so the hook stays under the
24,576-byte limit, and neither has state, an owner or a way to change.

The hook's address must carry its permissions in its lowest 14 bits: **0x2880**, which is `beforeInitialize`,
`beforeAddLiquidity` and `beforeSwap`. The hook has exactly these three callbacks. Pools can be opened only through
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
5.7.0 and hookmate at fixed commits and checks every one, including the four nested libraries the build imports (v4-core,
v4-periphery, solmate and permit2). `lib/` is not committed; that script is the record of what
the build uses.

There are 131 offline tests, plus 8 on forks (`./run.sh fork`): 95 for the hook, its example plug-in and the strategy
registry, 1 for its ABI (no admin function), the invariant campaign (eight invariants, which forge counts as one test),
14 for the human registry, 14 for the Chainlink price source and 6 for the fee and bound arithmetic (`CuratorMath`).
Eighteen of them are fuzz tests, at 10,000 runs each. Among them: the price source and the strategy registry are born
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
| `00_DeployHook` | Deploys the Chainlink price source born pricing native ETH and the chain's checked list, mines the salt for 0x2880 and deploys the hook through the CREATE2 deployer, then the lens, the strategy, and the strategy registry born listing it. The price source and the registry belong to `config.toml`'s `owner` from their first block (the Safe on a mainnet; the sender where none is set). Before it writes the record it reads every claim back: the bits, the PoolManager, the price source and its owner, every token's feed, the registry's Safe and listing. On a plain anvil node, which has no v4, it first deploys the PoolManager and router from their official bytecode | none |
| `AddTokens` | Registers native ETH and the chain's checked list with the price source, in batches; for a price source born before its list grew, or deployed before the price source was born with one (Unichain Sepolia's); sent by the owner, so on a mainnet it is a Safe transaction; safe to run again | none |
| `01_OpenPoolAndDeposit` | Opens a curated pool at Chainlink's price, the sender as curator, and deposits a tenth of the sender's balances. On a plain anvil node it makes two test tokens and stand-in feeds | `--sig 'openPair(string,string)' LINK USDC` (default: the chain's `pair` in `config.toml`, ETH/USDC) |
| `02_Deposit` | Buys shares with a tenth of the sender's balances | none |
| `03_Swap` | Swaps a hundredth of the sender's input token through Uniswap's v4 router | `--sig 'swap(bool)' false` for the other way |
| `04_Withdraw` | Sells half the sender's shares, in kind | `--sig 'sell(uint256)' 10000` for all |
| `05_Rebalance` | The curator signs a new range (EIP-712, the pool's next nonce, a deadline), centred on Chainlink's price at the other of two widths, checked against the pool's bounds before signing, and submits it through `execute` | none |
| `Holdings` | Reads only: the sender's native ETH and listed tokens, valued by the same Chainlink feeds, largest first (the order to offer a person's tokens in) | `--sig 'show(address)' <address>` |
| `Demo` | anvil only: the whole life of a pool with stand-in feeds, printed step by step | none |

`./run.sh anvil` runs 00 to 04 on a plain local chain and reads the result back with `cast call`. Measured 2026-11-04:
the first deposit paid 99,000 and 90,134.384812624424655976 test tokens for its shares, the two swaps moved the tick to
-28 and back to 0, and selling every share returned 187,960.886898289531472929 and 171,628.100871211135927086.

`./run.sh demo` forks Unichain Sepolia, deploys at Uniswap's own PoolManager there, and runs `Demo.s.sol`: two stand-in
Chainlink feeds for its test tokens, a pool opened at their price, a deposit, four trades over four blocks (the range
does not move), one feed dropped by 10% (the next block's first swap re-centres the range on the new price), a range
the curator signed and another account submitted, and a withdrawal of half, printing the range, the pool's tick,
Chainlink's tick, the liquidity, the holdings, the value against holding and the fees after each step.

`./run.sh fork` runs `test/fork/` with nothing mocked. Against a Unichain Sepolia fork, with the official PoolManager
and v4 router, Chainlink's live ETH/USD and USDC/USD feeds and the chain's own WETH and USDC, it checks the address
bits, a pool's whole life (open at Chainlink's price, deposit, swap through Uniswap's router, withdraw every share),
and fuzzes the deposit budget. Against forks of Unichain mainnet and the three testnets the kit deploys to, it builds
the price source as the deploy does and measures every pair's price read cold against its gas cap (above), with the
control that proves it sees a warm read. It is its own Foundry profile (`FOUNDRY_PROFILE=fork`), so the offline suite
never needs a network.

Both `run.sh` targets pick a free port, refuse a node that is not anvil on the expected chain, and remove their run
records on exit.

## Deploy

`script/deploy.sh <chain> <sender> <step>` is the only path to a public chain: the testnets below, and one mainnet,
Unichain (130). It runs the house sequence: predict, then send, then prove.

| Step | What it does |
|---|---|
| `check` | Chain id, nonce (latest and pending), a dry run against the live chain, the node's own gas estimate for every transaction against the limit forge will send (node + a fifth must fit), and the balance against the worst case. On the mainnet also: every library and the compiler at its latest release (`script/tools-current.sh`, which also rebuilds the chain's feed list from Chainlink's directory and needs it byte for byte the same), `config.toml`'s owner a Safe (code, threshold, owners, version) and not the sender, and an Etherscan key present |
| `rehearse` | The same deploy on a local fork of the chain at its latest block with the sender impersonated, every receipt status 1, then the same read-back the live run ends with, then the pool's life (`01` to `05`: open the config's pair and deposit, deposit again, swap, withdraw, the curator's rebalance). A pass on a clean tree is stamped with the commit, the sender, its nonce and every address the deploy will create; fork records never touch the folders a live run reads |
| `send` | A real terminal only, with no record for the chain yet and a clean tree; the stamp's commit, sender and nonce must match and be under an hour old, with nothing pending; on the mainnet a version tag at this commit that origin holds, and a phrase typed in full instead of `SEND`. It runs `check` again, signs from the Foundry keystore `deployer` (or the name given as a fourth argument), writes the record, reads back, compares every address with the rehearsal's, and runs `verify` |
| `read` | `cast call` on the chain: code at every address, the permission bits, the PoolManager against `config.toml`, `poolManager()`, `referencePrice()`, the price source's owner (on the mainnet, a Safe), sequencer and ETH/USD feeds and every token's feed, the registry's Safe and its listing of the strategy; ends in PASS or DIFFERENT |
| `verify` | Every contract the deploy created (the three libraries, the price source, the hook, the lens, the strategy, the registry), submitted to Sourcify and, where Etherscan lists the chain, Etherscan, from the commit the record names (a clean worktree of it when the tree has moved on), then each asked of both; ends in VERIFIED or NOT ALL VERIFIED. The Etherscan key is read from a file into forge's environment only: never a command line, never printed |

Unichain mainnet, every chain Uniswap deploys v4 on as a testnet, and Robinhood Chain's testnet, measured 2026-11-05
with `rehearse` on this kit: 8 transactions, all status 1, 10,790,670 to 11,048,446 gas; every read-back line ok (14
on Robinhood testnet, 18 or 19 on the testnets, 23 on Unichain mainnet); and the pool's life, `01` to `05`, wherever a
pair can open. Six sabotages were each caught by their own guard: an owner that is not a Safe and an owner that is the
sender (by `check`), two tokens born with each other's feeds and a price source and registry born to the sender (by
`00_DeployHook`'s read-back, and with that switched off, by `deploy.sh`'s).

| Chain | PoolManager | Chainlink (tokens priced) | Deploy |
|---|---|---|---|
| Unichain (130), mainnet | Uniswap's (`0x1F98400000000000000000000000000000000004`) | ETH/USD, sequencer uptime, and a feed for each of cbBTC, LINK, UNI, USDC, WBTC, WETH: 21 pairs | ready, for the owner's signature: `check` READY against the live chain, `rehearse` PASS at block 63,146,135 with the pool's whole life; the price source and registry belong to the Safe `0xF025EC0bB828dbFD896c22142a323dD8606F9A91` (Safe 1.5.0, 2 of 3) |
| Unichain Sepolia (1301) | Uniswap's | ETH/USD, USDC/USD (WETH, USDC) | **live** since 2026-11-05 from the kit before birth lists: hook `0x18b2E0b2dd9A572eb798a3710C891C07C13De880`, six contracts verified on Sourcify and Etherscan (`deploy.sh verify`: VERIFIED); addresses in `deployments/1301.json`, transactions in `deployments/1301.deploy.json`. That hook carries the first price cap, 60,000 gas, which holds Unichain Sepolia's worst cold read (49,377) about 1.2 times, not four; a deploy from this kit gets 300,000 |
| Base Sepolia (84532) | Uniswap's | ETH/USD, USDC/USD, LINK/USD (WETH, USDC, LINK) | ready |
| Arbitrum Sepolia (421614) | Uniswap's | ETH/USD at a 120 s heartbeat, USDC/USD (WETH, USDC) | ready |
| Robinhood Chain testnet (46630) | the same runtime as Uniswap's Robinhood mainnet PoolManager, at the same address; not on Uniswap's page | none: Chainlink has no Data Feeds on 46630 | the hook deploys; no pool can open until Chainlink lists the chain |
| Sepolia (11155111) | Uniswap's | ETH/USD, USDC/USD, LINK/USD | refused: the hook's creation costs 36,205,255 gas on Sepolia, over the 16,777,216 cap on one transaction (EIP-7825) |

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

After a deploy, run a pool's life with the same keystore through `script/pool-life.sh`: it opens the config's pair
and deposits (registering any token the price source does not price yet, in the same run), then swaps. Every
transaction goes out at twice forge's gas estimate, the rehearsal's records stay in `broadcast/rehearsal` and
`cache/rehearsal`, and `send` refuses unless this exact commit, with a clean tree, passed a rehearsal in the last hour:

```bash
forge script script/Holdings.s.sol --rpc-url unichain-sepolia --sig 'show(address)' <address>
script/pool-life.sh unichain-sepolia <address> rehearse
script/pool-life.sh unichain-sepolia <address> send <keystore>
```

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

## Licence

All rights reserved (`UNLICENSED`).
