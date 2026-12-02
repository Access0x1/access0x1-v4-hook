# How the hook works

Read from the code in `src/Mandate.sol` and `src/libraries/`. The front page is [`README.md`](../README.md); the chain record is [`ON-CHAIN.md`](ON-CHAIN.md); an app's guide is [`INTEGRATING.md`](INTEGRATING.md).

## Every part, and what it does

| Part | What it does |
|---|---|
| OPEN | Built. Settings saved once, pool started at Chainlink's price, first range inside the bounds. Refuses a base fee under 50 pips (`BadCurve`), so the move gap is never 0. |
| JOIN | Built, for ERC-20 pairs and native ETH. Asked in shares, with a maximum of each token. Needs a live price and the pool within `offsetMax` ticks of it. The FIRST deposit of a pool first takes the range out, sets an empty pool to Chainlink's price by the hook's own one-unit swap (`Opening.align`; a coin that would move, such as a limit order in the way, stops it), centres the range there, and is refused unless the pool's price is then within the move gap of Chainlink's and the deposit holds at least 1,000 raw units of each coin (`MIN_HOLD`). |
| SWAP, before | Built: on the first swap of a block the rule puts the range back at the price when the price has left it (STEER by the rule, below). Built: in a changing-fee pool the fee of each swap is `min(cap, base + gap x gapSlope + move x moveSlope)`, cap at most 1%, returned as v4's LP-fee override (the third return value of `beforeSwap`; the return delta is not used for it). The move term is Chainlink's move since the pool's last swap, counted only when that swap is at most 5 blocks back (`MOVE_BLOCKS`), and once a move is seen every swap owes it for 5 blocks from the block it grew in (`moveBlock`), so a dust swap first cannot take it from the swaps behind it. The setting `flow`, fixed at OPEN, says which swaps pay the gap term: 0 every swap, 1 only those that move the pool's price away from Chainlink's, 2 only those that move it back. A fixed-fee pool keeps its fixed fee. Built: waiting swaps (`park`, `takeBack`): an exact-input swap is first filled from tokens parked the other way, at Chainlink's price, only when that price is no worse for the swapper than the pool's and inside the swap's own price limit, for half the fee, which goes to the providers; this is the returned delta, and `HookSwap` is emitted. A wait is made by a verb, not by hook data. While the pool's protocol fee for the swap's direction is on, nothing is matched and the whole swap trades in the pool and pays it; the waits wait and match again once it is off (a match never trades in the pool, so the PoolManager would take no protocol fee on it). A wait may name a limit price (the worst Chainlink price its owner accepts) and an expiry; a wait whose limit is not met keeps waiting. Waits with a limit stand in a line of their own, per pool and direction, and one swap takes four steps in all, the plain line first. So no number of limited waits delays a plain wait by a single swap. Only a wait that chose a limit can be slowed: by the plain line using the steps, and by limited waits ahead of it whose limit is not met (the one at the head of that line is moved to the back, one per swap, so with N of them ahead it waits about N swaps that reach that line). A wait of dust that has nothing to give counts as done; a swap of dust moves no one in the line. |
| SWAP, after | Built: fills the limit orders the swap carried the price across (at most 32 tick-spacings per swap; a failure is logged and never refuses the swap). Built: receipts. A pool that turned receipts on at OPEN (any payee, only a registry's credential holders, or only inside a time window; optionally through one router whose `msgSender()` is the payer) writes one `Receipt` for a swap whose hook data is `abi.encode(payee, orderRef)`, carrying the swapper's whole delta. Bad, refused or repeated data leaves `ReceiptRefused` and the swap goes through. |
| Standing orders (`runOrder`, `cancelOrders`) | Built, on a pool that turned them on at OPEN. A provider signs (EIP-712) an exit of their OWN shares when Chainlink's price is at or below (`EXIT_BELOW`) or at or above (`EXIT_ABOVE`) a trigger, with the least they accept and a tip of at most 20 basis points for whoever runs it. Anyone may run it once it is triggered. The signed message carries the provider's address, so no one else's order, however alike, can use it up. `cancelOrders`, or moving shares out, raises the provider's epoch and kills every order signed before. The provider's own `exit` never needs an order. |
| Swap-fee share (`claimShare`) | Built. A pool may set `shareBps`, at most 30% of the swap fees the range collects, for up to eight named recipients, fixed at OPEN. It is apart from the curator's fee (at most 20% of the gain). Nothing is sent inside JOIN, LEAVE, SETTLE UP or a swap: a recipient takes what it is owed with `claimShare`, so a recipient that refuses payment blocks only its own claim. |
| Plug-in | Built. A pool may name one contract, fixed at OPEN, that is told of every JOIN, LEAVE and share transfer (`onMandate`, at most 100,000 gas, its answer ignored). A plug-in that reverts or burns its gas is skipped with `PluginSkipped`; a call sent with too little gas to tell it is refused (`PluginGas`), so a notice cannot be starved. A plug-in moves no money. |
| Strategy registry | Built: `StrategyRegistry`, a list of curators with an owner whose every change waits 48 hours in public (`propose`, `cancel`, then anyone may `execute`). A pool that names a registry opens only if its curator is listed; a curator removed later makes the pool close-only (`CloseOnly` on JOIN; exits, swaps and settling go on). A registry that reverts or answers badly stops new money only. |
| Gate (who may put money in) | Built, fixed at OPEN: none; a LIST (a Merkle root; anyone sends `admit(key, account, proof)` once per account); or a VERIFIER contract asked `allowed(account)` on every JOIN with 30,000 gas, where only the exact word 1 is a yes and a revert, a burn of the gas or any other answer is a no. It asks about the account that will HOLD the shares, on JOIN and on SWITCH's join side, never about the payer, and never on leaving, orders, waits, claims or share transfers. A gated pool and a close-only pool refuse liquidity added from outside the hook (`OutsideLiquidity` in `beforeAddLiquidity`). Wrong combinations are refused at OPEN (`BadGate`). |
| Native ETH | Built: a pool may have `address(0)` (ETH) as currency0. JOIN, PLACE and PARK are payable, spend only the ETH that call sent, and return the rest by `call`. |
| Stats (URC-3) | Built: `MandateStats`, a separate contract with no owner and no state, answers `IHookStats` reads for a pool: reserves are the providers' range at the pool's price plus the pool's idle claims. Limit-order and waiting-swap escrow, which belongs to each owner, is not counted. |
| Limit orders (`place`, `cancel`, `take`) | Built, on every pool: one tick-spacing wide, on the far side of the price, in a position of their own. |
| STEER by the rule | Built, once per block, on its first swap, in a try. Due only when the pool's price is a grid step or more outside the range (the tick it looks at is Chainlink's when the pool floats, with no liquidity at its price; the pool's own otherwise). A due move keeps the width, takes the range out, and places it by what the pool holds (`Compass.place`): a pool holding both coins is first set to Chainlink's price by the hook's own one-unit swap if it floats, then moves only with its price within the move gap of Chainlink's (the base fee in pips / 50: 10 ticks at 500 pips); a pool holding one coin (the other worth under one grid step at Chainlink's price) is placed on that coin's side of both prices (`Compass.side`), with no reset and no gap check. What does not fit stays idle, under a grid step's worth. When a due move happens: see [When a due move happens](#when-a-due-move-happens). |
| STEER by a signed width | Built: EIP-712 `Width(bytes32 pool,int24 width,address sender,uint256 nonce,uint256 deadline)` over chain, hook, pool, width, sender, nonce and deadline; the curator's key or ERC-1271; used once; one move per block; the width between `widthMin` and `widthMax` and on the grid. The hook places the range of that width the same way as the rule (a signed move sets no limit on the reset). The curator chooses how wide, never where. |
| SETTLE UP | Built: clawback, vest, fee. Built: the fee split. A pool opened with `openWith` and a split list shares each released fee with up to eight named recipients, in basis points of that fee, and the curator keeps the rest; opened with `open`, the curator gets the whole fee. The lists (`Store.Lists`: the fee split and the swap-fee share) are fixed at OPEN. |
| LEAVE (`exit`) | Built. Pays the slice of the range and of idle in kind. Needs no price. |
| SWITCH (`switchPool`) | Built, between two pools of the same pair on this hook. The caller names the shares to burn and the shares wanted; the exit must cover the join; the rest comes back. |
| TRANSFER | Built: `transfer`, `transferFrom`, `approve`, `setOperator`. |
| Refused at OPEN | A changing-fee pool without a valid curve, or a fixed-fee pool with one (`BadCurve`). A share above 30%, a share without a list or a list without a share (`BadSplit`). A curator not on the named registry (`NotListed`). A plug-in address with no code (`BadPlugin`). Bad receipt settings (`BadReceipts`). |
| Price source | Built: `ChainlinkSource`, one Chainlink USD feed per coin (roundId, answer, updatedAt and decimals read), each feed with its own age limit fixed when its coin is added (`addCoin(coin, aggregator, ageLimit)`: the feed's heartbeat and a margin; a feed older than its limit, or stamped after the block, is no price), and the pool's maxAge as the outer limit; add-only with a public wait, optional sequencer check. Tested against mock aggregators, and on a fork of Unichain Sepolia (chain 1301) against the REAL ETH/USD and USDC/USD feeds and the real PoolManager: `test/fork/UnichainSepolia.fork.t.sol` (runs only when `UNICHAIN_SEPOLIA_RPC` is set; on 2026-11-16 it read ETH at 1820.4978 dollars and matched the feeds within a millionth; a one-token change to the price formula turns it red). Most hook tests still use a settable stand-in behind the same interface. |
| Price for a chain with no feed | Built as contracts, tested with stand-ins for the forwarder and the CCIP router: `PriceRelay` (feed-shaped, immutable; written only by one CRE workflow through the forwarder, by the CCIP mirror, or by anyone re-reading a feed on the same chain) and `PriceMirrorSender` / `PriceMirrorReceiver` (the CCIP fallback). They import Chainlink's own CCIP library and interfaces and CRE `IReceiver` (chainlink-ccip f560834, chainlink-evm e640e1c, pinned in `install-deps.sh`), and the report metadata layout was read in Chainlink's `KeystoneForwarder`. No forwarder, router, selector or feed address is in the code (all constructor arguments); the CRE workflow in `cre/price-relay/` is source in this repository, and no PriceRelay, PriceMirrorSender or PriceMirrorReceiver is named in any record under `deployments/`. |

### When a due move happens

Only the first swap of a block asks the rule, with a live Chainlink price. With the fee curve on, the fees a move takes out arrive in both coins, so the pool counts as two coins. A two-coin pool that floats is first reset to Chainlink's price by the hook's own swap, and that reset is refused with PoolPriceOff (`0x324591dc`) when the asking swap's limit is at or short of Chainlink's price, which every arbitrage swap's limit is: on arbitrage flow alone the range does not move (`docs/EARNINGS.md`: 137 of 137 and 231 of 231 due moves skipped). It moves on a block's first swap whose limit lies past Chainlink's price (367 moves, 0 skipped, with one such 1-unit swap a block) or by the curator's signed width. So, by what the pool holds once its
range is taken out:

- **A pool that holds one coin**: on the first swap of the next block after the price leaves the range, of any size and in either
  direction. It is never reset and its price is never checked against Chainlink's.
- **A pool that holds two coins and floats** (no liquidity at its price): only on a block's first swap whose limit lies past
  Chainlink's price in its own direction, or by the curator's signed width. An arbitrage swap never qualifies, and a router sends no
  flow to a pool with no liquidity at its price; `script/nudge.sh` sends such a swap.
- **A pool that holds two coins and does not float** (someone else's liquidity at its price): there is no reset; it moves on the first
  swap of a block whose start finds the pool's own price within the move gap of Chainlink's (the base fee in pips / 50: 10 ticks at
  500 pips).

## The life of a pool

```mermaid
flowchart TD
    OPEN["<b>OPEN</b> · the curator<br/>checks the settings and the approved price source<br/>reads Chainlink: no live price, no pool<br/>starts the pool at that price<br/>places the first range inside the bounds"]
    JOIN["<b>JOIN</b> · a provider<br/>needs a live price<br/>the first deposit: the pool set to Chainlink's price, at least 1,000 of each coin<br/>1 collect swap fees into idle<br/>2 SETTLE UP<br/>3 pay for the slice of range and idle, rounded up<br/>4 mint shares, the first deposit locks 1,000<br/>5 check capacity, carry the marks"]
    LIVE(("pool<br/>is live"))
    BEFORE["<b>SWAP, before</b> · anyone, through any router<br/>first swap of the block: ask the rule<br/>a failure is logged, the swap goes on"]
    RULE["<b>STEER by the rule</b><br/>the price inside the range, or the range next to it: leave it<br/>else take the range out; a floating pool of two coins is set to Chainlink's price<br/>two coins: the pool's price within the move gap of Chainlink's<br/>place the same width by what the pool holds; one coin: on its side of both prices<br/>put back what fits, under a grid step stays idle"]
    FEE["changing-fee pools: swap fee = base + gap x gapSlope + move x moveSlope,<br/>never above the cap, cap at most 1%<br/>the base when Chainlink has no live price"]
    COW["waiting swaps the other way fill an exact-input swap first,<br/>at Chainlink's price, for half the fee (to the providers)"]
    AFTER["<b>SWAP, after</b><br/>fill the limit orders the swap crossed<br/>a failure is logged, the swap goes on"]
    SIGNED["<b>STEER by a signed width</b> · anyone sends, the curator signed<br/>fresh nonce, deadline, not moved this block, live price,<br/>a width the bounds allow<br/>collect, SETTLE UP, move: placed by the hook as the rule places it"]
    SETTLE["<b>SETTLE UP</b> · anyone<br/>needs a live price<br/>1 CLAWBACK burn unreleased fee if the ratio fell<br/>2 VEST release what time has earned to the curator<br/>3 FEE mint at most the cap of the gain above the mark"]
    EXIT["<b>LEAVE</b> · exit · a provider<br/>needs only the shares<br/>1 collect swap fees<br/>2 SETTLE UP if the price is live, inside a try<br/>3 burn the shares<br/>4 pay the slice of range and idle in kind, rounded down"]
    TRANSFER["<b>TRANSFER</b> · a provider<br/>moves shares: owner, operator or allowance"]
    SWITCH["<b>SWITCH</b> · a provider<br/>LEAVE one pool and JOIN another of the same pair<br/>inside one unlock; the rest comes back"]

    OPEN --> JOIN --> LIVE
    LIVE --> BEFORE
    BEFORE --> RULE --> FEE --> COW --> AFTER --> LIVE
    LIVE --> SIGNED --> LIVE
    LIVE --> SETTLE --> LIVE
    LIVE --> JOIN
    LIVE --> TRANSFER --> LIVE
    LIVE --> EXIT
    LIVE --> SWITCH --> LIVE
    EXIT --> OUT(["tokens back with the provider"])
```

### Where the money is

```mermaid
flowchart LR
    P["provider"] -- "JOIN: tokens" --> PM
    subgraph PM["Uniswap v4 PoolManager"]
        R["THE RANGE<br/>the hook's one position per pool<br/>earns swap fees"]
        I["IDLE<br/>ERC-6909 claims held by the hook<br/>counted per pool in the hook's book"]
    end
    R -- "collect: swap fees" --> I
    R -- "move: all out" --> I
    I -- "move: what fits" --> R
    PM -- "LEAVE: slice of both, in kind" --> P
    H["the hook<br/>holds no tokens<br/>holds the unreleased fee shares"] -. "books" .-> PM
```

### What SETTLE UP does to the curator's fee

The value ratio is what the pool holds now over what the providers would hold had nothing been done, both counted at Chainlink's price. A swap, a flash loan or a gift cannot move it.

```mermaid
flowchart TD
    A["ratio measured at Chainlink's price"] --> B{"ratio below<br/>the window's top?"}
    B -- "yes" --> C["CLAWBACK<br/>burn unreleased fee shares in proportion,<br/>all of them at or below the window's bottom, rounded up<br/>the top comes down to the ratio"]
    B -- "no" --> D
    C --> D["VEST<br/>release unreleased shares to the curator,<br/>linear over the vesting length, rounded down"]
    D --> E{"ratio above the<br/>high-water mark?"}
    E -- "yes" --> F["FEE<br/>mint supply x cap x gain / (10,000 x ratio), rounded down<br/>held by the hook as unreleased<br/>mark and top rise to the ratio, vesting restarts"]
    E -- "no" --> G["nothing is minted"]
```

## Where the price comes from

The dashed box is the CRE workflow in `cre/price-relay/`; no PriceRelay contract is named in any record under `deployments/`. Only Chainlink writes a price. A price that stops arriving goes stale, and a stale price stops JOIN, STEER and SETTLE UP while swaps and exits carry on.

```mermaid
flowchart LR
    subgraph A["a chain with a Chainlink Data Feed"]
        F["Data Feed proxy"]
        S["PriceMirrorSender<br/>mirror: anyone, pays the CCIP fee"]
        F --> S
    end
    subgraph B["the hook's chain"]
        F2["Data Feed proxy<br/>where one exists"]
        R["PriceRelay<br/>time only forward, bounded jump"]
        MR["PriceMirrorReceiver<br/>router, source chain and sender checked"]
        CS["ChainlinkSource<br/>one USD feed or relay per coin<br/>add-only, public wait"]
        P["Price.read in the hook<br/>150,000 gas, maxAge per pool<br/>(each feed also its own age limit in the source)"]
        F2 --> CS
        F2 -- "poke: anyone" --> R
        MR -- "write" --> R
        R --> CS --> P
    end
    W["CRE workflow, cron:<br/>heartbeat or deviation<br/><i>cre/price-relay/, no PriceRelay in the records</i>"] -- "report through the forwarder" --> R
    F -. "read" .-> W
    S -- "CCIP, data only" --> MR
    classDef dashed stroke-dasharray: 6 4,color:#777
    class W dashed
```

## One swap, step by step

This is what the code does today for a swap through any router. The price source is any contract behind the `IReferencePrice` interface: `ChainlinkSource` in `src/price/`, or the settable stand-in most tests use.

```mermaid
sequenceDiagram
    autonumber
    actor Swapper
    participant Router
    participant PM as PoolManager
    participant Hook as Mandate (thin hook)
    participant Lib as Swapping and Curation (libraries, DELEGATECALL)
    participant Price as Price source (Chainlink)

    Swapper->>Router: swap
    Router->>PM: unlock, then swap(key, params)
    PM->>Hook: beforeSwap
    Hook->>Lib: Swapping.beforeSwap
    alt first swap of this block, range not moved in this block
        Lib->>Lib: try Curation.recentre
        Lib->>Price: price(currency0, currency1), STATICCALL capped at 150,000 gas
        Price-->>Lib: sqrtPriceX96, updatedAt
        Note over Lib: no price if it reverts, is malformed, zero,<br/>from the future or older than the pool's maxAge
        alt the pool's price a grid step or more outside the range
            Lib->>PM: modifyLiquidity: take the whole range out
            Lib->>PM: mint claims (idle)
            opt two coins, the pool floats off Chainlink's price
                Lib->>PM: swap 1 unit, its limit at Chainlink's price (no coin may move)
            end
            Note over Lib: two coins: the pool's price within the move gap,<br/>else PoolPriceOff
            Lib->>PM: modifyLiquidity: add what fits, the same width placed by the holdings
            Lib->>PM: burn claims used
            Note over Lib: event Moved
        else anything else
            Note over Lib: range left alone, or event RecentreSkipped(reason)
        end
    else a later swap of the block
        Note over Lib: nothing
    end
    opt changing-fee pool
        Lib->>Price: price(currency0, currency1) again
        Note over Lib: fee = min(cap, base + gap x gapSlope + move x moveSlope),<br/>or the base with no live price
    end
    opt exact input, waits the other way, live price, no protocol fee in this direction
        Lib->>PM: mint the input claims, burn the output claims (Waits.matchSwap)
        Note over Lib: event HookSwap
    end
    Hook-->>PM: selector, the waits' delta (zero when nothing matched), fee override (0 for a fixed-fee pool)
    PM->>PM: the rest of the swap, against the range, at that fee
    PM->>Hook: afterSwap
    Hook->>Lib: Swapping.afterSwap, try Orders.fill
    Lib->>PM: for each limit order bucket the price crossed: modifyLiquidity out, mint claims
    Hook-->>PM: selector, 0
    PM-->>Router: balance delta
    Router->>PM: settle and take
    Router-->>Swapper: tokens
```

## Who can call what

| Function | Who may call it | What must be true | What it can never do |
|---|---|---|---|
| `open`, `openWith` | only the curator named in the settings | sane settings (a base fee of at least 50 pips), a source on the approved list, a live price, the pool not open yet; with a registry, the curator listed; `openWith` also takes the fee-split and swap-fee-share lists | start at any price but Chainlink's |
| `join` (payable for an ETH pool) | anyone | pool open, deadline not passed, live price, the pool's price within `offsetMax` ticks of Chainlink's (the first deposit: within the move gap after the hook's own alignment, and at least 1,000 raw units of each coin), capacity, not close-only; in a gated pool the HOLDER (`to`) is admitted (LIST) or allowed right now (VERIFIER) | take more than the caller's maximum, or take from anyone but the caller; keep ETH the call did not spend; let a holder in because the payer is let in |
| `admit` | anyone, with a Merkle proof | a LIST pool, a proof with no zero element that shows the account's leaf under the root fixed at `open` | admit any account but the one the proof shows |
| `runOrder` | anyone, with an order the holder signed | standing orders on for the pool, deadline, the holder's current epoch, unused, Chainlink's live price across the trigger, the holder gets at least the signed minimums | withdraw anyone's shares but the signer's, pay a tip above 0.2%, run twice, or use up another holder's order (the holder's address is in the signed message) |
| `cancelOrders` | anyone, for their own orders | | |
| `claimShare` | a recipient of the pool's swap-fee share | something owed | pay anyone but the recipient, or pay twice |
| `exit` | the holder of the shares | deadline not passed | be blocked: no gate, no pause, no fee, no price needed |
| `steer` | anyone, or only the sender the curator's signature names | fresh nonce, deadline, the named sender (if any), not moved this block, live price, a width between `widthMin` and `widthMax` on the grid; a pool that holds both coins needs its price within the move gap of Chainlink's | choose where the range sits (the hook places it by the holdings), use a signature twice, or send a width signed for someone else |
| `switchPool` | the holder of the shares | same pair, deadline, the exit side gives at least `min0`/`min1`, and for the join side everything `join` needs | take money from the caller: the exit must cover the join |
| `place`, `placeFor` | anyone; `placeFor` pays for an order that belongs to the owner it names | pool open, tick on the grid and on the far side of the price | touch the providers' range, or give the payer any right over an order placed for someone else |
| `cancel`, `take`, `takeFor` | the order's owner; `takeFor` is anyone asking the hook to pay a named owner | `cancel` before the fill, `take` after it | pay anyone but the owner, pay twice, or pay one owner the swap fees another owner's size earned (each owner is paid from a per-bucket fee counter) |
| `settle` | anyone | live price | pay above the cap, below the mark, or faster than vesting |
| `park` | anyone | pool open, a non-zero amount; a limit needs an expiry within 30 days | mix waiting money with the providers' shares, fill a wait at a Chainlink price worse than its limit or after its expiry |
| `takeBack` | the wait's owner | | pay anyone but the owner, or pay twice |
| `transfer`, `approve`, `setOperator` | the holder | | |
| `transferFrom` | the holder, an operator, or within an allowance | | move the locked shares or the hook's unreleased fee shares |
| `beforeInitialize` | only the PoolManager | | accept: it refuses every caller, so a pool starts through `open` only |
| `beforeSwap`, `afterSwap`, `beforeAddLiquidity` | only the PoolManager | | refuse a swap |
| `unlockCallback` | only the PoolManager | | |
| `ratioOf`, `settingsOf`, `bookOf`, `splitOf`, `shareOf`, `owedOf`, `orderEpochOf`, `orderDigest`, `admittedOf`, `balanceOf`, `totalSupply`, `allowance`, `isOperator` | anyone, read only | `ratioOf` refuses while an action of the hook is running | |

There is no admin function. A pool's settings cannot be changed by anyone after `open`.

## What happens inside each hook function

Read from the code in `src/Mandate.sol` and `src/libraries/`. The mask `0x28C8` has four callbacks and one return-delta bit. Every callback accepts only the PoolManager (`onlyPoolManager`, from v4-periphery's `BaseHook`); anyone else gets `NotPoolManager`. v4 does not call a hook's callbacks for actions the hook itself starts (`Hooks.noSelfCall`), so the hook's own `initialize` and `modifyLiquidity` calls never come back into these functions.

### How a call reaches the hook: verbs and callbacks

```mermaid
flowchart LR
    subgraph VERBS["normal calls to the hook (guarded: one action at a time)"]
        V1["open"] --> L1["Opening.open"]
        V2["join"] --> L2["Money.join"]
        V3["exit"] --> L3["Money.exit"]
        V4["settle"] --> L4["Curation.settleUp"]
        V5["transfer, transferFrom,<br/>approve, setOperator"] --> L5["Ledger"]
        V6["steer"] --> L6["Curation.steer"]
        V7["switchPool"] --> L7["Money.switchPool"]
        V8["runOrder"] --> L8["Standing.check, then Money"]
        V9["claimShare"] --> L9["Money (claim)"]
        V10["admit"] --> L10["Opening.admit (Gate)<br/>writes storage, no unlock"]
    end
    L8 -- "unlock" --> PM
    L9 -- "unlock" --> PM
    L1 -- "initialize" --> PM["PoolManager"]
    L2 -- "unlock" --> PM
    L3 -- "unlock" --> PM
    L4 -- "unlock" --> PM
    L6 -- "unlock" --> PM
    L7 -- "unlock" --> PM
    PM -- "unlockCallback" --> U["Mandate.unlockCallback<br/>Money.onUnlock<br/>JOIN, exit, SETTLE UP, STEER, SWITCH,<br/>standing ORDER, CLAIM SHARE"]
    subgraph CALLBACKS["hook callbacks (PoolManager only)"]
        C1["beforeInitialize"]
        C2["beforeAddLiquidity"]
        C3["beforeSwap"]
        C4["afterSwap"]
    end
    R["any router or contract"] -- "initialize, modifyLiquidity, swap" --> PM
    PM --> C1
    PM --> C2
    PM --> C3
    PM --> C4
```

Every library function runs by DELEGATECALL, so it reads and writes the hook's own storage (one ERC-7201 slot, `Store`).

### beforeInitialize

```mermaid
flowchart TD
    A["PoolManager.initialize(key, price)<br/>called by anyone but the hook"] --> B["Mandate.beforeInitialize"]
    B --> C{"caller is the<br/>PoolManager?"}
    C -- "no" --> X1["revert NotPoolManager"]
    C -- "yes" --> X2["revert NotThroughOpen<br/>always: no library is called"]
    X2 --> X3["the PoolManager reverts the initialize"]
    O["Opening.open (the verb OPEN)"] --> P["PoolManager.initialize at Chainlink's price"]
    P --> Q["callback skipped by v4: the hook is the caller"]
    Q --> S["pool exists"]
```

The refusal is the whole function. It is what makes every pool on this hook start through `open`, at Chainlink's price.

### beforeAddLiquidity

```mermaid
flowchart TD
    A["PoolManager.modifyLiquidity, liquidity added<br/>by anyone but the hook"] --> B["Mandate.beforeAddLiquidity"]
    B --> C{"caller is the<br/>PoolManager?"}
    C -- "no" --> X1["revert NotPoolManager"]
    C -- "yes" --> D["Opening.outside(key)"]
    D --> G{"the pool has a gate,<br/>or its registry no longer<br/>lists the curator?"}
    G -- "yes" --> X2["revert OutsideLiquidity"]
    G -- "no" --> F["return the selector: the liquidity is accepted"]
    J["Money (JOIN) and Curation (a move)<br/>add the hook's own liquidity<br/>JOIN asks the gate about the holder,<br/>and refuses CloseOnly"] --> K["callback skipped by v4: the hook is the caller"]
```

v4 skips this callback for the hook's own liquidity (`Hooks.noSelfCall`), so it sees only liquidity added from outside, through a router whose caller it cannot name. A gated pool or a close-only pool therefore refuses all of it: money enters such a pool only through JOIN, where the gate asks about the holder and close-only is checked. An open pool accepts outside liquidity as any v4 pool does. Removing liquidity has no callback at all, for anyone, so no gate can ever hold money in.

### beforeSwap

```mermaid
flowchart TD
    A["PoolManager.swap"] --> B["Mandate.beforeSwap"]
    B --> C{"caller is the<br/>PoolManager?"}
    C -- "no" --> X1["revert NotPoolManager"]
    C -- "yes" --> D["Swapping.beforeSwap"]
    D --> E{"book.lookedBlock<br/>is this block?"}
    E -- "yes: not the first swap" --> R
    E -- "no" --> F["set lookedBlock to this block"]
    F --> G{"book.movedBlock<br/>is this block?"}
    G -- "yes" --> R
    G -- "no" --> H["try Curation.recentre"]
    H --> I{"pool tick inside<br/>the range?"}
    I -- "yes" --> R
    I -- "no" --> J["Price.read: STATICCALL to the pool's source,<br/>150,000 gas, exactly two words"]
    J --> J2{"live and one coin?<br/>(the other worth under a grid step<br/>at Chainlink's price: Compass.trace)"}
    J2 -- "yes, range already on its side" --> R
    J2 -- "yes, range elsewhere" --> P1["take the range out<br/>Compass.side: that coin's side of both prices<br/>no reset, no gap check"]
    J2 -- "no: two coins, or no live price" --> K{"range next to the tick?<br/>(Chainlink's tick if the pool floats)"}
    K -- "yes" --> R
    K -- "no" --> L["take the range out<br/>a floating pool: the hook's own 1-unit swap<br/>to Chainlink's price, no coin may move"]
    L --> M{"pool tick within the move gap<br/>(base fee / 50) of Chainlink's?"}
    M -- "no" --> S2["revert PoolPriceOff, caught"]
    M -- "yes" --> N["Compass.place: the same width,<br/>where it holds the most of the pool's coins"]
    N --> O["Range.add what fits, PoolManager.burn claims<br/>set lower, upper, movedBlock<br/>the rest stays idle<br/>event Moved"]
    P1 --> O
    L -- "no live price" --> S1["revert NoPrice, caught"]
    S1 --> T["event RecentreSkipped(reason)"]
    S2 --> T
    O --> R
    T --> R
    R{"settings.feeCap<br/>is zero?"}
    R -- "yes: fixed-fee pool" --> W
    R -- "no" --> R1["Price.read again"]
    R1 --> R2{"live?"}
    R2 -- "no" --> R3["fee = base"]
    R2 -- "yes" --> R4["gap = ticks between the pool's tick and Chainlink's<br/>move = ticks Chainlink moved since lastRefTick (0 when the last swap is over 5 blocks back)<br/>plus the running move while owed (5 blocks from moveBlock)<br/>FeeCurve.lpFee: min(cap, base + gap x gapSlope + move x moveSlope)<br/>store lastRefTick, moveTicks, moveBlock"]
    R3 --> R5["fee with v4's override flag"]
    R4 --> R5
    R5 --> W
    W["try Waits.matchSwap: exact input only, live Chainlink price,<br/>no protocol fee in this direction,<br/>at most 4 waits the other way, oldest first"]
    W --> W1["per wait: x of the input to the wait, x at Chainlink's price to the swapper<br/>less half the fee, rounded up, which goes to idle"]
    W1 --> W2["PoolManager.mint the input claims, burn the output claims<br/>event HookSwap"]
    W -- "nothing matched, or any revert (MatchSkipped)" --> Z
    W2 --> Z["return selector, the delta (taken, -given) or zero, the fee override (0 for a fixed-fee pool)"]
```

Between `beforeSwap` and `afterSwap` the PoolManager runs the swap itself against the pool's liquidity (the hook's range, plus any outside liquidity) at the pool's fixed fee, or at the override for a changing-fee pool, and adds the result to the router's balance delta.

### afterSwap

```mermaid
flowchart TD
    A["PoolManager, after the swap"] --> B["Mandate.afterSwap"]
    B --> C{"caller is the<br/>PoolManager?"}
    C -- "no" --> X1["revert NotPoolManager"]
    C -- "yes" --> D["Swapping.afterSwap: read the tick noted before the swap (transient)"]
    D --> D1["try Orders.fill: walk at most 32 tick-spacings the price crossed"]
    D1 --> D2["each crossed bucket with orders: remove its liquidity,<br/>PoolManager.mint claims, mark it filled, start a new epoch<br/>event OrderFilled"]
    D1 -- "any revert" --> D3["event FillSkipped(reason)"]
    D2 --> E
    D3 --> E
    E{"receipts on, and hook data<br/>abi.encode(payee, orderRef)?"}
    E -- "no hook data" --> F
    E -- "allowed payee, fresh orderRef" --> E1["event Receipt: payee, orderRef, payer<br/>(the router's msgSender() if the pool named a router),<br/>the swapper's whole delta"]
    E -- "malformed, refused or repeated" --> E2["event ReceiptRefused(reason)<br/>the swap goes through"]
    E1 --> F
    E2 --> F
    F["return selector, 0"]
```

The address has no `afterSwapReturnDelta` bit, so the PoolManager ignores the second return value: nothing can be charged from a swap's output after the swap.

### The beforeSwapReturnDelta path

```mermaid
flowchart TD
    A["beforeSwap returns a BeforeSwapDelta"] --> B{"did waiting swaps<br/>take part of this swap?"}
    B -- "no" --> D["ZERO_DELTA: the swap runs in the pool for the full amount"]
    B -- "yes" --> C["delta = (taken of the input, minus given of the output)<br/>the hook already minted and burned the matching claims, so it owes nothing"]
    C --> E["the PoolManager swaps only the rest in the pool<br/>(nothing, when the waits took it all)"]
```

The bit `0x8` is what lets the PoolManager read this delta. It is non-zero only when `Waits.matchSwap` filled part of an exact-input swap.
