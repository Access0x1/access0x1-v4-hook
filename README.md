# Access0x1V4Hook

Curated liquidity inside a Uniswap v4 pool. Many liquidity providers hold ERC-6909 shares of one range that the hook
owns. A curator steers that range, but only inside limits the hook enforces around a price no single swap can move.
The curator's record is on chain, its pay is a performance fee that vests and is clawed back if the gain goes away,
and a provider's exit is never blocked.

## What it does

- **One shared range per pool.** Providers buy shares with `deposit` and sell them with `withdraw`, in kind. The first
  deposit locks a small number of shares forever, so the first depositor cannot inflate the share price.
- **A price no swap can move.** At the first swap of each block the hook records the tick the previous block settled
  at and moves its slow tick one eighth of the way towards it. Every value, fee and bound is measured at that slow tick, never at the spot
  price, so a swap inside one block cannot move what the hook believes.
- **The range follows a rule.** In `beforeSwap` the hook re-centres the range when the slow tick has moved far enough
  (`minMove`). The width comes from a strategy contract the pool names when it opens (`VolatilityStrategy`: calm pool,
  narrow range; moving pool, wide range). An optional reference price (`IReferencePrice`) can pull the centre, and is
  ignored when it is stale or too far from the slow tick.
- **Hard bounds for the curator.** Each pool fixes at `openPool`, for ever: the narrowest and widest range, how far the
  centre may sit from the slow tick, the largest gap to the reference price allowed, and how old a reference price may
  be. The rule and the curator are held to the same bounds.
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
- **Moving between pools.** `migrate` moves shares from one pool to another of the same pair in one call.
- **Nothing can stop an exit.** The hook declares no remove-liquidity callbacks and no returns-delta bits, so no
  setting, strategy, registry or reference price can block a withdrawal.

## Shape

| Contract | Runtime size (bytes) | What it is |
|---|---:|---|
| `Access0x1V4Hook` | 23,536 | The hook: all state, ERC-6909 shares, the three callbacks |
| `Access0x1Compass` | 6,220 | Linked library: where the range goes (strategy, reference price, bounds) |
| `Access0x1Intents` | 1,529 | Linked library: curators' signed ranges and nonces |
| `Access0x1V4Lens` | 7,624 | Read helper: rules, bounds, live state, value against holding, the digest to sign |
| `VolatilityStrategy` | 561 | The first strategy |
| `StrategyRegistry` | 1,148 | A list of strategies kept by a Safe; removing one puts its pools in close-only |

Sizes are from `forge build --sizes` with the settings in `foundry.toml` (solc 0.8.30, optimizer 20 runs, no metadata
hash). The two libraries carry code only. They run on the hook's storage by DELEGATECALL, so the hook stays under the
24,576-byte limit, and neither has state, an owner or a way to change.

The hook's address must carry its permissions in its lowest 14 bits: **0x2880**, which is `beforeInitialize`,
`beforeAddLiquidity` and `beforeSwap`. The hook has exactly these three callbacks. Pools can be opened only through
`openPool`, never by calling the PoolManager directly.

Every call to an outside contract (strategy, reference price, registry, credential registry) is gas-capped and reads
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

There are 46 tests: 40 for the hook and 6 for its fee and bound arithmetic (`CuratorMath`). Seven of them are fuzz
tests, at 10,000 runs each. Among them: the permissions match the address bits; a strategy that reverts, burns gas, returns garbage or
returns 150,000 bytes cannot hurt a swap; a credential registry that answers 2 instead of a bool counts as no; an
oversized deposit reverts instead of being cut short; a signed range from a Safe curator and from a curator whose
address carries an EIP-7702 delegation; a wrong key, a wrong chain, an expired or replayed signature are refused.

Five invariants run over 256 random sequences of 50 calls each (deposits, withdrawals, swaps both ways, new blocks,
checkpoints and curator-signed ranges), checked after every call:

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
code and the permission bits at the address. It prints the hook, lens and strategy addresses. Then run the whole life
of a pool, using those addresses:

```bash
HOOK=<hook> LENS=<lens> STRATEGY=<strategy> forge script script/Demo.s.sol --rpc-url http://127.0.0.1:8545 --broadcast --slow
```

`Demo.s.sol` refuses any node that is not anvil. It opens a pool, deposits, trades four times over four blocks,
executes a range the curator signed and another account submitted, and withdraws half, printing the range, the slow
tick, the liquidity, the holdings, the value against holding and the fees after each step.

After a fork run, delete `broadcast/*/1301` and `cache/*/1301`: forge files fork runs under the forked chain's id, the
same place a real run on that chain would be recorded.

To deploy to a public network, set `POOL_MANAGER` if the chain is not in hookmate's table, and optionally
`REFERENCE_PRICE`, and sign with your own wallet (for example `--account <keystore name>`); never put a real key on a
command line.

## Licence

All rights reserved (`UNLICENSED`).
