# Listing Mandate with Uniswap

Nothing here has been filed, and nothing is deployed: there is no address yet. Both filings are made by the deployer, made after a deployment whose source is verified. Every statement below is about the code at this commit.

1. **The hooklist** (github.com/Uniswap/hooklist, "Submit a Hook" issue). Only the chain and the hook address are required; the review reads the flag bits from the address and the verified source.
2. **Uniswap's routing allowlist** (the form linked from the hooklist's README). Mandate's address has the `beforeSwapReturnDelta` bit, and Uniswap's routing sends swaps to a returns-delta hook only after it is allowlisted. Being on the hooklist does not allowlist a hook.

## The issue form

| Field | Value |
|---|---|
| Chain | the chain of the deployment (the first target is Unichain Sepolia, 1301) |
| Hook address | printed by `script/Deploy.s.sol`; its low 14 bits are `0x28C8` |
| Name | Mandate |
| Description | Curated liquidity. Providers hold ERC-6909-shaped shares of one range that the hook owns; the hook has no owner, pause or upgrade. A pool can start only through the hook's `open`, at the price of a Chainlink-backed source on the hook's approved list. On the first swap of a block the range is re-centred on Chainlink's tick when it has left the pool's fixed bounds, or the curator moves it by a signed range (EIP-712, used once). A changing-fee pool charges `min(cap, base + gap x gapSlope + move x moveSlope)` per swap, cap at most 1%. The curator earns at most 20% of the gain above a high-water mark, vested, and clawed back if the gain goes. One-tick limit orders are filled in `afterSwap`. Tokens parked to wait are matched against exact-input swaps the other way at Chainlink's price. Withdrawal has no callback and needs no price. |
| Deployer | the account that sends the deployment |
| Audit URL | none |

## What the review should find, and where

| Property | Value | Why (source) |
|---|---|---|
| Flags | `0x28C8`: beforeInitialize, beforeAddLiquidity, beforeSwap, afterSwap, beforeSwapReturnDelta | `Mandate.getHookPermissions`; the constructor refuses any other address; `test/Mandate.address.t.sol` flips each of the 14 bits |
| `dynamicFee` | per pool | A changing-fee pool must bring a curve at `open` (`Opening._check`, `BadCurve`); `Swapping.beforeSwap` returns the fee with v4's override flag, capped by `FeeCurve.MAX_SWAP_FEE` = 10,000 pips. A fixed-fee pool gets override 0 |
| `upgradeable` | false | No proxy, no owner, no setter. The libraries (Opening, Money, Curation, Swapping, Orders, Waits) are linked at compile time and run by DELEGATECALL |
| `requiresCustomSwapData` | false | No callback reads `hookData` |
| `vanillaSwap` | false | `beforeSwap` may re-centre the hook's own range (in a try; a failure is logged as `RecentreSkipped`) and may override the fee; `afterSwap` fills limit orders the swap crossed (in a try; `FillSkipped`). Neither can refuse a swap |
| `swapAccess` | none | Anyone may swap. `beforeAddLiquidity` returns its selector for everyone |
| Returns delta | non-zero only for a match | `Waits.matchSwap` fills an exact-input swap from tokens parked the other way, at Chainlink's price, less half the fee (to the providers), and emits `HookSwap`; `Swapping.beforeSwap` returns that delta, else zero. A failure is logged (`MatchSkipped`) and the pool fills the swap |
| Remove-liquidity callbacks | none | The address has no before/after remove bit and no afterAddLiquidity bit |
| Who can open a pool | the curator named in the settings, through `open` only | `beforeInitialize` always reverts `NotThroughOpen`; v4 skips it for the hook's own `initialize` |
| Admin powers | none in the hook | The price source (`ChainlinkSource`) has an owner that can only ADD a coin's feed, after a public wait; it cannot change or remove one |

## Not true yet, so not claimed

- The gate, plug-ins, the fee split, native ETH pools: not built.
- No deployment, no verified source, no pool, no liquidity. The routing form needs a pool with liquidity.
- No outside audit. The in-house proof is in the README: test counts, the sabotage run, the sizes.
