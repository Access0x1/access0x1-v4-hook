# Access0x1V4Hook

> **This repository is the UHI11 Hookathon submission.** The older hook repositories (`uhi11v4hook`, `reversev4hook`,
> `uhi11v4hook-private`, `boomerang-hook`) are earlier work and are not part of it.

Curated liquidity inside a Uniswap v4 pool. Many liquidity providers hold ERC-6909 shares of one range that the hook
owns. A curator steers that range, but only inside limits the hook enforces around Chainlink's price, the only price the
hook uses.
The curator's record is on chain, its pay is a performance fee that vests and is clawed back if the gain goes away,
and a provider's exit is never blocked.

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

## Shape

| Contract | Runtime size (bytes) | What it is |
|---|---:|---|
| `Access0x1V4Hook` | 23,080 | The hook: all state, ERC-6909 shares, the three callbacks |
| `Access0x1Compass` | 6,193 | Linked library: the Chainlink price and its age, where the range goes (strategy, bounds) |
| `Access0x1Intents` | 1,529 | Linked library: curators' signed ranges and nonces |
| `Access0x1V4Lens` | 9,259 | Read helper: rules, bounds, the live price, state, value against holding, the digest to sign |
| `ChainlinkReferencePrice` | 4,088 | The price source: one Chainlink feed per token (USD, or ETH then ETH/USD), sequencer check on rollups |
| `WorldHumanRegistry` | 2,395 | Proven humans: World ID's Orb credential, one account per person, for pools that admit only humans |
| `VolatilityStrategy` | 545 | The first strategy |
| `StrategyRegistry` | 1,148 | A list of strategies kept by a Safe; removing one puts its pools in close-only |

Sizes are from `forge build --sizes` with the settings in `foundry.toml` (solc 0.8.30, optimizer 20 runs, no metadata
hash). The two libraries carry code only. They run on the hook's storage by DELEGATECALL, so the hook stays under the
24,576-byte limit, and neither has state, an owner or a way to change.

The hook's address must carry its permissions in its lowest 14 bits: **0x2880**, which is `beforeInitialize`,
`beforeAddLiquidity` and `beforeSwap`. The hook has exactly these three callbacks. Pools can be opened only through
`openPool`, never by calling the PoolManager directly.

Every call to an outside contract (strategy, price source, registry, credential registry) is gas-capped and reads
the answer only when it has exactly the expected size (`ExactRead`). A strategy that reverts, burns its gas or returns
a huge answer leaves the pool on its last good range and costs the swap nothing extra.

## Build and test

Requires [Foundry](https://getfoundry.sh) (tested with forge 1.8.3).

```bash
./install-deps.sh
forge build
forge test
```

`install-deps.sh` fetches forge-std, OpenZeppelin uniswap-hooks (with v4-core and v4-periphery) and hookmate at fixed
commits and checks every one, including the five nested libraries the build imports (solmate and permit2 among them). `lib/` is not committed; that script is the record of what
the build uses.

There are 80 tests: 47 for the hook, 14 for the human registry, 12 for the Chainlink price source and 6 for the fee and
bound arithmetic (`CuratorMath`). Twelve of them are fuzz tests, at 10,000 runs each. Among them: no swap moves the range, however far or
long it pushes the pool, and Chainlink's price does; a pool opens only at Chainlink's price; with a stale, future, zero
or failing price, swaps and exits go on while deposits, signed moves and checkpoints wait; whatever any feeds or a
sequencer feed answer, by either route and with any token decimals, the price source never reverts and every price it
gives is a valid pool price; a token priced in ETH goes through ETH/USD and takes that feed's time when it is older; the permissions match the address bits; a strategy that reverts, burns gas, returns garbage or
returns 150,000 bytes cannot hurt a swap; a credential registry that answers 2 instead of a bool counts as no; an
oversized deposit reverts instead of being cut short; a signed range from a Safe curator and from a curator whose
address carries an EIP-7702 delegation; a wrong key, a wrong chain, an expired or replayed signature are refused.

Five invariants run over 256 random sequences of 50 calls each (deposits, withdrawals, swaps both ways, new blocks,
Chainlink moving up to 3,000 ticks or going stale, checkpoints and curator-signed ranges), checked after every call:

- every share is accounted for: the LPs', the locked minimum, the curator's and the unvested add up to the supply;
- the hook's claims on the PoolManager equal the idle amounts it records, and it holds no loose tokens;
- the range is on the tick grid, inside the usable ticks, and its width inside the pool's bounds;
- no swap reverts, except when the price already sits at the protocol's edge in that direction (the PoolManager's own
  refusal, which any v4 pool gives once one side is empty), and no holder's withdrawal ever reverts;
- from any state reached, every holder can withdraw all their shares at once.

## Run it on a local fork

Start a fork of Unichain Sepolia, where the official PoolManager is deployed:

```bash
anvil --fork-url https://sepolia.unichain.org --port 8545
```

Deploy with anvil's first development account (local only):

```bash
forge script script/Deploy.s.sol --rpc-url http://127.0.0.1:8545 --broadcast --slow --private-key 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
```

`Deploy.s.sol` mines a salt for the 0x2880 address, deploys through the deterministic CREATE2 deployer and checks the
code and the permission bits at the address. It also deploys the Chainlink price source, owned by the sender, unless
`REFERENCE_PRICE` names one. It prints the hook, lens, price source and strategy addresses. Then run the whole life of
a pool, using those addresses:

```bash
HOOK=<hook> LENS=<lens> STRATEGY=<strategy> PRICE=<price> forge script script/Demo.s.sol --tc Demo --rpc-url http://127.0.0.1:8545 --broadcast --slow
```

`Demo.s.sol` refuses any node that is not anvil. It sets up two stand-in Chainlink feeds for its test tokens, opens a
pool at their price, deposits, trades four times over four blocks (the range does not move), drops one feed by 10%
(the next block's first swap re-centres the range on the new price), executes a range the curator signed and another
account submitted, and withdraws half, printing the range, the pool's tick, Chainlink's tick, the liquidity, the
holdings, the value against holding and the fees after each step.

After a fork run, delete `broadcast/*/1301` and `cache/*/1301`: forge files fork runs under the forked chain's id, the
same place a real run on that chain would be recorded.

To deploy to a public network, set `POOL_MANAGER` if the chain is not in hookmate's table, `SEQUENCER_FEED` on a rollup
that has Chainlink's uptime feed, `ETH_USD_FEED` for tokens Chainlink prices in ETH, and `PRICE_OWNER` (a Safe) for the account
that adds tokens, and sign with your own wallet (for example `--account <keystore name>`); never put a real key on a
command line.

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
PRICE=<price source> forge script script/AddTokens.s.sol --rpc-url <chain> --broadcast --account <keystore name>
```

`AddTokens.s.sol` refuses a list made for another chain and a price source whose ETH/USD feed is not the list's, skips
tokens already added with the same feed (so a stopped run can be run again), and stops before sending anything if a
token was added with a different feed. `Deploy.s.sol` takes the chain's sequencer uptime feed and ETH/USD feed from the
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

## Licence

All rights reserved (`UNLICENSED`).
