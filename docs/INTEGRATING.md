# Using Mandate from an app

For any app, the owner's or a stranger's. Nothing is deployed yet, so every address below is an environment variable: `HOOK`, `POOL_MANAGER`, `SOURCE`, `TOKEN0`, `TOKEN1`, `DOOR`, `RPC_URL`. There is no allowlist and no key of ours: every verb is a plain call to the hook.

A pool is named by its key: `(currency0, currency1, fee, tickSpacing, hooks)` with `currency0 < currency1` and `hooks = HOOK`. The examples write it as `$KEY`, e.g. `"($TOKEN0,$TOKEN1,3000,60,$HOOK)"`. A pool's share id is its pool id as a number.

## Who may call what

| Verb | Function | Caller | Needs a live Chainlink price |
|---|---|---|---|
| OPEN | `open(key, settings, width)` | the curator named in `settings` | yes |
| JOIN | `join(key, shares, max0, max1, to, deadline)` | anyone; in a gated pool the holder `to` must be let in; refused (`PoolPriceOff`) while the pool's price is more than `offsetMax` ticks from Chainlink's | yes |
| ADMIT | `admit(key, account, proof)` | anyone, with a Merkle proof for `account` (LIST pools) | no |
| RUN ORDER | `runOrder(order, signature)`, `cancelOrders()` | anyone, with the holder's signature; each holder cancels their own | yes, to run |
| CLAIM SHARE | `claimShare(key)` | a recipient of the pool's swap-fee share | no |
| LEAVE | `exit(key, shares, min0, min1, to, deadline)` | the holder of the shares | no |
| SWITCH | `switchPool(from, to, sharesOut, sharesIn, min0, min1, deadline)` | the holder | yes, for the pool joined |
| SETTLE UP | `settle(key)` | anyone | yes |
| STEER | `steer(key, lower, upper, sender, deadline, signature)` | anyone if the signed `sender` is zero, else only that sender | yes |
| TRANSFER | `transfer`, `transferFrom`, `approve`, `setOperator` | the holder, an operator, or within an allowance | no |
| Limit orders | `place(key, tick, zeroForOne, liquidity)`, `cancel(key, tick, zeroForOne)`, `take(key, tick, zeroForOne, epoch)` | anyone places; the owner cancels and takes | no |
| Waiting swaps | `park(key, zeroForOne, amountIn)`, `takeBack(key, number)` | anyone parks; the owner takes back | only to be matched |
| SWAP | through any Uniswap v4 router, no hook data | anyone | no |

## One example per verb

Each is the call an app makes. `cast send` needs a signer (`--account <keystore-name>`); these are shapes to adapt, not commands that were run: nothing is deployed.

**Read first.** A pool's settings, book and value ratio, and a holder's shares:
```sh
cast call $HOOK "settingsOf(bytes32)" $POOL_ID --rpc-url $RPC_URL
cast call $HOOK "bookOf(bytes32)" $POOL_ID --rpc-url $RPC_URL
cast call $HOOK "ratioOf((address,address,uint24,int24,address))(bool,uint256)" "$KEY" --rpc-url $RPC_URL
cast call $HOOK "balanceOf(address,uint256)(uint256)" $HOLDER $POOL_ID --rpc-url $RPC_URL
```
The price the hook uses is the pool's source: `cast call $SOURCE "price(address,address)(uint160,uint256)" $TOKEN0 $TOKEN1` returns the square-root price (Q64.96) and when it was set; it is live while it is not older than the pool's `maxAge`.

**OPEN** (the curator; settings are for ever). The fields, in order (`Store.Settings`): curator, feeCapBps (at most 2000), vestPeriod (at least 86400 when there is a fee), maxAge (1 to 259200), source, widthMin, widthMax, offsetMax, capacity, feeBase, feeCap, gapSlope, moveSlope (these four are zero for a fixed-fee pool), flow, receipts, payeeRegistry, windowStart, windowEnd, router, standing, shareBps, registry, plugin, gate, gateRoot, gateVerifier. The example is an open pool with every optional part off.
```sh
cast send $HOOK "open((address,address,uint24,int24,address),(address,uint16,uint32,uint32,address,int24,int24,int24,uint128,uint24,uint24,uint24,uint24,uint8,uint8,address,uint40,uint40,address,uint8,uint16,address,address,uint8,bytes32,address),int24)" \
  "$KEY" "($CURATOR,2000,2592000,3600,$SOURCE,600,6000,120,1000000000000000000000000000000,0,0,0,0,0,0,0x0000000000000000000000000000000000000000,0,0,0x0000000000000000000000000000000000000000,0,0,0x0000000000000000000000000000000000000000,0x0000000000000000000000000000000000000000,0,0x0000000000000000000000000000000000000000000000000000000000000000,0x0000000000000000000000000000000000000000)" 1200
```
**A gate** (fixed at OPEN): `gate` 1 with a non-zero `gateRoot` and no verifier is a LIST; `gate` 2 with a `gateVerifier` that has code and no root is a VERIFIER; `gate` 0 needs both empty; anything else is refused `BadGate`. A LIST leaf is `keccak256(bytes.concat(keccak256(abi.encode(account))))` and pairs are hashed sorted (OpenZeppelin `MerkleProof`); a proof with a zero element is refused `BadProof`, so pad an odd level by repeating a node, never with zero. Anyone sends the proof once: `cast send $HOOK "admit((address,address,uint24,int24,address),address,bytes32[])" "$KEY" $ACCOUNT "[$NODE1,$NODE2]"`, read back with `admittedOf(bytes32,address)`. A VERIFIER is asked `allowed(address)` on every JOIN with 30,000 gas, and only the exact word 1 is a yes. The gate asks about the holder `to`, not the payer. A gated pool refuses liquidity added from outside the hook (`OutsideLiquidity`); leaving, orders, waits and share transfers are never gated.
`script/NftxPair.s.sol` is the same call as a script, with every value from the environment.

**JOIN** (approve the hook for both tokens first; the first deposit must be more than 1,000 shares):
```sh
cast send $HOOK "join((address,address,uint24,int24,address),uint256,uint256,uint256,address,uint256)" "$KEY" $SHARES $MAX0 $MAX1 $ME $DEADLINE
```
Through the helper, which pulls the tokens, joins and returns the rest (approve `$DOOR` for the tokens instead):
```sh
cast send $DOOR "join((address,address,uint24,int24,address),uint256,uint256,uint256,uint256)" "$KEY" $SHARES $MAX0 $MAX1 $DEADLINE
```

**LEAVE** (always open; no price needed):
```sh
cast send $HOOK "exit((address,address,uint24,int24,address),uint256,uint256,uint256,address,uint256)" "$KEY" $SHARES 0 0 $ME $DEADLINE
```
The stock helper `StockDoor` has no exit: shares joined through it are the holder's, and the holder leaves with `exit` on the hook itself (an exit through a helper would move the holder's shares, which cancels their standing orders).

**SWITCH** (same pair, both pools on this hook): `switchPool(fromKey, toKey, sharesOut, sharesIn, min0, min1, deadline)`. `min0`/`min1` bind what leaving the first pool must give, as `exit` does. It reverts `Slippage` when the exit gives less than that or does not cover the join.

**SETTLE UP:** `cast send $HOOK "settle((address,address,uint24,int24,address))" "$KEY"`.

**STEER:** the curator signs the EIP-712 message `Range(bytes32 pool,int24 lower,int24 upper,address sender,uint256 nonce,uint256 deadline)` under the domain `(name "Mandate", version "1", chainId, verifyingContract = HOOK)`, with `nonce` = the pool's `bookOf(...).nonce`. `sender` = the zero address lets anyone send it; any other address lets only that one send it (`NotSender` otherwise), so a range cannot be copied out of the mempool and sent first. The sender calls `steer(key, lower, upper, sender, deadline, signature)`.

**TRANSFER:** `cast send $HOOK "transfer(address,uint256,uint256)" $TO $POOL_ID $AMOUNT`.

**Limit order:** `place(key, tick, zeroForOne, liquidity)` with `tick` on the grid and on the far side of the price; the `OrderPlaced` event gives the `epoch` that `take` needs after `OrderFilled`.

**Waiting swap:** `park(key, zeroForOne, amountIn)` returns the wait's number (also in the `Waiting` event); `takeBack(key, number)` any time.

**SWAP:** an ordinary v4 swap through any router with the pool's key and empty hook data.

## Attribution with a builder code

A builder code attributes a transaction to an app. It is a public identifier, set in the app's environment or config (`BUILDER_CODE`; this project's own is `bc_5f824aso`, registered on the Base Dashboard as "Mandate"; a payout address for it is not set yet), never in a contract. It travels as an ERC-8021 data suffix appended to the END of the transaction's calldata:

```
data = calldata + codes (ASCII, several joined by commas) + length of codes (1 byte) + 0x00 + 0x80218021802180218021802180218021
```

The hook does not read it and needs no change: `test/Attribution.t.sol` shows a JOIN with the suffix does exactly what the same JOIN does without it. An indexer finds it by the last 16 bytes.

- In TypeScript: `appendSuffix(calldata, [code])` from `sdk/attribution.ts` (no dependencies; `decodeSuffix` reads one back).
- In a shell: `cast send "$HOOK" "$(cast calldata '<signature>' <arguments>)$(script/suffix.sh)"` with `BUILDER_CODE` set.
- In a wallet that supports ERC-5792, pass the suffix as the data-suffix capability (as Base's documentation describes; not tried here).
- For an ERC-4337 smart account the draft says the suffix goes on `userOp.callData`, not on the outer transaction.

What is and is not verified: the layout was written from the ERC-8021 draft text (ethereum/ERCs pull request 1209, commit 457532f, not merged when read on 2026-11-16), and its own example reproduces byte for byte in the test. No transaction with a suffix was sent to any chain, so no indexer or registry has confirmed an attribution. Only Schema 0 (the chain's canonical registry) is built. Where rewards for a code are paid is set by the code's owner in the Base dashboard, outside this repository.

## Events an app listens to

`PoolOpened`, `Joined`, `Exited`, `Switched`, `FeesCollected`, `CuratorFee`, `Vested`, `Clawback`, `Moved`, `RecentreSkipped`, `OrderPlaced`, `OrderFilled`, `OrderTaken`, `OrderCancelled`, `Waiting`, `HookSwap`, `TakenBack`, `Admitted`, and the share ledger's `Transfer`, `Approval`, `OperatorSet`. All are declared in `src/interfaces/IMandate.sol`; use that interface's ABI to decode them.

## Join with one token

`StockDoor.joinOne(key, payIn0, amountIn, minShares, deadline)` returns `(shares, back0, back1)`. Approve the door for the one token. The door swaps the part the pool's mix needs through the pool, joins for the caller and sends the rest back in kind; the shares are the caller's. Name `minShares` from a quote you trust (for example a dry call of `joinOne` at the current block, less your tolerance). Refused: a stale price (`NoPrice`), a pool price further than offsetMax from Chainlink, before or after the door's own swap (`PoolPriceOff`), fewer shares than named (`TooFewShares`), an empty pool (`Empty`), a native-ETH pool (`NotForNative`), a token that keeps a fee on transfer (`ShortArrival`).
