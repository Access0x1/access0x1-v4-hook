# Listing Access0x1V4Hook with Uniswap

Two filings, both made by the owner after the Unichain mainnet send, from `deployments/130.json`. Nothing here is
filed by a script. Read 2026-11-05 from github.com/Uniswap/hooklist. The source is now one hook, one address, so each
filing is made once; the Unichain Sepolia records in the repository are of the earlier two-hook kit, and a mainnet
record does not exist yet.

1. **The hooklist** ("Submit a Hook" issue, github.com/Uniswap/hooklist/issues/new/choose), once: the hook (`hook`,
   whose address's low 14 bits are `0x28C8`). The issue opens a review that reads the flag bits from the address and the
   verified source from the Etherscan V2 API (chain 130). A hook whose source Etherscan does not hold is labelled
   `unverified` and stops: run `script/deploy.sh unichain … verify` first and see every contract verified on Etherscan,
   not Sourcify alone.
2. **Uniswap's routing allowlist** (share.hsforms.com/15fMHwt6NTzuKuQdxw6nHwws8pgg), once, for the hook. Its
   `beforeSwapReturnDelta` bit is set, and Uniswap's routing sends swaps to a returns-delta hook only once it is
   allowlisted, for the pools of either mode: until it is, a swap reaches this hook's pools only by naming the pool.
   Being on the hooklist does not allowlist a hook.

## The issue form

| Field | Value |
|---|---|
| Chain | Unichain (130) |
| Hook address | `hook` in `deployments/130.json` |
| Name | Access0x1V4Hook |
| Description | Curated liquidity: many LPs hold ERC-6909 shares of one range the hook owns, re-centred on Chainlink's price within hard bounds; a curator Safe steers it by signed intents; an LP's exit is never blocked. Each pool chooses its mode when it opens: a routed pool holds one-tick limit orders as liquidity in the pool, filled in afterSwap once the price has passed them, and never returns a delta; a CoW pool lets a swap wait (96 bytes of hook data) and fills a later swap the other way from it at the pool's price for half the LP fee, donated to the range. A swap with no hook data trades as usual in both. |
| Deployer | the sender of `deploy.sh send` (`0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73`) |
| Audit URL | none (optional) |

## What the review should find, and where in the source

The review classifies five properties. Our reading of each, so a wrong label can be challenged with a line number:

| Property | Value | Why (source at the deployed commit) |
|---|---|---|
| `dynamicFee` | false | `beforeInitialize` refuses a dynamic-fee key (`DynamicFeeNotSupported`, `src/Access0x1V4Hook.sol`); `beforeSwap` returns fee override 0 |
| `upgradeable` | false | No proxy, no owner, no setter for code. The six libraries (Compass, Intents, Modes, Plugins, and under Modes the CoW and Limits libraries) are linked at compile time and run by DELEGATECALL; the review's own rule counts that as not upgradeable (`test/NoUpgrade.t.sol` reads the delegation from the code) |
| `requiresCustomSwapData` | false | Empty hook data swaps normally in both modes. On a CoW pool a wait is asked for by exactly 96 bytes; any other length is an ordinary swap (`Access0x1CoW`, `WAIT_DATA_LENGTH`); a routed pool ignores hook data |
| `vanillaSwap` | false | At the first swap of a block `beforeSwap` may re-centre the hook's range on Chainlink's price (a self-call in try/catch, so the swap never fails because of it). On a routed pool `afterSwap` fills the limit orders the swap's price has passed, by a self-call with a fixed 1,500,000 gas (`Access0x1Limits.FILL_GAS`): a fill that fails leaves the swap whole (`FillSkipped`), and a swap that crosses orders with too little gas left for that call reverts `FillOutOfGas`. A gas limit from the node's `eth_estimateGas` fills (measured 2026-11-05: 1,904,598 estimated, 353,469 used); one sized from the gas a simulation used does not. On a CoW pool `beforeSwap` also matches waiting orders and returns a delta |
| `swapAccess` | none | Anyone may swap. The credential gate in `beforeAddLiquidity` applies to outside liquidity only, never to swaps |

The 14 flag bits: `0x28C8` (beforeInitialize, beforeAddLiquidity, beforeSwap, afterSwap, beforeSwapReturnDelta).
`deploy.sh read` checks it against `getHookPermissions()`.

## After the listing: the route check

1. Ask Uniswap's Trading API for an exact-input quote of a small ETH → USDC swap on Unichain (130) and check that the
   route names the routed pool on the hook (its pool id is the one `safe-curator.sh open` printed: `opened pool
   0x…`). The quote is a read, no
   signature; the API key is read from where it is kept, never written into a file or a command line.
2. After the routing allowlist answers for the hook: the same quote for the CoW pool, which Uniswap's routing reaches only once the hook is allowlisted.
3. Record each answer (route, pool id, amount out) under the chain's row in the README, with the date.
