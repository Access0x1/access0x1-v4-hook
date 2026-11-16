# 09. SECURITY: WHAT THE V4 HOOK AUDITORS AND FOUNDATIONS SAY, AND HOW THE PSEUDOCODE ANSWERS IT

> BUILDER: this is the safety design of the SINGLETON (see [README.md](README.md), "Three targets"); the front end's safety is in [13](13-FRONT-END-DESIGN-AND-VERSIONS.md) part E.
> What the Uniswap Foundation's Security Fund asks for is in [15](15-UNISWAP-WANTS-AND-MUST-DO.md) part G.

Added 2026-11-13. Pseudocode and rules only. Nothing is built.

------------------------------------------------------------------
A. WHERE THIS COMES FROM (read on 2026-11-13)
------------------------------------------------------------------
  Trail of Bits   "Building secure Uniswap v4 hooks" (2026-07-30): seven recurring failure patterns, an 8-item builder
                  checklist and 7 auditor questions. https://blog.trailofbits.com/2026/07/30/building-secure-uniswap-v4-hooks/
  Uniswap         the Self-Directed Security Framework (Uniswap Foundation, 2026-01-06): risk classes, nine self-scoring
                  dimensions, feature triggers, a baseline checklist. https://docs.uniswap.org/contracts/v4/security
  Certora         "Uniswap v4 audits: what we learned": accounting and native-token edge cases.
                  https://certora.com/blog/uniswap-v4-audits-what-we-learned-about-defi-security
  OpenZeppelin    its audit of a limit-order hook found a penalty bypass through fee collection (read from a search
                  summary only).
  CYFRIN          "Uniswap V4 Hooks Security Deep Dive" (2025-11-14) https://www.cyfrin.io/blog/uniswap-v4-hooks-security-deep-dive
                  THE PAGE IS BEHIND A BOT CHECK, so it could not be read, and the check was not got around. From its
                  search summary only: it sorts findings from public audits of custom v4 hooks, calls hooks "benign but
                  vulnerable" or "intentionally malicious", and says to check whether actions meant to go THROUGH the hook
                  can be called straight on the underlying v4 contracts. OWNER'S HANDS: to add the rest, open the page in your browser and save it as text.
                  Cyfrin's course also has the limit-order exercise our Limits code was built after.
  CYFRIN'S GITHUB ORG, READ 2026-11-13 (github.com/Cyfrin, 255 repositories): cyfrin-audit-reports (nine v4 hook audit SUMMARIES; the findings are NOT public),
                  audit-checklist (the Solodit checklist, 370 items in 13 categories), solcurity (a Solidity security and code-quality standard) and defi-uniswap-v4
                  (the course: exercises, not a security text). What was taken from them is in part H. The blog page above stays unread.

------------------------------------------------------------------
B. THE SEVEN FAILURE PATTERNS (Trail of Bits) AND OUR ANSWER TO EACH
------------------------------------------------------------------
 1  ANYONE CAN CALL YOUR HOOK                   (real case: Cork, about $12M, 2025)
    RULE   every callback and the unlock callback accept only the PoolManager. Every state-changing verb checks who
           the caller is allowed to be (the curator, the owner of the shares, the signed intent).
    TEST   a stranger calls every external function; each reverts or does nothing for them.

 2  TREATING ANY POOL AS LEGITIMATE              (real case: Semantic Layer's SVFHook, a custom pool earning points)
    RULE   a pool can exist on our hook ONLY if openPool created it: beforeInitialize accepts only the hook itself.
           Every verb that takes a PoolKey re-derives the pool id and demands it is a known pool.
    TEST   try to initialize a pool with our hook address through the PoolManager directly: refused.
           pass a wrong key (other fee, other spacing) to JOIN or LEAVE: refused as unknown.
           (This is also Cyfrin's point: nothing meant to go through the hook may work on the PoolManager alone.)

 3  CUSTOM ACCOUNTING LEAKS VALUE                (real case: Bunni, $8.4M, 2025: 44 tiny withdrawals after a flash-loan push)
    RULE   keep LP money, swap fees, curator fee shares, order money and waiting-swap money in SEPARATE labelled
           buckets. Label every balance with who owns it and who can move it. Shares round against whoever acts.
    TEST   the three accounting invariants, after every call in a random sequence:
             a  no one receives an output the accounting did not charge for
             b  a round trip in one transaction cannot create value from accounting alone
             c  the hook's books equal what it actually holds (the range, idle claims, orders, waits)
           plus: many small LEAVEs never beat one big LEAVE (the Bunni lesson, already a PoolMath test).

 4  RIGHT LOGIC, WRONG HOOK (before versus after)   (real case: a liquidity-penalty hook that checked fees too late)
    RULE   each piece of logic lives in the callback that sees the state it needs:
             BEFORE the swap  needs the pre-swap state: re-centre, fee curve, waiting-swap fill
             AFTER the swap   needs the result: limit-order fills, receipts
             collect fees on EVERY join and leave, so no one can dodge a charge by splitting the action
    TEST   a table in the code and a test per row; a swap that moves the price across an order in both directions
           (zeroForOne true AND false).

 5  ADDRESS BITS ARE PART OF THE API             (real case: Angstrom's fee returned a delta without the return-delta bit)
    RULE   the permission bits must equal what the code does. A returns-delta callback needs ITS OWN bit. Never a
           remove-liquidity bit. The deploy script refuses to send if the mined address's bits differ from
           getHookPermissions().
    TEST   mine the wrong mask on purpose: the constructor check and the deploy check both fail.
           with a returns-delta feature on and its bit off: the test fails loudly, not silently.

 6  HOOK FAILURES CAN BLOCK POOL ACTIONS         (a reverting reward or oracle call stops swaps or exits)
    RULE   optional logic can never stop a swap or an exit:
             re-centre: self-call in try/catch.            plug-ins: gas-limited try/catch.
             the fee curve is pure and bounded.            idle work: fail-soft or off.
           a REQUIRED dependency (the price) FAILS CLOSED for things that value money, and OPEN for swap and LEAVE.
           never use a stale price silently. Rewards or cleanup that could revert live in a separate function a person
           calls AFTER exiting.
    TEST   a hostile plug-in, source, strategy and curve each revert or burn gas: swap and LEAVE still work.

 7  STATE CAN CHANGE DURING A CALLBACK SEQUENCE
    RULE   no shared scratch state. Anything kept between callbacks is keyed by pool id and caller, refused if another
           action is live, and cleared after use. Checks, effects, then interactions. One hook serves many pools.
    TEST   nested swaps and liquidity changes across several pools of the same hook; a reentrant token (ERC-777 style).

------------------------------------------------------------------
C. THE BUILDER CHECKLIST (Trail of Bits) AGAINST OUR PLAN
------------------------------------------------------------------
  Gate every callback and unlock path ............... planned: onlyPoolManager everywhere (BaseHook / SafeCallback style)
  Allowlist pools, not just tokens ................... planned: only openPool pools exist
  Label every balance and delta ....................... planned: the buckets in pattern 3 above
  Keep LP funds, fees, incentives separate ............. planned
  Keep non-essential code off the main flow ............. planned: pattern 6 above
  Verify address permissions ............................ planned: deploy-time check and a sabotage test
  Fuzz nested callbacks, fee extremes, malicious pools, malicious or odd tokens .. planned: hostile mocks, part F
  Isolate callback state ................................. planned

THE AUDITOR'S SEVEN QUESTIONS: our SECURITY.md answers each with a line number: can a callback be called directly; can
logic run through a malicious pool; does accounting match balances; is each piece of logic in the right callback; do
the address bits match; can a hook failure block an exit; can state change mid-callback.

------------------------------------------------------------------
D. UNISWAP'S FRAMEWORK: WHAT OUR HOOK TRIGGERS
------------------------------------------------------------------
Score the hook on the framework's nine dimensions on build day (complexity, custom math, external dependencies, external
liquidity exposure, TVL potential, team maturity, upgradeability, autonomous parameter updates, price-impacting
behaviour) and keep the result in the repo. It has not been scored yet: the brackets need the framework's exact table.

Feature triggers our design hits, and what the framework asks for each (its own words, shortened):
  HOLDS ITS OWN LIQUIDITY ........ monitoring; invariant tests for the accounting; an audit that checks liquidity flow
  ORACLE DEPENDENCY (Chainlink) ... scenario tests of dependency failure; review of trust assumptions and fallbacks;
                                    monitoring of the dependency's health
  AUTONOMOUS UPDATES (re-centre) ... invariant tests of state transitions; monitoring; recovery steps written down
  PRICE-IMPACTING (fee curve and its direction, CoW fills) ... a maths-specialist reviewer; worst-case attacker simulations
  CUSTOM MATH ..................... unit tests of every intermediate step and boundary; stateful fuzzing
  HIGH TVL POTENTIAL .............. monitoring, a bug bounty, an emergency procedure, and "liquidity limits or kill
                                    switches should be considered"
OUR ANSWERS: capacity caps limit what any pool can hold (the hook's version of a limit); a pool can be closed to new
money by its registry (close-only), so there is no admin kill switch and nobody can freeze a holder's exit. On audits the
owner's decision stands: in-house review, Tom's early review and a cold review at the end; the framework's own text
asks for an outside audit at high TVL, and that is noted here once, plainly, as the framework says it.

------------------------------------------------------------------
E. THINGS TO CHECK THAT THE REPORTS POINT AT
------------------------------------------------------------------
  NATIVE TOKEN THAT IS ALSO AN ERC-20 (Certora's Celo case: one deposit credited twice).
      Arc's gas token is USDC and also has an ERC-20 form. Before ANY pool on Arc: test that native and ERC-20 USDC
      cannot both be credited for one deposit. Keep "sync, then pay, then settle" with no second sync in between.
  ODD TOKENS (fee-on-transfer, rebasing, ERC-777, pausable or blacklisting, strange decimals):
      JOIN measures the balance it actually received and reverts if it is less than asked (fee-on-transfer refused);
      rebasing tokens are unsupported and stated so; a reentrant token meets the reentrancy guard; decimals are read, never assumed.
      A token that can FREEZE the hook's address could block that leg of a LEAVE. DEFAULT: not handled in the first build; it is a stated
      limit in SECURITY.md ("a token that can freeze this hook's address can freeze that leg"). The option, for later: a LEAVE that pays each
      leg on its own and leaves a failing leg as a claim the person takes later, so one frozen leg never traps the other.
  FEES: bound every fee; never derive it from something an attacker can move cheaply (our curve uses Chainlink's gap and
      Chainlink's own movement, with a hard cap); a fee cannot be raised after seeing one person's trade.
  MULTI-HOP: one swap through a router may call the hook twice in a transaction: test two hops through the same pool and
      through two pools of the hook.
  DIRECT CALLS: for every verb, try it straight on the PoolManager without the hook.

------------------------------------------------------------------
F. THE TEST PLAN (what runs on build day)
------------------------------------------------------------------
  1  unit tests per library, each broken once on purpose (sabotage)
  2  stateful invariant tests over whole sequences (Foundry): conservation, share totals, range inside bounds, fee within
     cap, every holder can LEAVE
  3  fuzzing of nested callbacks, fee extremes, malicious pools, hostile tokens (Foundry first; Echidna or Medusa as an
     extra tool)
  4  symbolic checks of the bounds rule (Halmos: we already have a bounds proof for Compass)
  5  fork tests against the real PoolManager and real Chainlink feeds
  6  hostile mocks: a fee-on-transfer token, a rebasing token, a reentrant token, a pausable token, a reverting source, a
     lying source, a gas-burning plug-in, a hostile registry
  7  a differential test: the shared maths equals the hook's own maths
  8  the deploy check: mined address bits equal declared permissions

------------------------------------------------------------------
G. OPERATIONS THAT BELONG TO SECURITY
------------------------------------------------------------------
  - a public SECURITY.md: the seven answers, the supported token behaviours, the powers of every address (the "who controls
    what" table already in the README)
  - a disclosure contact; every review published with its commit; a changelog
  - monitoring of the hook's events and of its price source (our own watcher, or a service)
  - a written recovery note: there is no admin, so "emergency" means close-only pools by registry, new pools on new sources,
    and SWITCH; nothing can be paused
  - re-score the risk whenever the money in the hook grows
  - THE AUDIT-READY KIT, built as the code is built (file 15, part G): INVARIANTS.md (every invariant mapped to its test), an ASSUMPTIONS.md per
    function, the in-house pass report (Slither, Aderyn, coverage; every High read in the code; what was not read, said), the symbolic results
    table (what was proved and what timed out), and the stranger-test table
  - the stranger tests that are still open on the earlier kit are required tests here (file 15, part G.2)
  - OUR OWN REVIEW SUMMARY, in Cyfrin's public format (part H, item 12), so it can be published and checked by its hash

------------------------------------------------------------------
H. CYFRIN'S CHECKLIST AND REPORTS, APPLIED (read from github.com/Cyfrin on 2026-11-13)
------------------------------------------------------------------
WHAT THE ORG GIVES, STATED HONESTLY. Cyfrin's public audit reports are SUMMARIES: scope, dates, methods, counts of findings by severity and status, an attestation
with a SHA-256 hash. They say outright that "technical details of individual findings are omitted ... the complete audit report was delivered privately". So the
findings of those audits cannot be read. The checklist and the standard can, and they are the useful part.
WHAT THE SUMMARIES STILL SHOW (nine v4 hook audits, public counts):
  Bunni v2 (custom accounting, rebalancing, surge fees, vault reserves)   40 days   1 Critical, 1 High, 16 Medium, 7 Low   manual review and stateful fuzzing
  Paladin Valkyrie (incentives on full-range and multi-range hooks)        10 days   3 Critical, 9 High, 7 Medium, 7 Low
  Sorella L2 Angstrom (a tax on JIT liquidity and top-of-block swaps)      10 days   1 High, 4 Medium, 5 Low               manual review and stateless fuzzing
  Steer Phantom Liquidity Hook (Chainlink-priced settlement hook)          20 days   0 Critical, 0 High, 5 Medium, 41 Low   manual review and an AI tool
  vibe/vibe (launchpad and hooks), Dowgo (permissioned pool allowlist)     13 and 2 days   5 Medium each
  GlazeCorp (a shared full-range hook), EulerSwap (a curve as a hook)      10 and 2 days   3 Low and 2 Low
THE LESSON FOR THE DESIGN: the severe findings sit in the hooks with the most custom accounting and incentive logic (Bunni v2, Valkyrie); the thin hooks (a shared
full-range hook, a curve) came back with Low findings. Our plan keeps the hook thin, puts every feature in a module that is off by default, and has no incentive or
reward logic in the hook (rewards live in plug-ins that can never block). The audit lengths (10 to 40 days) are what to expect when quotes come back.
THE CHECKLIST (370 items; the categories that apply, and our answer to each):
   1  ORACLE (14)   not deprecated Chainlink calls (latestRoundData only); price non-zero; update time checked; sequencer up with a grace period; heartbeat suited to the
                    use (maxAge must exceed the feed's heartbeat PLUS how late it has been, measured per chain: the USDC/USD feed ran 2 to 16 seconds late); decimals read,
                    never assumed; no hard-coded feed address (feeds are in an add-only source); the pair must exist on every chain where a pool opens (checked when a
                    coin is added); oracle reverts handled (NoPrice, quiet pool); never an AMM spot price; FLASH CRASHES: see decision D6
   2  AMM AND SWAP (14)   deadline (decision D1); no hard-coded slippage (every JOIN and LEAVE takes limits; the demo scripts' zero minimum is a known fix); reserves validated
                    (books against holdings, part B3); rounding (PoolMath rounds against the actor); no arbitrary call from user input (decision D3); fee-on-transfer and
                    rebasing handled (part E); the caller of every callback is verified (the PoolManager only); slippage enforced at the last step
   3  UNISWAP (10)  pools allow-listed (only pools our own openPool created); no reliance on pool reserves or slot0 for anything that values money; no hard-coded fee tier
                    (a pool setting); the order of token0 and token1 is by address on each chain; unchecked only inside Uniswap's own maths libraries
   4  SIGNATURE (5) EIP-712 with the chain id and the contract in the domain (a signed range cannot be replayed on another chain); no malleability (s in the lower half,
                    or the nonce makes the repeat harmless); the recovered signer equals the curator; ERC-1271 for a Safe; the deadline checked
   5  MERKLE (5)    a leaf is a hash of a hash of the account (a leaf can never pass for a node); a zero hash and a duplicated proof are refused; and THE GATE CHECKS THE ACCOUNT
                    THAT WILL HOLD THE SHARES, never a caller-supplied stand-in (decision D2)
   6  DONATION, FIRST DEPOSIT, DUST (Defi general)   the books use internal accounting, never balanceOf: a gift raises holdings above books and changes nothing else; the
                    first deposit locks a few shares for ever (the inflation attack); a pool left with 1 wei still joins and leaves without a division by zero
   7  FLASH LOANS AND SAME-BLOCK (2 and 1)   a deposit and a withdrawal in one block are allowed (exits are never blocked): see decision D7
   8  REENTRANCY (2)   state before interaction; and a value view must not read half-updated state during an action (decision D5)
   9  GRIEFING (2)    a public checkpoint at a chosen moment only starts the vesting and clawback clocks (both are fenced by the high-water mark); a caller must not be able to
                    starve a plug-in of gas on purpose (decision D4)
  10  FRONT-RUNNING (4)   the first opener of a pool key owns its rules (a stated, tested behaviour; the app shows the rules before anyone deposits); no commit-reveal needed
  11  DOS AND LOOPS (6 and 11)   pull payments (take, take back, claim); every loop has a bound; split lists, gate lists and registries have a MAXIMUM length (decision D8)
  12  TIMELOCK, CENTRALIZATION (1 and 7)   the registry waits 48 hours in public; the price source's public wait (08, part O); every power of every address is in the
                    "who controls what" table
  13  CHAINLINK CCIP (8)   for the later cross-chain share leg only: allow-list the source chain and the sender, verify the router, decode the data safely, account for
                    finality, match token pool types, do not hard-code extra arguments, and handle a message that fails after the execution window
THE DECISIONS THE CHECKLIST ADDED (each goes into the design; the defaults are on the answer sheet, 11 part E):
  D1  JOIN, LEAVE and SWITCH TAKE A DEADLINE (the caller sets it; the call reverts after it). Cheap, and it stops a transaction that waited in the mempool.
  D2  THE GATE CHECKS THE ACCOUNT THAT WILL HOLD THE SHARES (the recipient of a join), and the Merkle leaf includes that account.
  D3  NO CALLER-NAMED CALL TARGETS. A function never calls a contract the caller names, except through an executor or position manager pinned at deploy. (The earlier
      kit's audit-style findings in Deposits and Migrate were exactly this.)
  D4  A PLUG-IN IS CALLED ONLY IF ENOUGH GAS IS LEFT for its whole limit; otherwise the action reverts (the caller's own transaction), so nobody can make a plug-in
      silently miss an event by choosing the gas.
  D5  VALUE VIEWS REFUSE DURING AN ACTION. The views an outside protocol would use to value a share (ratio, worth) revert with Locked while an unlock is live, so a lender
      reading them from inside a callback cannot see half-updated numbers. (Read-only reentrancy.)
  D6  FLASH-CRASH GUARDS FOR THE PRICE: (a) the price source gains a feed kind that takes TWO independent Chainlink feeds, uses the geometric mean and REFUSES (NoPrice)
      when they differ by more than a set spread (the design of the Chainlink-priced Steer hook as its audit summary describes it; file 08, part D); (b) an OPTIONAL step
      limit on M1: a re-centre moves each edge by at most N ticks per move (a per-pool setting; DEFAULT OFF, because it slows a legitimate move).
  D7  SAME-BLOCK DEPOSIT AND WITHDRAWAL (JIT) IS ALLOWED, MEASURED AND STATED. Exits are never blocked, so no same-block lock. A test measures what a deposit, a swap and a
      withdrawal in one block earn, and shows it can never exceed that swap's pro-rata fees. An OPTIONAL module, off by default and the owner's call (06, row 17), would
      charge a decaying early-exit fee that goes to the remaining holders, never to a treasury (Angstrom taxes JIT; this is the same idea inside our shares).
  D8  MAXIMUM LENGTHS: a split list, a gate list and a registry have a stated maximum (starting values: 8 recipients; 32 registered strategies).
  D9  THE BOOKS ARE NEVER EQUAL TO HOLDINGS BY ASSUMPTION: the invariant is "holdings are at least the books"; a donation is ignored (the surplus is not claimable by anyone).
  D10 NATSPEC AND THE STANDARD: every function, struct and event carries natspec (what, why, who may call, what it never does) and the code follows Cyfrin's solcurity
      rules that apply: no tx.origin, no unbounded loop, named constants instead of magic numbers, block.timestamp only for long intervals, an explicit initialised flag,
      a reason written beside every reentrancy lock. Natspec is also the ASSUMPTIONS.md per function (file 15, part G).
  D11 SOLODIT'S CHECKLIST AS A TEST: the 370 items are walked ONCE on the build day (block 6), each marked: not applicable, answered by a named test, or a finding. The
      result is a table in the repo.
  D12 OUR REVIEW SUMMARY IN CYFRIN'S PUBLIC FORMAT: About this document; disclaimer; audit overview (dates, methods, counts by severity with FOUND, RESOLVED and
      ACKNOWLEDGED); scope (files and commit); a risk classification table (likelihood against impact); a protocol summary; and an attestation with the SHA-256 of
      the full report and the command to check a copy. It is in-house, and it says so on its first page.
THE NEW TESTS (added to part F): a deposit-swap-withdraw in one block earns at most that swap's pro-rata fees; a gift to the hook changes no share's worth; a 1-wei pool
joins and leaves; a malleated signature and a replayed signature on another chain are refused; a Merkle proof with a zero hash or a duplicated sibling is refused; a join with a
caller-supplied gate stand-in is refused; a value view called inside a callback reverts; a plug-in called with too little gas reverts the action; a split list one over its
maximum is refused; a flash-crash price from a lone feed is refused by the two-feed kind; an expired deadline reverts JOIN, LEAVE and SWITCH.
