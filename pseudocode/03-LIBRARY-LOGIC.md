# 03. The earlier hooks as library logic (PRIVATE)

Source: `~/Desktop/boomerang-hook` (seven hooks and four contracts; ReverseV4Hook is the main one; Boomerang is live on
mainnet at one address on Ethereum, Base, Unichain and Arc; the ReverseV4 family is live on Base). Read on 2026-11-12
from its README and file list; the function bodies were NOT re-read, so every "how" below is a plan to check
against that code, not a claim about it.

STATUS 2026-11-13: three of the pieces below are BUILT as libraries in the singleton repo (`Access0x1/access0x1-singleton-hook`, `src/libraries/`), each with
tests, each broken once on purpose and caught: `FeeCurve`, `FeeShare` and `Gate`. The pseudocode below is the SHAPE THAT WAS BUILT (the earlier sketch
had a `floor` and tick arguments that the built version does not use). The rest is still a plan.

## The idea
A hook is one address with one set of callbacks. The earlier hooks each did one job well, but each needed its own address
(and some needed callbacks that block routing or exits). A LIBRARY carries the job's logic and no callbacks. Our one
hook then calls the library at the right moment inside callbacks it already has. The earlier hooks stay as they are on
chain (immutable); we reuse their ideas, not their addresses.

## Two rules the earlier work already taught us
1. UPDATED 2026-11-12 (owner): Uniswap's automatic routing is NOT a design constraint any more; we build the best hook
   and request Uniswap's routing allowlist (target Tuesday Nov 17). A returns-delta bit is therefore allowed, and the toxic
   tax of ReverseV4Hook (a return delta) is back on the table as a SHOULD, to be judged on whether it is good for LPs and
   swappers, not on routability. Each added bit still costs something else, so add only what earns its place: the
   no-remove-callback rule stays (it is the exit guarantee, CROPS, and what Arrakis's module needs).
2. Arrakis's module refuses any pool whose hook has after-add, before-remove or after-remove callbacks. Boomerang's mask
   (0x0503) uses add/remove-after callbacks, so its logic must be re-done INSIDE the hook's own fee collection, with no
   new callbacks.

## The map
| Earlier piece | What it did (from its README) | Becomes | Where it is called | Why it makes us unique |
|---|---|---|---|---|
| ReverseV4Hook fee engine (`ReverseFeeCalculator`, `ReverseFeeEngine`) | an LP fee that follows the market: low when calm and near a reference price, higher where LPs carry the risk, capped by the swapper | `FeeCurve` (BUILT) | `beforeSwap`, returned as the LP-fee override | a fee tied to the gap between the pool and CHAINLINK's price, on a curated range: nobody pairs these |
| Boomerang (`BoomerangHook`) | a fixed share of LP fees, never principal, to a treasury | `FeeShare` (BUILT) | inside the hook's own `collect` (it is the only LP, so it sees every fee) | the app fee share and the treasury share with no new callback |
| IdleReturn (`IdleReturnHook`) | a treasury's idle liquidity placed for one swap and taken back | `IdleWork` | around a swap: place before, take back after | our hook holds idle claims between moves: this puts them to work for providers. TO DECIDE (risk, gas) |
| TakeProfit (`TakeProfitHook`) | take-profit orders filled in `afterSwap` | already `Orders` (Limits, after Cyfrin's LimitOrder) | `afterSwap` | compare for tests only |
| Points (`Points`, `PointsBase`) | ERC-1155 points per swap | a PLUG-IN, not a library | `onDeposit`, `onTransfer` | points with no hook address |
| LpPoints | points for LP positions through PositionManager's subscriber interface | a plug-in | same | |
| Businesses (`BusinessList`) | one Merkle root a hook can check a payment against | `Gate` (Merkle kind) (BUILT) | `beforeAddLiquidity`, `openPool` | a pool restricted to a list, fixed at open, never an exit gate |
| ColmadoHook, RebatoHook, QuantLHook | a lower fee for holders of a credential; a lower fee in a promotion window; a higher fee at the weekend | `FeeInputs` (to build) | `beforeSwap`, choosing the base of `FeeCurve` (M15) | one pool can price by who swaps and when, with the cap above all of it |
| ClickReservHook, HemiAIHook, Access0x1ReceiptHook | one receipt for a swap that names a payee and an order | `Receipts` (to build) | `afterSwap` (M16) | a payment reference on chain with no router and no second contract |
| Aggregator hook (0x2888) | a v4 pool with no liquidity that fills exact-input swaps from Aerodrome | `Orders` fallback fill | CoW mode when no opposite swap waits | a waiting swap could be filled from outside instead of waiting. COULD |
| Cycle (VRF draw), Index | a prize draw in points; a backed index token | not used | | out of scope; the draw has a regulated side |

## Pseudocode: the three that matter (the built shapes)
```
library FeeCurve {
    struct Curve { base, cap, gapSlope, volSlope }       // base: the fee when calm and on the reference; cap: the most a swap can ever pay
                                                         // gapSlope: pips added per TICK of gap; volSlope: pips added per unit of volatility
    function validate(curve) pure { require curve.base <= curve.cap and curve.cap <= HOOK_MAX_SWAP_FEE }
    // HOOK_MAX_SWAP_FEE is a constant of the hook, default 10,000 pips (1%), never the v4 maximum (100%): Uniswap's routing review names unbounded fees first
    // and wants an immutable cap at a reasonable low amount (call 2026-11-13; 06 row 18).
    // the pool's LP fee for ONE swap. Pure: the same inputs give the same fee. Gap and volatility are clamped first so nothing can overflow.
    function lpFee(curve, gapTicks, volatility) pure returns (fee) {
        fee = curve.base + gapTicks * curve.gapSlope + volatility * curve.volSlope
        return min(fee, curve.cap)
    }
    function asOverride(fee) pure { return fee | OVERRIDE_FEE_FLAG }   // how beforeSwap hands it back to the PoolManager
}
// the gap is in ticks: about 100 ticks is a 1% price gap. The hook computes the gap between the pool's tick and Chainlink's tick. Nothing a swapper
// sends can lower this fee.
```
```
library FeeShare {
    // takes `bps` of an amount for one recipient; the rest stays. Rounds DOWN, so a recipient never takes more than its part. Never principal.
    function split(amount, bps) pure returns (share, rest)             { require bps <= 10000 ; share = floor(amount * bps / 10000) ; rest = amount - share }
    function split2(amount0, amount1, bps) pure                          // the same for two tokens at once
    function splitMany(amount, bpsList) pure returns (shares, rest)      { require sum(bpsList) <= 10000 }
    function checkWithinCap(bpsList, capBps) pure                        // reverts if the shares together exceed the cap
}
// the recipients are named in the pool's rules at open and cannot change. The app share, a treasury share and the curator fee are separate recipients;
// checkWithinCap keeps them together inside the cap.
```
```
library Gate {
    kinds: NONE | WORLD | MERKLE                         // (close-only is a separate flag on a pool's bounds, not a gate kind)
    struct Config { kind, registry, credentialId, root }
    function validate(config) pure { WORLD needs a registry ; MERKLE needs a root }
    function admit(config, who, proof) view {
        if kind == WORLD:   ask registry.hasValidCredential(who, credentialId) inside try/catch; a registry that reverts counts as NOT credentialed
        if kind == MERKLE:  require proof shows leaf(who) under root          // leaf = hash of hash of the address, so a leaf cannot pass for a node
    }
    // applies to deposits and opening ONLY. withdraw, migrate and checkpoint never call Gate.
}
```

## What must be checked before any of this is built
1. Read the earlier function bodies (not just the README) and list what each really does.
2. Is a dynamic-fee pool routed by Uniswap's router when the hook sets the fee override in `beforeSwap` and returns no
   delta? (Our current hook refuses dynamic-fee pools; a pool flag would change that.) VERIFY on a fork. What the hooklist review will make of it: file 15, part F.
3. Does `FeeCurve` make a swap worse for a customer? A fee that rises when the pool is off Chainlink's price also
   charges the arbitrageur who fixes it: test who pays, and show the swapper's cost against a plain pool.
4. Do FeeShare and the curator fee together stay under the cap in every sequence? Fuzz it.
5. Size: each library has its own 24 KB; link order and gas cost are measured, not assumed.
6. HOOK_MAX_SWAP_FEE: a cap above it never validates, and the fee is never above it for any inputs (fuzz); raise the constant on purpose and the bound test goes red (06 row 18).
