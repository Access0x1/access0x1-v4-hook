# Mandate

![Mandate: a range that follows Chainlink's price inside fixed bounds](docs/hero.svg)

Hookathon project HK-UHI11-1185. One Uniswap v4 hook for curated pools, written fresh from the start of the Hookathon, from a written pseudocode plan, which is kept in the author's course notes and not in this repository.

A curator opens a pool and steers its range. Providers put money in and hold shares. Chainlink is the only price the hook trusts. The hook has no owner, no pause and no upgrade, and nothing can stop a provider from leaving.

The hook contract is thin: it answers the PoolManager and routes every rule to a library. Its address bits are `0x28C8`: `beforeInitialize`, `beforeAddLiquidity`, `beforeSwap`, `afterSwap`, `beforeSwapReturnDelta`. There is no remove-liquidity bit.

## What is built today, and what is not

| Part | State today |
|---|---|
| OPEN | Built. Settings saved once, pool started at Chainlink's price, first range inside the bounds. |
| JOIN | Built, for ERC-20 pairs. Asked in shares, with a maximum of each token. |
| SWAP, before | Built: the rule re-centres the range on the first swap of a block. Built: in a changing-fee pool the fee of each swap is `min(cap, base + gap x gapSlope + move x moveSlope)`, cap at most 1%, returned as v4's LP-fee override (the third return value of `beforeSwap`; the return delta is not used for it). A fixed-fee pool keeps its fixed fee. Built: waiting swaps (`park`, `takeBack`): an exact-input swap is first filled from tokens parked the other way, at Chainlink's price, for half the fee, which goes to the providers; this is the returned delta, and `HookSwap` is emitted. A wait is made by a verb, not by hook data. |
| SWAP, after | Built: fills the limit orders the swap carried the price across (at most 32 tick-spacings per swap; a failure is logged and never refuses the swap). Receipts are NOT built. |
| Limit orders (`place`, `cancel`, `take`) | Built, on every pool: one tick-spacing wide, on the far side of the price, in a position of their own. |
| STEER by the rule | Built. Keeps the width, centres on Chainlink's tick, once per block. |
| STEER by a signed range | Built: EIP-712 over chain, hook, pool, range, nonce and deadline; the curator's key or ERC-1271; used once; one move per block; inside the bounds. |
| SETTLE UP | Built: clawback, vest, fee. The fee split list is NOT built: a released fee goes to the curator. |
| LEAVE (`exit`) | Built. Pays the slice of the range and of idle in kind. Needs no price. |
| SWITCH (`switchPool`) | Built, between two pools of the same pair on this hook. The caller names the shares to burn and the shares wanted; the exit must cover the join; the rest comes back. |
| TRANSFER | Built: `transfer`, `transferFrom`, `approve`, `setOperator`. |
| Refused at OPEN for now | A pool with native ETH (`NativeNotSupported`). A changing-fee pool without a valid curve, or a fixed-fee pool with one (`BadCurve`). |
| Deployment | `script/Deploy.s.sol` mines the address for `0x28C8` and checks it. Rehearsed on a fork of Unichain Sepolia (chain 1301) without broadcasting: the script ran and printed a hook address ending `E8C8`; the stage that replays the transactions was skipped (no funded sender). Nothing is deployed. `script/deploy.sh handoff <keystore-name>` prints the owner's one send-and-verify command. |
| CI | `install-deps.sh` was run on a clean clone: it installed the libraries at their pins and the build and the 192 tests of that commit passed there. `.github/workflows/ci.yml` has not run on GitHub yet. |
| Not built | Gate, plug-ins, strategy registry, swap-fee share, standing orders, receipts, every helper contract, the fee curve's direction setting (every swap pays the gap term), deployment scripts. |
| Price source | Built: `ChainlinkSource`, one Chainlink USD feed per coin (roundId, answer, updatedAt and decimals read; the pool's maxAge decides freshness), add-only with a public wait, optional sequencer check. Tested against mock aggregators only: no fork test against real feeds yet. Most hook tests still use a settable stand-in behind the same interface. |
| Price for a chain with no feed | Built as contracts, tested with stand-ins for the forwarder and the CCIP router: `PriceRelay` (feed-shaped, immutable; written only by one CRE workflow through the forwarder, by the CCIP mirror, or by anyone re-reading a feed on the same chain) and `PriceMirrorSender` / `PriceMirrorReceiver` (the CCIP fallback). They import Chainlink's own CCIP library and interfaces and CRE `IReceiver` (chainlink-ccip f560834, chainlink-evm e640e1c, pinned in `install-deps.sh`), and the report metadata layout was read in Chainlink's `KeystoneForwarder`. NOT done: no forwarder, router, selector or feed address is in the code (all constructor arguments); the CRE workflow in `cre/price-relay/` is source only, never simulated or deployed; nothing was run against a real forwarder or router. |

Nothing is deployed. `lib/` is not in the repository: the libraries are forge-std, hookmate, openzeppelin-contracts and uniswap-hooks (which brings v4-core and v4-periphery).

## The life of a pool

Solid boxes are built. Dashed boxes are in the design and not built yet.

```mermaid
flowchart TD
    OPEN["<b>OPEN</b> · the curator<br/>checks the settings and the approved price source<br/>reads Chainlink: no live price, no pool<br/>starts the pool at that price<br/>places the first range inside the bounds"]
    JOIN["<b>JOIN</b> · a provider<br/>needs a live price<br/>1 collect swap fees into idle<br/>2 SETTLE UP<br/>3 pay for the slice of range and idle, rounded up<br/>4 mint shares, the first deposit locks 1,000<br/>5 check capacity, carry the marks"]
    LIVE(("pool<br/>is live"))
    BEFORE["<b>SWAP, before</b> · anyone, through any router<br/>first swap of the block: ask the rule<br/>a failure is logged, the swap goes on"]
    RULE["<b>STEER by the rule</b><br/>needs a live price and the pool's own price near it<br/>range still inside the bounds: leave it<br/>else take the range out, centre it on Chainlink's tick,<br/>put back what fits, the rest stays idle"]
    FEE["changing-fee pools: swap fee = base + gap x gapSlope + move x moveSlope,<br/>never above the cap, cap at most 1%<br/>the base when Chainlink has no live price"]
    COW["waiting swaps the other way fill an exact-input swap first,<br/>at Chainlink's price, for half the fee (to the providers)"]
    AFTER["<b>SWAP, after</b><br/>fill the limit orders the swap crossed<br/>a failure is logged, the swap goes on"]
    SIGNED["<b>STEER by a signed range</b> · anyone sends, the curator signed<br/>fresh nonce, deadline, not moved this block, live price,<br/>pool price near it, range inside the bounds<br/>collect, SETTLE UP, move"]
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

    classDef todo stroke-dasharray: 6 4,color:#777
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
    R -- "re-centre: all out" --> I
    I -- "re-centre: what fits" --> R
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

Only Chainlink writes a price. A price that stops arriving goes stale, and a stale price stops JOIN, STEER and SETTLE UP while swaps and exits carry on.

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
        P["Price.read in the hook<br/>150,000 gas, maxAge per pool"]
        F2 --> CS
        F2 -- "poke: anyone" --> R
        MR -- "write" --> R
        R --> CS --> P
    end
    W["CRE workflow, cron:<br/>heartbeat or deviation<br/><i>source only, not deployed</i>"] -- "report through the forwarder" --> R
    F -. "read" .-> W
    S -- "CCIP, data only" --> MR
    classDef todo stroke-dasharray: 6 4,color:#777
    class W todo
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
        alt price live, pool price near it, range outside the bounds
            Lib->>PM: modifyLiquidity: take the whole range out
            Lib->>PM: mint claims (idle)
            Lib->>PM: modifyLiquidity: add what fits at the new range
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
    Hook-->>PM: selector, zero delta, fee override (0 for a fixed-fee pool)
    PM->>PM: the swap, against the range, at that fee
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
| `open` | only the curator named in the settings | sane settings, a source on the approved list, a live price, the pool not open yet | start at any price but Chainlink's |
| `join` | anyone | pool open, deadline not passed, live price, capacity | take more than the caller's maximum, or take from anyone but the caller |
| `exit` | the holder of the shares | deadline not passed | be blocked: no gate, no pause, no fee, no price needed |
| `steer` | anyone, with a range the curator signed | fresh nonce, deadline, not moved this block, live price, pool price near it, range inside the bounds | move the range outside the bounds, or use a signature twice |
| `switchPool` | the holder of the shares | same pair, deadline, and for the join side everything `join` needs | take money from the caller: the exit must cover the join |
| `place` | anyone | pool open, tick on the grid and on the far side of the price | touch the providers' range |
| `cancel`, `take` | the order's owner | `cancel` before the fill, `take` after it | pay anyone but the owner, or pay twice |
| `settle` | anyone | live price | pay above the cap, below the mark, or faster than vesting |
| `park` | anyone | pool open, a non-zero amount | mix waiting money with the providers' shares |
| `takeBack` | the wait's owner | | pay anyone but the owner, or pay twice |
| `transfer`, `approve`, `setOperator` | the holder | | |
| `transferFrom` | the holder, an operator, or within an allowance | | move the locked shares or the hook's unreleased fee shares |
| `beforeInitialize` | only the PoolManager | | accept: it refuses every caller, so a pool starts through `open` only |
| `beforeSwap`, `afterSwap`, `beforeAddLiquidity` | only the PoolManager | | refuse a swap |
| `unlockCallback` | only the PoolManager | | |
| `ratioOf`, `settingsOf`, `bookOf`, `balanceOf`, `totalSupply`, `allowance`, `isOperator` | anyone, read only | `ratioOf` refuses while an action of the hook is running | |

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
    end
    L1 -- "initialize" --> PM["PoolManager"]
    L2 -- "unlock" --> PM
    L3 -- "unlock" --> PM
    L4 -- "unlock" --> PM
    L6 -- "unlock" --> PM
    L7 -- "unlock" --> PM
    PM -- "unlockCallback" --> U["Mandate.unlockCallback<br/>Money.onUnlock<br/>action 1 JOIN, 2 exit, 3 SETTLE UP,<br/>4 STEER, 5 SWITCH"]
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
    C -- "yes" --> D["close-only check<br/><i>not built</i>"]
    D --> E["gate check<br/><i>not built</i>"]
    E --> F["return the selector: the liquidity is accepted"]
    J["Money (JOIN) and Curation (re-centre)<br/>add the hook's own liquidity"] --> K["callback skipped by v4: the hook is the caller"]
    classDef todo stroke-dasharray: 6 4,color:#777
    class D,E todo
```

Today this is a stub: outside liquidity is always accepted. Removing liquidity has no callback at all, for anyone.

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
    H --> I["Price.read: STATICCALL to the pool's source,<br/>150,000 gas, exactly two words"]
    I --> J{"live: in v4's range, not from the future,<br/>not older than maxAge?"}
    J -- "no" --> S1["revert NoPrice, caught"]
    J -- "yes" --> K{"pool tick within offsetMax<br/>of Chainlink's tick?"}
    K -- "no" --> S2["revert PoolPriceOff, caught"]
    K -- "yes" --> L{"Compass.inside: range still<br/>inside the bounds?"}
    L -- "yes" --> R
    L -- "no" --> M["Compass.centre: same width, on Chainlink's tick"]
    M --> N{"new range inside<br/>the bounds?"}
    N -- "no" --> S3["revert OutOfBounds, caught"]
    N -- "yes" --> O["Range.remove all liquidity, fees to idle<br/>PoolManager.mint claims<br/>set lower, upper, movedBlock<br/>LiquidityAmounts: what fits at the pool's price<br/>Range.add, PoolManager.burn claims<br/>event Moved"]
    S1 --> T["event RecentreSkipped(reason)"]
    S2 --> T
    S3 --> T
    O --> R
    T --> R
    R{"settings.feeCap<br/>is zero?"}
    R -- "yes: fixed-fee pool" --> W
    R -- "no" --> R1["Price.read again"]
    R1 --> R2{"live?"}
    R2 -- "no" --> R3["fee = base"]
    R2 -- "yes" --> R4["gap = ticks between the pool's tick and Chainlink's<br/>move = ticks Chainlink moved since lastRefTick<br/>FeeCurve.lpFee: min(cap, base + gap x gapSlope + move x moveSlope)<br/>store lastRefTick"]
    R3 --> R5["fee with v4's override flag"]
    R4 --> R5
    R5 --> W
    W["try Waits.matchSwap: exact input only, live Chainlink price,<br/>at most 4 waits the other way, oldest first"]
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
    E["receipt for a swap that named a payee<br/><i>not built</i>"]
    E --> F["return selector, 0"]
    classDef todo stroke-dasharray: 6 4,color:#777
    class E todo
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

## Where the price comes from

Only Chainlink writes a price. A price that stops arriving goes stale, and a stale price stops JOIN, STEER and SETTLE UP while swaps and exits carry on.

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
        P["Price.read in the hook<br/>150,000 gas, maxAge per pool"]
        F2 --> CS
        F2 -- "poke: anyone" --> R
        MR -- "write" --> R
        R --> CS --> P
    end
    W["CRE workflow, cron:<br/>heartbeat or deviation<br/><i>source only, not deployed</i>"] -- "report through the forwarder" --> R
    F -. "read" .-> W
    S -- "CCIP, data only" --> MR
    classDef todo stroke-dasharray: 6 4,color:#777
    class W todo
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
        alt price live, pool price near it, range outside the bounds
            Lib->>PM: modifyLiquidity: take the whole range out
            Lib->>PM: mint claims (idle)
            Lib->>PM: modifyLiquidity: add what fits at the new range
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
    Hook-->>PM: selector, zero delta, fee override (0 for a fixed-fee pool)
    PM->>PM: the swap, against the range, at that fee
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
| `open` | only the curator named in the settings | sane settings, a source on the approved list, a live price, the pool not open yet | start at any price but Chainlink's |
| `join` | anyone | pool open, deadline not passed, live price, capacity | take more than the caller's maximum, or take from anyone but the caller |
| `exit` | the holder of the shares | deadline not passed | be blocked: no gate, no pause, no fee, no price needed |
| `steer` | anyone, with a range the curator signed | fresh nonce, deadline, not moved this block, live price, pool price near it, range inside the bounds | move the range outside the bounds, or use a signature twice |
| `switchPool` | the holder of the shares | same pair, deadline, and for the join side everything `join` needs | take money from the caller: the exit must cover the join |
| `place` | anyone | pool open, tick on the grid and on the far side of the price | touch the providers' range |
| `cancel`, `take` | the order's owner | `cancel` before the fill, `take` after it | pay anyone but the owner, or pay twice |
| `settle` | anyone | live price | pay above the cap, below the mark, or faster than vesting |
| `transfer`, `approve`, `setOperator` | the holder | | |
| `transferFrom` | the holder, an operator, or within an allowance | | move the locked shares or the hook's unreleased fee shares |
| `beforeInitialize` | only the PoolManager | | accept: it refuses every caller, so a pool starts through `open` only |
| `beforeSwap`, `afterSwap`, `beforeAddLiquidity` | only the PoolManager | | refuse a swap |
| `unlockCallback` | only the PoolManager | | |
| `ratioOf`, `settingsOf`, `bookOf`, `balanceOf`, `totalSupply`, `allowance`, `isOperator` | anyone, read only | `ratioOf` refuses while an action of the hook is running | |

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
    end
    L1 -- "initialize" --> PM["PoolManager"]
    L2 -- "unlock" --> PM
    L3 -- "unlock" --> PM
    L4 -- "unlock" --> PM
    L6 -- "unlock" --> PM
    L7 -- "unlock" --> PM
    PM -- "unlockCallback" --> U["Mandate.unlockCallback<br/>Money.onUnlock<br/>action 1 JOIN, 2 exit, 3 SETTLE UP,<br/>4 STEER, 5 SWITCH"]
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
    C -- "yes" --> D["close-only check<br/><i>not built</i>"]
    D --> E["gate check<br/><i>not built</i>"]
    E --> F["return the selector: the liquidity is accepted"]
    J["Money (JOIN) and Curation (re-centre)<br/>add the hook's own liquidity"] --> K["callback skipped by v4: the hook is the caller"]
    classDef todo stroke-dasharray: 6 4,color:#777
    class D,E todo
```

Today this is a stub: outside liquidity is always accepted. Removing liquidity has no callback at all, for anyone.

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
    H --> I["Price.read: STATICCALL to the pool's source,<br/>150,000 gas, exactly two words"]
    I --> J{"live: in v4's range, not from the future,<br/>not older than maxAge?"}
    J -- "no" --> S1["revert NoPrice, caught"]
    J -- "yes" --> K{"pool tick within offsetMax<br/>of Chainlink's tick?"}
    K -- "no" --> S2["revert PoolPriceOff, caught"]
    K -- "yes" --> L{"Compass.inside: range still<br/>inside the bounds?"}
    L -- "yes" --> R
    L -- "no" --> M["Compass.centre: same width, on Chainlink's tick"]
    M --> N{"new range inside<br/>the bounds?"}
    N -- "no" --> S3["revert OutOfBounds, caught"]
    N -- "yes" --> O["Range.remove all liquidity, fees to idle<br/>PoolManager.mint claims<br/>set lower, upper, movedBlock<br/>LiquidityAmounts: what fits at the pool's price<br/>Range.add, PoolManager.burn claims<br/>event Moved"]
    S1 --> T["event RecentreSkipped(reason)"]
    S2 --> T
    S3 --> T
    O --> R
    T --> R
    R{"settings.feeCap<br/>is zero?"}
    R -- "yes: fixed-fee pool" --> W
    R -- "no" --> R1["Price.read again"]
    R1 --> R2{"live?"}
    R2 -- "no" --> R3["fee = base"]
    R2 -- "yes" --> R4["gap = ticks between the pool's tick and Chainlink's<br/>move = ticks Chainlink moved since lastRefTick<br/>FeeCurve.lpFee: min(cap, base + gap x gapSlope + move x moveSlope)<br/>store lastRefTick"]
    R3 --> R5["fee with v4's override flag"]
    R4 --> R5
    R5 --> W
    W["try Waits.matchSwap: exact input only, live Chainlink price,<br/>at most 4 waits the other way, oldest first"]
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
    E["receipt for a swap that named a payee<br/><i>not built</i>"]
    E --> F["return selector, 0"]
    classDef todo stroke-dasharray: 6 4,color:#777
    class E todo
```

The address has no `afterSwapReturnDelta` bit, so the PoolManager ignores the second return value: nothing can be charged from a swap's output after the swap.

### The beforeSwapReturnDelta path

```mermaid
flowchart TD
    A["beforeSwap returns a BeforeSwapDelta"] --> B{"address has the<br/>beforeSwapReturnDelta bit 0x8?"}
    B -- "yes, this hook" --> C["PoolManager reads the delta"]
    C --> D["today: always ZERO_DELTA<br/>the swap amount is unchanged,<br/>the hook owes and is owed nothing"]
    D --> E["the swap runs for the full amount"]
    C --> F["design: a waiting swap is filled from a parked one,<br/>the hook takes the matched part of the amount<br/><i>not built</i>"]
    classDef todo stroke-dasharray: 6 4,color:#777
    class F todo
```

The bit is declared because the design needs it for waiting swaps, and the address test pins it. Until that module is built the hook never returns a non-zero delta: there is no code path that builds one.

## CROPS

Four questions, each answered by a code path, and what is not met said plainly.

| | Guarantee | Enforced by | Not met |
|---|---|---|---|
| **C** control | No admin, pause or upgrade in the hook | `src/Mandate.sol` has no owner, no setter and no proxy; the libraries are linked at compile time; a pool's settings are written once in `Opening.open` and no function writes them again | The price source has an owner. It can only ADD a coin's feed (`ChainlinkSource.addCoin`, add-only, public wait), but a coin it never adds can never have a pool |
| **C** | An exit is always open | The address has no remove-liquidity bit (`test/Mandate.address.t.sol`); `Money._exit` reads the price only to decide whether to TRY SETTLE UP, and that try cannot stop it; invariants `noExitOfTheSequenceEverFailed` and `everyHolderCanLeave_withAnyPrice` | A token that can freeze the hook's or the PoolManager's address can freeze that leg of an exit |
| **C** | The curator cannot censor or take | The curator can only `open` and sign ranges, and every range must pass `Compass.inside` against bounds fixed at `open`; no curator function touches shares, exits or swaps; the fee is capped (`FeeBook.MAX_FEE_BPS`), vested and clawed back | A curator can stop steering; the pool then sits where it is and providers leave or `switchPool` |
| **C** | No keeper, server or script of ours is needed | The rule runs inside `beforeSwap`; `settle`, `steer` (with a signature) and `PriceRelay.poke` are callable by anyone; `exit` is one call to the hook from any wallet or block explorer | JOIN, SETTLE UP and range moves need a live Chainlink price: they stop while a feed is stale. The CRE workflow that would feed a relay is not deployed |
| **O** open | Builds and tests from this repository | `install-deps.sh` pins the libraries by commit; `forge test` needs no key, no `.env` and no network | The files are marked `UNLICENSED`: the licence is the owner's decision and is not made. CI has not run on GitHub yet |
| **P** privacy | The hook learns and stores nothing about a person | No callback reads `hookData`; no storage holds anything but addresses, balances and pool numbers (`src/libraries/Store.sol`); there is no server, no analytics and no front end in this repository | Everything is on a public chain: addresses, amounts and times are visible to all. No privacy layer is built |
| **S** security | The hook keeps no tokens and no keys | Money is a position and ERC-6909 claims inside the PoolManager (invariants `theHookHoldsNoTokensButGifts`, `theIdleBookIsCoveredByTheHooksClaims`); shares sit in the holder's own account; one action at a time (`guarded`, `test/Mandate.guard.t.sol`); no key or `.env` in the repository | No outside audit. The parts added after the 175-test core have focused tests and sabotage mutations, no fuzz or invariant runs of their own, except the waiting-swap rounding fuzz |

## Use with NFTX (Robinhood Chain, 4663)

Not deployed and not rehearsed. This is how the pieces fit, and what must be true first.

An NFTX floor token is a plain ERC-20: one NFT of a collection goes into NFTX's Locker and one floor token comes out; burning one redeems an NFT. Mandate does not attach to NFTX's own pools (a v4 pool names exactly one hook). It opens its OWN pool, floor token against USDG or another ERC-20, with `key.hooks` = Mandate.

1. **Mint** the floor token through NFTX (their Locker; read its function names from NFTX's verified source, none are assumed here).
2. **Open** the pool with `script/NftxPair.s.sol`. Every address is an environment variable: the hook, the floor token, the quote token, the price source. Confirm each on chain first.
3. **Provide** liquidity with `join`, leave with `exit`, both through Mandate.
4. **Redeem** NFTs for floor tokens through NFTX, outside Mandate.

**The price.** Mandate opens a pool only at a live Chainlink price. No Chainlink feed for an NFT collection's floor is known to this repository, so today the script stops with "no live Chainlink price for this pair" and the pool cannot open. A `PriceRelay` could carry one only if a Chainlink feed or a Chainlink CRE workflow for that floor exists; none is invented here.

**Artwork and traits.** The hook stores no art. An app reads a collection's tokens and traits from NFTX's public read-only API (`/v1/4663/collections/{collection}/tokens`, `/tokens/{id}`, `/traits`); whether it returns image URLs is unconfirmed. Native ETH pools (and so a pool against a native-ETH wrapper used as native) are not supported by this build.

## Tokenized stocks on Robinhood Chain (4663)

Not deployed. `src/helpers/StockDoor.sol` is a helper around the hook for a pool of a stock token against a dollar token: no owner, no state, and it holds nothing between calls. The hook address is its one constructor argument; no token or chain address is in the code.

```mermaid
flowchart TD
    H["a holder of a stock token and a dollar token"] -- "StockDoor.join(key, shares, max0, max1, deadline)" --> D["StockDoor<br/>pulls the tokens, measures what arrived<br/>(a fee-on-transfer token is refused)"]
    D -- "Mandate.join, shares to the holder" --> P["the pool's range and idle<br/>shares held by the holder"]
    D -- "what the shares did not cost" --> H
    P -- "swap fees collect into idle" --> P
    P -- "StockDoor.exit, or Mandate.exit directly:<br/>in kind, no price needed" --> H
    C{"market closed:<br/>the Chainlink price is stale"} -- "join refused: NoPrice" --> D
    C -. "leaving stays open" .-> P
    X["exit below a price (standing order)<br/><i>not built</i>"]
    classDef todo stroke-dasharray: 6 4,color:#777
    class X todo
```

What the code does today:
- `join` is asked in shares, with a maximum of each token, like the hook's own JOIN. The shares belong to the holder, never to the helper, so the holder can always leave through the hook itself.
- `exit` on the helper needs the holder's approval of the helper for those shares (`approve` on the hook) and pays in kind. It works while the price is stale.
- When a stock's market is closed its feed stops updating; once the price is older than the pool's `maxAge`, JOIN, SETTLE UP and range moves refuse (`NoPrice`) and swaps and exits carry on. That is the existing price rule, not new code. Whether a feed carries a market-status field was not checked, and none is read.

Not built, and not faked: an exit-below-a-price order (`setExit`). The design has it as a standing order; no standing-order code exists yet, so the helper has no such function. A one-sided join (stock only) is not built either: a join pays both tokens in the range's proportion.

What a holder should know, plainly. The position is a mix of the stock token and the dollar token, not the stock alone. As the stock's price rises the range sells stock for dollars; as it falls the range buys more stock. Against simply holding, that is a loss when the price moves, and the swap fees may or may not make up for it. Until the exit-below order exists there is no automatic guard: the holder leaves by hand. Nothing here is a promise of earnings.

## Use it from your app

`docs/INTEGRATING.md` is the guide for any app, the owner's or a stranger's: who may call which verb, one example call per verb with every address from the environment, the events to listen to, and what is not built. There is no allowlist and no key of ours between an app and the hook. The helper `StockDoor` gives a one-transaction join and exit; `IMandate` is the ABI for every event and error.

## Attribution

An app can attribute its transactions with a builder code (Base Builder Codes, ERC-8021): a short data suffix appended to the end of the calldata. The code is the app's own public identifier and lives in its environment (`BUILDER_CODE`), never in a contract.

| Piece | State |
|---|---|
| `sdk/attribution.ts` | Built: encodes, appends and decodes the Schema 0 suffix; no dependencies; `node --experimental-strip-types sdk/attribution.test.ts` passes 13 assertions, including the draft's own example |
| `script/suffix.sh` | Built: prints the same bytes for `BUILDER_CODE` in a shell; `script/deploy.sh handoff` shows how a `cast send` carries it |
| The hook | Needs nothing: `test/Attribution.t.sol` shows a JOIN with the suffix does exactly what it does without |
| Not verified | The layout comes from the ERC-8021 draft (ethereum/ERCs pull request 1209, not merged when read on 2026-11-16) and may change. No transaction with a suffix was sent, so no indexer has confirmed an attribution. A `forge script` deployment cannot carry a suffix. Schemas 1 and 2 are not built |

## The proof, with the commands

Measured on 2026-11-16 with forge 1.8.3 and solc 0.8.38 (cancun, `via_ir = false`, optimizer runs 20, `bytecode_hash = "none"`, 10,000 fuzz runs, invariants 64 runs of 64 calls).

**Tests.** `forge test`: 22 test suites, 195 tests passed, 0 failed, 0 skipped, with each of `--fuzz-seed 1` and `2` at this commit (193 with seeds 1, 2 and 3 two tests earlier). Forge picks a new fuzz seed on every run without that flag; one such run (seed `0x61fde1fe…c1bb`) found a wrong rule in a FeeBook fuzz test, which is corrected and pinned (see `FIXES.md`). The table lists the first 13 suites (176 tests now: `test/FeeBook.t.sol` has 19); the eight added since are `test/ChainlinkSource.t.sol`, `test/PriceRelay.t.sol` (3), `test/Mandate.fee.t.sol`, `test/Mandate.signed.t.sol` and `test/Mandate.orders.t.sol`, `test/StockDoor.t.sol` (2 tests each), `test/Mandate.waits.t.sol` (4) and `test/Mandate.guard.t.sol` (1), focused tests only: the newer parts have no fuzz, invariant or sabotage coverage.

| Suite | Tests |
|---|---|
| `test/Mandate.address.t.sol` (the address is the permissions; each of the 14 bits flipped once is refused) | 6 |
| `test/PoolMath.t.sol` | 12 |
| `test/FeeBook.t.sol` | 19 |
| `test/Compass.t.sol` | 14 |
| `test/Price.t.sol` | 10 |
| `test/Ledger.t.sol` | 14 |
| `test/Mandate.open.t.sol` | 22 |
| `test/Mandate.join.t.sol` | 19 |
| `test/Mandate.settle.t.sol` | 17 |
| `test/Mandate.exit.t.sol` | 24 |
| `test/Mandate.transfer.t.sol` | 6 |
| `test/Mandate.steer.t.sol` | 12 |
| `test/Mandate.invariant.t.sol` (7 invariants over random sequences, counted by forge as 1 test: 4,096 calls, 0 reverts) | 1 |

**Sabotage.** `script/sabotage.sh` breaks one rule at a time in `src/` and requires a failing test (a mutation that only breaks the compile does not count). It has 87 mutations, covering the core and the parts added after it. The last full run (86 mutations): `sabotage: 85 red, 1 not caught or not applied`; the one was a mutation whose text had moved, and it is red after the repair (run alone), as is the mutation added since. It runs with 256 fuzz runs and 32 invariant runs per mutation.

**Sizes.** `script/sizes.sh` (`forge inspect <contract> deployedBytecode`), bytes of runtime code (the limit is 24,576):

| Contract | Bytes |
|---|---|
| `Mandate` (the hook) | 11,903 |
| `Curation` (library) | 13,200 |
| `Money` (library) | 10,838 |
| `Orders` (library) | 7,580 |
| `Waits` (library) | 6,655 |
| `Opening` (library) | 6,494 |
| `Swapping` (library) | 4,965 |
| `StockDoor` (helper) | 2,375 |
| `ChainlinkSource` (price source) | 3,664 |
| `PriceRelay` | 2,686 |
| `PriceMirrorSender` | 2,462 |
| `PriceMirrorReceiver` | 1,319 |

**Arrakis.** Whether Arrakis's v4 module accepts a pool on a hook with the mask `0x28C8` (it has a return-delta bit) is NOT tested: no module address could be verified from here, and none is guessed. Nothing in this README claims compatibility.

**Not checked.** The Mermaid diagrams were not rendered locally (no renderer on the build machine, no network). The second stage of the deploy rehearsal (replaying the transactions) was skipped. A clean clone was installed with `install-deps.sh`, built and tested (192 passed, one commit before the 193rd test). The CI workflow itself has not run on GitHub. No fork test against real Chainlink feeds, no deployment.

Readings taken where the written plan was silent are in [`FIXES.md`](FIXES.md), one dated line each.
