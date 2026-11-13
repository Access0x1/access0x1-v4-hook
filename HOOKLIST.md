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
| Description | Curated liquidity: LPs hold ERC-6909 shares of one range the hook owns; it is re-centred on Chainlink's price within hard bounds and steered by a curator's signed intents (an EOA, or a contract through ERC-1271). Each pool picks a mode when it opens: routed (one-tick limit orders filled in afterSwap) or CoW (a swap can wait, 96 bytes of hook data, and a later opposite swap fills it). A swap with no hook data trades as usual. |
| Deployer | the sender of `deploy.sh send` (`0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73`) |
| Audit URL | none (optional) |

## Before filing: what the registry's review rejects (read from Uniswap/hooklist, 2026-11-13) and what ReservHook taught us

The form needs only the chain and the address; name, description, deployer and audit URL are optional ("Claude will generate a summary if not provided").
The review (`.claude/prompts/review-hook.md`) checks every TECHNICAL claim in a description against the verified Solidity, allows deployment context
(which project, pool or launch), and rejects audit claims, safety guarantees and marketing words not present in the source. A name may not carry words like
"Official", "Verified", "Audited", "Safe" or "Trusted".

- ReservHook (Base, issue 10650, filed 2026-11-01) lost two rounds. Our text said a "2-of-3 Safe" owns it: nothing in the source says so, so the registry threw our
  description away and wrote its own. That text, and ours before it, gave the ETH split as 20% businesses / 20% draw / 60% donated; the contract gives 20% / 16% /
  64% (the draw is 20% of the 80% that remains after the businesses' 20%, `_routeEth`). The reviewer recomputed it from the code and required the fix.
  The numbers had been right in the code and the test the whole time; the prose was typed from memory, and a README written before the business share was added still
  said 80 / 20.
- So: (1) no governance claim in the form (a Safe, a threshold, a timelock): the proof is the on-chain owner address and `getThreshold()`, linked from the README;
  (2) no percentage in the form unless it is recomputed from the constants that day and names its base; (3) no audit, safety or "never" wording: say what the code
  does; (4) the contract is verified on Etherscan BEFORE filing (an unverified hook is labelled and stops); (5) lowercase address; (6) the deployer field is public
  and permanent.
- `python3 script/check-hooklist.py` fails on those words and on a description over 450 characters (our own cap, not the registry's), warns on every percentage, and
  `--self-test` proves it fails on ReservHook's two rejected texts and passes on the one above. Run it before filing.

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
