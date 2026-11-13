# Listing Access0x1V4Hook with Uniswap

Two filings, both made by the owner after the Unichain mainnet send, from `deployments/130.json`. Nothing here is
filed by a script. Read 2026-11-05 from github.com/Uniswap/hooklist.

1. **The hooklist** ("Submit a Hook" issue, github.com/Uniswap/hooklist/issues/new/choose), once per hook: the routed
   hook (`hook`, whose address's low 14 bits are `0x28C0`) and the CoW hook (`cowHook`, `0x2888`). The issue opens a review that
   reads the flag bits from the address and the verified source from the Etherscan V2 API (chain 130). A hook whose
   source Etherscan does not hold is labelled `unverified` and stops: run `script/deploy.sh unichain … verify` first
   and see every contract verified on Etherscan, not Sourcify alone.
2. **Uniswap's routing allowlist** (share.hsforms.com/15fMHwt6NTzuKuQdxw6nHwws8pgg), for the CoW hook only. Its
   `beforeSwapReturnDelta` bit is set, and Uniswap's routing sends swaps to a returns-delta hook only once it is
   allowlisted. The routed hook sets no delta bit. Being on the hooklist does not allowlist a hook.

## The issue form, per hook

| Field | Routed hook | CoW hook |
|---|---|---|
| Chain | Unichain (130) | Unichain (130) |
| Hook address | `hook` in `deployments/130.json` | `cowHook` in `deployments/130.json` |
| Name | Access0x1V4Hook (routed) | Access0x1V4Hook (CoW) |
| Description | Curated liquidity: LPs hold ERC-6909 shares of one range the hook owns; it is re-centred on Chainlink's price within hard bounds and steered by a curator's signed intents (an EOA, or a contract through ERC-1271). One-tick limit orders wait in the pool as liquidity and are filled in afterSwap once the price has passed them. A swap with no hook data trades as usual. | Curated liquidity: LPs hold ERC-6909 shares of one range the hook owns; it is re-centred on Chainlink's price within hard bounds and steered by a curator's signed intents (an EOA, or a contract through ERC-1271). A swap can wait (96 bytes of hook data) and a later swap the other way is filled from it at the pool's price for half the LP fee, donated to the range. A swap with no hook data trades as usual. |
| Deployer | the sender of `deploy.sh send` (`0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73`) | the same |
| Audit URL | none (optional) | none (optional) |

## What the review should find, and where in the source

The review classifies five properties. Our reading of each, so a wrong label can be challenged with a line number:

| Property | Routed | CoW | Why (source at the deployed commit) |
|---|---|---|---|
| `dynamicFee` | false | false | `beforeInitialize` refuses a dynamic-fee key (`DynamicFeeNotSupported`, `src/Access0x1V4Hook.sol`); `beforeSwap` returns fee override 0 |
| `upgradeable` | false | false | No proxy, no owner, no setter for code. The five libraries (Compass, Intents, CoW, Limits, Plugins) are linked at compile time and run by DELEGATECALL; the review's own rule counts that as not upgradeable |
| `requiresCustomSwapData` | false | false | Empty hook data swaps normally on both. In CoW mode a wait is asked for by exactly 96 bytes; any other length is an ordinary swap (`Access0x1CoW.onSwap`, `WAIT_DATA_LENGTH`) |
| `vanillaSwap` | false | false | At the first swap of a block `beforeSwap` may re-centre the hook's range on Chainlink's price (a self-call in try/catch, so the swap never fails because of it). In the routed mode `afterSwap` fills the limit orders the swap's price has passed, by a self-call with a fixed 1,500,000 gas (`Access0x1Limits.FILL_GAS`): a fill that fails leaves the swap whole (`FillSkipped`), and a swap that crosses orders with too little gas left for that call reverts `FillOutOfGas`. A gas limit from the node's `eth_estimateGas` fills (measured 2026-11-05: 1,904,598 estimated, 353,469 used); one sized from the gas a simulation used does not In CoW mode `beforeSwap` also matches waiting orders and returns a delta |
| `swapAccess` | none | none | Anyone may swap. The credential gate in `beforeAddLiquidity` applies to outside liquidity only, never to swaps |

The 14 flag bits: routed `0x28C0` (beforeInitialize, beforeAddLiquidity, beforeSwap, afterSwap); CoW `0x2888`
(beforeInitialize, beforeAddLiquidity, beforeSwap, beforeSwapReturnDelta). `deploy.sh read` checks both against `getHookPermissions()`.

## After the listing: the route check

1. Ask Uniswap's Trading API for an exact-input quote of a small ETH → USDC swap on Unichain (130) and check that the
   route names the pool on the routed hook (its pool id is the one `safe-curator.sh open` printed: `opened pool
   0x…`). The quote is a read, no
   signature; the API key is read from where it is kept, never written into a file or a command line.
2. After the routing allowlist answers for the CoW hook: the same quote, now expecting the CoW pool.
3. Record each answer (route, pool id, amount out) under the chain's row in the README, with the date.
