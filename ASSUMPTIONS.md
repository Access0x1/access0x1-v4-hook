# Assumptions, per function

What each external function takes for granted. If one of these is false, the function's promise may not hold.

| Function | Assumes |
|---|---|
| every function | The PoolManager is Uniswap v4's and behaves as v4-core at the pinned commit. Tokens are plain ERC-20s: no fee on transfer (refused when seen), no rebasing, no freezing of the hook or the PoolManager. |
| `open` | The approved-sources contract given at deployment is honest about which source is approved. The source's price is Chainlink's. The curator chose sane bounds for the pair: the hook checks their shape, not their wisdom. |
| `join` | Chainlink's price, not older than the pool's `maxAge`, is close to the market. The caller's maximums are their real limits: the pool's own price decides the mix of tokens paid. |
| `exit` | Nothing about the price. The receiver can receive the tokens. Enough gas for the whole call. |
| `settle` | Chainlink's price is live. The ratio counts the range at Chainlink's price, so a pool whose own price is away from it is valued as if arbitrage had already happened. |
| `steer` (signed) | The curator's key, or the contract behind ERC-1271, is not compromised. The chain id does not change between signing and sending (the domain is rebuilt at call time). |
| the rule (in `beforeSwap`) | Someone swaps: the rule runs only inside a swap. The pool's own price is within the offset limit of Chainlink's when it runs; otherwise it waits. |
| the fee curve | A changing-fee pool's fee is set by override on every swap, so the pool's stored fee does not matter. Chainlink's tick moves between swaps of different blocks; a swapper who waits a block after a move pays no move term. |
| `place`, `cancel`, `take` | A limit order is filled only if a swap carries the price across its whole tick-spacing and within 32 spacings of where the swap started; otherwise it stays, cancellable. |
| `park`, `takeBack` | Chainlink's price is close to the market: a wait is filled at it, before its expiry if it named one, and, if it named a limit, only while Chainlink's price is at or above the limit when selling token0, at or below it when selling token1; and only a swap for which that is no worse than the pool (Chainlink's price less half the fee against the pool's price less the whole fee) and within the swap's own price limit (fix round D4, 2026-11-27). A wait with a limit must name an expiry within 30 days (`Waits.MAX_LIMIT_LIFE`). |
| `switchPool` | Both pools are on this hook and of the same pair; the exit covers the join. |
| `ChainlinkSource.addCoin` / `price` | The aggregator is a real Chainlink proxy (the owner's check, with a public wait). Both coins have USD feeds. The sequencer feed, where given, is the chain's. |
| `PriceRelay.onReport` | The forwarder address is the chain's real CRE forwarder. The metadata layout (64 bytes: workflow id at 0, name at 32, owner at 42, report id at 62) was read in `KeystoneForwarder.sol` and `KeystoneFeedsConsumer.sol` of chainlink-evm at e640e1c; "workflow id" there is the field named workflow_cid. Not run against a live forwarder. |
| `PriceMirrorSender.mirror` / `PriceMirrorReceiver.ccipReceive` | The router is the chain's real CCIP router. Compiled against Chainlink's own `Client`, `IRouterClient` and `IAny2EVMMessageReceiver` (chainlink-ccip at f560834). The extraArgs are the deployer's, built for the lane. Not run against a live router. |
| `StockDoor.join` / `exit` | The holder approved the helper for the tokens (join) and for the shares (exit). |
| `HumanCheck.isHuman` | The address book is World's and the badge contract is the issuer's: one badge per World ID per chain. A source that reverts, runs out of its 40,000 gas or answers in another shape is a "no". |
| `HumanRebate.swap` / `collect` / `cashOut` / `retire` | The human check is honest. The Safe's daily caps are what the pot can afford to pay one person: a rebate is at most a tenth of the lowest fee, so a round trip costs a swapper more than it pays back, EXCEPT a verified human who is also the pool's main provider, who earns most of that fee back as a provider; for them the rebate is a gain, held only by the daily cap. The pot's coins are plain ERC-20s or native ETH. |
| `TipJar.enter` / `close` / `claim` | Chainlink's VRF v2.5 coordinator answers honestly, and within 3 days or the day expires with no winner. The Safe keeps the subscription funded with this contract as a consumer: if it does not, `close` reverts and the tips wait (nobody can take them out another way). Tips given after a day ended still go to that day's entrants while it is not closed. |
| `FloorToDollars.sell` / `quote` | The floor pool is the one the caller means: any v4 pool with flETH on exactly one side is accepted, and a hostile one can cost only its caller. flETH unwraps to ETH; what arrives is what is sold. |
| `PrivateSwap.bind` / `seal` / `run` | The issuer signs one tag per person and its key is not compromised. Whoever holds an order and its salt may run it. `block.number` moves forward: on an Arbitrum-stack chain (Robinhood Chain) it is the parent chain's block number, so "from the next block" can be about 12 seconds, never sooner than one block. |
| `script/Deploy.s.sol` | The deterministic CREATE2 deployer exists on the chain (checked) and `POOL_MANAGER` is the chain's real PoolManager (checked only for code). |
