# 07. ONE LIBRARY, TWO SIDES, AND A TOKEN YOU CAN ACTUALLY GET (pseudocode, easy to read)

Added 2026-11-13 from the owner's direction. Nothing here is built. Where a source is named, the path is real; where a
piece is only an idea, it says so.

------------------------------------------------------------------
A. THE DECISION, IN THREE LINES
------------------------------------------------------------------
1  ONE library holds everything: the hook's Solidity libraries, the helpers, and the client pieces taken from the
   Access0x1 Click button, NFTeria and UNICA.
2  The hook is a PRODUCT THAT EARNS. It is kept separate from the side a regular person connects to.
3  The token must be ATTAINABLE: a stranger holding only ETH can end up holding it, or the doors that need it do not work.

------------------------------------------------------------------
B. THE ONE LIBRARY: LAYERS AND WHERE EACH PIECE COMES FROM
------------------------------------------------------------------
  one-library/
    core/       (Solidity, runs on chain, the hook calls these)
                Compass  Intents  FeeBook  Orders (CoW + Limits)  FeeCurve  FeeShare  Gate  PoolMath  Plugins  ExactRead  CuratorMath
                FROM: the Hookathon hook (copied in), PoolMath, the three new ones
    helpers/    (Solidity, their own contracts, no owner)
                Deposits  Migrate  Share  Lens  Replay (a script)  ShadowLog (optional)  Doors  Names+Logo  Registry  Price  Zap
                FROM: the Hookathon hook (Deposits, Migrate, Share, Lens, Registry, Price); new (Replay, ShadowLog, Doors, Names+Logo);
                      Zap comes from the UNICA idea (stock in, dollars out; and the reverse) and the Robinhood stock contract
    client/     (TypeScript, runs in an app or a server)
                click      the one-verb button        FROM: fleet/packages/@fleet/ui/src/click (ClickButton, ClickCap, ClickPress)
                pay        pay with any token         FROM: fleet/packages/@access0x1/swap-pay and any-token
                names      ENS names, avatars         FROM: @access0x1/ens  (+ the pool name and logo maths)
                human      a one-time human proof     FROM: @access0x1/human (World)
                holdings   what a wallet holds        FROM: @access0x1/holdings
                money      x402 pay-per-use           FROM: @access0x1/x402
                gates      token gate and tier gate   FROM: NFTeria (fleet/apps/nfteria/lib: token-gate.ts, tier-gate.tsx, tiers.ts)
                credentials  held credentials, tickets  FROM: NFTeria (credential.ts, held-credentials.ts, tickets.ts, provenance.ts)
                web3 seam  addresses, ABIs, guarded reads  FROM: fleet/packages/@nfteria/web3 (the single Access0x1 consumption point)
                unica      stock-in / dollars-out payment idea  FROM: UNICA (see the note below)

NOTE ON UNICA: its source is NOT on this disk any more (removed 2026-10-23). It is private on GitHub: to get it back run
  cd ~/Desktop && git clone git@github.com:NFTeria/UNICA.git unica       (main at 38645651)
Until it is read again, only what the notes say is used: it paid for a coffee with a tokenized stock (stock in, dollars out)
on Robinhood Chain's testnet. The function-level pieces of UNICA are NOT known today.

------------------------------------------------------------------
C. THE LICENCE LINE (this decides what can ever be public)
------------------------------------------------------------------
The Hookathon hook may go public at submission. NFTeria, UNICA and the Click button are proprietary. So the one library
has TWO halves that never mix:

  PUBLIC CORE     core/ and the hook itself. Open licence (to be chosen). No NFTeria, UNICA or Access0x1 code inside.
  PRIVATE LAYER   helpers/ that carry our business (Zap, Doors with our rules) and all of client/. Proprietary.

  RULE  the core never imports the private layer. The private layer may import the core. One direction only.

------------------------------------------------------------------
D. TWO SIDES: THE MONEY SIDE AND THE PERSON SIDE
------------------------------------------------------------------
        PERSON SIDE (a regular person)                     MONEY SIDE (the Hookathon product)
        connects with a Click, a wallet, a login           curators, providers, apps, the fee streams
        pays, joins, gets a pass, logs in with a pool      the hook, its libraries, the pools we curate
        never has to know what a hook is                   earns when the hook is used

            Click --------------> one verb ------------>  JOIN / LEAVE / SWAP through the hook
        (the person's side calls the money side; the money side NEVER calls or depends on the person side)

  WHY: the hook stays a standalone product anyone can use, and what a regular person connects to can change without
  touching the money. The person side may be turned off; the money side keeps working.

------------------------------------------------------------------
E. HOW THE HOOK MAKES MONEY (the streams, in plain words)
------------------------------------------------------------------
No stream below is a promise of return to anyone. Each is a fee paid for a service, written in the pool's settings.

  STREAM                       WHO PAYS               WHO RECEIVES                 WHEN
  1 Curator fee, on our pools  providers, out of      Access0x1's Safe as curator,  at vesting, only above the mark,
                               their GAIN (cap 20%)   then split to named wallets   clawed back if the gain goes
  2 App fee share              the curator fee        an app that brought providers at vesting; comes OUT of the 20%
  3 Swap-fee share (option)    providers' swap fees   up to 8 named recipients       on every collect; OFF unless chosen (H.3)
  4 Pay-per-use services       a person or an app     SebasTN / Access0x1           per call (x402): shadow scores, records, names
  5 Token utility discounts    holders                (a discount, not income)      app side; the token is a key, not a yield

  The five payout wallets and one on-chain split for the Hookathon money are the owner's to name (task 240): the split
  uses the same FeeShare maths, so the shares add up to at most 100% of the fee.

A worked example (illustration, not a forecast): a vested fee of 19.05 shares is split 60% curator wallet, 30% the
bringing app, 10% treasury: 11.43, 5.72 and 1.90 shares (rounded down; the leftover stays with the curator).

------------------------------------------------------------------
F. THE TOKEN YOU CAN ACTUALLY GET (attainable, so the doors work)
------------------------------------------------------------------
Why it matters: the token is the key that apps accept (pay with it, doors, fee discounts). If a person cannot get it in
one simple step, nothing built on it works. So acquisition is a design goal with its own test.

ACQUIRE   (a person, by any of four ways)
  1 BID      during the auction (CCA): place a bid with ETH; after it ends, CLAIM.            (once, at launch)
  2 BUY      after the auction: ETH or any token is swapped into the token inside one payment
             (the pay-with-anything route), landing in the person's wallet.                    (one Click)
  3 EARN     a rewards plug-in releases token from an allocation FIXED AT LAUNCH, for actions the pool can prove
             (a deposit that stays, a signed range that earned). No treasury sales, no new minting.      (TO DECIDE size)
  4 RECEIVE  another person sends it by a claim link or a text, so a friend can start with no wallet.        (planned)

NEEDS (what must exist, or ACQUIRE fails)
  - a token pool with real depth: the auction's proceeds become its liquidity (the treasury never sells)
  - a hook for that pool built for the auction, then a manager (Arrakis) once the auction ends
  - the official address published on chain and read by every app (no imposter)
  - routing: the pool must be allowlisted or the BUY path must reach it by its exact pool
  - a price for the token that is Chainlink-delivered (a Data Feed or a CRE feed: file 08, part I). Until it exists the hook REFUSES the token's pool and
    nothing priced depends on the token; the token trades in a plain pool

THE ATTAINABLE TEST (written first, must pass before anything is called done)
  A stranger wallet holds only ETH. In ONE Click it ends holding the token, and then:
    - a door in an app opens for it
    - it can sell the token back to ETH
    - it never needed an account, a whitelist or a key from us
  The test runs on a fork first (the auction, the pool, the Click), then on a testnet.

------------------------------------------------------------------
G. WHAT IS REAL TODAY, WHAT IS NOT
------------------------------------------------------------------
  REAL     the singleton repo holds 11 libraries (FeeShare, FeeCurve, Gate, PoolMath, CuratorMath, ExactRead, Compass, Intents, CoW, Limits, Plugins);
           39 tests pass, for FeeShare, FeeCurve, Gate, CuratorMath and PoolMath; the Click button component; the swap-pay, ens, human, holdings and x402
           packages; NFTeria's gates and credentials in its app; the Robinhood stock prototype.
  NOT YET  the one-library folder itself; Zap; Doors; Replay and ShadowLog; the client/ merge; reading UNICA's source again; the token, its hook and its
           auction; the ACQUIRE paths and the attainable test; the money split wallets.

DECISIONS (each has a default that stands; 06 holds the owner's calls)
  1  The licence for the public core (open) and the private layer (proprietary): default, stay private and relicensable (06 row 1).
  2  Whether EARN exists at launch and how big its fixed allocation is: default, EARN does not exist at launch; BID and BUY are enough for the attainable test.
  3  The price source for a token with no Chainlink feed: CLOSED. A Chainlink-delivered price or the hook refuses (08, part I; 06 row 8).
  4  The names of the five payout wallets and the shares: the owner's; constructor arguments (06 row 9).
  5  Whether to restore UNICA from GitHub now: default no (06 row 10).

------------------------------------------------------------------
H. WHO MAKES FEES, AND HOW THEY WILL WANT TO USE THE HOOK (added 2026-11-14; owner: "we need to let people make fees; how are they going to want to use it")
------------------------------------------------------------------
RULE  A person makes fees only through a mechanism written in a pool's settings at OPEN, shown before anyone deposits, and never raised afterwards. The hook has no fee
of its own and no Access0x1-only code (11 part A). So "letting people make fees" means: each kind of person below has a mechanism, a verb to use it, and a view that
shows what they earned. Where a person cannot yet make fees, this part says so (H.3).

H.1 THE PEOPLE: what each wants, does and earns
  PROVIDER (a person, a business, a DAO)
    wants   fees without watching a market; to leave at any time
    does    JOIN (any token, through the Deposits helper); standing orders if the pool has M14 (exit below or above a price, reclaim, compound); LEAVE
    earns   the swap fees on the pool's range, through their shares (02 section 5), less the curator fee (only on gain above the high-water mark, at most the cap of 20%)
            and less the swap-fee share if the pool has M11 on. The position is inside the pool and nothing gates an exit (02 section 9).
  CURATOR (a strategist, an app, a business)
    wants   performance pay that can be checked; no admin keys to hold
    does    OPEN a pool and put in own money; STEER by rule or by signed range; SETTLE UP
    earns   the curator fee: at most the cap (20%) of gain above the mark, vesting, clawed back if the gain goes (02 sections 5 and 6); it can be split among up to 8
            named recipients (M4)
  APP (a wallet, a neobank, merchant software)
    wants   to offer "earn" and "pay with anything" and take a cut
    does    calls the public verbs for its users; is named in a pool
    earns   a part of that pool's curator-fee split (M4) and/or of its swap-fee share (M11); in a pool the app opened it is the curator or names itself. No contract of
            ours is integrated and no permission is asked: the pool's opener naming it is the only step. It pays the pool's app-use price where the pool sets one (11 A.2).
  BUSINESS THAT IS PAID (a ClickReserv merchant)
    wants   to be paid in the token it chose, with a record of each order
    does    customers pay through the swap-pay route (11 part D); M16 puts each order on chain
    earns   swap fees only as a provider in the pair's pool
  KEEPER (a bot, a solver)
    wants   a job that pays
    does    runs a provider's standing order (M14): an exit when Chainlink's fresh price crosses the trigger, or a reclaim or compound each epoch
    earns   the tip signed inside the order, at most 20 pips of the amount withdrawn, paid to the caller; the keeper pays its own gas
  STRATEGY AUTHOR
    wants   pay for range logic
    does    publishes a strategy contract; a pool's registry lists it (M10: changes take 48 hours, in public)
    earns   only if a pool's opener names the author in the curator split (M4); nothing pays an author automatically
  SWAPPER
    wants   a better price than a plain pool
    does    swaps, or asks to wait (COW)
    pays    the pool's fee, at most 1% (HOOK_MAX_SWAP_FEE); a swap filled from a parked one pays half of it, and that half goes to the providers (02, WAIT)
  US (Access0x1)
    wants   the product to pay for itself
    does    curates the pools the Safe opens; names itself where it wants a share
    earns   the curator fee and the swap-fee share of OUR pools, and the app-use price (11 part A.2). Nothing comes from a power inside the hook.

H.2 FEE RECIPES: the starting points the pool-opening screen offers (13 part A). Every number is a STARTING VALUE from 11 part E, tuned on the fork, and can be edited
inside the caps. Each recipe ends at the "who gets what" table, which is a view function (11 A.4).
  R1 PLAIN      a business or a person who wants a simple pair pool: MODE ROUTED; flat base fee 500 pips (0.05%); no curve; curator fee 0; no split; M11 off.
  R2 CURATED    a strategist: R1 plus the swap fee curve (base 500, cap 10,000 pips = 1.00%, gap slope 10 pips per tick, move slope 0 until the movement input is measured on
                a fork; 11 row 6), direction BOTH; curator fee cap 20% with a vesting length chosen at open; a registered strategy or signed ranges; standing orders (M14) on.
  R3 APP POOL   an app that wants its cut: R2 with the app named in the curator split and/or in the swap-fee share (M11). The split and the slice are the opener's choice
                inside the caps (8 recipients each; the M11 slice at most 30%) and are shown before anyone deposits.
  R4 PAYMENTS   the first real use, ClickReserv's then Colmado's any-token pay: MODE COW (a swap that meets a parked one the other way is filled at the pool's price for
                half the fee), M16 receipts (a payee rule chosen at open), base fee as R1; the pool is listed in the router's swap-pay table, which takes the best quote
                (11 part D), so the pool earns when its fee and depth give the best output.
  R5 REGULARS   a business that rewards its customers: R1 plus M15 MEMBER (holders of a credential start from a base of their own, set lower to reward them) and/or
                WINDOW (a start, an end and a base: a promotion). The discount comes out of the providers' income, so this recipe is for a pool whose provider is the business.
  R6 WEEKEND    a pair whose reference market closes at the weekend (a stock token): R2 plus M15 SCHEDULE (a base of its own on Saturday and Sunday, UTC).
  R7 ANTI-LVR   a volatile pair: R2 with the gap term counting only swaps that move the pool back toward Chainlink's price (TOWARD: the arbitrage that takes value from the
                providers pays it) or only swaps that move it away (AWAY), chosen after the fork replay shows which helps the providers (15 part D).

H.3 HOW AN APP MAKES FEES: the three doors
  1  NAMED IN A POOL    a pool's settings name up to 8 recipients for the curator-fee split (M4) and up to 8 for the swap-fee share (M11), fixed at OPEN. An app that opens
                        its own pool (R3) names itself; a curator can name an app. From then on the app earns on every provider of that pool, with no code for any one
                        app. This is the way to make fees TODAY.
                        M4 pays in pool shares: the curator fee is minted as new shares that vest (02 section 6) and the split divides them among the recipients, who LEAVE
                        when they want. M11 pays by credit and claim: at each collect the slice is divided among the recipients (FeeShare, rounded down; the dust stays with
                        the providers), each part is added to that recipient's owed balance, and the recipient takes it with CLAIM SHARE (02, extra verbs). Nothing is sent
                        to a recipient inside JOIN, LEAVE, SETTLE UP, STEER or a swap: a recipient that reverts, or that a token has blacklisted, can only hurt itself
                        (09 part H, item 11: pull payments).
  2  THE PLUG-IN (M9)   a pool names one plug-in at OPEN. After a JOIN, a LEAVE, a SWITCH and a TRANSFER the hook tells it (the kit's interface: onDeposit, onWithdraw,
                        onMigrate, onTransfer) with a fixed gas limit (the kit's PLUGIN_GAS is 100,000); a plug-in that reverts or runs out of gas is ignored and never blocks
                        anything, and it gets no tokens and no authority over shares. An app keeps its own books there: points, a tier, an allocation (the kit's ProviderPoints).
  3  THE HELPERS        Deposits (join in any token, one signature), Doors ("does this address hold shares of pool X": log in with your pool), Share (the ERC-20 form of
                        shares), Lens (read-only views, H.4).
  WHAT AN APP CANNOT DO YET: earn on providers it brought into a pool it neither opened nor is named in. DESIGNED, NOT BUILT (06 row 25): a Referral helper. It is (a) a
  front door for JOIN, like Deposits: the app calls the helper, which records the app's address against the account that will hold the shares (the first tag wins and never
  changes) and joins the pool for that account; (b) the pool's plug-in, which keeps shares-referred per app from the hook's told actions in the ProviderPoints way (read the
  hook's balanceOf, never keep counts of its own); (c) a named recipient of the pool's M11 slice and/or curator split, which it divides among apps pro rata by referred shares
  (a reward-per-share accumulator, rounded down, claimed by pull). LIMITS: a pool has one plug-in, so a pool that uses the helper has no other plug-in; and its bookkeeping
  must fit the plug-in's gas limit. The kit's ProviderPoints settles two accounts in 60,101 gas above a plug-in that does nothing, of the kit's 100,000; the helper also updates
  the app's total, so its heaviest call is measured before it is built, and if it does not fit, referral stays per pool.

H.4 WHAT EACH PERSON SEES: the earnings views. The Lens must answer each as a view function. The tests are 02 section 9 (the "who gets what" view equals what an event log
shows, over random sequences) and 13 part A (each screen's numbers equal the contract's at the same block).
  provider    the value of their shares in both tokens; the fees accrued in the range and not yet collected, at their share; the curator fee a SETTLE UP would take now
  curator     fee shares vested and unvested, the high-water mark and the ratio, the record
  recipient   its basis points in the split and in M11; the shares received so far (M4); the amount owed now and the amount claimed so far (M11)
  keeper      the OrderRun events: the order run and the tip paid
  everyone    the "who gets what" table before signing (11 A.4)

H.5 WHERE THE VOLUME COMES FROM. A fee needs a swap, and the hook creates none. In the order they can happen:
  1  ClickReserv's any-token pay, then Colmado's: the kit's swap-pay table prices the standard pools and the hook's pools and swaps through the best quote, which is the
     hook's pool whenever it quotes best (11 part D). The apps are the first users, not the only ones.
  2  Waiting swaps (COW): a swap that meets a parked one the other way is filled at the pool's price for half the fee, and that half goes to the providers (02, SWAP step 3).
     The pool earns on matched flow at half the rate.
  3  Direct calls, and aggregators that quote the pool.
  4  Uniswap's own routing, only after an allowlist entry: on 2026-11-14 Unichain's routing config (Uniswap/guidestar-public, config/130.json) listed `hooks` 0 and
     `adhoc_hooks` 1.
  Nothing here promises a return to anyone. The figure the README states is MEASURED (task 256). The arithmetic: swap fees per $1,000 swapped = 1,000 x fee in pips /
  1,000,000, less the M11 slice; the curator fee only on gain above the mark (02 section 6 works one through).
  ILLUSTRATION (arithmetic on stated inputs, not a forecast): $1,000,000 swapped at 500 pips is $500.00 of swap fees. If an app is the one recipient of an M11 slice of 10%,
  $50.00 is credited to the app and $450.00 stays with the providers.

H.6 DECISIONS (defaults in 06): row 24, the swap-fee share has up to 8 named recipients, at most 30% of the collected swap fees (HOOK_MAX_SWAP_FEE_SHARE = 3,000 bps), paid by
credit and claim; row 25, referral across pools is designed here and built only if an app asks. No fee, share or recipient list can change after OPEN.
