# Access0x1 Hook

![Access0x1 Hook: a range that follows Chainlink's price inside fixed bounds](docs/hero.svg)

**The Hookathon entry (project HK-UHI11-1185) is the build named `Hook`**: `src/Hook.sol`, live on Ethereum, Base, Unichain and Robinhood Chain at one address, `0x26d74318430E761643E81B6434b9dC89b9a868c0` (address bits `0x28C0`), with an ETH/USDC pool at a fixed 0.05% fee on Ethereum (pool id `0xffd4624d5e316b711b8ebd07c353b6959b4cb1c521633c0c7fa7e7e7b7c3e288`), Base (`0x2b8d35cd68f9d7c3f17744678907b8207c947134c48ba4b04fb1b0571512dec0`) and Unichain (`0x63a1067fe23b7f21372dc795c154cb4491ebc478e5457752d73edb48614f3694`) (`deployments/<chain id>.mandate.json`, `access0x1Hook`). It was submitted to Uniswap's routing allowlist and to the Hooklist on 2026-12-02. It is the second build of this repository's one source; the first, fuller build is the contract named `Mandate` (`src/Mandate.sol`), and most of this page describes that one: where the two differ, the table below says how.

The first build's contract is named `Mandate`: that is the name the explorers show for it, and the name a wallet shows when you sign a request for either build (the signing name is in the libraries both share). Its helpers `MandateFill` and `MandateStats` carry the same name. The contracts are immutable, so those names stay.

**One Uniswap v4 hook, priced by Chainlink.** Swappers pay a fee that follows the market. Providers hold shares of one range that
follows the price, collect every swap's fee, and leave any time with nothing but their shares.

- **Live** on Ethereum, Base, Unichain, Ink and Robinhood Chain at one address, `0x0e35514B94E46FBd75Db57606173f72B3E0628c8`
  (`deployments/*.mandate.json`). ETH/USDC pools are open on Ethereum, Base, Unichain and Ink. On Robinhood Chain no pool of the hook is open; StockStarter (`0x9c9b0dA6D44a22019324fc70Cc4E7Ad34ca9964E`, live since 2026-12-01) opens a stock's pool for any holder with one coin in one transaction.
- **Two builds of one source, two address masks.** `Hook` (`src/Hook.sol`, live on four networks at
  `0x26d74318430E761643E81B6434b9dC89b9a868c0`) is the build with nothing Uniswap's routing asks a form for; `Mandate`
  (`src/Mandate.sol`, the address above) adds two things on top of it.

  | | `Hook`, bits `0x28C0` | `Mandate`, bits `0x28C8` |
  |---|---|---|
  | Callbacks | beforeInitialize, beforeAddLiquidity, beforeSwap, afterSwap | the same four |
  | Swap returns-delta bit | none: it never returns a swap delta | `beforeSwapReturnDelta`, non-zero only when parked tokens fill a swap |
  | Fee | the pool key's fixed fee; a dynamic-fee pool is refused at `open` (`FixedFeeOnly`) | fixed, or a changing fee by the pool's own curve |
  | Parking a token (WAIT) | refused (`NoParkingInThisHook`) | yes |
  | hookData | not needed | not needed |
  | Everything else (open at Chainlink's price, one range that follows it, shares, limit orders, the curator's limits, the exit) | the same code, the same six libraries | the same |
  | Live | Ethereum, Base, Unichain, Robinhood Chain; pools on the first three; Sepolia (test) | Ethereum, Base, Unichain, Ink, Robinhood Chain; pools on four |

- **Try it:** [access0x1.com/hook](https://access0x1.com/hook) opens on Ethereum with real money; [access0x1.com/hook/?net=test](https://access0x1.com/hook/?net=test) uses the test pool on Unichain Sepolia, test coins.
- **Adding liquidity:** Liquidity enters through the hook's `join` and leaves with `exit` on the hook; a provider who joins holds the hook's shares, not a v4 position token. A gated or close-only pool refuses an add from outside the hook (`OutsideLiquidity()`); the five open ETH/USDC pools (two on Ethereum and two on Base, one of each pair curated by RangeDesk with tick spacing 20, and one on Unichain) have no gate and no registry (`settingsOf`, read 2026-12-01), so the hook does not refuse an outside add there. The LP fee is dynamic, capped at 1%, and is credited at the next join, exit, range move or public `settle`.

## Why someone puts money in the hook

Two reasons, each one a rule in the code, not a promise:

1. **Their money earns on Uniswap, more ways than one.**
   - A provider earns every swap's fee in the pool. The fee is higher while the pool is away from Chainlink's price, so the
     swappers who take the most from a pool pay the most (`beforeSwap`).
   - Waiting swaps that meet each other at Chainlink's price pay half the fee, and that half goes to providers too.
   - A stock holder can bring a Stock Token and keep it while it earns a pool's fees (StockLend, `docs/STOCK-LEND.md`, live on Ethereum Sepolia and Robinhood Chain testnet since 2026-12-01, not on a main network).
   - On the test networks, a dollar lender's USDG becomes the dollar half of those pools. Measured against holding syrupUSDG (4.9307% a year from
     Chainlink's own rate feed), a lender earns more once more than about half the pot is lent: 10.4625% at 75%, 14.742% at 90%.
     Below half lent, syrupUSDG pays more, and this README says so.
     Worked through for 1000 syrupUSDG (1020.99741 dollars): kept, it earns about 50.34 a year; brought over, it arrives as 1019.025735
     USDG (the swap costs 1.97) and earns 106.62 a year at 75% lent, 56.27 more (`docs/STOCK-LEND.md`).
   - A verified human (World ID) who swaps gets a tenth of the pool's lowest fee back from the pot; one who stakes lend shares in the LenderPot (on the test networks) gets a share of a tenth of StockLend's interest.
2. **They can always leave.**
   - `exit` needs nothing but the shares: no price, no permission, no one else, and it works on a weekend or with a feed paused.
   - The hook's address has no remove-liquidity bit, no owner, no pause and no upgrade, so nobody can lock a provider in.
   - Exit can wait on one thing: a paused Stock Token cannot leave a pool until its issuer lifts the pause.

**Privately, in three layers (Ethereum first):**

| Layer | What it hides | State on 2026-11-30 |
|---|---|---|
| Private reads (anon RPC), one press | Which pool or wallet a visitor looks at: once chosen, reads go over Tor and fail closed | Offered on every page of access0x1.com/hook through the EF demo gateway; since 2026-12-05 the pages read directly until pressed, and say so. We run no gateway and no cached server of our own. |
| Sealed swaps (Chainlink CRE Confidential) | A swap's pool, direction, amount, limit and recipient until it runs; only its hash is on chain (`seal`) | `PrivateSwap` live on Ethereum (`0xbfCf…D433`, verified); its workflow is built, tested and simulated against a fork of Ethereum (`docs/CONFIDENTIAL.md`) |
| Private sends (Flashbots Protect) | The transaction itself, from the public mempool until it is in a block | Every Ethereum send of ours goes this way |
| Private range choice (Chainlink CRE Confidential) | The strategy that picks a pool's range width; the width itself is public once written | `RangeDesk` 0x914f…a40F live on Ethereum and Base with a desk pool on each; its workflow `mandate-range-chooser` runs every ten minutes and has chosen a width twice on Base mainnet, where the hook moved the range ([640](https://basescan.org/tx/0x075f716165b20fe8925dd8cddb68d871ad994b684f24eeea42dcf5e17d1f2ed2), [600](https://basescan.org/tx/0xc73e21a9efe9527c2f30e939067450b4af604e2d89d61593b8b8a2049add0ac3), 2026-12-01); it holds, and writes nothing, while a pool is further from Chainlink's price than the hook's limit. No Arrakis vault uses it on a main network (`docs/CONFIDENTIAL.md`) |

These are not a shielded pool. Once a swap runs, its amounts are public on chain like any Uniswap swap, and the pages never say otherwise.

## In more detail

The hook is one Uniswap v4 hook for curated liquidity. A curator opens a pool and chooses its range's width inside bounds that are fixed when the pool opens; the hook places the range by what the pool holds. Providers join and hold shares of that one range. Chainlink is the only price the hook trusts. The hook has no owner, no pause and no upgrade, and an exit needs nothing but the shares.

It is Hookathon project HK-UHI11-1185 (Uniswap Hook Incubator, cohort 11), written from the start of the Hookathon. Start: commit `311d999` (tag `HK-UHI11-1185`, 2026-11-15), the root of this history, which adds only a three-line README; the end commit is the commit of the git tag `uhi11-submission`, which is made at submission (`docs/SUBMISSION.md`). Licence: proprietary, all rights reserved (`LICENSE`).

**Use it:** [access0x1.com/hook](https://access0x1.com/hook) runs on Unichain Sepolia, a test network. You can join and leave with free test coins, and every page reads the pool from the chain. Since 2026-11-29 the hook is one address on four main networks, `0x0e35514B94E46FBd75Db57606173f72B3E0628c8` on Ethereum, Base, Unichain and Robinhood Chain (each contract made by CREATE3 through CreateX, no proxy, nothing upgradeable), source-verified on Sourcify and on each network's explorer. Its ETH/USDC pool is open on Ethereum, Base and Unichain, each with its first deposit, and World ID's payback is set up on all four (the pot pays a swapper who holds the badge a tenth of the pool's lowest fee). Since 2026-12-04 it is on Ink too, at the same address, with its ETH/USDC pool open with a first deposit, the pot and the tip jar, and no World ID check. On Robinhood Chain no pool of the hook is open; StockStarter (`0x9c9b0dA6D44a22019324fc70Cc4E7Ad34ca9964E`, live since 2026-12-01) opens a stock's pool for any holder with one coin (the stock, USDG or another listed coin such as WETH; native ETH is refused) in one transaction ([`docs/ROBINHOOD.md`](docs/ROBINHOOD.md)). The daily draw's tip jar is live on all four networks for donations and tips; its VRF subscription and human check are unset (`subId()` and `human()` read zero on all four, 2026-12-01), so no draw runs. The kits sent before it are replaced and named once in [`docs/ON-CHAIN.md`](docs/ON-CHAIN.md). On Unichain Sepolia the fixed build's test kit is live since 2026-11-28 (hook `0x93cF29D3B67b89382a2E92585E3B1D10b543a8c8`, verified 9 of 9 on Uniscan; its ETH/USDC pool opened with its first deposit), with no pot, no World ID check and no draw on that kit; the earlier test deployment there is replaced and named once in [`docs/ON-CHAIN.md`](docs/ON-CHAIN.md). Every deployed address is in [`docs/ON-CHAIN.md`](docs/ON-CHAIN.md).

## Where it runs, and why

The first build is live on five main networks (Ink since 2026-12-04; the entry build is not on Ink); Arc has a fork rehearsal only. On the five the hook and its helpers have one address each, made by CREATE3 through CreateX
(the hook's bits are `0x28C8`), and the price source or gate is owned by the one Safe (`docs/ON-CHAIN.md`). Every address is read from the chain records (`deployments/<chain id>.mandate.json` once sent,
`deployments/<chain id>.rehearsal.json` before), never typed here.

| Network | What runs there | Why there | Now |
|---|---|---|---|
| Ethereum (1) | the hook, two ETH/USDC pools (tick spacing 10, and RangeDesk's desk pool at spacing 20), the pot, the tip jar, the floor helper | The deepest ETH and USDC on any network, and Chainlink's ETH / USD and USDC / USD feeds. Its sends go through Flashbots Protect, because its mempool is public | live at the one address since 2026-11-29; its two ETH/USDC pools are open, each with its first deposit (RangeDesk's desk pool since 2026-12-01); PrivateSwap is live (`deployments/1.mandate.json`, `docs/ON-CHAIN.md`) |
| Base (8453) | the hook, two ETH/USDC pools (tick spacing 10, and RangeDesk's desk pool at spacing 20), the pot, the tip jar, the floor helper | Where Access0x1, the first app to route through the hook, takes wallet payments; the Arrakis private-vault test passed on a Base fork | live at the one address since 2026-11-29; its two ETH/USDC pools are open, each with its first deposit (RangeDesk's desk pool since 2026-12-01; `docs/ON-CHAIN.md`) |
| Unichain (130) | the hook, an ETH/USDC pool, the pot, the tip jar | Uniswap's own network, a Hookathon partner, and the main network of the live test pool on Unichain Sepolia | live at the one address since 2026-11-29; its ETH/USDC pool is open with its first deposit (`docs/ON-CHAIN.md`) |
| Arc (5042) | the hook, a USDC/EURC pool, the pot, the tip jar (donate only: Chainlink's VRF is not on Arc) | The dollar network: Arc's own coin is USDC, so gas is paid in dollars and the pool's USDC side is the chain's money, not a bridged token; Circle's USDC and EURC with Chainlink's USDC / USD and EURC / USD feeds. | a fork rehearsal exists (`deployments/5042.rehearsal.json`); no contract of ours is on Arc; a local copy of Arc refuses every token transfer (measured 2026-10-12) |
| Ink (57073) | the hook, an ETH/USDC pool, the pot, the tip jar | A Hookathon partner; Blockscout, which the Uniswap hooklist reads there | live at the one address since 2026-12-04; its ETH/USDC pool is open with its first deposit, with no World ID check and no floor helper (`deployments/57073.mandate.json`) |
| Robinhood Chain (4663) | the hook with the stock satellite: StockGate (the price source and the way in with any listed token), StockDoor (one transaction in), StockLens (what a holder sees before acting), StockShelf (one stock as a ladder of limit orders), AgentFloat (an AI agent's money inside its owner's caps), StockStarter (a stock's pool opened with one coin); the pot, the tip jar | Robinhood's Stock Tokens with Chainlink feeds for each stock. A stock pool is the one place where "Chainlink is the only price" matters most: the market closes, the feed stops, and joins stop while exits stay open | live at the one address since 2026-11-29 (`docs/ON-CHAIN.md`); no pool of the hook is open there; StockStarter (`0x9c9b0dA6D44a22019324fc70Cc4E7Ad34ca9964E`) opens a stock's pool with one coin in one transaction ([`docs/ROBINHOOD.md`](docs/ROBINHOOD.md)) |

The live test pool stays on Unichain Sepolia, where anyone can try the pages with free test coins.

## What it adds to a v4 pool

Each line names the callback or the verb that does it.

| | What happens | Done by |
|---|---|---|
| The range follows the price | When the price has left the range by a grid step (one tick spacing of the pool) or more, the first swap of a block takes the range out and puts it back at the price with everything the pool holds, at the same width. While the price is inside the range, or the range is next to it, nothing moves. A pool with no liquidity at its price (it floats) is first set to Chainlink's price by the hook's own one-unit swap; a pool that holds both coins moves only with its price within the move gap of Chainlink's: the base fee / 50 ticks (10 ticks at 500 pips; a pip is a millionth of the swap, so 500 pips is 0.05%); a pool that holds one coin is placed on that coin's side of both prices, with no price check. With the fee curve on the pool counts as two coins, and the reset is refused (PoolPriceOff) when the asking swap's limit is at or short of Chainlink's price, which every arbitrage swap's limit is, so on arbitrage flow alone the range does not move: it moves on a block's first swap whose limit lies past Chainlink's price, or by the curator's signed width ([when a due move happens](docs/HOW-IT-WORKS.md#when-a-due-move-happens)). No keeper runs the move, but a floating two-coin pool waits for such a swap from someone. | `beforeSwap` |
| The fee follows the market | In a changing-fee pool each swap pays `min(cap, base + gap x gapSlope + move x moveSlope)`, with the cap at most 1%. The fee is higher while the pool is away from Chainlink's price or Chainlink has just moved: a move is owed by every swap for five blocks from the block it grew in, and a pool quiet for more than five blocks pays no move for the drift. It is set through v4's fee override. | `beforeSwap` |
| Swaps meet waiting swaps first | An exact-input swap is first filled from coins waiting to swap the other way, at Chainlink's price, for half the fee, which goes to the providers. Only the rest runs through the pool, as an ordinary v4 swap: its price is bounded only by the swap's own price limit (`sqrtPriceLimitX96`) and any minimum the swapper's router checks; the hook adds no bound of its own. | `beforeSwapReturnDelta` |
| Limit orders fill inside the pool | An order one tick-spacing wide, placed on the far side of the price, is filled when a swap carries the price across it. One swap fills at most 32 tick-spacings. | `afterSwap` |
| It opens at Chainlink's price | A pool on this hook starts only through `open`, which reads Chainlink and starts the pool at that price, and refuses a base fee under 50 pips. Every other start is refused. | `beforeInitialize` |
| Outside money follows the pool's rules | An open pool takes outside liquidity as any v4 pool does. A gated or close-only pool refuses it, so money enters only through `join`, where the gate is asked. | `beforeAddLiquidity` |
| No one joins at a pushed price | A join needs a fresh Chainlink price and the pool within `offsetMax` ticks of it. The first deposit needs more: an empty pool is set to Chainlink's price by the hook's own swap, the pool's price must then be within the move gap of Chainlink's, and the deposit must hold at least 1,000 raw units of each coin. | `join` |
| One range, shares for everyone | Every provider holds shares of the same range, its collected fees included. Shares move like a token. | `transfer`, `approve` |
| Leaving never waits | `exit` needs no price, no permission and no one else. The address has no remove-liquidity bit. | `exit` |
| A curator inside fixed limits | The curator signs only a width, between the pool's narrowest and widest; the hook places the range of that width by what the pool holds. They are paid at most the pool's fee cap (at most 20%) of the gain above the high-water mark, in shares, released over a vesting period. What is not yet released is burned if the value of a share falls. | `steer`, `settle` |

For a swapper, the quote is what the swap pays. Uniswap's own `V4Quoter` quotes every path to the unit, and `test/Mandate.quoter.t.sol` checks this. No swap needs hook data.

## Who can do what

Each line names the call. "Live" means the call is on Ethereum's live hook (the fixed build); calls on a pool work on the five open ETH/USDC pools (two on Ethereum, two on Base, one on Unichain; `docs/ON-CHAIN.md`). "Built" means the code is deployed or in the kit but waits for the step named.

| Who | What they can do | Call | On Ethereum |
|---|---|---|---|
| A swapper | Swap through any Uniswap router. No hook data is needed, and the quote is what the swap pays. | the PoolManager's `swap` | live |
| A provider | Join at Chainlink's price; leave at any time, with no price and no permission; move to another pool of the same pair in one call; send or approve their shares like a token. | `join`, `exit`, `switchPool`, `transfer`, `approve`, `setOperator` | live |
| A UniswapX filler | Fill an open UniswapX order out of a pool of the hook and keep what is left past the order's outputs, at least `minKeep`. The contract holds nothing between calls and has no owner. | MandateFill `fill` | live on all four networks since 2026-12-01 at `0x0df07De7B9a7d8f347a1C4928b6683fE0e396c80`; it has filled no order (no `Filled` event on any of the four, read 2026-12-01) |
| A provider | Sign a standing order: leave when Chainlink's price crosses a level. Anyone runs it for a tip of at most 0.2%. Cancel every order at once. | `runOrder`, `cancelOrders` | live |
| Anyone | Place a limit order one tick spacing wide (for themselves or for someone else), cancel it, and take what it filled. | `place`, `placeFor`, `cancel`, `take`, `takeFor` | live |
| Anyone | Park a token to be filled by swaps the other way at Chainlink's price, with a price limit and an expiry, and take back what is left. | `park`, `takeBack` | live |
| Anyone | Settle the curator's pay (clawback, vesting, fee). It needs a live price. | `settle` | live |
| Anyone | Give coins to the pool's in-range providers at once. | TipJar `donate` | live |
| A verified human (World ID) | Swap through the pot and get part of the fee back: up to a tenth of the pool's lowest fee on that swap, in the coin the swap spent, up to a daily cap per person. | HumanRebate `swap`, `rebateOf` | live on all four networks: the pot's human check is `HumanCheck` `0xd18C5FeDC0F13AA912f57a1194e62D68987E5f7F` (`human()` read 2026-11-30), and the Safe's terms on the three open ETH/USDC pools are a tenth with a cap near $5 a day; each pot holds nothing until `collect` brings its fee share in (`potOf` read 0 / 0 on 2026-11-30) |
| A verified human | Enter the free daily draw, once a day; the prize is the tips. Anyone may tip, and a tip never buys an entry. | TipJar `enter`, `tip`, `close`, `claim` | the jar is deployed on all four networks; its `human()` and `subId()` read zero on all four (2026-12-01), and Unichain and Robinhood Chain name no VRF coordinator (donate and tip only), so no draw can run today |
| A curator | Open a pool at Chainlink's price, with settings and payout lists that never change, and sign a width inside the pool's bounds (the hook places the range). Their pay is capped, vests, and is clawed back if a share's value falls. | `open`, `openWith`, `steer` | live |
| An app | Earn a share of the swap fee (at most 30%, up to 8 wallets, fixed at open) and claim it. | `claimShare` | live |
| Anyone, in a list pool | Admit an account that the pool's Merkle root (fixed at open) proves. Anyone may send the proof. | `admit` | built (Ethereum's pool is not a list pool) |
| The Safe | Add a coin's price feed to the source with that feed's own age limit (add only, after a public wait; neither can be changed, except that on Robinhood Chain the stock gate lets its owner queue a replacement of a coin's feed or a route, which anyone may apply once a wait of at least one day has passed), set the pot's rate and caps, name the human check once, cash the pot's pool shares into coins, or give a pot to its pool's providers. It can never take the pot's coins. | the price source, HumanRebate `setTerms`, `setHuman`, `cashOut`, `retire` | live |
| A holder of a stock token (Robinhood Chain) | Join a stock pool with one token they hold; read the stock's feed, pauses, share multiplier and what an exit pays now; place one stock as a ladder of limit orders while the market is closed. | StockGate `enter`, `enterWithPermit`; StockDoor `join`, `joinOne`; StockLens; StockShelf | deployed on Robinhood Chain (2026-11-28); no pool of the hook is open there, and any holder opens one with StockStarter (`0x9c9b0dA6D44a22019324fc70Cc4E7Ad34ca9964E`) |
| An AI agent's owner (Robinhood Chain) | Let an agent pay for services in dollars and move idle dollars into stocks and pools and back, only inside limits the owner set, checked on chain. The coins stay in the owner's wallet. | AgentFloat | live on Robinhood Chain since 2026-11-28; it can join only a pool that exists, and no pool of the hook is open there today |

**Where World ID's 10% comes from.** The pot (`HumanRebate`) is named at 1,000 of 10,000 (10%) on both of the pool's payout lists:
the swap-fee share and the curator split. So 10% of everything those lists earn goes to the pot, and only verified humans are paid
from it. On Ethereum, Base and Unichain the pot's terms are set and its human check is named (read on 2026-12-01: `termsOf` 1,000 basis points
with daily caps, `human()` the HumanCheck of `deployments/<chain id>.mandate.json`), but each pool's pot is still empty (`potOf` 0 and 0),
so the pots had paid no one when read (2026-12-01). The human stage is its own, apart from the draw (no VRF
subscription): `script/mainnet.sh <chain> live human` sent it on all four networks on 2026-11-29 (the badge contract with the
Safe as admin, the Safe's grant of the issuer role to the server's key-service key, HumanCheck, the Safe's `setHuman` on the pot,
once for ever). What it sends is `script/HumanStage.sol`, the stage the earlier Unichain Sepolia test deployment ran (named on its pot at block
68554360; that deployment is replaced, and the fixed build's test kit there has no pot). The badges are minted only by a voucher the server signs with the issuer's key.

## The address bits

The low 14 bits of `Mandate`'s address are `0x28C8`. `test/Mandate.address.t.sol` checks them, and the constructor refuses any other address. `Hook`'s are `0x28C0`: the table below without its last row, `beforeSwapReturnDelta` (`test/Hook.t.sol` checks them, and that its constructor refuses `Mandate`'s bits).

| Bit | Flag | What the hook does with it |
|---|---|---|
| `1 << 13` | `beforeInitialize` | Refuses every caller, so a pool starts only through `open`, at Chainlink's price |
| `1 << 11` | `beforeAddLiquidity` | Refuses outside liquidity in a gated or close-only pool, and accepts it otherwise |
| `1 << 7` | `beforeSwap` | On the first swap of a block, puts the range back at the price when the price has left it; sets a changing-fee pool's fee; matches waiting swaps |
| `1 << 6` | `afterSwap` | Fills the limit orders the swap crossed, and writes a receipt when the swap asks for one |
| `1 << 3` | `beforeSwapReturnDelta` | Carries the part of a swap that waiting swaps filled; zero otherwise |

There is no remove-liquidity callback, so nothing can hold an exit. There is no `afterSwapReturnDelta` bit, so nothing can be taken from a swap's output.

## What no one can do

| Property | Enforced by | Where it stops |
|---|---|---|
| No admin, pause or upgrade in the hook | `src/Mandate.sol` has no owner, no setter and no proxy. The six libraries are linked at compile time and the hook calls them by delegatecall at addresses fixed in its bytecode; they are the only code it delegates to (`python3 script/delegate-targets.py all`). A pool's settings are written once in `Opening.open` and never again. | The price source has an owner. On Ethereum, Base and Unichain it is `ChainlinkSource`, whose owner can only ADD a coin's feed (add-only, after a public wait) and can never change or remove one. On Robinhood Chain it is `StockGate`, whose owner can also queue a replacement of a listed coin's feed or of a route, which anyone may apply once `replaceWait()` has passed (86400 seconds, never less than one day). A pool that names a `StrategyRegistry` gives that registry's owner one power: removing the curator, after 48 hours in public, makes the pool close-only. That power cannot touch money or stop an exit. |
| An exit is always open | There is no remove-liquidity bit. `Money._exit` reads the price only to decide whether to TRY settling up, and that try cannot stop it. The invariants `noExitOfTheSequenceEverFailed` and `everyHolderCanLeave_withAnyPrice` check this. | A token that its own issuer pauses, or that can freeze the hook's or the PoolManager's address, blocks every exit that would pay any of it until the pause is lifted (`test/Stock.paused.t.sol`). |
| The curator cannot censor or take | The curator can only `open` and sign widths. The first range must pass `Compass.inside` against bounds fixed at `open`; a signed width must pass `Compass.widthAllowed`; where a range sits is placed by the hook from the pool's holdings, at the pool's price within the move gap of Chainlink's (`test/Mandate.review.gap.t.sol`: a curator who pushes the price inside the gap, narrows the range and trades back gains nothing). The fee is capped (`FeeBook.MAX_FEE_BPS`), vested and clawed back. | A curator can stop signing. The rule still moves the range, and providers can leave or `switchPool`. A pool that was emptied to its 1,000 locked shares has lost one coin of its hold basket by rounding, and the first-deposit check does not run again: a provider who joins such a pool can then pay the curator a fee on a price move alone (finding S-1 of 2026-12-01, open in the deployed code; `test_FINDING_drainedToLockedShares_aPriceMoveAlonePaysTheCurator` in `test/Mandate.sizes.edges.t.sol`). None of the five open pools has been emptied. Before joining any pool, read `bookOf(poolId)`: `hold0` and `hold1` must both be above zero. |
| No keeper, server or script of ours is needed | The rule runs inside `beforeSwap`. `settle` and `steer` (with the curator's signature) are open to anyone. `exit` is one call from any wallet. | JOIN, SETTLE UP, range moves and waiting-swap fills need a live Chainlink price, so they stop while a feed is stale. Swaps and exits go on. A floating pool that holds two coins moves its range only on a block's first swap whose limit lies past Chainlink's price, or by a signed width: arbitrage alone does not move it. |
| The hook keeps no tokens and no keys | Money is a position and ERC-6909 claims inside the PoolManager (invariants `theHookHoldsNoTokensButGifts`, `theIdleBookIsCoveredByTheHooksClaims`). One action runs at a time (`test/Mandate.guard.t.sol`). | |
| The hook stores nothing about a person | Storage holds only addresses, balances and pool numbers (`src/libraries/Store.sol`). A receipt's payee and order reference are emitted, not stored. | Everything is on a public chain. A VERIFIER gate tells its verifier contract each holder's address on every JOIN. |

## Run it

```sh
bash install-deps.sh          # the libraries, each pinned by commit
forge test                    # no key, no .env, no network
bash script/sabotage.sh       # breaks one rule at a time in src/ and requires a failing test
(cd halmos && halmos --loop 4 --solver-timeout-assertion 120000)   # symbolic checks of the fee, split and share maths
bash script/analyze.sh        # forge lint, slither, aderyn, sizes, the agent file, the chain record
```

**Deploy it.** None of these scripts holds a key or broadcasts by itself; a live send asks for the owner's keystore and a typed word.

```sh
RPC_URL=<rpc> POOL_MANAGER=0x... SOURCE_OWNER=0x... SOURCE_WAIT=600 bash script/deploy.sh rehearse
bash script/deploy.sh handoff <keystore>     # prints the one command that deploys and verifies in the same run
bash script/mainnet.sh <chain> check         # the kit as sent on Ethereum, Base and Unichain, on a fork of the live chain
bash script/mainnet.sh <chain> check pool    # the pool and its first deposit, a swap each way, on the same fork
bash script/robinhood.sh check               # Robinhood Chain's kit with the stock gate, on a fork
```

`script/Deploy.s.sol` is the plain deployment: a Chainlink price source, then the hook at a mined address whose low bits are
`0x28C8`. `script/MainnetKit.s.sol` (through `script/mainnet.sh`) and `script/RobinhoodChain.s.sol` (through `script/robinhood.sh`)
are what put the hook at one address on the four main networks, through CreateX's CREATE3; their `live` stages send, check every
receipt, write `deployments/<chain id>.mandate.json` and verify every contract in the same run.

On 2026-12-01, at commit `56c7274`, `forge test` printed `1129 tests passed, 0 failed, 0 skipped` across 118 suites (930 on 2026-11-29 at `afacc09`), and `script/coverage.sh` counted lines 3,416 of 3,416, branches 840 of 841 and functions 494 of 494 of `src/` at the same commit with the 1071 tests that need no fork: every line runs, and `docs/PROOF.md` names the one branch no test takes. The other 58 are fork tests: without a network they return at once and count as passed, so they are run against forks on their own (the Robinhood Chain suite last on 2026-12-01: 15 of 15 at block 127356692). `script/analyze.sh` printed `analysis: 895 findings from aderyn, forge-lint, slither; 895 reviewed with a reason, 0 new, 0 stale`. All 735 sabotage mutations apply (`ANCHORS_ONLY=1`, 2026-12-01); the whole run in one go on 2026-11-29, over the 709 rows of then, printed `sabotage: 705 red, 4 not caught or not applied`: one equivalent row, one known survivor, and two rows whose tests no longer reached their line, repaired the same day with no change under `src/` and each then run red by name (`docs/PROOF.md` names all four); the 26 rows added since were each run red by name, so 733 of 735 are caught. halmos proved 5 properties of the fee, split and share maths for every input in bounds; 2 more timed out and are not proven, and its 5 deliberately false controls each failed (2026-12-01, `docs/PROOF.md`). Four in-house cold reads of 2026-11-27 found 2 high, 8 medium and 8 low in all, the last none above low; `docs/PROOF.md` says where each was answered. The full record, with the per-suite counts, the sizes and the gas of every path, is in [`docs/PROOF.md`](docs/PROOF.md).

What a provider earns per dollar is measured, not asserted: [`docs/EARNINGS.md`](docs/EARNINGS.md) replays 500 real Chainlink ETH / USD rounds (nine days to 2026-11-27) through a pool of the hook and three plain v4 positions that start with the same dollars. Run again at this build: with the fee curve on, the hook's range never moved in the two main runs, because the fees a move takes out make the pool count as two coins, and the reset of a floating two-coin pool is refused when the asking swap's limit is at or short of Chainlink's price, which every arbitrage swap's is (137 of 137 and 231 of 231 skipped, all `PoolPriceOff`); with a 1-unit swap past Chainlink's price opening each stream block the range moved 367 times, 0 skipped; with the fee fixed at the plain fee, the hook ended below every plain position and was in range 131 of 499 steps. So no earnings advantage is claimed for this build. The measure's provider-fee row had counted the events of undone moves; it is fixed, and the page says what was printed.

## Known limits

- **Waiting swaps pause under a protocol fee.** A match never trades in the pool, so the PoolManager would take no protocol fee on it. While the pool's protocol fee for a swap's direction is on, nothing is matched and the whole swap pays the fee. The hook live on Unichain Sepolia is the fixed build (`77950e1`, `deployments/1301.mandate.json`), which has this rule.
- **A range move costs the swap that triggers it.** It used 488,254 gas, against 213,907 for a first swap of a block that leaves the range alone (`snapshots/mandate.json`, 2026-11-27, `ce7dd66`). It happens at most once per block, and only when the pool's tick has left the range.
- **New money needs a fresh price and the pool near it.** JOIN, SETTLE UP, range moves and waiting-swap fills stop while a feed is stale. A test network has nobody trading the pool's price back to Chainlink's, so a join there pauses when the two are more than `offsetMax` ticks apart; the live site's join puts the price back in the same confirmation.
- **Four live contracts are close to the size limit.** `Money` is 26 bytes under 24,576, `Curation` 349 and the hook 603 (`python3 script/sizes.py .forge/out`, 2026-11-27, `ce7dd66`); `AgentFloat` on Robinhood Chain is 315 under (`cast codesize` 24261, 2026-12-01).
- **One comment is wrong.** The NatSpec of `ChainlinkSource.wait` says the main-network wait is 24 hours; the live source on Ethereum, Base and Unichain waits 1 hour (`wait()` reads 3600, `docs/ON-CHAIN.md`). The comment stays as it was deployed and verified.
- **Open and join are two transactions.** A pool is opened empty, then the first deposit (at least 1,000 raw units of each coin, the pool's price within the move gap of Chainlink's) makes its range; the kits do both in one run, but a stranger can act on the pool between the two. `ASSUMPTIONS.md` lists what is not proven, among it how far the bound on idle coins (what the pool holds outside its range) can grow after Chainlink moves since the last placement.
- **Arrakis and NFTX are proven on forks of the live networks.** Their helpers are live (RangeDesk and FloorToDollars, each on Ethereum and Base); no Arrakis vault uses RangeDesk and no floor token has been sold through a pool of the hook on a main network. The results are in "Proven on forks of the live networks", below.

## Integrations

Only what runs today is listed.

| Partner | What the hook uses | Where it runs |
|---|---|---|
| Uniswap v4 | The `PoolManager`, the hook interface through `v4-periphery`'s `BaseHook`, ERC-6909 claims for money held in the pool, and v4's fee override. Uniswap's `V4Quoter` quotes every swap path (`test/Mandate.quoter.t.sol`). The hook emits URC-2 `HookSwap` when waiting swaps fill part of a swap, and `MandateStats` answers URC-3 `IHookStats` | Ethereum, Base, Unichain and Robinhood Chain, the hook live at one address since 2026-11-29 (ETH/USDC pools open on Ethereum, Base and Unichain); Unichain Sepolia, live |
| Chainlink Data Feeds | The only price the hook trusts: one feed per coin, read through `latestRoundData` by `ChainlinkSource`. The live pools read ETH / USD and USDC / USD: on Ethereum `0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419` and `0x8fFfFfd4AfB6115b954Bd326cbe7B4BA576818f6` (ChainlinkSource's `feeds`, read 2026-12-01), on Base `0x50015f8b17fb2C290Dde41fDc246ed0dcEE93a8b` and `0x7e860098F58bBFC8648a4311b374B1D669a2bc6B`, on Unichain `0xBcE70e194940a157f3A80566505a7E96f5238CCa` and `0xbd1cD1518eFB92a92100da62D4C488c810dFd75b`, on Unichain Sepolia `0xd9c93081210dFc33326B2af4C2c11848095E6a9a` and `0x25DdD2fEd0d51fe79d292Da47dd9f10AbdB4b3EC` | Ethereum, Base and Unichain, live (ChainlinkSource `0x3A196208Dc29f3dB42A3E0AF50E6eFBAc00AA808`); Robinhood Chain's StockGate prices from Chainlink's stock feeds; Unichain Sepolia, live |
| World ID | A wallet proves once with World ID; the server's issuer key signs a voucher and the wallet mints a badge (`CredentialSbt`), one per World ID per chain. `HumanCheck` reads the badge, and the pot (`HumanRebate`) pays a rebate only to a wallet it answers yes for | all four networks: badges `0x74Ee632b405B06b6b57832ecd4B800E2da5a6343`, check `0xd18C5FeDC0F13AA912f57a1194e62D68987E5f7F`, named on the pot by the Safe; the Verified humans page works on the test network (Unichain Sepolia) |
| Safe | A Safe made by Safe's own proxy factory (`createProxyWithNonce`) is the `owner` of the price source (on Ethereum, Base and Unichain it can only add a coin's feed, after a public wait; on Robinhood Chain, where the price source is `StockGate`, it can also queue a replacement of a feed or a route, applied by anyone after at least one day) and the `safe` of the pot (its rate, caps and human check; it can never take the pot's coins) | Ethereum, Base and Unichain, live (the price source's `owner()` reads the Safe `0x303dD8247D4F33E57564714e410cEdF66af65c12` on all three, 2026-12-01); the pot on Unichain Sepolia (`deployments/1301.mandate.json`) |

| Morpho | The pages' Borrow screen (`app/extend/screens/borrow.tsx`): a person puts a Stock Token up in a Morpho Blue market on Robinhood Chain (`0x9D53d5E3bd5E8d4Cbfa6DB1ca238AEA02E651010`) and borrows USDG, then pays back and takes the stock back. The markets are read from Morpho's own `CreateMarket` events (`script/borrow.py`); every call is checked against the record before the wallet is asked (`assertBorrowCall`). Uniswap comes first on that screen: the stock earns in a pool of the hook, and Morpho lends against it | Robinhood Chain, live at access0x1.com/hook/borrow since 2026-11-30 (fork round trip 3 of 3, `app/extend/tests/borrow.fork.test.ts`) |

### The integrations the hook is built around

The hook's set is ten: **Arrakis, Morpho, NFTX, ENS, Chainlink, World ID, Paxos, ClickReserv, Colmado and Realsley**, with Uniswap v4 under all of them. The tables above and below say where each one stands today; one that is not live is never described as live.

| Partner | Where it stands today | What it does with the hook |
|---|---|---|
| Chainlink | Live (above) | The hook's only price |
| World ID | Live on Ethereum, Base, Unichain and Robinhood Chain (above) | One badge per person; the pot's rebate only for a verified human |
| Paxos | Live on Robinhood Chain: Paxos's USDG is the gate's dollar | The gate lists all 36 Stock Tokens, and 27 of them have a pinned route to USDG (`routeOf`, read 2026-12-01 at block 127591923); USDG is the dollar half of a stock pool opened through StockStarter and what StockLend's lenders hold on the test networks. Its Chainlink USDG / USD feed prices it. On the testnets the coins are Paxos's own USDG (`docs/TESTNET-E2E.md`) |
| Morpho | Live on the pages (above) | Borrow USDG against a Stock Token held beside a pool of the hook |
| Arrakis | `RangeDesk` 0x914f…a40F is live on Ethereum and Base and curates a desk pool on each; an Arrakis private v4 vault working with it is proven on forks of both (below); no Arrakis vault uses it on a main network | A managed vault places liquidity beside the hook's range, and Arrakis's live executor can choose the width of a pool curated by a `RangeDesk` |
| NFTX | `FloorToDollars` is live on Ethereum and Base; a floor token sold for dollars through a pool of the hook is proven on forks (below); none has been sold on a main network | A floor token sold for dollars through a pool of the hook |
| ENS | No ENS name points at the hook | A name that resolves to the hook's one address on all four networks |
| ClickReserv | The package `@access0x1/mandate` exists and access0x1.com/build uses it; no ClickReserv payment routes through the hook on a main network today | Bookings paid in any coin swap through a pool of the hook before the business is paid |
| Colmado | The package `@access0x1/mandate` exists; no Colmado order routes through the hook on a main network today | Orders paid in any coin swap through a pool of the hook before the store is paid |
| Realsley | The package `@access0x1/mandate` exists; no Realsley listing fee routes through the hook on a main network today | Listing fees paid in any coin swap through a pool of the hook |

### Proven on forks of the live networks

Fork tests, with no real money: each test copies the live network at a recent block, runs against the partner's real contracts there, and sends nothing. NFTX ran at hook commit `69491d2` on 2026-11-29 (`src/` is the same at this commit). Arrakis ran again on 2026-11-30, with `RangeDesk` on both networks. Arrakis also ships its own v4 hook, so Arrakis is a peer as well as an integration.

| Partner | What the hook's side does | Test | Result | Date and blocks | Run it again |
|---|---|---|---|---|---|
| Arrakis | A private vault made by Arrakis's own factory, on its `UniV4StandardModuleV2Private` module, places a position in an ETH/USDC pool of the hook beside the hook's range. One swap pays both at the same rate per unit of liquidity. The vault's deposit, placement and removal do not move the hook's books, shares or position; the module ends empty; the hook's provider still exits in full. The hook needs no change: Arrakis's module refuses only a hook with a remove-liquidity or after-add bit, and `0x28C8` has neither. On Ethereum and on Base, Arrakis's live executor (read from its manager) also chooses the width of a pool whose curator is a `RangeDesk`: 600 was placed, a width out of bounds was refused, the provider left with everything and the desk held nothing. | `test/fork/Arrakis.fork.t.sol` | 5 of 5 passed | 2026-11-30: Ethereum block 26532052, Base blocks 64494965 and 64494966 (first passed 2026-11-21 at `e82dc68`) | `ETHEREUM_RPC=https://ethereum-rpc.publicnode.com BASE_RPC=https://mainnet.base.org forge test --match-path test/fork/Arrakis.fork.t.sol -vv` |
| NFTX | `FloorToDollars` sells a floor token in its NFTX v4 pool for flETH, unwraps the flETH and sells the ETH for USDC in an ETH/USDC pool of the hook, in one transaction. The sale pays exactly its quote, the seller pays exactly the amount in, the pool's providers earn its fee, the helper keeps nothing, and the dollars are within 1% of the ETH's worth at Chainlink's price. The floor pools are NFTX's own: on each network the one holding the most flETH in NFTX's list (read 2026-11-21, named in the test). | `test/fork/FloorToDollars.fork.t.sol` | 2 of 2 passed | 2026-11-29: Ethereum block 26521487, Base block 63859236 | `ETHEREUM_RPC=https://ethereum-rpc.publicnode.com BASE_RPC=https://mainnet.base.org forge test --match-path test/fork/FloorToDollars.fork.t.sol -vv` |

Without `ETHEREUM_RPC` and `BASE_RPC` set, each of these tests returns at once and counts as passed (`docs/PROOF.md`). No Arrakis vault and no floor sale has run on a live the hook pool.

### Other parts, and where each runs

- **StockLend, LenderPot and RateFeed** (`docs/STOCK-LEND.md`): a holder brings a Stock Token and keeps it while it earns the fees of a pool of the hook; lenders' USDG is the dollar half; a tenth of the interest goes to the LenderPot, where World ID verified people stake. Live on Ethereum Sepolia and Robinhood Chain testnet since 2026-12-01 with the review's fixes (four creations, each receipt read by hash); proven at the live Robinhood Chain head (L1, L2, L2b, S1); not on a main network. Measured against holding syrupUSDG (4.9307% a year from Chainlink's rate feed): a lender earns more only once more than about half the pot is lent. They run on Ethereum Sepolia and Robinhood Chain testnet (`docs/TESTNET-E2E.md`).
- `ChainlinkSource` checks a chain's sequencer-uptime feed where Chainlink publishes one. Unichain Sepolia has none, so the live source holds the zero address there.
- `PriceRelay` and `PriceMirror` carry a price by Chainlink CCIP or CRE. They are tested against mocks only (`test/PriceRelay.t.sol`, `test/PriceMirror.t.sol`).
- `FloorToDollars` is on Ethereum and Base only. Ink has no floor helper: NFTX's flETH is not on that chain (`deployments/57073.mandate.json`).
- `FloorToDollars`, the NFTX route in the table above, is deployed on Ethereum and Base at `0xe15Aa833eDB31b0bc45547E272388De5aFb3920e` (`deployments/1.mandate.json`, `deployments/8453.mandate.json`). Both ETH/USDC pools of the hook are open, so a sale fills today up to their small depth: on 2026-11-30 at Ethereum block 26531653, `quote` priced 0.00001 of NFTX's PUNK floor token at 0.000274868643037329 ETH and 0.454895 USDC through the live pool, and refused 0.0001 (`PartFilled`: the pool holds about $2.5).

## Read more

| | |
|---|---|
| [`docs/HOW-IT-WORKS.md`](docs/HOW-IT-WORKS.md) | Every part, the life of a pool, where the money and the price live, one swap step by step, who may call what, and each callback as a diagram |
| [`docs/INTEGRATING.md`](docs/INTEGRATING.md) | For an app or an agent: one example call per verb, the events, attribution with a builder code. There is no allowlist and no key of ours between an app and the hook. |
| [`docs/ROBINHOOD.md`](docs/ROBINHOOD.md) | The helpers for tokenized stocks on Robinhood Chain: `StockDoor`, `StockGate`, `StockLens`, `StockShelf`, `AgentFloat`, with their fork results |
| [`docs/STOCK-LEND.md`](docs/STOCK-LEND.md) | Bring a stock, keep it, earn Uniswap fees: the lending pot, its numbers, its gates |
| [`docs/TESTNET-E2E.md`](docs/TESTNET-E2E.md) | Which coins and Chainlink feeds each testnet has (read on chain), and the testnet-then-mainnet order |
| [`docs/PROOF.md`](docs/PROOF.md) | Tests, sabotage, symbolic checks, static analysis, sizes, gas, and what was not checked |
| [`docs/ON-CHAIN.md`](docs/ON-CHAIN.md) | Every deployment and its addresses, generated from the chain record |
| [`HOOKLIST.md`](HOOKLIST.md) | The two filings with Uniswap (the hooklist and the routing allowlist), and what their review should find |
| [`FIXES.md`](FIXES.md) | Each reading the build took where the written design was silent, one dated line each |
| `app/` | The pages at access0x1.com/hook. The hook's own code is in `app/extend/`, and what it proves is in `app/extend/PROVE.md`. An agent reads `app/extend/public/mandate.agent.json`. |

## Licence

Proprietary, `LICENSE`: copyright 2026 Access0x1, all rights reserved. This repository is public so that it can be read and judged; reading it gives no licence to use it. Every source file of the hook, its scripts and its tests says `SPDX-License-Identifier: UNLICENSED`, with one exception: `src/Hook.sol`, the 85 lines that make the second build, is MIT, as Uniswap's periphery is. The code deployed on Unichain Sepolia before 2026-11-23 was verified with its earlier MIT header; contracts on chain cannot change, and the header is a comment, so the code is byte for byte the same (`script/utils/build_hashes.py` before and after).

- **What the hook compiles from outside:** every `@uniswap/v4-core` and `@uniswap/v4-periphery` file the hook imports is MIT, with one exception: `v4-core/src/libraries/Position.sol` is BUSL-1.1. The hook does not import it. `Range.sol` writes the PoolManager's position key itself, and `test/Range.key.t.sol` proves the two are equal over random inputs. That test is the only place the file is read, and tests are not deployed. The Chainlink CCIP and CRE interfaces and OpenZeppelin's contracts are MIT.
- **The front end** in `app/` keeps its own licence: MIT, copyright GitHat Inc. (`app/LICENSE`), byte for byte as published.
- **Not licensed here:** the PoolManager itself is Uniswap's and is under its own licence (BUSL-1.1 on `PoolManager.sol`). The hook only talks to it.

## Borrowed code

Everything in `src/` is written for this hook. These are the outside files it builds on, each pinned by commit in `install-deps.sh`:

| What | Where | Licence | Pinned |
|---|---|---|---|
| Uniswap `v4-core`: the PoolManager's types, libraries and interfaces | imported throughout `src/` | MIT (the hook does not import the BUSL-1.1 `Position.sol`; see Licence) | `d153b048868a60c2403a3ef5b2301bb247884d46`, as the submodule of OpenZeppelin `uniswap-hooks` |
| Uniswap `v4-periphery`: `BaseHook` and `LiquidityAmounts` | `src/Mandate.sol` and the libraries | MIT | `7ebd04b161745b75ed0c24ba2df3bc7c25f65606`, the same way |
| OpenZeppelin `uniswap-hooks`, used only for the two submodules above | no file of it is imported | MIT | `bd5287c4a9f5c22c2393f7587a9b357662916115` |
| OpenZeppelin Contracts: `IERC20`, `SafeERC20`, `MerkleProof`, `SignatureChecker`, `Math`, `SafeCast` | `src/` | MIT | `cab19933c33c2ad1d4c7a84864a3601dddfd16f3` |
| Chainlink CCIP interfaces (`IAny2EVMMessageReceiver`, `IRouterClient`, `Client`) and CRE's `IReceiver` | `src/price/` | MIT | `chainlink-ccip` `f560834e0bb4ca24428d637b0f98e76f26443008`, `chainlink-evm` `e640e1c12078eef3838b151ac8af7abc707824a6` |
| `forge-std` (tests and scripts) and hookmate's `V4PoolManagerDeployer`, which deploys Uniswap's own PoolManager bytecode inside tests | `test/`, `script/`, not deployed | MIT (the PoolManager bytecode is Uniswap's, under its own licence) | `f3dae6e6ee381f25eb6a246f7da9b85c91a68219`, `ef3e9845e0b2bc9cd5810644d7d337b00c47bc75` |
| GitHat's `immutable` template (the kit's pages, parts, calls table, record check and tree hash) | `app/`, every file outside `app/extend/` and `app/deployment.json`, byte for byte | MIT (`app/LICENSE`) | fleet commit `42564bf3c3cf59598e8d5144e939255d566c4b58`, tree hash `9c29a94be41354c2033b090418bcaee5bbb9ee3ee57bf9cb63ebdddedf62ebc1` (270 files, `node app/scripts/verify.mjs`); the template is an unreleased draft, so no release is pinned yet |
