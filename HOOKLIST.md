# Listing the Access0x1 Hook with Uniswap

**The hook is live at one address, `0x0e35514B94E46FBd75Db57606173f72B3E0628c8`, on Ethereum, Base, Unichain and Robinhood Chain**
(`deployments/*.mandate.json`). On 2026-11-29 the hooklist's own checks printed 11 ok, 0 failed on Ethereum, Base and Unichain
(below). One issue per network carries the hook: Uniswap/hooklist#12160 (Ethereum), #12161 (Base) and #12162 (Unichain), with the bot's pull requests #12164, #12163 and #12165; all are open and need a maintainer's review (gh, 2026-12-01 19:10 UTC). The older #12149 names a replaced hook; its history is under "Filing history" at the end.

Two separate listings:

1. **The hooklist** (github.com/Uniswap/hooklist, "Submit a Hook" issue). Only the chain and the hook address are required; the review reads the flag bits from the address and the verified source.
2. **Uniswap's routing allowlist** (the form linked from the hooklist's README). The hook's address has the `beforeSwapReturnDelta` bit, and Uniswap's routing sends swaps to a returns-delta hook only after it is allowlisted. Being on the hooklist does not allowlist a hook.

## The issue form

| Field | Value |
|---|---|
| Chain | the main network of the deployment: `ethereum` (chain 1), `base` (8453) and `unichain` (130), one issue each for the same hook address; Robinhood Chain (4663) has no issue: the hooklist reads Blockscout there, which answers scripts with a challenge page that is not worked around; Sourcify matches (`docs/ON-CHAIN.md`) |
| Hook address | printed by `script/Deploy.s.sol`; its low 14 bits are `0x28C8` |
| Name | Access0x1 Hook (the three issues were opened as "Mandate", the contract's name; their name field is being changed) |
| Description | Owns one liquidity range per pool and issues shares to its providers. A pool opens only through the hook, at a Chainlink price. When the price leaves the range, the first swap of a block puts the range back at the price with all the pool holds; the curator signs only its width. A changing-fee pool sets each swap's fee, at most 1%. The curator earns a capped fee on gains above a high-water mark. Limit orders fill in afterSwap; parked tokens fill swaps the other way at Chainlink's price. |
| Deployer | the account that sends the deployment |
| Audit URL | `https://nfteria.click/audits/nfteria-2026-12-01-mandate.pdf`: an in-house review by NFTeria, which has the same owner as the developer (not independent) |

## What the review should find, and where

| Property | Value | Why (source) |
|---|---|---|
| Flags | `0x28C8`: beforeInitialize, beforeAddLiquidity, beforeSwap, afterSwap, beforeSwapReturnDelta | `Mandate.getHookPermissions`; the constructor refuses any other address; `test/Mandate.address.t.sol` flips each of the 14 bits |
| `dynamicFee` | per pool | A changing-fee pool must bring a curve at `open` (`Opening._check`, `BadCurve`); `Swapping.beforeSwap` returns the fee with v4's override flag, capped by `FeeCurve.MAX_SWAP_FEE` = 10,000 pips. A fixed-fee pool gets override 0 |
| `upgradeable` | false | No proxy, no owner, no setter. The libraries (Opening, Money, Curation, Swapping, Orders, Waits) are linked at compile time and run by DELEGATECALL |
| `requiresCustomSwapData` | false | No swap needs hook data. The one callback that reads it is the optional receipt in `afterSwap`: data that is missing writes nothing, and bad, refused or repeated data leaves `ReceiptRefused`; the swap goes through either way |
| `vanillaSwap` | false | `beforeSwap` may move the hook's own range when the price has left it (in a try; a failure is logged as `RecentreSkipped`; a floating pool's price may first be set to Chainlink's by the hook's own one-unit swap, which moves no coin) and may override the fee; `afterSwap` fills limit orders the swap crossed (in a try; `FillSkipped`). Neither refuses an ordinary swap |
| `swapAccess` | none | Anyone may swap, through any router, with no hook data. `beforeSwap` refuses one kind of swap: one sent while a hook action is under way (`Locked()`, read from transient slot 0), which only a pool token calling back into the PoolManager from inside the hook's own transfer can send (`test/Mandate.guard.t.sol`). No list, time window or owner decides who swaps. Outside liquidity is refused only in a gated or close-only pool (`OutsideLiquidity` in `beforeAddLiquidity`) |
| Returns delta | non-zero only for a match | `Waits.matchSwap` fills an exact-input swap from tokens parked the other way, at Chainlink's price when that is no worse for the swapper than the pool's and inside the swap's price limit, less half the fee (to the providers), and emits `HookSwap`; `Swapping.beforeSwap` returns that delta, else zero. Nothing is matched while the pool's protocol fee for the swap's direction is on, so the whole swap pays it. A failure is logged (`MatchSkipped`) and the pool fills the swap |
| Remove-liquidity callbacks | none | The address has no before/after remove bit and no afterAddLiquidity bit |
| Who can open a pool | the curator named in the settings, through `open` only | `beforeInitialize` always reverts `NotThroughOpen`; v4 skips it for the hook's own `initialize` |
| Where a user adds liquidity | the hook's `join`; leave with `exit` | `join` (`src/Mandate.sol:92`) gives the provider the hook's shares, not a v4 position token. A gated or close-only pool refuses an add from outside the hook (`OutsideLiquidity()`, `Opening.outside`); the five open ETH/USDC pools (two on Ethereum and two on Base, one of each pair curated by RangeDesk with tick spacing 20, and one on Unichain) have no gate and no registry (`settingsOf`, read 2026-12-01), so the hook does not refuse an outside add there. The LP fee is dynamic, capped at 1%; it is credited at the next join, exit, range move or public `settle` (`src/Mandate.sol:225`) |
| Admin powers | none in the hook | The price source (`ChainlinkSource`) has an owner that can only ADD a coin's feed, after a public wait; it cannot change or remove one. A pool that names a `StrategyRegistry` gives that registry's owner one power: removing the curator, after 48 hours in public, makes the pool close-only (no new money; exits, swaps and settling go on) |

## How the hooklist reads the source

The hooklist's own workflow (`analyze-hook.yml`) runs when the issue is labelled `submission`: it decodes the flags from the address, fetches the source, has Claude classify it against `.claude/prompts/classify-hook.md` (reading only the code, told to ignore comments), and opens a pull request; `review-hook.yml` then has Claude check that pull request against the source fetched again. The source comes only from the explorer the hooklist names for the chain (`chains.json`):

| Chain | Explorer the hooklist reads |
|---|---|
| Ethereum (1), Unichain (130), Base (8453), Arc (5042) | Etherscan (V2 API, `chainid=`) |
| Robinhood Chain (4663) | Blockscout (`robinhoodchain.blockscout.com/api`) |

A hook whose source is not verified on that explorer gets the `unverified` label and is not analysed. A Sourcify match alone is not read. So every deployment of the hook on Ethereum, Base and Unichain is verified on that chain's explorer as well as on Sourcify, in the same run as the deployment; on Robinhood Chain Sourcify matches and Blockscout answers scripts with a challenge page that is not worked around.

The submitter's name and description are suggestions: the classifier keeps only what the code shows, and drops claims of audits, safety or governance that the source does not carry. The description above says only what the code does.

## Before filing: the hooklist's own steps, run here

`python3 script/hooklist-check.py <chain> <hook>` runs the hooklist's deterministic steps at its commit `3017a83` (2026-11-16): the address and chain checks of `prefilter.py`, the flags of `compute_flags.py`, the source from the one explorer `fetch_source.py` reads, the words its classifier searches for (in the code, with comments and strings removed, since the classifier is told to ignore them), `getHookPermissions()` against the address, and the name and description against the classifier's rules (at most 100 and 500 characters, no claim the source does not show). The issue is filed only when it prints `0 failed`.

Run against the live hook on 2026-11-29 (`python3 script/hooklist-check.py ethereum 0x0e35514B94E46FBd75Db57606173f72B3E0628c8`, and the same for `base` and `unichain`) it printed, on each, `hooklist-check: 11 ok, 0 failed`: the flags `0x28c8`, the source verified on Etherscan as `Mandate`, the explorer's name equal to the issue's, no proxy, the fee override in `Swapping.sol`, `getHookPermissions()` equal to the address, and `swapAccess` none. Run earlier against the live test deployment on Unichain Sepolia (not a hooklist chain; the same Etherscan API), it printed `hooklist-check: 10 ok, 0 failed`: the flags `0x28c8`, the source verified as `Mandate` (75 files, v0.8.38, 1,000,000 runs, cancun), no proxy, none of `ERC1967`, `_implementation`, `upgradeTo` or `selfdestruct` in the code, and no hand-written `delegatecall` (the compiler emits DELEGATECALL for the linked libraries; `python3 script/delegate-targets.py all`), the fee override in `Swapping.sol`, and `getHookPermissions()` equal to the address. Sabotaged twice: the price source's address failed 4 checks, and a description of 542 characters failed 1.

`python3 script/utils/explorer_verify.py status <broadcast record> <chain id>` asks the explorer about every contract a deploy created. On the Unichain Sepolia kit it printed `explorer: 8 of 8 verified`, each with the constructor arguments Etherscan holds equal to the ones the deploy sent. `script/mainnet.sh` and `script/robinhood.sh` run its `verify` right after Sourcify in the same command as the deployment, and their `check` builds every Etherscan or Blockscout file from the fork's record first. On Base, Etherscan refused verification on the free plan (measured 2026-10-25); there it writes each contract's standard JSON input and constructor arguments into `.forge/verify-json/8453/` for Basescan's own Verify and Publish page, which needs no paid plan.

## Against Uniswap's v4 hook security guide

Uniswap's `v4-security-foundations` guide (uniswap-hooks 1.6.1) has a 13-point checklist and a gas budget per callback. Each answer below names where it is shown.

| # | Check | The hook |
|---|---|---|
| 1 | Every callback checks the PoolManager | Extends v4-periphery `BaseHook`: every callback is `onlyPoolManager`; `test/Mandate.stranger.t.sol` calls each one as a stranger |
| 2 | Router allowlisting if needed | Not needed: no swap is gated. The optional receipt reads the payer from the router the pool names, through `msgSender()`, and only from that router |
| 3 | No unbounded loops | Limit-order fills stop at `Orders.MAX_STEPS` = 32 ticks; wait matches at `Waits.MAX_MATCHES` = 4 |
| 4 | Reentrancy guarded | One transient lock across every hook action; a swap, join, exit or transfer that re-enters is refused with `Locked()` (`test/Mandate.guard.t.sol`) |
| 5 | Deltas sum to zero | Eight invariants (`test/Mandate.invariant.t.sol`: shares add up to the supply, the hook holds exactly the unreleased fee, every holder can leave at any price, after every move at most a grid step's worth sits idle, and more); Uniswap's `V4Quoter` quotes every swap path to the unit (`test/Mandate.quoter.t.sol`) |
| 6 | Fee-on-transfer tokens | `Pay.pull` measures what the PoolManager received; a short arrival reverts `ShortPayment` |
| 7 | No hard-coded addresses | The PoolManager and the price-source list are constructor arguments; per-chain addresses live in the deploy scripts |
| 8 | Slippage respected | `join` takes `max0`, `max1` and a deadline; `exit` takes `min0`, `min1` and a deadline |
| 9 | No sensitive data on chain | Addresses, amounts and ticks only |
| 10 | Upgrades secured | None to secure: no proxy, owner or setter |
| 11 | `beforeSwapReturnDelta` justified | Non-zero only when tokens parked the other way fill an exact-input swap at Chainlink's price; zero otherwise |
| 12 | Fuzz tested | 10,000 runs per fuzz test (`foundry.toml`) |
| 13 | Invariant tested | 64 runs of depth 64 |

**Gas.** The guide's budget is a target of 50,000 and a ceiling of 150,000 for `beforeSwap`, and 30,000 and 100,000 for `afterSwap`: together 80,000 and 250,000. `forge test --match-contract MandateGasShareTest --isolate` sends the same swap through a pool with no hook and through a pool of the hook holding the same liquidity on the same ticks. The hook's share, printed at `ce7dd66` on 2026-11-27 (`snapshots/mandate-share.json`): 73,180 for a token0 sale (the first swap of a block), 53,444 for a token1 sale (a later one), 109,551 for a swap filled by a waiting swap, and 336,125 for the swap that moves the range after Chainlink moved 900 ticks and the market followed it out of the range (at most once per block per pool; it is over the ceiling, and the swap that triggers it pays for it). The table is in `docs/PROOF.md`.

## What is not claimed

- The hook is live at one address on Ethereum, Base, Unichain and Robinhood Chain since 2026-11-29 and the ETH/USDC pool is open on the first three. The routing form was sent to Uniswap on 2026-12-01 at 11:41 UTC; Uniswap answered the same day asking for the hook address and network, verified source and a pool with liquidity, and our reply is written. Arc and Ink have no deployment.
- The hook on Unichain Sepolia is the fixed build (`77950e1`, `docs/ON-CHAIN.md`), which has the protocol-fee rule for waiting swaps. A main-network deployment is built from code that has it.
- The in-house proof is in `docs/PROOF.md`: the test counts, the sabotage mutations, static analysis, the sizes and the gas.

## Filing history

The first hooklist issue, [Uniswap/hooklist#12149](https://github.com/Uniswap/hooklist/issues/12149), "hook: Mandate", was opened 2026-11-26; read 2026-11-30 (`gh issue view 12149 --repo Uniswap/hooklist`), it is open with no label. That issue names the first Ethereum deployment's hook (`0x77A3…28c8`, 2026-11-24), **since replaced**: it is the build the first in-house cold read of 2026-11-27 faulted (2 high, 4 medium, 3 low; [`docs/PROOF.md`](docs/PROOF.md)), and its pool is empty, not seeded and not submitted for routing ([`docs/ON-CHAIN.md`](docs/ON-CHAIN.md), "Ethereum, replaced"). That hook is replaced by the one at `0x0e35514B94E46FBd75Db57606173f72B3E0628c8` (since 2026-11-29): Uniswap/hooklist#12160 (Ethereum), #12161 (Base) and #12162 (Unichain) carry it, with the bot's pull requests #12164, #12163 and #12165 open and a maintainer's review required (gh, 2026-12-01 19:10 UTC). The routing form was sent to Uniswap on 2026-12-01 at 11:41 UTC; Uniswap answered the same day asking for the hook address and network, verified source and a pool with liquidity; our reply is written. On Robinhood Chain the hook is the one address `0x0e35514B94E46FBd75Db57606173f72B3E0628c8` since 2026-11-29 (read from `deployments/4663.mandate.json`); the `0x5B9B…e8c8` hook of 2026-11-28 is replaced. The hooklist reads Blockscout there, which answers scripts with a challenge page (HTTP 403) that is not worked around; Sourcify matches the kit's contracts (`docs/ON-CHAIN.md`). No hooklist issue is filed for Robinhood Chain: a hook not verified on that explorer would be labelled `unverified` and not analysed. No pool of the hook is open there; StockStarter (`0x9c9b0dA6D44a22019324fc70Cc4E7Ad34ca9964E`) opens a stock's pool with one coin. Both filings are made by the deployer, after a deployment on a main network whose source is verified. Every statement below is about the code at this commit.

Since 2026-11-29 the hook is the one address above on all four networks; both earlier hooks named in this paragraph are replaced (`docs/ON-CHAIN.md`, "Replaced kits").

## The second entry: Hook (`src/Hook.sol`), live on Ethereum since 2026-12-02

Address `0x26d74318430E761643E81B6434b9dC89b9a868c0` (bits `0x28C0`: beforeInitialize, beforeAddLiquidity, beforeSwap, afterSwap; no
returns-delta bit). Contract name on Etherscan: `Hook`, verified there and on Sourcify. It is the hook above without what Uniswap's
routing asks a form for: it returns no swap delta (parking is refused, `NoParkingInThisHook`) and no fee override (a dynamic-fee pool
is refused at open, `FixedFeeOnly`). Written after reading the eight hooks Uniswap's allowlist operator merged between 2026-11-25 and
2026-11-30: none of them uses a dynamic fee.

| Field | Value |
|---|---|
| Chain | `ethereum` |
| Hook address | `0x26d74318430E761643E81B6434b9dC89b9a868c0` |
| Name | Access0x1 Hook |
| Description | Liquidity-management hook for fixed-fee pools priced by Chainlink. A pool opens only through the hook, at Chainlink's price, and the hook holds the pool's one range: on the first swap of a block it moves the range back to Chainlink's price when the price has left it. The swap itself runs through the pool's own liquidity; the hook returns no delta and no fee override, and hookData is not needed. Providers join and exit through the hook and hold its shares (a gated or close-only pool refuses liquidity added any other way), and the hook never blocks an exit. Immutable, no owner; its price source's owner can only add a feed. |
| Deployer | blank |
| Audit URL | `https://nfteria.click/audits/nfteria-2026-12-02-access0x1-hook.pdf` (in-house, the same owner; its first part is the review of this build) |

Submitted 2026-12-02 as Uniswap/hooklist#12170 through the form (label `submission`); the generated entry is pull request #12171: `dynamicFee` false, the description below as submitted, deployer `0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73`, the audit link above. (A first submission, #12168 with pull request #12169, was withdrawn the same day: its generated entry carried the fee flag as true, no deployer and the earlier audit link.) The description as submitted, 439 characters, each claim named by its function: "Holds one liquidity range per pool and, on the first swap of a block, re-centres it on a Chainlink reference price; providers join and exit through the hook and hold its shares. Fixed-fee pools only: open() and openWith() revert FixedFeeOnly() on a dynamic-fee key and Opening._check reverts BadCurve() when a static-fee key carries a fee cap, so Swapping returns no fee override (feeCap is always 0). park() reverts NoParkingInThisHook()."

What the review should find: `dynamicFee` false (`FixedFeeOnly` at open; `Swapping.beforeSwap` returns override 0 for a fixed-fee
pool), `upgradeable` false, `requiresCustomSwapData` false, `vanillaSwap` false (beforeSwap may move the hook's own range), `swapAccess`
none.

