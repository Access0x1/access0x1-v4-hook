# 02. The design, in plain pseudocode

> BUILDER: this is the design of the SINGLETON (see [README.md](README.md), "Three targets"). Before each block read the file for it in
> [12-REFERENCE-MAP.md](12-REFERENCE-MAP.md). Prices that can grow: [08](08-PRICE-AND-GROWTH.md). Security: [09](09-SECURITY.md). Pay per use, CROPS and the
> answer sheet: [11](11-PAY-PER-USE-CROPS-AND-ANSWERS.md). What Uniswap asked for, and where this design answers it: [15](15-UNISWAP-WANTS-AND-MUST-DO.md).
> CROPS (toolkit): ~/Desktop/claude-toolkit/knowledge/crops/crops.md. Anon layers: ~/Desktop/claude-toolkit/knowledge/crops/ANON-IN-THE-HOOK.md.

Rewritten 2026-11-12 so it can be read in one sitting, corrected on 2026-11-13. The earlier version is in git history. Nothing here compiles: it
says WHAT happens and in WHAT ORDER, in words a person can follow. Numbers in the story are illustrations, not measurements.

## How to read it

Every action is written the same way:

```
VERB   (who calls it)
  NEEDS   what must be true first. If not, it stops and nothing changes.
  DOES    the steps, in order.
  TELLS   what is announced afterwards.
  NEVER   what this verb can never do.
```

## The words (said once)

| Word | Plain meaning |
|---|---|
| Pool | one trading pair on Uniswap v4 (for example ETH and USDC) |
| Hook | our contract. Uniswap calls it before and after certain things. It also owns the pool's money |
| Curator | whoever opens a pool and steers its range. Any address can be one |
| Provider | someone who puts money in and holds SHARES |
| Share | a provider's slice of the pool. 1,000 of 2,000 shares means half |
| Range | the price band where the pool's money trades, for example 1,900 to 2,100 |
| Idle | money that does not fit the range right now. It waits, still owned by the providers |
| Bounds | how far the curator may move the range, fixed when the pool opens, never changed |
| Reference price | Chainlink's price. The only price the hook trusts |
| Value ratio | what the providers hold now, divided by what they would hold if they had done nothing. Both are counted at Chainlink's price: the range's tokens are the ones it would hold at that price, never the ones the pool's own price says |
| High-water mark | the best value ratio so far. A curator is paid only for going above it |
| Vesting | a curator's fee is released slowly, not all at once |
| Clawback | if the gain goes away, the unreleased fee is burned and goes back to the providers |
| Gate | a rule about who may put money IN. It is never about taking money OUT |
| Plug-in | a small outside contract that is told what happens. It can never stop anything |
| Unlock | Uniswap's one door: the hook opens it, does all its money moves inside, and closes it balanced |

## 1. The picture

```
   people, apps, curators, other contracts
        |            (every call below is one of the verbs)
        v
 +---------------------------  THE HOOK (thin)  ----------------------------+
 |  owns the pool's money, keeps the share book, answers Uniswap's calls     |
 |  and for every rule it asks a LIBRARY, which only does maths and checks   |
 +--------------------------------------------------------------------------+
        |                                                   |
   libraries (rules)                                  helpers (own contracts)
   Compass  Intents  FeeBook  Orders                  Deposits  Migrate  Share
   FeeCurve  FeeShare  Gate  PoolMath                  Lens  Doors  Names and logo
   CuratorMath  ExactRead  Plugins
        |
        v
   Uniswap v4 PoolManager  +  Chainlink price  +  the chain
```

WHERE THE MONEY IS: in three places, and the hook can always say how much is in each.
```
 1 THE RANGE   the position inside Uniswap's PoolManager, earning swap fees
 2 IDLE        what did not fit the range, held as claims on the PoolManager
 3 ORDERS      money parked in limit orders or waiting swaps
 Every provider's share is a slice of all three. Leaving pays out a slice of all three.
```

## 2. A pool's settings (chosen once, when it opens, never changed)

```
WHO        curator (the only one who may open and steer it)
LIMITS     bounds: narrowest and widest the range may be, and how far off centre
FEES       curator fee cap (at most 20% of the gain), vesting length, optional split list
           a pool with a fee cap above zero vests over at least HOOK_MIN_VEST (86,400 seconds, one day): a fee released at once could never be clawed back
           optional swap fee curve (base, cap, slopes, direction)   -> only for pools that use a changing fee; the cap is never above HOOK_MAX_SWAP_FEE (default 1%)
MODE       ROUTED (limit orders) or COW (swaps may wait and be matched)
PRICE      which price source answers for this pair, and how old a price may be (maxAge): both named when the pool opens, never changed (file 08). Chainlink is the only price.
           maxAge is at least 1 second and at most HOOK_MAX_PRICE_AGE, 259,200 seconds (3 days; gate G-RH1 in 08 re-checks the number against the measured age of each feed):
           a zero maxAge makes the pool unusable, a huge one lets a dead feed count as live
           The source must be one of the hook's APPROVED sources (the list the hook is built with, add-only): a pool may not name a source of its own
MODULES    which of the optional modules are on (section 11), fixed for ever; the exit is never part of any module
GATE       none, or World credential, or a list (applies to putting money IN only)
CAPACITY   how much money the pool will take at first, and the most it may ever take
           (the first build keeps ONE number: the most shares the pool may ever have; it is checked on JOIN only and never changes)
PLUG-IN    none, or one outside contract that is told what happens
REGISTRY   none, or a list of allowed strategies (changes take 48 hours, publicly)
```

## 3. A pool's book (the numbers that change)

```
range lower and upper     shares outstanding       idle amounts of each token
high-water mark           unvested fee shares      when the last move happened
the hold basket (the tokens the providers put in, scaled with the shares: the "if they had done nothing" that the value ratio is measured against)
the curator's signing number (so a signed range cannot be used twice)
open limit orders and waiting swaps (who owns each, how much, which tick or which direction)
```

## 4. The verbs

### OPEN   (the curator)
```
NEEDS   the settings are sane: fee cap not over 20%, limits make sense, curve (if any) valid, gate (if any) valid, maxAge between 1 second and HOOK_MAX_PRICE_AGE
        the caller IS the curator
        the pool's price source (file 08) is on the hook's approved list, and has a live Chainlink price for this pair; a source off the list is refused
          (a fake price would let a curator centre the range off the market and mint itself fees), and a pair with no price is refused (NoPrice)
        the modules asked for are ones this hook has
        the strategy (if the settings name a registry) is on the registry's list
        the width of the first range is named in the call and, centred on Chainlink's price, is inside the limits
        STATED LIMITS OF THE FIRST BUILD: neither currency is native ETH (NativeNotSupported) and the pool's fee is a fixed fee (DynamicFeeNotSupported),
        until the native path of JOIN and the swap fee curve are built; both are refusals at OPEN, never a silent difference later
DOES    save the settings, the price source and the modules, for ever
        start the pool at Chainlink's price (nobody chooses the starting price)
        a hook that starts its own pool is never asked (v4 skips a hook's callbacks when the hook is the caller, `Hooks.noSelfCall`), so the hook's beforeInitialize
        refuses every OTHER caller: that refusal is what makes every pool on this hook start through OPEN
        place the first range around that price, inside the limits
TELLS   "pool opened, curator X"
NEVER   open a pool at any price but Chainlink's, or let anyone but the curator open it
```

### JOIN   (a provider; deposit)
```
NEEDS   the pool is open and not closing        (a pool being wound down takes no new money)
        the deadline has not passed              (the caller sets one; 09 part H, D1)
        the GATE says the account that will HOLD the shares may come in  (a gate is checked here and nowhere else; 09 part H, D2)
        Chainlink's price is live                (new money needs a trusted price)
        the provider names the SHARES wanted and the most of each token they will pay for them; the price of a share is worked out by the hook, never by the caller
DOES    1 collect the swap fees earned so far
        2 SETTLE UP the curator's fee           (so a newcomer never pays for an old gain)
        3 work out what the new shares cost, add that to the range and to idle
        4 take the money from the provider      (any token, or ETH sent with the call)
        5 mint the new shares to the provider   (the first deposit locks a few shares for ever)
        6 check the pool is under its capacity
        7 carry the marks across, so rounding never turns into a fee
TELLS   "deposited"; the plug-in hears it
NEVER   take more than the provider agreed to pay (a maximum is given), or mint more than was paid for (shares that round to no liquidity in a pool with no idle tokens
        are refused, NothingPaid: a share is never free)
```

### SWAP   (anyone, through any router; Uniswap calls the hook twice)
```
BEFORE THE SWAP
  1 first swap of this block, and pool not already moved this block?  ->  try to RE-CENTRE (see STEER).
    If that fails for ANY reason, ignore it: the swap carries on with the old range.
  2 if the pool uses a swap fee curve:
        gap = how far the pool's price is from Chainlink's, counted only when the swap is in the pool's DIRECTION (M13), else 0
        move = how much Chainlink's price moved since the hook last looked
        fee = base fee (M15 may choose it), widened by gap and by move, never above the cap
        tell Uniswap "use this fee for this swap"
  3 if the pool is COW:
        if the swap asks to wait   -> park it                    (a wait is asked for in a fixed form, else it is an ordinary swap)
        else if a waiting swap the other way exists -> fill it at the pool's price, for half the fee, the fee going to providers
  4 otherwise nothing: the swap trades against the hook's range like any other
THE SWAP   happens inside Uniswap
AFTER THE SWAP   (ROUTED pools)
  5 if the price moved past any limit order  ->  fill those orders
NEVER   a swap can never move the range, change the fee cap, or be refused for a bad reason
        (it reverts only if it asked to wait in a malformed way)
```

### STEER   (two ways to move the range)
```
A. THE RULE (automatic, at most once per block, from the first swap)
   NEEDS  Chainlink's price is live
          the pool's own price is within the pool's offset limit of Chainlink's (PoolPriceOff). Why: the range is put back at the pool's own price, so a
          range moved while that price is pushed away could be traded against on the way back (a sandwich of the move). A skips quietly, B is refused.
          NO GAS FLOOR (measured 2026-11-16): a swap whose try runs out of gas keeps only 1/64 of it, too little to finish the swap, so the whole
          transaction reverts and the block's attempt is not used up; a test sweeps the gas limits. A floor would also make a wallet's gas estimate
          settle on the amount that skips the rule
   DOES   1 note Chainlink's price
          2 ask the strategy where the range should be (the pool's own price is given only as information)
          3 squeeze the answer inside the bounds            <- a strategy can never leave them
            (optional per pool, default off: also limit each edge to a step of N ticks per move, against a bad price print; 09 part H, D6)
          4 if the new range is hardly different, stop
            (the built-in rule, used when the pool names no strategy: the range keeps its width and is centred on Chainlink's price;
            "hardly different" means the range in place is still inside the bounds around that price, so the pool's own
            offset limit is how far the price may drift before the rule moves the range)
          5 collect fees, take the range out, put it back at the new place, rest stays idle
   TELLS  "moved (by rule)"

B. A SIGNED RANGE (the curator, or a Safe, signs; anyone may send it)
   NEEDS  the signature is the curator's, the number is fresh, the deadline has not passed
          (EIP-712: the chain id, this hook and the pool are signed, so a signed range cannot be used on another chain, hook or pool; ERC-1271 for a Safe)
          not already moved this block;  Chainlink's price is live;  the range is inside the bounds;  the pool's own price is near Chainlink's (as in A)
   DOES   collect fees, SETTLE UP, take the range out, put it back at the signed place
   TELLS  "moved (by signature)"
   NEVER  run inside someone's swap, or move outside the bounds
```

### SETTLE UP   (anyone, any time; also done inside JOIN, STEER B and LEAVE)
```
DOES    in this order:
        1 CLAWBACK  if the value ratio has fallen below where the fee was earned:
                    burn the matching part of the curator's unreleased fee
                    (the window runs from the mark where the oldest still-unreleased fee started, up to the highest
                    ratio since: all of it is burned at or below the bottom, none at or above the top, in proportion between)
                    after a clawback the top of the window comes down to the ratio just measured, so the same fall is
                    never charged twice; the high-water mark itself never falls, so the same gain is never paid twice
        2 VEST      release the part of the unreleased fee that time has earned
                    (by default straight to the curator; a split list shares it, see section 5)
        3 FEE       if the value ratio is above the high-water mark:
                    mint a new fee for the curator (at most the cap of the gain), release it slowly,
                    and raise the mark to the new ratio; the window's bottom moves only when nothing is
                    unreleased, so a later fee never shortens the window of an earlier one
NEVER   pay a fee on a gain that is not above the mark, pay faster than vesting allows, or pay above the cap
```

### LEAVE   (a provider; withdraw)
```
NEEDS   only that the provider holds the shares, and that the caller's deadline has not passed
DOES    1 collect fees (even if Chainlink's price is stale)
        2 if the price is live, SETTLE UP; if not, skip it (leaving never waits for a price); if SETTLE UP itself fails, skip it too: SETTLE UP is its own library and
          LEAVE calls it inside a try/catch, so nothing inside SETTLE UP can ever stop an exit
          NO GAS FLOOR (measured 2026-11-16): nobody can skip SETTLE UP, and with it the curator's fee, by sending just too little gas for the try: a try that
          runs out keeps only 1/64 of the gas, too little to finish the exit, so the whole call reverts. A test sweeps the gas limits and requires that every
          exit that went through had settled; a floor of 500,000 was tried first and only refused exits that would have worked
        3 burn the shares
        4 pay out the provider's slice of the range, of idle and of orders, IN KIND, rounded down
        5 carry the marks across
TELLS   "withdrawn"; the plug-in hears it
NEVER   be blocked: no pause, no gate, no fee, any state of the pool, any state of the curator
```

### SWITCH   (a provider; fire a curator)
```
NEEDS   both pools are the same pair; the caller's deadline has not passed
DOES    LEAVE the old pool and JOIN the new one in one go; whatever the new pool cannot take comes back to the provider
        (nothing reaches the provider's wallet in between)
NEVER   leave the provider with less than leaving and joining separately would
```

### TRANSFER   (a provider sends shares to someone else)
```
DOES    move the shares; the plug-in is told
NEVER   move a share the sender does not own, or spend someone else's shares without their approval
```

## 5. The fees, on one page

Three streams of money, kept apart on purpose:
```
 SWAP FEE         paid by swappers on every swap, set by the pool's fee (fixed, or by the fee curve).
                  goes to the PROVIDERS, through the range.                        [FeeCurve decides the size]

 CURATOR FEE      paid out of the providers' GAIN above the high-water mark, at most the cap (20%).
                  vests slowly, can be clawed back.
                  when it vests, it can be SPLIT among named recipients (the curator, the app that
                  brought the provider, a treasury): their shares add up to at most 100% of the fee,
                  so a split never makes the fee bigger.                           [FeeShare divides it]

 SWAP-FEE SHARE   a fixed slice (at most 30%) of the swap fees, divided among up to 8 named recipients: a treasury, an app, a creator (an old Boomerang idea).
                  OFF unless the pool's settings turn it on. It costs the providers, so default = off.
                  Paid by credit and claim: each recipient is credited and takes it with CLAIM SHARE; nothing is sent during a deposit, withdrawal or swap.
```

## 6. A worked story (illustration)

Carol opens an ETH/USDC pool with a 20% cap. Chainlink says 1 ETH = 2,000 USDC. She places a range 1,800 to 2,200.
Alice and Bob each deposit; the pool now has 2,000 shares and the value ratio is 1.00, so the high-water mark is 1.00.

Things go well: the pool earns fees and tracks the price, so the value ratio rises to 1.05. At the next SETTLE UP:
- the gain over the mark is 0.05; the fee is `shares x cap x gain / (10,000 x ratio)`, with the cap in basis points (2,000 = 20%): `2,000 x 2,000 x 0.05 / (10,000 x 1.05)`
  which is about 19.05 new shares. Those shares are worth about 19.8% of the gain: under the 20% cap.
- the mark moves to 1.05. The 19.05 shares are unreleased: they vest over the pool's vesting period.
Later the ratio falls back to 1.02. At the next SETTLE UP the CLAWBACK burns `19.05 x (1.05 - 1.02) / (1.05 - 1.00)`
= 60% of the unreleased fee, returning it to Alice and Bob. Carol keeps what had already vested.
(Had a second, small fee been earned just above 1.05 before the fall, the window would still start at 1.00 while any of the
first fee is unreleased, so a fall back to 1.05 would burn only about that second fee and leave the first alone.)
Bob, unhappy with Carol, does SWITCH to Dave's pool in one call. Alice stays. Nobody could stop either of them leaving.

## 7. When things go wrong

| What happens | What the hook does |
|---|---|
| Chainlink's price is stale or missing | no new money (JOIN), no moves (STEER), no fee settling. LEAVE still works |
| The strategy answers nonsense or reverts | the rule re-centre fails quietly, the swap goes on with the old range; a signed range can still move it |
| A plug-in reverts or burns its gas | it is cut off at its gas limit; the action goes through; the plug-in is simply not told |
| A World registry reverts | the gate refuses that one deposit; exits are untouched |
| A curator disappears | nothing breaks: the range stays, providers can leave or SWITCH |
| A strategy is removed from the registry | its pools stop taking new money (close only); LEAVE and SWITCH keep working |
| Someone donates tokens into the pool | the range earns them like fees; a test must show nobody can turn that into a profit |
| Two moves in one block | the second is refused |

## 8. What each library does, and who calls it

| Library | One line | Used by | State (2026-11-13, singleton repo) |
|---|---|---|---|
| Compass | where the range should be, and whether a range is inside the bounds | OPEN, STEER | built, no tests there yet (the earlier kit's tests and Halmos checks exist) |
| Intents | checks a curator's signature, number and deadline | STEER B | built, no tests there yet |
| CuratorMath | the curator's rules in numbers: clamps, vesting, the fee maths | STEER, SETTLE UP | built, tested |
| FeeBook | the SETTLE UP maths: clawback, vest, fee, marks (assembled from CuratorMath and PoolMath) | JOIN, STEER, SETTLE UP, LEAVE | to build (block 1) |
| Orders | limit orders (the library `Limits`) and waiting swaps (the library `CoW`) | SWAP | built, no tests there yet |
| FeeCurve | the swap fee from the gap (in ticks) and the move | SWAP | built, tested |
| FeeShare | divides an amount among recipients, rounding down, inside a cap | SETTLE UP (vest) | built, tested |
| Gate | who may put money in: anyone, a World credential, or a list | OPEN, JOIN | built, tested |
| PoolMath | share maths that rounds against whoever acts; the pool's name from its id | JOIN, LEAVE, names | built, tested |
| ExactRead | exact reads of the PoolManager's state | many | built |
| Plugins | tells plug-ins, with a gas limit, never reverting | JOIN, LEAVE, SWITCH, TRANSFER | built, no tests there yet |

## 9. The promises, and the test that proves each

| Promise | Test |
|---|---|
| Nobody can switch it off | no admin function and no upgrade path exist |
| An exit never fails | after any sequence of calls, every holder can LEAVE |
| The range stays inside the bounds | a fuzzer tries every strategy answer and cannot leave them |
| Only Chainlink moves the centre | swaps, flash loans and donations leave the range unchanged |
| The fee is never above the cap | fuzz over gains, marks and supplies |
| Shares round against whoever acts | many small exits never beat one big one |
| A stranger cannot spend another's money | every state-changing call is tried by a stranger |
| A plug-in or gate can never block an exit | a hostile one is plugged in and LEAVE still works |
| A price source can grow without replacing the hook; a dead feed never traps an exit | add-only tests; a reverting or lying source leaves swap and LEAVE working (08) |
| No module can touch LEAVE | every hostile module is plugged in at once and LEAVE still works |
| A recipient cannot block anything | a recipient that reverts on receipt is named at OPEN; JOIN, LEAVE, SETTLE UP and a swap still work, and owed balances plus the providers' value equal what the hook holds (M11) |
| Only the published fee is ever taken | the "who gets what" view equals what an event log shows, over random sequences (11) |
| The hook keeps working with every server of ours switched off | the exit page withdraws with no app server running (13 G) |
| The screens tell the truth | each screen's numbers equal the contract's at the same block (13 A) |

## 10. Decisions made while thinking it through

1. Two groups, not one: SETTINGS (never change) and BOOK (always change). The old version mixed them.
2. Eight verbs name everything the hook does: OPEN, JOIN, SWAP, STEER, SETTLE UP, LEAVE, SWITCH, TRANSFER.
3. The app and treasury shares come out of the CURATOR FEE when it vests. They are never added on top of the 20% cap and
   never taken from providers. A swap-fee share exists only as an option that is off.
4. The swap fee curve needs a pool that allows a changing fee. The "move" input is Chainlink's own movement since the
   last look, so no slow average of the pool's price is ever used.
5. MODE is a setting of each pool (ROUTED or COW), so one hook address can serve both.
6. A gate is checked in OPEN and JOIN only. Nothing about taking money out ever consults a gate, a registry or a plug-in.

CLOSED BY DEFAULT (the owner may change any of them; 06 and the answer sheet in 11): the curve's constants (11, row 6); the swap-fee share exists
only as the option M11, off; SWITCH works inside this hook only in the first build; the libraries are built in the order of file 10.


## 11. The biggest hook: every module

```text
THE BIGGEST HOOK: EVERY MODULE, IN CLEAN ORDER (pseudocode, easy to read)

How this fits: sections 1 to 10 above give the eight core verbs. This part adds everything else, so the whole hook is on one page. Same format: NEEDS, DOES, TELLS, NEVER. Nothing here is built.

------------------------------------------------------------------
A. WHAT "BIGGEST" MEANS
------------------------------------------------------------------
ONE hook address. ONE thin core. Every feature is a MODULE that a pool switches on or off when it OPENS, and that
choice is fixed for ever. A module can never touch LEAVE: the exit is not part of any module.

  MODULE                    WHAT IT ADDS                                    DEFAULT   COST / RISK
  M1  Range rule            the range follows Chainlink inside the bounds   ON        the heart; tested hardest
  M2  Signed ranges         the curator steers by signature                 ON        signature handling
  M3  Fee book              curator fee above a mark, vesting, clawback     ON        accounting; the most fuzzing
  M4  Fee split             the vested fee is shared with an app/treasury   off        rounding; capped inside the 20%
  M5  Swap fee curve        the swap fee follows gap to Chainlink + move    off        needs a changing-fee pool
  M6  Limit orders          orders wait as liquidity, filled after a swap   mode      the afterSwap route
  M7  Waiting swaps (CoW)   a swap waits and a swap the other way fills it  mode      returns-delta bit; emits HookSwap (URC-2)
  M8  Gate                  who may deposit: anyone / World / a list        off        never an exit
  M9  Plug-in               an outside contract is told what happens        off        gas-limited, cannot block
  M10 Strategy registry     only listed strategies, 48-hour changes         off        a Safe is a control point
  M11 Swap-fee share        a slice of swap fees to up to 8 named recipients  off      costs providers
  M12 Idle work             idle money works for one swap, then returns     off        experimental; extra gas
  M13 Toxic-flow direction  which swaps pay the fee's gap term: all, only those that move away, or only those that fix it   BOTH   fee only
  M14 Standing orders       a provider's own conditions, run by anyone       off*       see M14 below; *built right after the core, default ON once tested
  M15 Fee inputs            the base of the swap fee: who swaps, or when    off        one wrapped read per swap; needs M5
  M16 Receipts              a swap that names a payee leaves one receipt    off        a log; never reverts a swap

THE ADDRESS BITS: 0x28C8, computed from this design, not chosen (section 12): beforeInitialize 0x2000 + beforeAddLiquidity 0x800 + beforeSwap 0x80 + afterSwap 0x40 + beforeSwapReturnDelta 0x8.
It is exactly the union of the two live modes of the earlier kit (routed 0x28C0 and CoW 0x2888). NEVER a remove-liquidity bit and never afterAddLiquidity: that is the exit guarantee (and what Arrakis's module needs).
No afterSwapReturnDelta: nothing takes a charge from a swap's output after the swap (see M13).

M14. STANDING ORDERS: A PASSIVE PROVIDER GETS THE ACTIVE BENEFITS (added 2026-11-14 from the Uniswap call of 2026-11-13)
  SOURCE   a Uniswap host said: passive LPs generally lose money and active ones make money; let a passive LP take decisions when providing that keep shaping
           how the position performs (stay centred, change with volatility, auto exit, auto buy, shrink, reclaim or compound fees); some need oracles, some do not;
           the hard part is incentivization; their view is an intent-based solver system, "maybe there's a pure on-chain way". They are building something similar
           (private, not public). OURS: the signed-intent shape we already have (M2), turned around so the PROVIDER signs the instruction, a keeper runs it, and
           Chainlink is the only oracle.
  WHAT     a provider signs (EIP-712, or ERC-1271 for a contract) a STANDING ORDER about THEIR OWN shares in one pool:
             EXIT_BELOW(x) / EXIT_ABOVE(x)   when Chainlink's price for the pair crosses x, withdraw `shares` to the provider (stop-loss, take-profit)
             RECLAIM(everyEpoch, minAmount)  send the fees vested to the provider's shares out to the provider, at most once per epoch, only if over minAmount
             COMPOUND(everyEpoch)            the same fees go back in as more shares instead (a deposit through the pool's own rules)
             NARROW_IF(vol over y)           ask the curator's rule for a narrower range: NOT a new power; it is the rule M1 already has, read with the provider's flag
           AUTO BUY is NOT in the hook: swapping needs a router. It is a helper (the Zap): the provider's EXIT order names the Zap as the receiver of the withdrawal and
           the Zap swaps to the coin chosen in the order inside the same transaction (exact-in, minimum out signed by the provider). The hook never swaps for anyone.
  WHO RUNS  anyone (a keeper, a solver, the provider's own bot). The keeper's pay is a TIP signed inside the order: a number of pips of the AMOUNT WITHDRAWN,
           at most HOOK_MAX_KEEPER_TIP (default 20 pips = 0.2%), paid to msg.sender of the execute call, taken from the output, never from principal beyond it.
           That is the incentive: no token, no subsidy; the keeper wins the tip by being first and pays its own gas. The provider chooses the tip, so a provider who
           wants certainty pays more. (The open problem the host named; this is our answer, to be measured.)
  NEEDS    the pool has M14 on (fixed at OPEN); the order is signed by the shares' owner at the time of execution (not a past owner), unexpired, its nonce not used or
           cancelled; the order names this pool and this hook (replay across pools and hooks impossible); Chainlink's price is fresh (maxAge) and crosses the trigger.
  DOES     checks, marks the nonce used, calls the same internal path as LEAVE (withdraw) for `shares`, pays the tip, sends the rest to the provider or the named Zap.
  TELLS    OrderRun(pool, owner, orderHash, kind, sharesOut, tipPaid, keeper), OrderCancelled(owner, nonce).
  NEVER    block or delay LEAVE: the provider can always withdraw directly, with no order and no price; an order is an extra door, never the only one.
           run on a stale or missing price (it simply waits; the provider's own exit is unaffected); pay a tip above the cap; send funds to anyone but the owner or the
           Zap the owner named; run twice; run after the owner sold the shares (ownership is read at execution); use the pool's own price as a trigger.
  CANCEL   the owner bumps a per-owner nonce floor (one call, free of any condition), which kills every older order at once; a transfer of the shares also kills them.
  TESTS    EXIT triggers exactly on the crossing and not before; a stale price never runs it; the tip never exceeds the cap (fuzz); replay on another pool or hook fails; a
           bought-then-sold share cannot be exited by the old owner's order; a hostile receiver cannot make the order revert LEAVE; cancel kills old orders; the keeper
           is paid only on success; gas griefing: an order that reverts costs the keeper, never the provider; sabotage each guard once.
  BYTES    the order check is a library (like Intents); the hook only routes. The Zap and the keeper bot are helpers outside the hook (file 07 helpers list).
  OPEN     measure keepers' real costs on Unichain before fixing the default tip; whether EXIT through a Zap needs the Zap to be allowlisted by the pool at OPEN (default:
           the pool names its allowed Zaps at OPEN, none by default, so a standing order can only pay the owner).

M15. FEE INPUTS: WHO SWAPS AND WHEN PICK THE BASE OF THE SWAP FEE (added 2026-11-14 from the hooks ColmadoHook, RebatoHook and QuantLHook, which each did one of these alone)
  WHAT     a pool that uses the swap fee curve (M5) may name, at OPEN and for ever, up to three inputs. Each one picks the BASE the curve starts from; the gap and move terms and the cap of M5 still apply:
             WINDOW    a start, an end and a base: a swap whose block time is inside [start, end) starts from that base (a promotion)
             MEMBER    a credential registry, a credential kind and a base: a swap by a holder of the credential starts from that base (regulars, members)
             SCHEDULE  a base for Saturday and Sunday (UTC): a swap on a weekend starts from that base (a market that is closed at the weekend)
           the first input that applies wins, in this order: WINDOW, MEMBER, SCHEDULE; if none applies the pool's normal base is used
  NEEDS    the pool is a changing-fee pool and uses M5; every named base is at most the pool's cap; a window is not empty; the registry has code; the pool names the router that reports the swapper
  DOES     in beforeSwap, before the curve: choose the base as above, then fee = min(cap, base + gap x gapSlope + move x moveSlope) as in M5 and tell Uniswap to use it
           the swapper is whoever the pool's named router reports (its msgSender()), never hookData; a swap through any other router has no known swapper and gets no MEMBER base
  TELLS    nothing extra: the Swap event already carries the fee applied
  NEVER    revert a swap: the registry read is wrapped and a revert means no MEMBER base; raise a fee above the cap; read hookData; let a window be extended or changed after OPEN; refuse a swap because the swapper holds no credential
  TESTS    each input picks its base exactly at its edge (the first and last second of a window, midnight UTC at the weekend edge); a hostile registry that reverts or burns gas leaves the swap at the normal base; the fee is never above the cap (fuzz); hookData cannot name a member; sabotage each guard once
  BYTES    a library (FeeInputs) like FeeCurve; the hook only routes

M16. RECEIPTS: A SWAP THAT NAMES A PAYEE LEAVES ONE RECEIPT (added 2026-11-14 from the hooks ClickReservHook, HemiAIHook and Access0x1ReceiptHook)
  WHAT     a pool may turn receipts on at OPEN, for ever, with a payee rule: any payee, or a payee that holds a credential in a registry the pool names, or a payee inside a time window
  NEEDS    the pool has M16 on; the swap's hookData is exactly 64 bytes, abi.encode(bytes32 payee, bytes32 orderRef), the payee an address written as a bytes32 (anything in its top 12 bytes is not an address and is refused); the payee rule says yes
  DOES     in afterSwap, with the swap's final amounts: write one Receipt(id, pool, payee, orderRef, payer, sender, amount0, amount1); id = hash(pool, payee, orderRef, payer), so the same four facts give one receipt
           the payer is whoever the pool's named router reports, or empty; never taken from hookData
  TELLS    Receipt(...); or ReceiptRefused(pool, sender, reason) when receipt data came and no receipt was written (the swap still goes through)
  NEVER    revert a swap (bad, missing or repeated receipt data means no receipt; the registry read is wrapped); move funds; return a delta; change a price or a fee; take the payer from hookData
  TESTS    a swap with no hookData leaves nothing; a malformed one leaves ReceiptRefused and the swap goes through; a repeated order leaves one receipt; a hostile registry cannot stop a swap; the amounts equal the swap's final delta (fuzz); sabotage each guard once
  NOTE     the hookData of a waiting swap (M7) is 96 bytes and a receipt's is 64, so the two never collide
  NOT HERE the PAY PATH (PayHook, SingletonPayHook, ClickReservPayHook) is not a module: see 06 row 23

Helpers around the hook (their own contracts, no owner):
  Deposits    join in any token, one signature        Migrate   bring a v3 position in
  Share       the ERC-20 form of shares               Lens      read-only views, the curator record and each person's earnings (07 H.4)
  Replay      a script: a curator's would-be record, no money      ShadowLog  an optional tiny contract that only logs a hash (file 15 part D)
  Doors       does this address hold shares of pool X
  Names+Logo  a pool's name and picture from its id   Price     Chainlink feeds + the verified token list
  Registry    allowed strategies                      Zap       (Robinhood Chain) pay in a stock token, join a pool
  Referral    designed, built only if an app asks (07 H.3; 06 row 25): records which app brought a provider and divides what it receives among apps

------------------------------------------------------------------
B. THE PIPELINE: WHAT RUNS WHEN, IN ORDER
------------------------------------------------------------------
  CALLBACK              STEPS, IN THIS ORDER
  beforeInitialize      only the hook itself may start a pool
  beforeAddLiquidity    1 close-only?  2 gate (M8)                          (outside liquidity only)
  beforeSwap            1 re-centre once a block (M1)    -> failure ignored, but RecentreSkipped(pool, reason) is logged (costs a log, never the swap)
                        2 swap fee from the curve (M5): base chosen by the fee inputs (M15), gap term by the direction (M13)
                        3 idle work: place idle money (M12)
                        4 waiting swaps: park or fill (M7)                  (CoW pools)
  THE SWAP              happens inside Uniswap
  afterSwap             5 limit orders the swap passed: fill (M6)           (ROUTED pools)
                        6 idle work: take the money back (M12)
                        7b receipt for a swap that named a payee (M16)
  collect fees          8 swap-fee share, if on (M11): credit each recipient, send nothing
  settle up             9 clawback  10 vest, split among recipients (M4)  11 new fee above the mark (M3)
  JOIN                  gate (M8) -> collect -> settle up -> add -> mint -> capacity -> plug-in (M9)
  LEAVE                 collect -> settle up if the price is live -> burn -> pay in kind -> plug-in (M9)
                        NO gate, NO registry, NO module can stop it

------------------------------------------------------------------
C. THE EXTRA VERBS
------------------------------------------------------------------
PLACE / CANCEL / TAKE   (limit orders; ROUTED pools; M6)
  NEEDS   the pool is ROUTED; the order is one tick wide and sits on the far side of the price
  DOES    PLACE   the owner's tokens go into the pool as one-tick liquidity above (or below) the price
          a swap later carries the price past it: afterSwap fills it, the owner's side turns into the other token
          CANCEL  before it is filled: the owner takes the tokens back
          TAKE    after it is filled: the owner takes the proceeds
  NEVER   fill an order at a worse price than the order named, or let anyone but the owner TAKE or CANCEL

WAIT / TAKE BACK   (waiting swaps; COW pools; M7)
  NEEDS   the pool is COW; the swap asks to wait in the one fixed form (96 bytes of hook data); anything else is a plain swap
  DOES    WAIT       the swap is parked and its tokens held
          a swap the other way arrives: it is filled from the parked one at the pool's price,
          for half the fee, the fee going to the providers
          TAKE BACK  the owner takes back what is left, or what the fill gave
  NEVER   fill at any price but the pool's, or hold anyone's tokens that were not asked to wait

CLAIM SHARE   (a named recipient of M11)
  NEEDS   the pool has M11 on; the caller is a named recipient and is owed something
  DOES    sets the caller's owed balance to zero, then pays the caller what was owed, in each currency (native ETH by `call`)
  NEVER   be needed by JOIN, LEAVE, SETTLE UP, STEER or a swap; pay anyone but the caller; pay more than was credited; touch the providers' value or another recipient's balance

BRING IN   (Migrate helper; a provider with a v3 position at Uniswap, PancakeSwap or SushiSwap)
  NEEDS   a position of the same pair; the owner sends the position token to the helper
  DOES    the helper takes the position apart, JOINS the pool with the tokens, and the shares land with the owner;
          what the pool cannot take goes back to the owner
  NEVER   hold anything between calls, or send shares to anyone but the owner

JOIN ANY TOKEN   (Deposits helper)
  DOES    one signature; the helper swaps whatever token the provider holds into the pool's pair inside the same
          transaction, then JOINS; leftovers go back
  NEVER   hold anything between calls; a bad swap route can only fail the join

WRAP / UNWRAP   (Share helper)
  DOES    WRAP   shares become an ERC-20, one for one, so wallets, lending and cross-chain tools can hold them
          UNWRAP the ERC-20 turns back into shares
  NEVER   change a balance when the range moves; the exit is still the hook's LEAVE

SHADOW   (the REPLAY script; a record with no money. Full design: file 15, part D)
  NEEDS   a pool, a block range and a strategy (a function from the pool's state to a range)
  DOES    walks the pool's real Swap and ModifyLiquidity events in order and works out what a small pretend position of that range WOULD have earned
          in fees; CONTROL FIRST: run it with the curator's ACTUAL ranges and it must reproduce the fees the hook really collected
  USED    to show a curator's record before they hold anyone's money, and to score ANY position (even another manager's vault) on the same board
  NEVER   move money, be counted as a real result, or be shown without the word SHADOW beside it
  NOTE    the earlier idea (note fee-growth numbers inside a range and multiply later) is NOT used: it is wrong when the price crosses an edge that no
          position has initialised

DOOR   (Doors helper; "log in with your pool")
  DOES    answer one question from the chain: does this address hold shares of pool X? (shares or wrapped shares)
  USED    an app lets a person in because of their pool shares; nothing moves, nothing is spent
  NEVER   ask for a signature that moves money, or read anything private

NAME   (Names+Logo helper)
  DOES    pool id -> a label of 64 hex characters -> an ENS node under a parent name -> a colour and a picture
          the same id always gives the same name and picture, on any chain, with no registry to ask
  NEVER   hold state or decide anything

------------------------------------------------------------------
D. THREE OPTIONAL MODULES, IN PLAIN WORDS
------------------------------------------------------------------
M11 SWAP-FEE SHARE (old Boomerang idea)   when the hook collects swap fees, a fixed slice (set at open, at most HOOK_MAX_SWAP_FEE_SHARE = 3,000 bps, 30%) is
    divided by FeeShare among up to 8 named recipients (a treasury, an app, a creator, a charity), rounded down, never principal. It lowers what providers earn,
    so it is OFF unless a pool turns it on, and it shows in the pool's settings and in the "who gets what" view.
    HOW IT PAYS: credit and claim. At each collect the hook divides the slice (FeeShare, rounded down; the dust stays with the providers) and adds each part to that
    recipient's owed balance, outside the providers' share value; a recipient takes it with CLAIM SHARE (section C). NEVER: send anything to a recipient inside JOIN,
    LEAVE, SETTLE UP, STEER or a swap (a recipient that reverts, or that a token has blacklisted, could block an exit; 09 part H, item 11: pull payments); take more than
    the slice; change the slice or the list after OPEN.
    TESTS: a recipient that reverts on receipt is named at OPEN and JOIN, LEAVE, SETTLE UP and a swap still work; owed balances plus the providers' value equal what the
    hook holds (fuzz); the parts add up to the slice (fuzz); each recipient is credited exactly its basis points of the slice.
M12 IDLE WORK (old IdleReturn idea)       between moves the hook holds idle money that earns nothing. For ONE swap it
    can place that money as liquidity just before the swap and take it back just after, so providers earn more fees.
    Risks: more gas on every swap and a more complicated afterSwap. OFF; build last; measure before trusting.
M13 TOXIC-FLOW DIRECTION (old ReverseV4Hook idea)   the swap fee curve (M5) has a gap term: pips per tick between the pool's price and Chainlink's.
    The pool says at OPEN, for ever, which swaps pay it:
      BOTH     every swap pays it (the default: it charges the swap that moves the pool away and the arbitrage that fixes it)
      AWAY     only a swap that moves the pool further from Chainlink's price pays it (ReverseV4Hook's "toxic" swap)
      TOWARD   only a swap that moves the pool back toward Chainlink's price pays it (the arbitrage that takes value from the providers)
    The hook decides in beforeSwap from the sign of (pool tick - Chainlink tick) and the swap's direction: while the pool is above Chainlink's price a swap
    that moves the tick up (oneForZero) is AWAY and one that moves it down (zeroForOne) is TOWARD; below it, the reverse; at equal ticks the gap is 0.
    A swap that starts TOWARD and would overshoot is still TOWARD (the hook knows the direction before the swap, not the end price). Where the swap is not
    in the pool's direction the gap term is 0; the move term and the cap are unaffected. This is fee only, so it needs no extra address bit.
    NOT CARRIED OVER from ReverseV4Hook, on purpose: its tax in the input currency and the rebate ledger that pays corrective swaps. A tax taken as a return
    delta after the swap sits outside the PoolManager's protocol fee, which Uniswap's routing criteria say a hook must not bypass (call 2026-11-13); and a
    rebate market between swappers moves money from one swapper to another instead of to the providers, a pegged-pair mechanism not shown to help a volatile
    pair's providers. If ever wanted it needs afterSwapReturnDelta (0x4, so the address would become 0x28CC) and its own review: 06, row 23 is the same bit.
    Tests: each direction charges exactly its swaps (fuzz over ticks and directions); BOTH equals the plain curve; a stale price leaves the base fee.

------------------------------------------------------------------
E. THE BIGGEST BURGER (the hook's layers, top to bottom)
------------------------------------------------------------------
              .-"""""""""""""""""""""""""""""""""-.
            .'   TOP BUN: OPEN (settings, modules)  '.
           /___________________________________________\
           ~~~ LETTUCE: THE DOOR (close-only, gate) ~~~~
           === CHEESE: JOIN (any token, bring in) =======
           ##### PATTY: THE SWAP (re-centre, fee curve,  #####
           ##### waits and fills, limit orders)          #####
           ~~~ TOMATO: STEER (rule or signed) + SETTLE UP ~~
           ::: EXTRAS: orders, shadow, doors, names ::::::::
           \___________________________________________/
            '.  BOTTOM BUN: LEAVE (never blocked)     .'
              '-.....................................-'

------------------------------------------------------------------
F. WHAT KEEPS A BIG HOOK SAFE
------------------------------------------------------------------
  1  Modules are chosen when the pool opens and never change. Nobody can switch one on later.
  2  No module is called by LEAVE. A test plugs every hostile module in and proves LEAVE still works.
  3  Every module has a budget: a gas limit for outside contracts, a cap for every number, a bound on every loop.
  4  Every module is a library or a helper, so the hook only routes. The hook's own code stays small and readable.
  5  A module that fails cannot stop a swap: re-centre, plug-in, fee curve and idle work all fail quietly.
  6  Each module has its own tests and is broken once on purpose before it is trusted.
  7  The bytes are measured at every step. If the hook gets too big, a module moves out, never a safety check.

------------------------------------------------------------------
G. OPEN DECISIONS FOR THE BIGGEST HOOK
------------------------------------------------------------------
  1  CLOSED BY DEFAULT: M1, M2, M3 on; M4 to M9, M13, M15 and M16 as options; M10 to M12 built last, behind measurements (06 and 11).
  2  CLOSED 2026-11-14: M13 is fee only, so the address has no afterSwapReturnDelta bit and is 0x28C8 (section 12). A return-delta tax would make it 0x28CC and needs the owner's say and its own review (06, row 23 is the same bit).
  3  CLOSED BY DEFAULT: the swap fee curve's constants are in 11 (row 6); "move" means Chainlink's own movement since the hook last looked.
  4  CLOSED: SHADOW is the off-chain REPLAY with its control test, plus an optional hash log (file 15 part D); not on chain per swap.
  5  Which chain gets the Zap first: Robinhood Chain; which stock tokens have real depth: only deep pools (NVDA against USDG at 0.30% in the measurement of 2026-11-07).
  6  The order the modules are built in (recommendation: the extras that make the hook USEFUL first: Deposits,
     Migrate, Share, Doors, Names; then M4 and M5; then orders; then M11 and M12).
```

## 12. THE ADDRESS: ITS MASK IS COMPUTED FROM THIS DESIGN

A hook's permissions are the low 14 bits of its address. They are not chosen: they are the callbacks the design needs. The table below is the one place that
says which. `from-scratch/hook-mask.py` reads it, checks it against the pipeline (section 11 B) and the module table (section 11 A), adds the bits, and checks
the result against v4-core's own constants, against the two live hooks of the earlier kit, and against Uniswap's hooklist. In the build, `getHookPermissions()`
and the CREATE2 mining flags are generated from this table (`hook-mask.py --solidity`), and Block 0's test proves that the declared permissions equal the
address bits.

```text
HOOK-PERMISSIONS BEGIN
beforeInitialize                | YES | OPEN                      | only the hook may start a pool, and only at Chainlink's price
afterInitialize                 | NO  | -                         | OPEN places the first range itself once initialize has returned
beforeAddLiquidity              | YES | M8, M10                   | close-only pools and the gate refuse liquidity added by anyone but the hook
afterAddLiquidity               | NO  | -                         | FORBIDDEN: Arrakis's module refuses a hook with it, and the exit guarantee leaves no after-add hook
beforeRemoveLiquidity           | NO  | -                         | FORBIDDEN: nothing may stand in the way of LEAVE
afterRemoveLiquidity            | NO  | -                         | FORBIDDEN: same
beforeSwap                      | YES | M1, M5, M7, M12, M13, M15 | re-centre, the swap fee, waiting swaps (park or fill), idle money
afterSwap                       | YES | M6, M12, M16              | limit orders the swap crossed (ROUTED), idle money taken back, receipts
beforeDonate                    | NO  | -                         | a donation is a gift to the range; there is nothing to check
afterDonate                     | NO  | -                         | a donation is earned like a fee; there is nothing to do
beforeSwapReturnDelta           | YES | M7                        | a waiting swap is filled from a parked one: the hook takes the matched part of the amount
afterSwapReturnDelta            | NO  | -                         | nothing takes a charge from a swap's output after the swap: toxic flow pays through the fee (M5, M13)
afterAddLiquidityReturnDelta    | NO  | -                         | needs afterAddLiquidity, which is forbidden
afterRemoveLiquidityReturnDelta | NO  | -                         | needs afterRemoveLiquidity, which is forbidden
HOOK-PERMISSIONS END
```

Every flag that is YES is there because a module of this design needs it, and no flag is there for any other reason. If a module is added or removed, this table
changes first and the mask follows; `hook-mask.py` fails when the table, the pipeline and the module table disagree.

## 13. THE THIN HOOK, ITS LIBRARIES AND THE ROBINHOOD SATELLITE (decision 29, 2026-11-14)

THE THIN HOOK RULE  The hook contract holds no logic of its own. It holds: the immutables (the PoolManager, the library addresses), the one namespaced storage slot (ERC-7201 style, so every library reads the same layout),
  the four callbacks, the ERC-6909 selectors and one-line wrappers for the verbs (open, join, leave, steer, settle, switch, transfer, claim). Each wrapper calls an external library function, which Solidity makes a DELEGATECALL
  to an address fixed when the hook is deployed. Shares are a small ERC-6909-compatible ledger library over that storage (the hook does not inherit a token). No proxy, no upgrade, no admin, no selector table that can change,
  no delegatecall to anything but its own immutable libraries (the 2026-11-07 objection to facets was a router with per-chain facets, which this is not).
THE HOOK'S ABI  An event or error that a library emits through DELEGATECALL is logged at the hook's address but is NOT in the hook's ABI (measured in pass 1 on 2026-11-14 with `forge inspect src/Mandate.sol:Mandate abi --json`:
  only what the hook's own code emits is listed). The front end and the subgraph read the hook's ABI, so every library event and error is declared again in one interface the hook implements (IMandate),
  and a test compares the hook's ABI with the events and errors of its libraries. The ERC-6909 Transfer event's `caller` is the acting account, not the PoolManager (mint and burn run inside the unlock
  callback, where msg.sender is the PoolManager), so the acting account is passed into the ledger.

THE LIBRARIES  Split by verb group so each one fits 24,576 bytes (measured at every block with `forge inspect <library> deployedBytecode`: the `--sizes` table leaves out libraries with external functions): Opening (OPEN and its checks), Money (JOIN, LEAVE, SWITCH, TRANSFER and the ledger), Curation (STEER A and B, SETTLE UP as FeeBook),
  Swapping (the two swap callbacks: re-centre, fee curve, waiting swaps, limit orders), Modules (M4 to M16, each off unless the pool turned it on), Views (the lens). The pure libraries (CuratorMath, PoolMath, FeeCurve, FeeShare, Gate, Compass,
  Intents, Limits, CoW, Plugins, ExactRead) are inlined into them. The libraries are deployed by CREATE2 from the shared factory, so each has the same address on every chain. The hook's own init code is the same on every chain only if the PoolManager's address is not a constructor argument
  (it differs per chain): gate G-ADDR below decides between a chain-id table of PoolManager addresses inside the code (one init code, one mined address everywhere) and mining
  the hook once per chain (08 part P: one code on every chain, no chain-only versions, holds either way).

SIZE, MEASURED  36 to 47 bytes of runtime per non-comment line in the pass-1 repo (the kit's hook: 24,533 bytes for 668 lines; Compass: 7,000 for 148; Intents: 1,549 for 43). The core's hook-side logic is about 2,260 to 2,650 lines
  (libraries 1,495 + hook 668 to 1,000 + FeeBook 100 to 150, see `hookathon/security/LOC-2026-11-14.md`), so about 81 to 125 KB: four to six libraries. The number is re-measured at every block; it is a plan, not a result.

THE SATELLITE  Robinhood Chain allows 98,304 bytes of runtime and 196,608 of init code (the chain's docs, read 2026-11-07), four times Ethereum's limit. That room goes to ONE contract that the hook CALLS (never delegatecalls),
  through the seams a pool names when it opens: PRICE (`IReferencePrice`), STRATEGY (`IStrategy`), PLUG-IN (`IAccess0x1Plugin`), STATS (`IHookStats`, URC-3). One address may fill all four. On every other chain the same seams are filled by
  smaller contracts (`ChainlinkReferencePrice`, `VolatilityStrategy`, the lens) and the hook cannot tell the difference, so there is no Robinhood-only hook.
  RULES  (a) never on the exit path: LEAVE consults no satellite (02 section 9: a plug-in, gate or module can never block an exit); (b) every call is gas-capped (`ExactRead`, `Plugins`) and failure is quiet; (c) cheap on the swap path:
  the first swap of a block reads price and strategy under the cap, and heavy work happens only where a caller pays for it; (d) it holds no pool liquidity and no shares, only what a user sends it; (e) immutable, hard-wired to the PoolManager
  and to the hook's address, no admin.
  WHAT GOES IN IT, in order of value: 1 the stock-token price kind (08 part P: stock feed over USDG feed, the multiplier and corporate-action guards, maxAge, the NO PRICE rules); 2 the standing-orders runner (M14: EXIT_BELOW, EXIT_ABOVE, RECLAIM,
  COMPOUND and the keeper tips); 3 the stats provider and the views (earnings, the curator's record, replay inputs); 4 the hub that leads payments and LPs into the pools (task 233: it USES the hook, where the others are used BY it);
  5 later: referral across pools, and a stock payout (counsel first; the prototype is `hookathon/robinhood-hub`).

GATES  (build-day Block 5; pass condition, then fallback)
  G-RH4  `forge inspect <library> deployedBytecode` shows every library at most 24,576 bytes and the satellite at most 98,304; on a fork of 4663 a read-only `eth_estimateGas` of the satellite's creation is accepted.
         PASS: both. FALLBACK: split the satellite into two contracts and name both in the seams.
  G-ADDR One init code or mining per chain: build the hook with a chain-id table of PoolManager addresses (no constructor argument for it) and place it by CREATE2 on forks of two chains.
         PASS: the init code hash is identical on both and the address is the same. FALLBACK: the PoolManager stays a constructor argument and the hook is mined once per chain; the libraries
         keep one address everywhere either way, and nothing else in the plan depends on the hook's address being equal across chains.
  G-RH5  A swap (the first of a block, then a later one) through a pool whose seams are the satellite costs within 5% of the same pool with the small seams, measured on the fork. PASS: written down with the numbers.
         FALLBACK: the swap path reads only the cheap seam; the heavy work waits for a keeper call.
