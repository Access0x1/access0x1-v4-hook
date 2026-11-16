# Mandate

Hookathon project HK-UHI11-1185. One Uniswap v4 hook for curated pools, written fresh from the start of the Hookathon, from the pseudocode in [`pseudocode/`](pseudocode/).

A curator opens a pool and steers its range. Providers put money in and hold shares. Chainlink is the only price the hook trusts. The hook has no owner, no pause and no upgrade, and nothing can stop a provider from leaving.

The hook contract is thin: it answers the PoolManager and routes every rule to a library. Its address bits are `0x28C8`: `beforeInitialize`, `beforeAddLiquidity`, `beforeSwap`, `afterSwap`, `beforeSwapReturnDelta`. There is no remove-liquidity bit.

## What is built today, and what is not

| Part | State today |
|---|---|
| OPEN | Built. Settings saved once, pool started at Chainlink's price, first range inside the bounds. |
| JOIN | Built, for ERC-20 pairs. Asked in shares, with a maximum of each token. |
| SWAP, before | Built: the rule re-centres the range on the first swap of a block. The swap fee rule (base + gap + move) is NOT built: the pool's fixed fee applies. Waiting swaps (CoW) are NOT built: the returned delta is always zero. |
| SWAP, after | A stub that returns its selector. Limit orders are NOT built. |
| STEER by the rule | Built. Keeps the width, centres on Chainlink's tick, once per block. |
| STEER by a signed range | NOT built. |
| SETTLE UP | Built: clawback, vest, fee. The fee split list is NOT built: a released fee goes to the curator. |
| LEAVE (`exit`) | Built. Pays the slice of the range and of idle in kind. Needs no price. |
| SWITCH | NOT built. A provider can `exit` one pool and `join` another in two calls. |
| TRANSFER | Built: `transfer`, `transferFrom`, `approve`, `setOperator`. |
| Refused at OPEN for now | A pool with native ETH (`NativeNotSupported`) and a changing-fee pool (`DynamicFeeNotSupported`). |
| Not built | Gate, plug-ins, strategy registry, swap-fee share, standing orders, receipts, every helper contract, a Chainlink-backed price source (the tests use a settable stand-in behind the same interface), deployment scripts. |

Nothing is deployed. `lib/` is not in the repository: the libraries are forge-std, hookmate, openzeppelin-contracts and uniswap-hooks (which brings v4-core and v4-periphery).
