# 08. PRICES THAT CAN GROW: EVERY COIN GETS A CHAINLINK PRICE, NEW COINS CAN BE ADDED, THE HOOK IS NEVER REPLACED

> BUILDER: this is the price design of the SINGLETON (see [README.md](README.md), "Three targets"). Where it plugs in: [02](02-ARCHITECTURE.md) (a pool names its
> price source when it opens). Safety rules: [09](09-SECURITY.md). The answer sheet: [11](11-PAY-PER-USE-CROPS-AND-ANSWERS.md), part E.

Added 2026-11-13 from the owner's concern. Pseudocode, easy to read. Facts about today's code come from
ChainlinkReferencePrice.sol and IReferencePrice.sol on the hook's main branch; everything else is a plan.

------------------------------------------------------------------
A. THE WORRY, IN ONE LINE
------------------------------------------------------------------
The hook is immutable. If a coin becomes popular later and it has no feed in our price list, pools of that coin cannot
open, and the hook (and the app) would have to be replaced. The design must make that never necessary.

------------------------------------------------------------------
B. THE ANSWER, IN THREE LAYERS
------------------------------------------------------------------
  1  THE HOOK KNOWS ONE TINY QUESTION and nothing else about prices:
         "what is the price of this pair?"   ->  a price and the time it was set, or "no price"
     It never learns which feed, which coin or which kind of feed. So new kinds of price never need a new hook.
  2  EACH POOL NAMES ITS PRICE SOURCE WHEN IT OPENS, and that choice is fixed for that pool. The name must be on the hook's APPROVED list (add-only, the same contract on every chain):
     a pool that could name a source of its own would let its curator name a fake price, centre the range off the market and mint itself fees. OPEN refuses any source not on the list.
     (Today the hook holds ONE source in its constructor, because a pool id depends on the hook's address. Naming the
     source per pool at open removes that limit: the source is a setting of the pool, not of the hook.)
  3  THE DEFAULT SOURCE ("Prices") IS ADD-ONLY AND KEEPS GROWING: new coins, and new KINDS of feed, are added over time;
     nothing already added can be changed or removed.
  Together: new coins and new feed types arrive as new entries or new sources, and the immutable hook just keeps asking.

------------------------------------------------------------------
C. WHAT THE HOOK ASKS, AND WHAT "NO PRICE" DOES (as today)
------------------------------------------------------------------
  ASK       source.price(currency0, currency1)  ->  (sqrtPrice, updatedAt)
  NO PRICE  a zero price, a price from the future, a price older than the pool's maxAge, a revert, or a malformed answer.
  WHEN THERE IS NO PRICE:
     OPEN, JOIN, STEER, SETTLE UP (anything that values money)  ->  stop, nothing changes
     SWAP and LEAVE                                              ->  carry on as normal
  A pool whose price source dies is therefore quiet but never trapped: everyone can still leave.

------------------------------------------------------------------
D. THE DEFAULT SOURCE: HOW A COIN IS ADDED
------------------------------------------------------------------
ADD COIN   (the owner Safe; for the Streams route see E)
  NEEDS   the coin is not already in the list              (add-only: a coin can never be re-added or changed)
          the feed answers right now, with a positive price and a fresh timestamp
          the feed's number of decimals is sane
          a USD feed, or an ETH feed together with the ETH/USD feed
          on a rollup: the chain's sequencer-uptime feed says up, and has been up past the grace period
  DOES    1 announce the coin and its feed on chain (an event anyone can watch)
          2 after the public wait (a setting of the source: testnet 10 minutes, mainnet 24 hours; part O) the coin counts as added
          3 every pool opened afterwards may use it
  NEVER   change or remove a feed already added; touch any pool; move any money

ADD KIND   (a new KIND of feed, so we are never stuck if Chainlink offers something new)
  A "kind" is a small contract with the same one-question interface. Today's kinds, and the next ones:
     DATA FEED     a Chainlink aggregator, priced in USD or ETH             (built)
     DERIVED       coin/ETH feed times ETH/USD                              (built)
     DATA STREAM   a signed Chainlink report, verified on chain by Chainlink's verifier   (planned; TO VERIFY per chain)
     TWO FEEDS     two independent Chainlink feeds for the same pair; the price is their geometric mean and the answer is "no price" when they differ by more than a
                   set spread (the design Cyfrin's public summary describes for the Chainlink-priced Steer hook; a guard against one bad print; planned; 09 part H, D6)
     NEXT KIND     whatever Chainlink ships next
  ADD KIND is add-only and waits the same public time. An old pool keeps its kind; a new pool may pick the new one.

------------------------------------------------------------------
E. THE FAST ROUTE FOR NEW COINS: DATA STREAMS (planned, to verify)
------------------------------------------------------------------
Chainlink Data Streams reports are signed by the oracle network and checked on chain by a verifier contract, so a price can
be proven without anyone vouching for it. If a coin has a stream, then:
  - no Safe approval is needed to PROVE the price, only to list which stream id belongs to which coin
  - an app or keeper attaches the signed report to the call that needs a price (JOIN, STEER), the source verifies it, and
    the hook stores that price with its time
Costs: more complexity on those calls, and the report must be fetched off chain. Decide after the simple route works.

------------------------------------------------------------------
F. THE POOL'S SOURCE: WHAT IT MEANS FOR SAFETY
------------------------------------------------------------------
  - a pool shows its source in the lens, so a provider sees it before joining
  - a bad source can only make a pool PRICELESS (quiet) or give the range a bad centre INSIDE the bounds; it cannot move
    anyone's principal anywhere, because the hook never sends money anywhere but back to the owner
  - anyone may deploy their own source and open a pool with it: no single key (not even ours) can stop a coin being used
  - an optional list of "recommended sources" can be kept by a Safe, with a 48-hour public wait, like the strategy registry

------------------------------------------------------------------
G. WHEN A FEED DIES OR A SOURCE IS STUCK
------------------------------------------------------------------
  1  the pool goes quiet (part C): no new money, no moves; LEAVE works
  2  a curator opens a NEW pool of the same pair with a working source
  3  providers use SWITCH (same pair) to move their shares in one call
  Nothing is replaced: not the hook, not the app.

------------------------------------------------------------------
H. COVERAGE WATCH (so we never find out too late)
------------------------------------------------------------------
  A small scheduled job (on the free AWS tier, owner's rule) does this on a timer:
     1  list the most traded coins on each chain we serve
     2  check which have no entry in the default source
     3  text the owner a short list ("these 3 popular coins have no price")
     4  show the same list on a public page: "prices we support" and "coming next"
  TARGET: a popular coin is added within 7 days of showing up (a starting value; part L).

------------------------------------------------------------------
I. THE ACCESS0X1 TOKEN AND THE CHAINLINK RULE
------------------------------------------------------------------
The owner's rule is that every coin the hook serves has a Chainlink price. A brand-new token has none at launch. Routes:
  1  a Chainlink Data Feed, if Chainlink lists the token (needs market depth; may not be possible early)
  2  a custom feed built with Chainlink's Runtime Environment (CRE): a workflow reads the token's pool(s) and publishes the
     price on chain through the network (TO VERIFY: availability, cost, how decentralized it is for a new token)
  3  until one exists: the hook REFUSES to open the token's pool (NoPrice) and the token trades in a plain Uniswap pool,
     managed by Arrakis after the auction. The rule is kept; nothing is bent.
So the order is: token launches -> its price is built -> it is ADDED -> the hook's pool for it can open.

------------------------------------------------------------------
J. WHAT IS FIXED FOR EVER, AND WHAT CAN GROW
------------------------------------------------------------------
  FIXED     the hook; the one-question interface; every coin and feed already added; a pool's source once chosen
  CAN GROW  new coins in the default source; new feed kinds; new sources; new pools; the recommended-sources list
  NEVER     changing or removing a feed; a pool changing its source; a source moving money; anyone but the owner adding to
            the default source

------------------------------------------------------------------
K. TESTS THAT PROVE IT
------------------------------------------------------------------
  - add a coin: it works, and adding it again reverts; its feed cannot be replaced
  - a stale or dead feed: JOIN and STEER stop, SWAP and LEAVE work
  - a hostile source (reverts, lies, burns gas): the pool is quiet, no money moves, LEAVE works
  - a source added AFTER a pool opened: the old pool is unaffected; a new pool can use it
  - a new KIND added later: an old pool still works; a new pool uses it
  - the pool names its source at open and it can never change (fuzz the settings)

------------------------------------------------------------------
L. DECISIONS (each has a default that stands; the owner may change any)
------------------------------------------------------------------
  1  the public wait before an added coin counts: CLOSED, part O (testnet 10 minutes, mainnet 24 hours; a constructor setting)
  2  one Safe or more owners for the default source: the Safe that owns the router (2 of 3); a lost key must not freeze growth because anyone can run their own source
  3  whether to build the Data Streams route, and for which chains: not in the first build (part E says decide after the simple route works)
  4  how often the coverage watch runs, and the target time to add a popular coin: STARTING VALUES, daily and 7 days, to be tuned after the first month
  5  which route the Access0x1 token's price takes: CLOSED, part I and part M (a Data Feed or a CRE feed; until then the hook refuses the token's pool)


## M TO O. CRE, THE SPONSORS, AND THE PUBLIC WAIT TIMED FOR JUDGING (added 2026-11-13; continues parts A to L above)

Nothing here is built.

------------------------------------------------------------------
M. CHAINLINK CRE: YES
------------------------------------------------------------------
The owner's call: CRE is in, as the route to a Chainlink-delivered price for coins and for the Access0x1 token.
What was read on 2026-11-13 (Chainlink's own docs, through a search; and our toolkit notes):
  - CRE workflows run on a schedule or on a chain event, fetch data, reach CONSENSUS across the oracle network, and write
    to a contract. The "custom data feed" template does exactly that for off-chain data.
  - Chainlink documents a "self-managed feed" pattern: a CRE workflow reads Data Streams and writes to a proxy contract that
    answers like a normal Data Feed. Such feeds carry no SLA and are not on Chainlink's public lists.
  - CRE says it is in EARLY ACCESS: things can change.
  - OUR OWN STATE (toolkit notes, 2026-09-11): the estate's CRE work was simulator-only; CRE deploy access was NOT enabled
    for our org, and no workflow of ours was deployed. Check the access status first: it decides whether this is a day
    of work or a wait.
So the PRICE module gets a fourth feed KIND (alongside Data Feed, Derived, Data Stream):
     CRE FEED   a self-managed feed fed by a CRE workflow, read through the same one-question interface.
Rules for it: add-only like every kind; its proxy address and its workflow are published; the feed states its sources and
update rule; a pool that uses it says so in its settings. For the Access0x1 token the workflow reads the token's pools and
publishes the price; until it is live and added, the hook refuses the token's pool (NoPrice).

------------------------------------------------------------------
N. THE SPONSORS
------------------------------------------------------------------
What our notes say: the Hookathon's prize pool is sponsored by the Uniswap Foundation and Atrium Academy. The host named
"partner integrations" with examples such as Reactive Network and Launch. No full sponsor list was found in our files.
The host's rule: the README may list a partner integration ONLY if it is actually done. So CRE goes under "Partner
integrations" only after a CRE-fed price is really in use; until then it is "planned". Chainlink's price feeds are done and in use, so they are listed.
OWNER'S HANDS: paste the sponsor list from the Hookathon page and each sponsor is mapped to a place in the design.

------------------------------------------------------------------
O. THE PUBLIC WAIT, TIMED FOR JUDGING
------------------------------------------------------------------
The wait before an added coin counts is a CONSTRUCTOR SETTING of each price-source deployment, not a rule of the hook. So:
     TESTNET DEMO (what judges can use)    a SHORT wait, for example 10 minutes, so adding a coin can be shown and seen
     MAINNET                                 24 hours (the owner can choose longer), because the wait protects providers
A short wait weakens that protection, so it exists ONLY on testnet and is labelled "demo wait" in the app.
THE SCHEDULE: judging (Tom, over a weekend after the deadline) must find everything finished and live:
     - add every coin we want judges to see EARLY, and at least one full wait before the submission freeze
     - open the demo pools, seed them, and let the app show "added at" and "active since" for each coin
     - nothing is waiting on a timer when judging starts: all waits have passed
     - the submission names the commit and the addresses, so what judges see is what was submitted

------------------------------------------------------------------
P. STOCK TOKENS ON ROBINHOOD CHAIN (added 2026-11-14; 06 rows 26 and 27)
------------------------------------------------------------------
FEEDS     Chainlink's reference-data directory (`feeds-robinhood-mainnet.json`, read 2026-11-14) lists 62 feeds on chain 4663, each with a heartbeat of 86,400 s. They include "Robinhood X / USD" for TSLA,
          NVDA, GOOGL, AMZN, AAPL, SPY, QQQ, PLTR, COIN, MSTR, MU, INTC, CRCL, ORCL, TSM, RGTI, RKLB, IONQ, EWY, SNDK, SPCX and SGOV; a separate "(24/7)" feed for TSLA, NVDA, GOOGL and SNDK; and USDG / USD
          and ETH / USD.
BEHAVIOUR (Robinhood's docs, saved 2026-11-07: chain/oracles-and-price-feeds and chain/building-with-stock-tokens)
          - the feed returns the price of ONE TOKEN: the underlying share price times the token's multiplier `uiMultiplier()` (18 decimals). The multiplier is already in the answer: do not apply it again.
          - stock feeds update 24/5, following market hours. What the "(24/7)" feeds do is not in those pages: OPEN, gate G-RH1.
          - during a corporate action the oracle is paused and `oraclePaused()` reads true. The flag is advisory and not enforced on chain; the docs say to keep the staleness check (updatedAt against the
            heartbeat) as the primary guard.
          - a pending change is readable ahead of time: `newUIMultiplier()` and `effectiveAt()` (ERC-8056); `UIMultiplierUpdated` is emitted when it applies.
          - Chainlink lists no sequencer-uptime feed for Robinhood Chain (toolkit, verified 2026-09-11).
THE KIND  STOCK TOKEN, a derived kind (part D): feed(stock / USD) divided by feed(USDG / USD), each with its own updatedAt (the older one counts), plus two reads on the token.
          NO PRICE (part C) when: either leg is zero, from the future, or older than the pool's maxAge; or `oraclePaused()` is true; or `newUIMultiplier()` differs from `uiMultiplier()` and `effectiveAt()`
          is within the pool's corporate-action window of the block time (starting value 1 hour either side, tuned on the fork). A token read that reverts counts as "not paused": the staleness check stays the
          primary guard, as the docs say. With no price, OPEN, JOIN, STEER and SETTLE UP stop; SWAP and LEAVE carry on (part C), and the fee base is the pool's closed-market base (M15 SCHEDULE).
MAXAGE    set per pool at OPEN; starting value for a 24/5 feed: the heartbeat plus one hour (90,000 s). The hook refuses a maxAge of 0 and anything above HOOK_MAX_PRICE_AGE (259,200 s, 02 section 2); this gate writes the measured ages next to it and confirms the cap. Over a weekend a 24/5 feed goes quiet, so JOIN, STEER and re-centring wait for the open and exits stay
          open: that is the rule working, not a fault. A pool that wants priced actions at the weekend picks a "(24/7)" feed once G-RH1 shows how it behaves.
NO SEQUENCER FEED  part D asks "on a rollup, the sequencer-uptime feed says up". It cannot be met on this chain. It is skipped where Chainlink publishes none, the lens says so, and the guards are the pool's
          maxAge, the fee cap and the bounds (06 row 27).
FIRST POOLS (06 row 26)  NVDA/USDG and TSLA/USDG. NVDA 0xd0601CE157Db5bdC3162BbaC2a2C8aF5320D9EEC and TSLA 0x322F0929c4625eD5bAd873c95208D54E1c003b2d (Robinhood's registry file, chain 4663). A stock token is
          identified by its address, never its symbol: look-alikes exist. The tokens are beacon proxies, so the beacon's implementation is recorded before and after every stage. The one deep hookless pool
          measured on 2026-11-07 is NVDA/USDG at 0.30%, tick spacing 60 (100 USDG buys NVDA at $188.8, 100,000 USDG at $197.4): our pool meets it on fee and depth. TSLA/USDG depth is not measured yet.
GATES, run in build-day Block 5 (pass condition, then fallback)
  G-RH1   On a fork of 4663 at the live head, read feed(NVDA/USD), feed(TSLA/USD), feed(USDG/USD) and, on each token, `oraclePaused()`, `uiMultiplier()`, `newUIMultiplier()` and `effectiveAt()`.
          PASS: every call answers and the price source returns a price on a weekday; each feed's age at the last update is written next to its maxAge, for a 24/5 and a "(24/7)" feed.
          FALLBACK: a token read that reverts is treated as "not paused" and noted; a feed that does not answer is dropped from the first pools.
  G-RH2   Depth: `hookathon/robinhood-hub/scripts/pool_depth.py` for TSLA, then the tenth-deepest unhooked pool's liquidity for each token against USDG (the routing depth gate, 15 part F item 7a).
          PASS: a seed target per pool is written down. FALLBACK: open with the measured amount and say the pool is not expected to be routed.
  G-RH3   The routing config for 4663 is read again on the day (`adhoc_hook_quotes_enabled`, `unknown_hook_admission_enabled`, `hooks`, `adhoc_hooks`). PASS: the allowlist form names the right list.
          FALLBACK: none needed; the form is the same.
THE SIZE  Robinhood Chain allows 98,304 bytes of contract code; Ethereum and Arbitrum allow 24,576. THE HOOK is built to the smaller limit and has one code on every chain: there is no Robinhood-only version. The 98,304 bytes go to a SATELLITE the hook calls through its seams (02 section 13, decision 29).
