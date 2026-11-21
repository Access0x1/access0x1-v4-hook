# Tokenized stocks on Robinhood Chain (4663)

The helpers around the hook for tokenized stocks: `StockDoor`, `StockGate`, `StockLens`, `StockShelf` and `AgentFloat`. None is deployed. The hook itself is in [`HOW-IT-WORKS.md`](HOW-IT-WORKS.md).

Not deployed. `src/helpers/StockDoor.sol` is a helper around the hook for a pool of a stock token against a dollar token: no owner, no state, and it holds nothing between calls. The hook address is its one constructor argument; no token or chain address is in the code.

```mermaid
flowchart TD
    H["a holder of a stock token and a dollar token"] -- "StockDoor.join(key, shares, max0, max1, to, deadline)" --> D["StockDoor<br/>pulls the tokens, measures what arrived<br/>(a fee-on-transfer token is refused)"]
    D -- "Mandate.join, shares to the holder" --> P["the pool's range and idle<br/>shares held by the holder"]
    D -- "what the shares did not cost" --> H
    P -- "swap fees collect into idle" --> P
    P -- "Mandate.exit, by the holder<br/>(the door has no exit): in kind, no price needed" --> H
    C{"market closed:<br/>the Chainlink price is stale"} -- "join refused: NoPrice" --> D
    C -. "leaving stays open" .-> P
    X["standing order, signed by the holder:<br/>exit at or below a Chainlink price, run by anyone (runOrder)"] -- "pays in kind, less a tip of at most 0.2%" --> H
```

What the code does today:
- `join` is asked in shares, with a maximum of each token, like the hook's own JOIN. The shares belong to the holder, never to the helper, so the holder can always leave through the hook itself.
- The door has no exit. The holder leaves with `exit` on the hook itself, paid in kind, and it works while the price is stale.
- When a stock's market is closed its feed stops updating. With `StockGate` as the pool's source, once the last print is older than the stock's print limit (at most 12 hours, set when the coin is added), JOIN, SETTLE UP, range moves, waiting-swap fills and standing orders stop (`NoPrice`), and swaps and exits carry on. With another source the pool's `maxAge` alone decides. Whether a feed carries a market-status field was not checked, and none is read.

- An exit below a price is a standing order on the hook itself (`runOrder`, kind `EXIT_BELOW`), in a pool opened with standing orders on. The holder signs it once; anyone may run it when Chainlink's price is at or below the trigger. While the market is closed and the feed is stale, the order waits (`NoPrice`): it fires on Chainlink's price only, never on the pool's own. The helper adds nothing to it.

- `joinOne(key, payIn0, amountIn, minShares, to, deadline)` takes ONE token (the stock, or the dollar). The part the pool's mix needs in the other token is found by halving over the amount (20 steps), each step priced at the pool's price AFTER that swap (with the pool's active liquidity and the LP fee in slot0), because a narrow range's mix moves with the price: priced at the price before, about 1.5% came back unused. The door swaps that part through the PoolManager like any router (the hook's own swap callbacks run), calls `settle` so the swap's fees and the curator's fee are counted, works out the shares its two balances buy (less a pad of two wei and one unit of liquidity per token, and one part in a million, for the hook's rounding up), joins for them to `to` (the caller on a direct call, the person when a helper routes the payment) and sends the rest back to the caller. A price pushed past offsetMax refuses it (`PoolPriceOff`), and so does a join large enough to push the price that far itself. A fee the hook sets per swap, a crossed tick and a matched wait are not in the split: what they change comes back to the caller with the rest.

## StockGate: the price and the way in, in one contract

Not deployed. `src/helpers/StockGate.sol` is the one contract Robinhood Chain needs beside the hook and the door (21,395 bytes of runtime, `python3 script/sizes.py .forge/out`). It has three jobs (the third, `swap`, is described further down):

- **The price.** A pool opened with `source` = the gate reads its price from the gate, and the gate is the hook's sources list on that chain (the hook is built naming it; it vouches only for itself). Each coin has one Chainlink USD feed. For a stock token it first reads `oraclePaused()` and `effectiveAt()` (ERC-8056), each with exactly 40,000 gas and room for one 32-byte word: a call that fails or answers less than a word reads as no answer, and a longer answer is never copied. There is no price while the issuer pauses its oracle, within `window` seconds of a multiplier change, or after a change has applied while the feed is still older than it. A feed answer more than `jumpBps` from either of the two rounds before it is no price either (an odd value printed twice is still refused; printed three times it is the new level). Each stock coin is added with a print limit of at most 12 hours: an answer older than that is no price, whatever the pool's `maxAge` (which has to be longer than the feeds' one-day heartbeat). So a closed market's last print stops pricing joins, waiting swaps and standing orders within hours, not days; swaps and exits carry on. A call left with too little gas for the reads gets no price, so the gas a caller picks cannot choose the answer (a test sweeps the gas from 20,000 to 120,000 in steps of 50 against a token that reverts when short).
- **The way in.** `enter(key, payIn0, tokenIn, amountIn, minShares, deadline)` takes any token the gate lists, native ETH included. The token goes through the one route pinned for its pair (up to three v4 pools, each hookless or on this hook, every one taking the whole amount). What arrives must be at least Chainlink's price less the band (`BelowFeed`). Then `StockDoor.joinOne` joins with it. The shares go to the person and the rest comes back to the person; the gate holds nothing after a call. The gate never sends ETH: native ETH only comes in, as the amount, and is paid to the PoolManager in the same call; a native-ETH pool and native ETH as `swap`'s token out are refused (`NotForNative`).

Its tables (`addCoin`, `addRoute`): each entry counts after a wait fixed at construction and can never be removed. A coin's feed or a pair's route can be replaced, never at once: `replaceCoin` and `replaceRoute` only queue the new entry, the one in place serves until the replacement wait has passed (the same wait, and at least one day) and anyone calls `applyCoin` or `applyRoute`. Without that, a route pinned to a thin pool, or a feed Chainlink retires, would be stuck for ever, because the hook can never name another price source. Leaving never touches it: `exit` on the hook needs no price. The deploy circle (the hook names the gate, the gate names the door, which names the hook) is broken by the deployer's nonces. The hook takes nonce `n`, the door `n + 1` and the gate `n + 2`, so the gate's address is known before the hook is built ([`INTEGRATING.md`](INTEGRATING.md)).

```mermaid
flowchart LR
    P["a person holding TSLA<br/>(or ETH, or any listed token)"] -- "StockGate.enter" --> G["StockGate"]
    G -- "the pinned route:<br/>hookless TSLA/USDG pool" --> R["USDG arrives<br/>at least Chainlink's price less the band"]
    R -- "StockDoor.joinOne, shares to the person" --> M["the Mandate USDG/NVDA pool"]
    G -- "what was not used" --> P
    M -- "Mandate.exit, no price, no gate" --> P
    G -. "price(USDG, NVDA): Chainlink + the stock token's own pause and change reads" .-> M
```

On the real chain. `test/fork/RobinhoodChain.fork.t.sol` deploys the hook, the door and the gate on a fork of Robinhood Chain (4663). It uses the real PoolManager, the real NVDA, TSLA and USDG tokens, their Chainlink feeds, and the live hookless TSLA/USDG and NVDA/USDG pools (fee 0.30%, spacing 60, each checked against its pool id). It runs only when `ROBINHOOD_RPC` is set: `ROBINHOOD_RPC=https://rpc.mainnet.chain.robinhood.com forge test --match-path test/fork/RobinhoodChain.fork.t.sol -vv`. Run on 2026-11-20 at block 119,565,986 (the suite pins the fork to the head it reads and prints it), all 14 passed. The US market was closed, so the suite replayed the last print: it sets the fork's clock back to one minute after the newest feed answer and says so (`REPLAY`); without that the stocks' prints are past their limit and the gate has no price, which one test checks on the real feed.
- NVDA and TSLA sit behind the beacon and the code recorded in the test, and each answers both reads the price guard makes inside the gas the gate gives; USDG does not answer them. If the issuer upgrades the code or renames a read, this test fails.
- The gate's NVDA price (sqrtPriceX96 6948711015578223981663683213990016) was 0.2128% from the live NVDA/USDG pool's (6941330318279265795781793803420576), a pool that had kept trading after the last print.
- A price of two stock tokens (TSLA against NVDA: four token reads and two feeds, each with its two rounds before), every account cold, cost 108,417 gas; one stock token against USDG cost 96,984. The hook gives a price read 150,000, and a call with exactly 150,000 got a price.
- A person paid 1 TSLA through the live TSLA/USDG pool and held shares of the NVDA pool; the gate and the door held nothing after. Leaving at once paid what was worth 348,836,928 against 349,995,000 paid, in USD with 6 decimals at the feeds' prices (0.3309% less: two pool fees and the price gaps).
- After a sale of 250 TSLA pushed the live route pool down, the same entry was refused (`BelowFeed`). With that check deleted from the code, this test fails.
- With the gate's code replaced by a revert and the feeds 30 days stale, the person still left and was paid.
- A holder parked 20 TSLA in a Mandate TSLA/USDG pool and four buyers' swaps of 1,000 USDG each were filled from it at Chainlink's price: the Mandate pool's price did not move, the live hookless pool was not touched, the holder sold 11.428163259474975804 TSLA and received exactly 4,000.000000 USDG against a Chainlink value of 3,999.999999, the buyers got 11.411021014585763340 TSLA and the pool's providers 0.017142244889212464 TSLA (half the 0.30% fee).
- A Mandate pool of two stocks, TSLA against NVDA with no dollar in it, opened at the gate's cross price, took a join, swapped both ways (1 TSLA bought 2.682087593941878688 NVDA against a Chainlink cross of 2.692358507513399408; 1 NVDA bought 0.370800592477159582 TSLA against 0.371421561136587665), took a one-token join, and paid its members out with the gate's code gone.
- One second past TSLA's print limit (4 hours in this suite) the gate had no price for it, though the pool would have allowed that print for two days.

`script/robinhood-create-gas.sh` asks Robinhood Chain's own node what creating the gate costs (its gas includes the L1 data). It answered 4,833,100 gas at block 119,528,533, with a stand-in door passed as a state override; without the stand-in the creation reverts, which the script checks first.

## What a holder of a lot of one stock can do, and how much one call takes

Four ways in for someone who holds a stock token and no dollars, each a different trade:

| Way | What it is | What it needs | Where it stops |
|---|---|---|---|
| `StockShelf.shelve` | A ladder of limit orders above the price, one per tick spacing, in one call. No stock is sold first. Each rung earns the pool's swap fee while the price is inside it and turns into dollars only when a swap carries the price across it, at prices inside that spacing. | No Chainlink price: it works while the market is closed. | At most 32 rungs a call. An order is one tick spacing wide. |
| `park` (a waiting sale) | The stock waits; buyers' swaps are filled from it at Chainlink's price, with no effect on the pool's price. The holder may name the worst price they accept and an expiry. Half the pool's fee on the filled part goes to the pool's providers, none to the holder. | A live price for each fill. | One swap looks at four waits. With a stale or guarded price nothing is filled. |
| `StockGate.enter` / `StockDoor.joinOne` | Shares of the pool's managed range for one token: the door swaps the part the pool's mix needs through the pool itself, then joins. | A live price, and the pool's price within `offsetMax` of Chainlink's after the door's own swap. | Measured below: about a third of the pool's value in one call. |
| `StockGate.swap` | The stock for another listed token through the pinned route. | A live price. | Measured below: what the route's pool takes inside the band. |

Measured on a fork of Robinhood Chain at block 119,527,698 (`test_fork_measured_*`, each found by halving to a thousandth of a TSLA):
- One call selling TSLA through the live hookless TSLA/USDG pool (the route `enter` and `swap` take) passes up to 119.556427001953125 TSLA; above that what arrives is under Chainlink's price less the 2% band and the call is refused (`BelowFeed`). The live pool's depth sets this, so it moves with that pool; a deeper pool can be queued as the route's replacement.
- One `joinOne` paying TSLA into a Mandate TSLA/USDG pool that held 71.373519566009763905 TSLA and 13,636.144398 USDG (worth 38,615.837570 USD at the feeds; width 1,200 ticks, `offsetMax` 120) passes up to 36.156463623046875 TSLA (12,654.581485 USD), which is 3,277 parts per 10,000 of the pool's value. Above that the door's own swap leaves the pool further than `offsetMax` from Chainlink and the hook refuses the join (`PoolPriceOff`).

## StockGate.swap

`swap(tokenIn, tokenOut, amountIn, minAmountOut, to, deadline)` sells one listed token for another through the pair's pinned route (the same routes `enter` takes) and sends what arrives to `to`. It is refused under Chainlink's price less the band (`BelowFeed`), under the caller's own minimum (`TooLittle`), and on a price that is missing, guarded or older than 90,000 seconds (`NoPrice`). A Mandate pool on the route fills the swap first from sales waiting there, at Chainlink's price. On the fork, 1 TSLA bought 349.605508 USDG against a Chainlink value of 350.012500, and the same swap was refused after a 250 TSLA sale pushed the route's pool.

## StockLens

`src/helpers/StockLens.sol` is read-only: no state, no owner. `coin(token)` shows whether the gate lists the token, its feed's last answer and its age against the coin's print limit, the issuer's oracle pause and token pause (two different switches, shown apart), and the ERC-8056 multiplier with any scheduled change and its date. `position(key, holder)` shows the two amounts an exit of the holder's shares pays at the pool's price now (equal to the hook's exit to the unit when no fees are waiting to be collected; a test compares them), and each stock amount in underlying shares (the amount times the multiplier). On the fork the lens read NVDA's multiplier as 1000775159164630595 (18 decimals; last change applied at 1788998430) and TSLA's as 1000000000000000000.

## StockShelf

`src/helpers/StockShelf.sol`: `shelve(key, zeroForOne, firstTick, rungs, amountPerRung, deadline)` pulls `rungs x amountPerRung` of the one token and places one order per tick spacing, upward from `firstTick` when selling currency0 and downward when selling currency1, each through the hook's `placeFor` with the caller as its owner. The shelf has no state and holds nothing after the call; every order is the holder's own on the hook's ledger, so only the holder cancels one (`cancel` on the hook), and the hook pays fees and proceeds to the holder. `takeAll(key, zeroForOne, ticks, epochs, owner)` asks the hook to pay the owner's filled rungs; anyone may call it. Tested: a buyer who carries the price across 3 of 10 rungs pays exactly those 3, the other 7 cannot be taken, and the 6 the price never reached come back whole (`test_aBuyerCrossingThreeOfTenRungs_paysExactlyThoseThree`). On the fork a holder of 100 TSLA and no USDG shelved ten rungs while the gate had no price, a buyer crossed three, and the holder was paid 10,628.806435 USDG against 10,501.854346 for 30 TSLA at the first rung's own price.

What a holder should know, plainly. The position is a mix of the stock token and the dollar token, not the stock alone. As the stock's price rises the range sells stock for dollars; as it falls the range buys more stock. Against simply holding, that is a loss when the price moves, and the swap fees may or may not make up for it. A standing order is a guard only once Chainlink's price is live again: a gap at the open is filled at the price then. Nothing here is a promise of earnings.

What an issuer's pause does. A token whose issuer can pause it is the one exception, and it is the token's, not the hook's: an exit pays both tokens in one call, so while such a token is paused an exit that would pay any of it reverts whole, the other token with it. Nothing is lost, the shares can still be transferred, an exit that pays none of the paused token goes through, and the exit pays in full once the pause is lifted (`test/Stock.paused.t.sol`). Robinhood Chain's stock tokens have a `paused()` switch.

## AgentFloat: an agent's money, kept by its owner

Not deployed. `src/helpers/AgentFloat.sol` (18,852 bytes of runtime, `python3 script/sizes.py .forge/out`) lets an owner give an AI agent a float: dollars the agent may move inside limits the owner set, checked on chain. Every coin and every share stays in the owner's wallet. The contract moves them from the owner to the owner (dollars to a stock and back, dollars to pool shares and back) or from the owner to a payee, and holds nothing after a call. The agent's own key holds nothing.

- `open(terms)`: the owner names the agent, the dollar token, an expiry, a period with a spend cap and a trade cap, a short burst window with its own cap (for example $10 a minute, so an agent stuck in a loop cannot spend the period's cap in seconds), a buffer of dollars that `buy` and `joinPool` must leave in the wallet, and a slip under Chainlink's price (at most 1,000 basis points). The terms never change; `close(id)` ends the agent's power at once.
- `pay(id, to, amount, ref)`: dollars from the owner to a payee the owner allowed (or to anyone, if the owner chose `anyPayee`), never to the agent itself.
- `buy` and `sell`: dollars to an allowed coin and back, through StockGate's pinned Uniswap routes, never under Chainlink's price less the owner's slip, nor under StockGate's own band.
- `joinPool` and `leavePool`: dollars into a Mandate pool of dollars and an allowed coin through the door's one-sided join, and back to dollars; only while the pool's price is within the owner's slip of Chainlink's and that price is younger than the pool's `maxAge`.
- `left`, `burstLeft` and `plan` are reads for the agent: what it may still move, and how many dollars to bring back or put away so the wallet keeps between one and two buffers.

Tested: 33 tests in `test/AgentFloat.t.sol`, one of them a fuzz test that the burst cap is never passed inside a window; 41 sabotage mutations, all red. On a fork of Robinhood Chain at block 119,593,279 an agent paid an API 5 USDG, bought TSLA with 500 USDG (1.427171210179501041 TSLA, worth 499.502787 USDG at Chainlink's prices), put 200 USDG into the NVDA pool and took it out again as 197.755437 USDG, and the float held nothing after (`test_fork_anAgentFloat_paysBuysTSLA_joinsAndLeavesTheNVDAPool_holdingNothing`).

What an owner should know. `leavePool` moves the owner's shares through this contract for one call, and the hook ends every standing order a wallet signed when shares leave it, so a float's owner should be a wallet kept for the float. The owner's own exit never goes through the float.
