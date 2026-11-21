# Mandate

![Mandate: a range that follows Chainlink's price inside fixed bounds](docs/hero.svg)

Hookathon project HK-UHI11-1185. One Uniswap v4 hook for curated pools, written fresh from the start of the Hookathon, from a written pseudocode plan, which is kept in the author's course notes and not in this repository.

A curator opens a pool and steers its range. Providers put money in and hold shares. Chainlink is the only price the hook trusts. The hook has no owner, no pause and no upgrade, and nothing in it can stop a provider from leaving (a token that its own issuer pauses can: see "Tokenized stocks on Robinhood Chain").

The hook contract is thin: it answers the PoolManager and routes every rule to a library. Its address bits are `0x28C8`: `beforeInitialize`, `beforeAddLiquidity`, `beforeSwap`, `afterSwap`, `beforeSwapReturnDelta`. There is no remove-liquidity bit.

## What is built today, and what is not

| Part | State today |
|---|---|
| OPEN | Built. Settings saved once, pool started at Chainlink's price, first range inside the bounds. |
| JOIN | Built, for ERC-20 pairs. Asked in shares, with a maximum of each token. |
| SWAP, before | Built: the rule re-centres the range on the first swap of a block. Built: in a changing-fee pool the fee of each swap is `min(cap, base + gap x gapSlope + move x moveSlope)`, cap at most 1%, returned as v4's LP-fee override (the third return value of `beforeSwap`; the return delta is not used for it). The setting `flow`, fixed at OPEN, says which swaps pay the gap term: 0 every swap, 1 only those that move the pool's price away from Chainlink's, 2 only those that move it back. A fixed-fee pool keeps its fixed fee. Built: waiting swaps (`park`, `takeBack`): an exact-input swap is first filled from tokens parked the other way, at Chainlink's price, for half the fee, which goes to the providers; this is the returned delta, and `HookSwap` is emitted. A wait is made by a verb, not by hook data. Built 2026-11-20, not yet deployed: a wait may name a limit price (the worst Chainlink price its owner accepts) and an expiry; a wait whose limit is not met keeps waiting. Waits with a limit stand in a line of their own, per pool and direction, and one swap takes four steps in all, the plain line first. So no number of limited waits delays a plain wait by a single swap. Only a wait that chose a limit can be slowed: by the plain line using the steps, and by limited waits ahead of it whose limit is not met (the one at the head of that line is moved to the back, one per swap, so with N of them ahead it waits about N swaps that reach that line). A wait of dust that has nothing to give counts as done. |
| SWAP, after | Built: fills the limit orders the swap carried the price across (at most 32 tick-spacings per swap; a failure is logged and never refuses the swap). Built: receipts. A pool that turned receipts on at OPEN (any payee, only a registry's credential holders, or only inside a time window; optionally through one router whose `msgSender()` is the payer) writes one `Receipt` for a swap whose hook data is `abi.encode(payee, orderRef)`, carrying the swapper's whole delta. Bad, refused or repeated data leaves `ReceiptRefused` and the swap goes through. |
| Standing orders (`runOrder`, `cancelOrders`) | Built, on a pool that turned them on at OPEN. A provider signs (EIP-712) an exit of their OWN shares when Chainlink's price is at or below (`EXIT_BELOW`) or at or above (`EXIT_ABOVE`) a trigger, with the least they accept and a tip of at most 20 basis points for whoever runs it. Anyone may run it once it is triggered. The signed message carries the provider's address, so no one else's order, however alike, can use it up. `cancelOrders`, or moving shares out, raises the provider's epoch and kills every order signed before. The provider's own `exit` never needs an order. |
| Swap-fee share (`claimShare`) | Built. A pool may set `shareBps`, at most 30% of the swap fees the range collects, for up to eight named recipients, fixed at OPEN. It is apart from the curator's fee (at most 20% of the gain). Nothing is sent inside JOIN, LEAVE, SETTLE UP or a swap: a recipient takes what it is owed with `claimShare`, so a recipient that refuses payment blocks only its own claim. |
| Plug-in | Built. A pool may name one contract, fixed at OPEN, that is told of every JOIN, LEAVE and share transfer (`onMandate`, at most 100,000 gas, its answer ignored). A plug-in that reverts or burns its gas is skipped with `PluginSkipped`; a call sent with too little gas to tell it is refused (`PluginGas`), so a notice cannot be starved. A plug-in moves no money. |
| Strategy registry | Built: `StrategyRegistry`, a list of curators with an owner whose every change waits 48 hours in public (`propose`, `cancel`, then anyone may `execute`). A pool that names a registry opens only if its curator is listed; a curator removed later makes the pool close-only (`CloseOnly` on JOIN; exits, swaps and settling go on). A registry that reverts or answers badly stops new money only. |
| Gate (who may put money in) | Built, fixed at OPEN: none; a LIST (a Merkle root; anyone sends `admit(key, account, proof)` once per account); or a VERIFIER contract asked `allowed(account)` on every JOIN with 30,000 gas, where only the exact word 1 is a yes and a revert, a burn of the gas or any other answer is a no. It asks about the account that will HOLD the shares, on JOIN and on SWITCH's join side, never about the payer, and never on leaving, orders, waits, claims or share transfers. A gated pool and a close-only pool refuse liquidity added from outside the hook (`OutsideLiquidity` in `beforeAddLiquidity`). Wrong combinations are refused at OPEN (`BadGate`). |
| Native ETH | Built: a pool may have `address(0)` (ETH) as currency0. JOIN, PLACE and PARK are payable, spend only the ETH that call sent, and return the rest by `call`. |
| Stats (URC-3) | Built: `MandateStats`, a separate contract with no owner and no state, answers `IHookStats` reads for a pool: reserves are the providers' range at the pool's price plus the pool's idle claims. Limit-order and waiting-swap escrow, which belongs to each owner, is not counted. |
| Limit orders (`place`, `cancel`, `take`) | Built, on every pool: one tick-spacing wide, on the far side of the price, in a position of their own. |
| STEER by the rule | Built. Keeps the width, centres on Chainlink's tick, once per block. |
| STEER by a signed range | Built: EIP-712 over chain, hook, pool, range, nonce and deadline; the curator's key or ERC-1271; used once; one move per block; inside the bounds. |
| SETTLE UP | Built: clawback, vest, fee. Built: the fee split. A pool opened with `openWith` and a split list shares each released fee with up to eight named recipients, in basis points of that fee, and the curator keeps the rest; opened with `open`, the curator gets the whole fee. The lists (`Store.Lists`: the fee split and the swap-fee share) are fixed at OPEN. |
| LEAVE (`exit`) | Built. Pays the slice of the range and of idle in kind. Needs no price. |
| SWITCH (`switchPool`) | Built, between two pools of the same pair on this hook. The caller names the shares to burn and the shares wanted; the exit must cover the join; the rest comes back. |
| TRANSFER | Built: `transfer`, `transferFrom`, `approve`, `setOperator`. |
| Refused at OPEN | A changing-fee pool without a valid curve, or a fixed-fee pool with one (`BadCurve`). A share above 30%, a share without a list or a list without a share (`BadSplit`). A curator not on the named registry (`NotListed`). A plug-in address with no code (`BadPlugin`). Bad receipt settings (`BadReceipts`). |
| Deployment | Live on Unichain Sepolia (chain 1301), a test network, since 2026-11-21: the hook `0x2a66693F77B68fefAF8C4d4f5646FEa3618968C8` (its low 14 bits are `0x28C8`), built from main as it stands, its six linked libraries, and the price source `0xEb058222b2BA213696D1E03CC0B96a7849Db4970` with native ETH and Circle's test USDC on it. Sent from the owner's keystore by `script/unichain-sepolia.sh` after a rehearsal on a fork, every new contract source-verified on Uniscan in the same run, the sent bytes checked against a rebuild of the commit, and read back from the chain into `deployments/1301.mandate.json`. The ETH/USDC pool `0x28c72b0e782b37cc59b91fae109b1aaec7e767ba38a6ba9a658a852349ad0150` is open on it since the same day (spacing 20, a range of 2,000 ticks, about 10% each side of Chainlink's price), every setting on, seeded with 0.002351447814999798 ETH and 4.045420 USDC, with the strategy registry `0xbDfE238CDf0c5497Af008ba9CeC5dE8a1034f236` and the stats helper `0x3140fC44ab369853D633e39e10698Dc14AA5628F` (both verified); anyone can join it with test coins they get for free. A test pool has nobody trading its price back to Chainlink's, so joins pause when the two are more than 60 ticks apart; `script/nudge.sh` moves it back while Chainlink's price is still inside the range. Nothing is on a main network. |
| CI | `forge test` on 2026-11-20, after AgentFloat, printed `514 tests passed, 0 failed, 0 skipped` across 49 suites, with no warning. `install-deps.sh` was run on a clean clone earlier (192 tests passed there). `.github/workflows/ci.yml` runs on GitHub; its result is read from the Actions page, not from this file. |
| One-sided join (`StockDoor.joinOne`) | Built, in the helper, not the hook (the hook never swaps for anyone). Pay one token; the door swaps the part the pool's mix needs through the pool itself, settles up, joins with what it holds and sends the rest back in kind. Measured on 1e17 at a price of one: 2,454,275,391,130 + 50,743,293,764 came back (about 0.0025%). Two guards bound a pushed price: `minShares`, and the hook's own rule that refuses a JOIN further than offsetMax from Chainlink. Two ERC-20s only; not into an empty pool. |
| Robinhood Chain (`StockGate`, `StockDoor`, `StockLens`, `StockShelf`) | Built, not deployed. `StockGate` is the hook's price source on Robinhood Chain (Chainlink, each stock token's own pause and multiplier-change reads, a print limit per stock so a closed market's last print stops pricing, a jump guard over two rounds), lets a person join paying any listed token (`enter`) or swap one listed token for another (`swap`) through a pinned route at no less than Chainlink's price less a band, and lets its owner replace a feed or a route only through a public wait of at least a day. `StockLens` is a read-only view for holders. `StockShelf` places a holder's ladder of one-token limit orders in one call. Tested offline (96 tests in 7 suites: `StockGate.enter`, `StockGate.price`, `StockLens`, `StockShelf`, `Stock.paused`, `StockDoor`, `StockDoor.one`) and on a fork of the real chain (14 tests: real tokens, feeds and pools). See "Tokenized stocks on Robinhood Chain". |
| Price source | Built: `ChainlinkSource`, one Chainlink USD feed per coin (roundId, answer, updatedAt and decimals read; the pool's maxAge decides freshness), add-only with a public wait, optional sequencer check. Tested against mock aggregators, and on a fork of Unichain Sepolia (chain 1301) against the REAL ETH/USD and USDC/USD feeds and the real PoolManager: `test/fork/UnichainSepolia.fork.t.sol` (runs only when `UNICHAIN_SEPOLIA_RPC` is set; on 2026-11-16 it read ETH at 1,820.4978 dollars and matched the feeds within a millionth; a one-token change to the price formula turns it red). Most hook tests still use a settable stand-in behind the same interface. |
| Price for a chain with no feed | Built as contracts, tested with stand-ins for the forwarder and the CCIP router: `PriceRelay` (feed-shaped, immutable; written only by one CRE workflow through the forwarder, by the CCIP mirror, or by anyone re-reading a feed on the same chain) and `PriceMirrorSender` / `PriceMirrorReceiver` (the CCIP fallback). They import Chainlink's own CCIP library and interfaces and CRE `IReceiver` (chainlink-ccip f560834, chainlink-evm e640e1c, pinned in `install-deps.sh`), and the report metadata layout was read in Chainlink's `KeystoneForwarder`. NOT done: no forwarder, router, selector or feed address is in the code (all constructor arguments); the CRE workflow in `cre/price-relay/` is source only, never simulated or deployed; nothing was run against a real forwarder or router. |

On a test network only (above). `lib/` is not in the repository: the libraries are forge-std, hookmate, openzeppelin-contracts and uniswap-hooks (which brings v4-core and v4-periphery).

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
| `open`, `openWith` | only the curator named in the settings | sane settings, a source on the approved list, a live price, the pool not open yet; with a registry, the curator listed; `openWith` also takes the fee-split and swap-fee-share lists | start at any price but Chainlink's |
| `join` (payable for an ETH pool) | anyone | pool open, deadline not passed, live price, the pool's price within `offsetMax` ticks of Chainlink's, capacity, not close-only; in a gated pool the HOLDER (`to`) is admitted (LIST) or allowed right now (VERIFIER) | take more than the caller's maximum, or take from anyone but the caller; keep ETH the call did not spend; let a holder in because the payer is let in |
| `admit` | anyone, with a Merkle proof | a LIST pool, a proof with no zero element that shows the account's leaf under the root fixed at `open` | admit any account but the one the proof shows |
| `runOrder` | anyone, with an order the holder signed | standing orders on for the pool, deadline, the holder's current epoch, unused, Chainlink's live price across the trigger, the holder gets at least the signed minimums | withdraw anyone's shares but the signer's, pay a tip above 0.2%, run twice, or use up another holder's order (the holder's address is in the signed message) |
| `cancelOrders` | anyone, for their own orders | | |
| `claimShare` | a recipient of the pool's swap-fee share | something owed | pay anyone but the recipient, or pay twice |
| `exit` | the holder of the shares | deadline not passed | be blocked: no gate, no pause, no fee, no price needed |
| `steer` | anyone, or only the sender the curator's signature names | fresh nonce, deadline, the named sender (if any), not moved this block, live price, pool price near it, range inside the bounds | move the range outside the bounds, use a signature twice, or send a range signed for someone else |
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
    J["Money (JOIN) and Curation (re-centre)<br/>add the hook's own liquidity<br/>JOIN asks the gate about the holder,<br/>and refuses CloseOnly"] --> K["callback skipped by v4: the hook is the caller"]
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

## CROPS

Four questions, each answered by a code path, and what is not met said plainly.

| | Guarantee | Enforced by | Not met |
|---|---|---|---|
| **C** control | No admin, pause or upgrade in the hook | `src/Mandate.sol` has no owner, no setter and no proxy; the libraries are linked at compile time; a pool's settings are written once in `Opening.open` and no function writes them again | The price source has an owner. It can only ADD a coin's feed (`ChainlinkSource.addCoin`, add-only, public wait), but a coin it never adds can never have a pool. A pool that names a `StrategyRegistry` gives that registry's owner one power: removing the curator, after 48 hours in public, makes the pool close-only. It cannot touch money or stop an exit |
| **C** | An exit is always open | The address has no remove-liquidity bit (`test/Mandate.address.t.sol`); `Money._exit` reads the price only to decide whether to TRY SETTLE UP, and that try cannot stop it; invariants `noExitOfTheSequenceEverFailed` and `everyHolderCanLeave_withAnyPrice` | A token that can freeze the hook's or the PoolManager's address, or that its issuer pauses, blocks every exit that would pay any of that token, the other token with it, until it is lifted (`test/Stock.paused.t.sol`) |
| **C** | The curator cannot censor or take | The curator can only `open` and sign ranges, and every range must pass `Compass.inside` against bounds fixed at `open`; no curator function touches shares, exits or swaps; the fee is capped (`FeeBook.MAX_FEE_BPS`), vested and clawed back | A curator can stop steering; the pool then sits where it is and providers leave or `switchPool` |
| **C** | No keeper, server or script of ours is needed | The rule runs inside `beforeSwap`; `settle`, `steer` (with a signature) and `PriceRelay.poke` are callable by anyone; `exit` is one call to the hook from any wallet or block explorer | JOIN, SETTLE UP and range moves need a live Chainlink price: they stop while a feed is stale. The CRE workflow that would feed a relay is not deployed |
| **O** open | Builds and tests from this repository | `install-deps.sh` pins the libraries by commit; `forge test` needs no key, no `.env` and no network | MIT (`LICENSE`, and `SPDX-License-Identifier: MIT` in every Solidity file the repository owns). CI runs on every push |
| **P** privacy | The hook learns and stores nothing about a person | The only callback that reads `hookData` is the receipt (a payee and an order reference the swapper chose to send; it is emitted, not stored, except a used-reference flag); no storage holds anything but addresses, balances and pool numbers (`src/libraries/Store.sol`; a LIST gate stores only a root and which addresses were admitted); there is no server and no analytics; the front end in `app/extend/` is a static export (no API route) whose only network calls are the chain's RPC and the visitor's own wallet | Everything is on a public chain: addresses, amounts and times are visible to all. A VERIFIER gate tells the verifier contract each holder's address on every JOIN. No privacy layer is built |
| **S** security | The hook keeps no tokens and no keys | Money is a position and ERC-6909 claims inside the PoolManager (invariants `theHookHoldsNoTokensButGifts`, `theIdleBookIsCoveredByTheHooksClaims`); shares sit in the holder's own account; one action at a time (`guarded`, `test/Mandate.guard.t.sol`); no key or `.env` in the repository | No outside audit. The signed range, the limit orders, the guard, `StockDoor`, `ChainlinkSource` and `PriceRelay` have focused tests and sabotage mutations but no fuzz test of their own |

## Use with NFTX (Robinhood Chain, 4663)

Not deployed and not rehearsed. This is how the pieces fit, and what must be true first.

An NFTX floor token is a plain ERC-20: one NFT of a collection goes into NFTX's Locker and one floor token comes out; burning one redeems an NFT. Mandate does not attach to NFTX's own pools (a v4 pool names exactly one hook). It opens its OWN pool, floor token against USDG or another ERC-20, with `key.hooks` = Mandate.

1. **Mint** the floor token through NFTX (their Locker; read its function names from NFTX's verified source, none are assumed here).
2. **Open** the pool with `script/NftxPair.s.sol`. Every address is an environment variable: the hook, the floor token, the quote token, the price source. Confirm each on chain first.
3. **Provide** liquidity with `join`, leave with `exit`, both through Mandate.
4. **Redeem** NFTs for floor tokens through NFTX, outside Mandate.

**The price.** Mandate opens a pool only at a live Chainlink price. No Chainlink feed for an NFT collection's floor is known to this repository, so today the script stops with "no live Chainlink price for this pair" and the pool cannot open. A `PriceRelay` could carry one only if a Chainlink feed or a Chainlink CRE workflow for that floor exists; none is invented here.

**Artwork and traits.** The hook stores no art. An app reads a collection's tokens and traits from NFTX's public read-only API (`/v1/4663/collections/{collection}/tokens`, `/tokens/{id}`, `/traits`); whether it returns image URLs is unconfirmed.

## Tokenized stocks on Robinhood Chain (4663)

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

### StockGate: the price and the way in, in one contract

Not deployed. `src/helpers/StockGate.sol` is the one contract Robinhood Chain needs beside the hook and the door (21,395 bytes of runtime, `python3 script/sizes.py .forge/out`). It has three jobs (the third, `swap`, is described further down):

- **The price.** A pool opened with `source` = the gate reads its price from the gate, and the gate is the hook's sources list on that chain (the hook is built naming it; it vouches only for itself). Each coin has one Chainlink USD feed. For a stock token it first reads `oraclePaused()` and `effectiveAt()` (ERC-8056), each with exactly 40,000 gas and room for one 32-byte word: a call that fails or answers less than a word reads as no answer, and a longer answer is never copied. There is no price while the issuer pauses its oracle, within `window` seconds of a multiplier change, or after a change has applied while the feed is still older than it. A feed answer more than `jumpBps` from either of the two rounds before it is no price either (an odd value printed twice is still refused; printed three times it is the new level). Each stock coin is added with a print limit of at most 12 hours: an answer older than that is no price, whatever the pool's `maxAge` (which has to be longer than the feeds' one-day heartbeat). So a closed market's last print stops pricing joins, waiting swaps and standing orders within hours, not days; swaps and exits carry on. A call left with too little gas for the reads gets no price, so the gas a caller picks cannot choose the answer (a test sweeps the gas from 20,000 to 120,000 in steps of 50 against a token that reverts when short).
- **The way in.** `enter(key, payIn0, tokenIn, amountIn, minShares, deadline)` takes any token the gate lists, native ETH included. The token goes through the one route pinned for its pair (up to three v4 pools, each hookless or on this hook, every one taking the whole amount). What arrives must be at least Chainlink's price less the band (`BelowFeed`). Then `StockDoor.joinOne` joins with it. The shares go to the person and the rest comes back to the person; the gate holds nothing after a call. The gate never sends ETH: native ETH only comes in, as the amount, and is paid to the PoolManager in the same call; a native-ETH pool and native ETH as `swap`'s token out are refused (`NotForNative`).

Its tables (`addCoin`, `addRoute`): each entry counts after a wait fixed at construction and can never be removed. A coin's feed or a pair's route can be replaced, never at once: `replaceCoin` and `replaceRoute` only queue the new entry, the one in place serves until the replacement wait has passed (the same wait, and at least one day) and anyone calls `applyCoin` or `applyRoute`. Without that, a route pinned to a thin pool, or a feed Chainlink retires, would be stuck for ever, because the hook can never name another price source. Leaving never touches it: `exit` on the hook needs no price. The deploy circle (the hook names the gate, the gate names the door, which names the hook) is broken by the deployer's nonces. The hook takes nonce `n`, the door `n + 1` and the gate `n + 2`, so the gate's address is known before the hook is built (`docs/INTEGRATING.md`).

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

### What a holder of a lot of one stock can do, and how much one call takes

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

### StockGate.swap

`swap(tokenIn, tokenOut, amountIn, minAmountOut, to, deadline)` sells one listed token for another through the pair's pinned route (the same routes `enter` takes) and sends what arrives to `to`. It is refused under Chainlink's price less the band (`BelowFeed`), under the caller's own minimum (`TooLittle`), and on a price that is missing, guarded or older than 90,000 seconds (`NoPrice`). A Mandate pool on the route fills the swap first from sales waiting there, at Chainlink's price. On the fork, 1 TSLA bought 349.605508 USDG against a Chainlink value of 350.012500, and the same swap was refused after a 250 TSLA sale pushed the route's pool.

### StockLens

`src/helpers/StockLens.sol` is read-only: no state, no owner. `coin(token)` shows whether the gate lists the token, its feed's last answer and its age against the coin's print limit, the issuer's oracle pause and token pause (two different switches, shown apart), and the ERC-8056 multiplier with any scheduled change and its date. `position(key, holder)` shows the two amounts an exit of the holder's shares pays at the pool's price now (equal to the hook's exit to the unit when no fees are waiting to be collected; a test compares them), and each stock amount in underlying shares (the amount times the multiplier). On the fork the lens read NVDA's multiplier as 1000775159164630595 (18 decimals; last change applied at 1788998430) and TSLA's as 1000000000000000000.

### StockShelf

`src/helpers/StockShelf.sol`: `shelve(key, zeroForOne, firstTick, rungs, amountPerRung, deadline)` pulls `rungs x amountPerRung` of the one token and places one order per tick spacing, upward from `firstTick` when selling currency0 and downward when selling currency1, each through the hook's `placeFor` with the caller as its owner. The shelf has no state and holds nothing after the call; every order is the holder's own on the hook's ledger, so only the holder cancels one (`cancel` on the hook), and the hook pays fees and proceeds to the holder. `takeAll(key, zeroForOne, ticks, epochs, owner)` asks the hook to pay the owner's filled rungs; anyone may call it. Tested: a buyer who carries the price across 3 of 10 rungs pays exactly those 3, the other 7 cannot be taken, and the 6 the price never reached come back whole (`test_aBuyerCrossingThreeOfTenRungs_paysExactlyThoseThree`). On the fork a holder of 100 TSLA and no USDG shelved ten rungs while the gate had no price, a buyer crossed three, and the holder was paid 10,628.806435 USDG against 10,501.854346 for 30 TSLA at the first rung's own price.

What a holder should know, plainly. The position is a mix of the stock token and the dollar token, not the stock alone. As the stock's price rises the range sells stock for dollars; as it falls the range buys more stock. Against simply holding, that is a loss when the price moves, and the swap fees may or may not make up for it. A standing order is a guard only once Chainlink's price is live again: a gap at the open is filled at the price then. Nothing here is a promise of earnings.

What an issuer's pause does. A token whose issuer can pause it is the one exception, and it is the token's, not the hook's: an exit pays both tokens in one call, so while such a token is paused an exit that would pay any of it reverts whole, the other token with it. Nothing is lost, the shares can still be transferred, an exit that pays none of the paused token goes through, and the exit pays in full once the pause is lifted (`test/Stock.paused.t.sol`). Robinhood Chain's stock tokens have a `paused()` switch.

### AgentFloat: an agent's money, kept by its owner

Not deployed. `src/helpers/AgentFloat.sol` (18,852 bytes of runtime, `python3 script/sizes.py .forge/out`) lets an owner give an AI agent a float: dollars the agent may move inside limits the owner set, checked on chain. Every coin and every share stays in the owner's wallet. The contract moves them from the owner to the owner (dollars to a stock and back, dollars to pool shares and back) or from the owner to a payee, and holds nothing after a call. The agent's own key holds nothing.

- `open(terms)`: the owner names the agent, the dollar token, an expiry, a period with a spend cap and a trade cap, a short burst window with its own cap (for example $10 a minute, so an agent stuck in a loop cannot spend the period's cap in seconds), a buffer of dollars that `buy` and `joinPool` must leave in the wallet, and a slip under Chainlink's price (at most 1,000 basis points). The terms never change; `close(id)` ends the agent's power at once.
- `pay(id, to, amount, ref)`: dollars from the owner to a payee the owner allowed (or to anyone, if the owner chose `anyPayee`), never to the agent itself.
- `buy` and `sell`: dollars to an allowed coin and back, through StockGate's pinned Uniswap routes, never under Chainlink's price less the owner's slip, nor under StockGate's own band.
- `joinPool` and `leavePool`: dollars into a Mandate pool of dollars and an allowed coin through the door's one-sided join, and back to dollars; only while the pool's price is within the owner's slip of Chainlink's and that price is younger than the pool's `maxAge`.
- `left`, `burstLeft` and `plan` are reads for the agent: what it may still move, and how many dollars to bring back or put away so the wallet keeps between one and two buffers.

Tested: 33 tests in `test/AgentFloat.t.sol`, one of them a fuzz test that the burst cap is never passed inside a window; 41 sabotage mutations, all red. On a fork of Robinhood Chain at block 119,593,279 an agent paid an API 5 USDG, bought TSLA with 500 USDG (1.427171210179501041 TSLA, worth 499.502787 USDG at Chainlink's prices), put 200 USDG into the NVDA pool and took it out again as 197.755437 USDG, and the float held nothing after (`test_fork_anAgentFloat_paysBuysTSLA_joinsAndLeavesTheNVDAPool_holdingNothing`).

What an owner should know. `leavePool` moves the owner's shares through this contract for one call, and the hook ends every standing order a wallet signed when shares leave it, so a float's owner should be a wallet kept for the float. The owner's own exit never goes through the float.

## Use it from your app

`docs/INTEGRATING.md` is the guide for any app, the owner's or a stranger's: who may call which verb, one example call per verb with every address from the environment, the events to listen to, and what is not built. There is no allowlist and no key of ours between an app and the hook. The helper `StockDoor` gives a one-transaction join, with two tokens or with one (`joinOne`); on Robinhood Chain, `StockGate.enter` joins paying any listed token; a holder leaves with `exit` on the hook itself. An app or an agent reads one file, `app/extend/public/mandate.agent.json` (served at `access0x1.com/hook/mandate.agent.json`): the chain, the addresses once the deploy is read back, every read, the writes the pages build, every error and event with the linked libraries' included, and the rules. `script/agent-file.py` generates it from forge's build and `script/analyze.sh` stops when it is stale. `IMandate` declares the hook's events and errors only.

## Attribution

An app can attribute its transactions with a builder code (Base Builder Codes, ERC-8021): a short data suffix appended to the end of the calldata. The code is the app's own public identifier and lives in its environment (`BUILDER_CODE`), never in a contract.

| Piece | State |
|---|---|
| `sdk/attribution.ts` | Built: encodes, appends and decodes the Schema 0 suffix; no dependencies; `node --experimental-strip-types sdk/attribution.test.ts` passes 13 assertions, including the draft's own example |
| `script/suffix.sh` | Built: prints the same bytes for `BUILDER_CODE` in a shell; `script/deploy.sh handoff` shows how a `cast send` carries it |
| The hook | Needs nothing: `test/Attribution.t.sol` shows a JOIN with the suffix does exactly what it does without |
| Not verified | The layout comes from the ERC-8021 draft (ethereum/ERCs pull request 1209, not merged when read on 2026-11-16) and may change. No transaction with a suffix was sent, so no indexer has confirmed an attribution. A `forge script` deployment cannot carry a suffix. Schemas 1 and 2 are not built |

## The proof, with the commands

Tests and sizes re-measured on 2026-11-20 with forge 1.8.3 and solc 0.8.38 (cancun, `via_ir = false`, optimizer runs 1,000,000 since `8a34883`, `bytecode_hash = "none"`, 10,000 fuzz runs, invariants 64 runs of 64 calls): `forge test` printed `Ran 49 test suites ... 514 tests passed, 0 failed, 0 skipped` with no warning, and `python3 script/sizes.py .forge/out` printed the sizes below. The sabotage figures further down are from the full run of 2026-11-20 and the AgentFloat run of the same night.

**Tests.** `forge test`: 49 test suites, 514 tests passed, 0 failed, 0 skipped. `test/Mandate.audit.t.sol` holds one test per finding of the cold audit of 2026-11-17 (A1 to A5; A6 and A7 are in the signed and native suites), each red on the code the audit read (`FIXES.md`). `test/Mandate.stranger.t.sol` calls every state-changing external function of the hook and of its helpers as an account with no role, no signature and no allowance; each one reverts or changes nothing that belongs to anyone else (17 tests; an earlier one, a stranger leaving through the stock door, went with the door's exit, and one was added for the door's one-sided join). It found that the standing order's signed message did not carry the holder's address (fixed; `FIXES.md`). `test/Mandate.gate.t.sol` has 14 tests, one of them fuzzed over every account. Of the parts added after the 175-test core, these have focused tests and sabotage mutations but no fuzz test of their own: the signed range, the limit orders, the guard, `StockDoor`, `ChainlinkSource`, `PriceRelay` and the donation; the one-sided join has a fuzz test over amount, side and pool price (`test/StockDoor.one.t.sol`, 11 tests); StockGate's entry has a fuzz test over amounts (`test/StockGate.enter.t.sol`); the fee curve and the fee split are fuzzed in their pure suites (`FeeCurve`, `FeeSplit`). Every other part has at least one fuzz test. Forge picks a new fuzz seed on every run without `--fuzz-seed`; one such run (seed `0x61fde1fe…c1bb`) found a wrong rule in a FeeBook fuzz test, which is corrected and pinned (see `FIXES.md`). The fork suites talk to a chain only when `UNICHAIN_SEPOLIA_RPC` or `ROBINHOOD_RPC` is set; without it each of their tests returns at once and counts as passed.

| Suite | Tests |
|---|---|
| `test/AgentFloat.t.sol` | 33 |
| `test/Attribution.t.sol` | 1 |
| `test/ChainlinkSource.t.sol` | 4 |
| `test/CuratorRecipe.t.sol` | 3 |
| `test/Compass.t.sol` | 14 |
| `test/FeeBook.t.sol` | 19 |
| `test/FeeCurve.t.sol` | 3 |
| `test/FeeSplit.t.sol` | 7 |
| `test/Ledger.t.sol` | 14 |
| `test/Mandate.address.t.sol` | 6 |
| `test/Mandate.audit.t.sol` | 8 |
| `test/Mandate.donate.t.sol` | 4 |
| `test/Mandate.exit.t.sol` | 24 |
| `test/Mandate.fee.t.sol` | 6 |
| `test/Mandate.gas.t.sol` | 1 |
| `test/Mandate.gate.t.sol` | 14 |
| `test/Mandate.guard.t.sol` | 2 |
| `test/Mandate.invariant.t.sol` | 1 |
| `test/Mandate.join.t.sol` | 19 |
| `test/Mandate.native.t.sol` | 11 |
| `test/Mandate.open.t.sol` | 22 |
| `test/Mandate.orders.t.sol` | 5 |
| `test/Mandate.plugins.t.sol` | 11 |
| `test/Mandate.receipts.t.sol` | 13 |
| `test/Mandate.registry.t.sol` | 7 |
| `test/Mandate.settle.t.sol` | 17 |
| `test/Mandate.share.t.sol` | 7 |
| `test/Mandate.signed.t.sol` | 3 |
| `test/Mandate.split.t.sol` | 8 |
| `test/Mandate.standing.t.sol` | 20 |
| `test/Mandate.steer.t.sol` | 12 |
| `test/Mandate.stranger.t.sol` | 17 |
| `test/Mandate.transfer.t.sol` | 6 |
| `test/Mandate.waits.t.sol` | 15 |
| `test/MandateStats.t.sol` | 6 |
| `test/PoolMath.t.sol` | 12 |
| `test/Price.t.sol` | 10 |
| `test/PriceMirror.t.sol` | 8 |
| `test/PriceRelay.t.sol` | 3 |
| `test/Range.key.t.sol` | 2 |
| `test/Stock.paused.t.sol` | 4 |
| `test/StockDoor.t.sol` | 3 |
| `test/StockDoor.one.t.sol` | 11 |
| `test/StockGate.enter.t.sol` | 31 |
| `test/StockGate.price.t.sol` | 34 |
| `test/StockLens.t.sol` | 9 |
| `test/StockShelf.t.sol` | 7 |
| `test/fork/RobinhoodChain.fork.t.sol` | 15 |
| `test/fork/UnichainSepolia.fork.t.sol` | 2 |

**Sabotage.** `script/sabotage.sh` breaks one rule at a time in `src/` and requires a failing test (a mutation that only breaks the compile does not count). It has 390 mutations (`ANCHORS_ONLY=1 bash script/sabotage.sh` printed `sabotage: 390 red, 0 not caught or not applied` on 2026-11-20, which counts them; no test runs in that mode). All of them were run in one go on 2026-11-20, on the code of `cf2a0c8` with 347 mutations: `sabotage: 346 red, 1 not caught or not applied`. The survivor was `stockgate-a-short-answer-counts`: no test had a token whose read succeeds but answers less than a word. Two tests were added (`test_price_aTokenReadThatAnswersShort_countsAsClear` and `test_addCoin_aTokenWhoseReadsAnswerShort_isNoStock`, each with an answer of no bytes and one of 31), and the mutation is red, run alone. The lens reads tokens the same way, so two mutations of that rule were added for it (`lens-a-short-answer-shown`, `lens-a-failed-read-shown`) with one lens test; both are red. The 41 AgentFloat mutations were run on their own the same night (`bash script/sabotage.sh float-`): `sabotage: 41 red, 0 not caught or not applied`; after the float's basis points and its 1e18 were named as constants, its three price-band mutations were run again (`float-near`): 3 red. No mutation survives. It runs with 256 fuzz runs and 32 invariant runs per mutation.

**Sizes.** `script/sizes.sh` (`forge inspect <contract> deployedBytecode`), bytes of runtime code (the limit is 24,576):

| Contract | Runtime bytes (limit 24,576) |
|---|---|
| `Mandate` (the hook) | 23,959 |
| `Opening` (library) | 14,665 |
| `Money` (library) | 24,208 |
| `Curation` (library) | 20,509 |
| `Swapping` (library) | 8,376 |
| `Orders` (library) | 11,997 |
| `Waits` (library) | 10,841 |
| `StockDoor` (helper) | 11,897 |
| `StockGate` (helper, Robinhood Chain) | 21,395 |
| `StockLens` (helper, read-only) | 7,142 |
| `StockShelf` (helper) | 5,569 |
| `AgentFloat` (helper, Robinhood Chain) | 18,852 |
| `MandateStats` (helper, URC-3 stats) | 5,293 |
| `StrategyRegistry` (helper) | 1,661 |
| `ChainlinkSource` (price source) | 4,408 |
| `PriceRelay` | 3,364 |
| `PriceMirrorSender` | 2,946 |
| `PriceMirrorReceiver` | 1,675 |

**Arrakis.** Whether Arrakis's v4 module accepts a pool on a hook with the mask `0x28C8` (it has a return-delta bit) is NOT tested: no module address could be verified from here, and none is guessed. Nothing in this README claims compatibility.

**Not checked.** The Mermaid diagrams were not rendered locally (no renderer on the build machine, no network). The second stage of the deploy rehearsal (replaying the transactions) was skipped. A clean clone was last installed with `install-deps.sh` and tested at 192 tests, not since. The CCIP mirror and the CRE relay were tested against Chainlink's mocks and a stand-in forwarder, never a real router or forwarder. No deployment.

Readings taken where the written plan was silent are in [`FIXES.md`](FIXES.md), one dated line each.

## Licence

MIT, `LICENSE`: copyright 2026 Access0x1. It is an open-source licence approved by the Open Source Initiative, which is what the Ethereum Foundation's CROPS ("open source") asks of code, and it is the licence Uniswap's own hook template, `v4-periphery`'s hook base and OpenZeppelin's `uniswap-hooks` use.
- **What the hook compiles from outside:** every `@uniswap/v4-core` and `@uniswap/v4-periphery` file the hook imports is MIT, with one exception, `v4-core/src/libraries/Position.sol` (BUSL-1.1, which is not an open-source licence). The hook no longer imports it: `Range.sol` writes the PoolManager's position key out itself, and `test/Range.key.t.sol` proves the two equal over random inputs. That test is the only place the file is read, and tests are not deployed. The Chainlink CCIP and CRE interfaces and OpenZeppelin's contracts are MIT.
- **The front end** in `app/` keeps its own licence: MIT, copyright GitHat Inc. (`app/LICENSE`), byte for byte as published.
- **Not licensed here:** the PoolManager itself is Uniswap's and is under its own licence (BUSL-1.1 on `PoolManager.sol`); the hook only talks to it.

## Borrowed code

| What | Where | Licence | Pinned |
|---|---|---|---|
| GitHat's `immutable` template (the kit's pages, parts, calls table, record check and tree hash) | `app/`, every file outside `app/extend/` and `app/deployment.json`, byte for byte | MIT (`app/LICENSE`) | fleet commit `96766d1464b4366bd101a09a1391104357daf113`, tree hash `a9a542cdb25ff2a0abd2aa88935fa8f540397a7a6e1ef5e98963aaea788b9d1a` (269 files, `node app/scripts/verify.mjs`); the template is an unreleased draft, so no release is pinned yet |
