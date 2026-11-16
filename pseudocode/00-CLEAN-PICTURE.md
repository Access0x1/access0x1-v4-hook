# 00. The clean picture

## The problem, in Uniswap's words (Workshop 9, 2026-11-03, the host)
- "Pair automation with accountability. Auto rebalancing alone is a bot. A vault alone is a wrapper."
- "Your differentiator needs to be the trigger, the execution, or a curator layer on top."
- "The trust model is the whole product. If your design can't answer what happens if the manager goes rogue, it isn't
  really finished."
- "A genuine integration with a real curator is close to automatic differentiation."
- Hooks that "enable performance fees, back testing and strategy migration for curators."

## The people, and what each needs
| Who | Needs | Must never happen to them |
|---|---|---|
| LP (liquidity provider) | put money in once, in any token, and see who steers it | be unable to leave |
| Curator | steer a range and be paid for results | take the LP's money, or be paid for luck |
| Swapper (customer) | the same swap through any router | a worse price because of the hook |
| App | one call to send its users in; a share for bringing them | hold the user's money or be liable for it |
| Developer | write a strategy or a plug-in without a new hook | need to mine an address or lock anything |
| Another hook | latch on without sharing a pool (a v4 pool has one hook) | be blocked by us |
| Judge / reviewer | read it, run it, break it | find a claim with no proof |

## The one sentence
Liquidity managed INSIDE the Uniswap v4 pool by the hook itself: providers hold shares of one range, a curator steers it
with signed ranges inside bounds fixed at the start, the price is Chainlink's and only Chainlink's, the curator's record
and pay are on chain, and an exit can never be blocked.

## Who uses it, and why it keeps running
- Our own apps are the FIRST users, not the only ones: the Access0x1 kit (the router live on four mainnets) swaps a payment through the hook's pool when
  that pool quotes the best price, and any business, up to the largest brands, can use the same kit. The hook has no Access0x1-only code. (Files 11 and 14.)
- Every use pays a published fee inside the same transaction, so the product pays for itself without anyone invoicing anyone. (File 11, part A.)
- CROPS keeps it alive: no admin, no upgrade, no remove callback, no server of ours in the path of a swap or an exit. If we disappear the hook and every
  holder's exit keep working; only conveniences stop. (File 11, part C.)

## What "done" looks like (the proofs a stranger can run)
1. `run the tests`: every property below passes, and each was broken once on purpose and went red.
2. A pool lives on a testnet (and mainnet if the owner signs), source-verified, with its life shown in the app.
3. The app is public at a link, with the exit panel first.
4. The video (4 to 5 minutes, the owner's own voice) shows the problem, how it works, and how it compares.
5. The README says only what the code and tests prove, and lists only integrations actually done.
6. One command sets up the pages' shell and its proof script passes: the `immutable` template, with the Hookathon front end built on top and kept apart (file 13).

## The properties (each becomes a test)
- P1 Nobody can switch it off: no admin, no upgrade (CROPS: censorship resistant).
- P2 An exit never reverts, in any state of the pool, the price or the curator.
- P3 The range is always inside the bounds fixed at the start; no swap, flash loan or sandwich moves it.
- P4 The only price is Chainlink's; a stale price stops new money and moves, never an exit.
- P5 A curator's fee is at most the cap, only above a high-water mark, vested, and clawed back if the gain goes.
- P6 Shares round against whoever acts, so many small exits never beat one big one.
- P7 After any sequence of calls, every holder can take their part out.

## Where to go next
01 says what must be true; 15 says who asked for each thing and where the plan answers it; 02 is the design. Which repo each piece belongs to: README, "Three targets".
