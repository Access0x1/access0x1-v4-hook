# Security

Every review of this code is in-house: cold reads by readers who had not seen the code or the earlier reads. The four of 2026-11-27, what each found and where it was fixed, are in `docs/PROOF.md` ("The four cold reads"); the last found no high and no medium. The fixed build in `src/` is deployed on Ethereum since 2026-11-28 (hook `0xBd5A8F88C5e55A84b030c4D14EA21DF4Da1CA8C8`, from `deployments/1.mandate.json`); its pool and first deposit follow about a day later, and World ID's payback and the draw are not set up yet on that kit. It replaced the first Ethereum deployment of 2026-11-24, the build the first of those reads faulted. The Unichain Sepolia test network runs the fixed build's test kit since 2026-11-28 (from `77950e1`, `deployments/1301.mandate.json`); it replaced the earlier test deployment there at a new address, because a deployed contract cannot be changed. Every address is in `docs/ON-CHAIN.md`. Report a problem privately to the repository's owner before saying it in public.

## The auditor's seven questions (Trail of Bits, "Building secure Uniswap v4 hooks")

| Question | Answer | Where |
|---|---|---|
| 1. Can a callback be called directly? | No. Every callback and `unlockCallback` accept only the PoolManager (`onlyPoolManager`). Every verb checks who may act: the curator for `open`, the holder for `exit` and transfers, the curator's signature for `steer`, the order's or wait's owner for `cancel`, `take`, `takeBack`. | `src/Mandate.sol`; `test_beforeInitialize_calledByAStranger_reverts`, `test_unlockCallback_byAStranger_reverts`, `test/Mandate.transfer.t.sol` |
| 2. Can logic run through a pool the hook did not make? | No. `beforeInitialize` always reverts, so a pool exists on this hook only if `open` started it, at Chainlink's price. Every verb re-derives the pool id from the key and refuses an unknown one (`UnknownPool`). | `Opening.open`; `test_initialize_straightOnThePoolManager_reverts`, `test_join_aPoolThatWasNeverOpened_reverts` |
| 3. Does the accounting match the balances? | Money is in labelled buckets: the range, idle claims (per pool, in the book), limit-order buckets, waiting swaps, and the curator's unreleased fee shares. The books never claim more than the hook holds; a gift is nobody's. Shares round against whoever acts. | invariants in `test/Mandate.invariant.t.sol`; the round-trip and split-exit fuzz tests in `test/Mandate.exit.t.sol` |
| 4. Is each piece of logic in the right callback? | Before the swap: the rule's move of the range, the fee, the match against waiting swaps (they need the state before it). After the swap: limit orders the price crossed (they need the result). Fees are collected on every join, exit, settle and move. | `Swapping.beforeSwap`, `Swapping.afterSwap`, `Range.collect` |
| 5. Do the address bits match the code? | The mask is `0x28C8`; the constructor refuses any other address; the return-delta bit is set and is used by waiting swaps only. No remove-liquidity bit. | `test/Mandate.address.t.sol` (each of the 14 bits flipped once); `script/Deploy.s.sol` checks the bits again |
| 6. Can a hook failure block a pool action? | A swap: no. The rule's move, the match and the order fills each run in a try and log the reason. An exit: no. It needs no price, and SETTLE UP inside it runs in a try. What needs a price fails closed: `open`, `join`, `settle`, range moves. | `test_rule_withAStalePrice...`, `test_exit_whenSettleUpItselfReverts_works_andSaysSo`, `test_exit_withADeadOrGasBurningSource_works`, invariant `everyHolderCanLeave_withAnyPrice` |
| 7. Can state change in the middle of a callback sequence? | One action of the hook at a time (a transient lock on every verb); the value view refuses during an action; the only state carried from `beforeSwap` to `afterSwap` is the tick before the swap, transient and keyed by the pool. | `guarded` in `src/Mandate.sol`; `test/Mandate.guard.t.sol` |

## Who controls what

| Who | Can | Cannot |
|---|---|---|
| Nobody | | pause, upgrade, change a pool's settings, stop an exit |
| A pool's curator | open the pool, sign a width inside the pool's bounds (the hook places the range), earn the capped, vested fee | choose where the range sits, touch shares, exits, swaps, the bounds, the fee cap, the price source |
| The price source's owner | add a coin's Chainlink feed with its own age limit, after a public wait | change or remove a feed or loosen its limit, move money, touch a pool |
| Anyone | join, swap, settle, send a signed width, place orders, park, poke a relay | |
| A float's agent (`AgentFloat`, Robinhood Chain) | pay the owner's named payees, buy and sell the owner's allowed coins, join and leave the owner's allowed pools, each within the owner's caps (a period cap and a short burst window for payments), slip, buffer and expiry | hold any coin or share, pay itself, raise a cap, add a payee or coin, act after `close` or expiry |

## Tokens

Supported: plain ERC-20s. Refused: a token that keeps a fee on transfer (`ShortPayment`, `ShortArrival`). Not supported: rebasing tokens. Native ETH (`address(0)`, always currency0) is supported since 2026-11-17: `join`, `place`, `placeFor` and `park` are payable and spend only the ETH that call sent (the hook notes its balance less `msg.value` before the action and refuses with `ShortPayment` if it ends below that), and the rest goes back to the caller by `call` (`src/Mandate.sol`, `test/Mandate.native.t.sol`). A token that calls back meets the lock. A token that can freeze the hook's or the PoolManager's address, or that its issuer can pause, blocks every exit that would pay any of that token while it lasts, the other token with it (an exit pays both in one call; `test/Stock.paused.t.sol` shows it): a stated limit.

## Known limits and open findings

See `FIXES.md` for every dated reading and review finding. Open today: the parts added after the 175-test core have focused tests only, apart from the sabotage mutations listed in `script/sabotage.sh`; the price relay and the CCIP mirror compile against Chainlink's own interfaces but were never run against a live forwarder or router; dust waits can delay a waiting-swap queue (each owner's share of a limit-order bucket's fees is counted per owner since 2026-11-17, `FIXES.md`); no fork test against a real forwarder or router. What the fixed build takes for granted, per function, is in `ASSUMPTIONS.md`.
