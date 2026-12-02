# What a submission form asks, and where each answer comes from

**Access0x1 Hook: one Uniswap v4 hook, priced by Chainlink.** Swappers pay a fee that follows the market; providers hold shares of one range
that follows the price and leave any time. Live at `0x0e35514B94E46FBd75Db57606173f72B3E0628c8` on Ethereum, Base, Unichain and
Robinhood Chain. Try it: https://access0x1.com/hook. The facts behind each line follow.

Every fact below is copied from the file named beside it; when that file changes, this page follows it. Addresses are read from
`deployments/1.mandate.json` and `deployments/4663.mandate.json`, never typed.

## The hook

- **Name:** Access0x1 Hook (its contract is named `Mandate` on the explorers and in wallet prompts). Hookathon project HK-UHI11-1185 (Uniswap Hook Incubator, cohort 11). Source: `README.md`.
- **What it does:** one Uniswap v4 hook for curated liquidity. A curator opens a pool and signs a range width inside bounds fixed when
  the pool opens; the hook places the range by what the pool holds; providers join and hold shares of that one range; Chainlink is
  the only price the hook trusts; the hook has no owner, no pause and no upgrade, and an exit needs nothing but the shares. Source:
  `README.md`.
- **The second build, `Hook` (`src/Hook.sol`, `0x26d74318430E761643E81B6434b9dC89b9a868c0` on Ethereum since 2026-12-02), has the mask `0x28C0`:** the four callbacks below and no return-delta bit. It returns no swap delta (parking is refused) and no fee override (a dynamic-fee pool is refused at open). Source: `src/Hook.sol`, `test/Hook.t.sol`.
- **`Mandate`'s flags (the low 14 bits of its address, `0x28C8`):** five flags, four callbacks and one return-delta bit. Source:
  `src/Mandate.sol` `getHookPermissions()` and the callbacks below it; `test/Mandate.address.t.sol` checks the bits.
  - `beforeInitialize` (`1 << 13`): refuses every caller, so a pool starts only through `open`, at Chainlink's price.
  - `beforeAddLiquidity` (`1 << 11`): refuses outside liquidity in a gated or close-only pool, and accepts it otherwise.
  - `beforeSwap` (`1 << 7`): runs the range rule (when the range may move is the stated limit below), sets a changing-fee pool's
    fee, and matches waiting swaps.
  - `afterSwap` (`1 << 6`): fills the limit orders the swap crossed, and writes a receipt when the swap asks for one.
  - `beforeSwapReturnDelta` (`1 << 3`): carries the part of a swap that waiting swaps filled; zero otherwise.
  - No remove-liquidity callback (nothing can hold an exit) and no `afterSwapReturnDelta` (nothing can be taken from a swap's output).

## Where it is

- **Chains:** Ethereum (chain id 1), Base (8453), Unichain (130) and Robinhood Chain (4663), one address on all four.
- **Hook address:** `0x0e35514B94E46FBd75Db57606173f72B3E0628c8`. Source: `deployments/<chain>.mandate.json` `hook`; every contract of each kit is in `docs/ON-CHAIN.md`.
- **Source, on Etherscan:** https://etherscan.io/address/0x0e35514B94E46FBd75Db57606173f72B3E0628c8#code (also Basescan and Uniscan at the same address, and Sourcify on all four networks; Robinhood Chain's Blockscout answers scripts with a challenge page, so the source there is on Sourcify).
- **Source, on Sourcify:** https://repo.sourcify.dev/1/0x0e35514B94E46FBd75Db57606173f72B3E0628c8 (match on creation and runtime code; the same on chains 8453, 130 and 4663).
- **Pools open, each with its first deposit:** ETH/USDC on Ethereum `0x3690a121f1b83b01bfc50ed3bd68507976439231938a78a0cd95b906dcbc8fba`,
  Base `0x382133c248f2906089a0034a88e702f5bdf46824d5aa27272e16b12ca022ebe9` and Unichain `0x72cb6863f2b965db1aac6f7e96a6449a5a68eb7e41d52353c8c4681e606d6926`.
  On Robinhood Chain no pool of the hook is open; StockStarter (`0x9c9b0dA6D44a22019324fc70Cc4E7Ad34ca9964E`, live since 2026-12-01) opens a stock's pool for any holder with one coin in one transaction.
- **PrivateSwap (Ethereum):** `0xbfCfA1D41a7117088d993a145ABcD2C6d332D433`, live since 2026-11-30 (nonce 114, verified on Etherscan and
  Sourcify). Source: `deployments/1.mandate.json` `privateSwap`; what it keeps private is in `docs/CONFIDENTIAL.md`.
- **Repository:** github.com/Access0x1/access0x1-v4-hook, public since 2026-12-02 and proprietary (`LICENSE`): anyone can read it, no licence to use it is given (`src/Hook.sol` alone is MIT).
- **Start and end commit:** start `311d999` (tag `HK-UHI11-1185`, 2026-11-15, `README.md`). The end commit is the commit of the git tag
  `uhi11-submission`. That tag is made at submission, so it does not exist before then; after that, `git rev-parse 'uhi11-submission^{commit}'` prints it.

## Partner integrations (from `README.md`, "Integrations")

- **Live:** Chainlink Data Feeds (the only price the hook trusts; all four main networks and Unichain Sepolia), Safe (owner of the price
  source or gate and of the pot's terms on all four) and World ID (the pot's human check is named on all four: a swapper who holds the
  badge is paid back a tenth of the pool's lowest fee).
- **Proven on forks of the live networks:** RangeDesk and FloorToDollars are live on Ethereum and Base; no Arrakis vault and no floor sale has run on a main network. The tests ran against the partners' real contracts (NFTX at hook commit `69491d2` on 2026-11-29, Arrakis on 2026-11-30).
  - Arrakis: `test/fork/Arrakis.fork.t.sol` passed 5 of 5 on 2026-11-30 (Ethereum block 26532052, Base blocks 64494965 and 64494966). A private Arrakis vault
    holds a position beside the hook's range in a pool of the hook, earns at the same rate, and moves nothing of the hook's. Arrakis also
    ships its own v4 hook, so Arrakis is a peer as well as an integration.
  - NFTX: `test/fork/FloorToDollars.fork.t.sol` passed 2 of 2 (Ethereum block 26521487, Base block 63859236). `FloorToDollars` sells a
    floor token in its NFTX v4 pool for flETH, unwraps it and sells the ETH for USDC in a pool of the hook, in one transaction, at its quote.

## The proof (from `docs/PROOF.md`)

- `forge test`: 1129 tests passed, 0 failed, 0 skipped, in 118 suites (2026-12-01, at `56c7274`).
- Mutations: `ANCHORS_ONLY=1 bash script/sabotage.sh` printed `sabotage: 735 red, 0 not caught or not applied`: all 735 rows apply (2026-12-01, at `56c7274`).
  The whole run in one go on 2026-11-29 printed `sabotage: 705 red, 4 not caught or not applied`; two of the four were tests that no longer
  reached their line and were repaired the same day (no change under `src/`), so 707 of those 709 are caught; the 26 rows added since were each run red by name, so 733 of 735 are caught, and `docs/PROOF.md` names the two that are not.
- Coverage of `src/`: lines 3,416 of 3,416, branches 840 of 841, functions 494 of 494 (2026-12-01, at `56c7274`, with the 1071 tests
  that need no fork); every line runs, and `docs/PROOF.md` names the one branch no test takes.
- Four in-house cold reads on 2026-11-27 (after an earlier one on 2026-11-17, whose seven findings, A1 to A7 in `FIXES.md`, were each fixed), each by a reader who had not written the code:
  - first, of `2d46345`: 2 high, 4 medium, 3 low; fixed in S2 to S8.
  - second, of `77a3c71`: 0 high, 3 medium, 4 low; fixed in S11, two not changed and said in `ASSUMPTIONS.md`.
  - third, of `1e5c1b3`: 0 high, 1 medium, 0 low; fixed in S13.
  - fourth, of `4e8da1f`: 0 high, 0 medium, 1 low; code not changed, the words corrected and a test added in S15.
- Size tests on 2026-12-01 (`test/Mandate.sizes.t.sol`, `test/Mandate.sizes.edges.t.sol`, `test/fork/Mandate.sizes.fork.t.sol`, commit `f9719fa`):
  joins, exits and swaps from 1 raw unit to 1e36 on pools from the least first deposit to the capacity; 20 tests without a fork, each fuzz
  test at 10000 runs, 20 passed in 186.83 s. They found one fault in the deployed hook, graded medium in the NFTeria review (S-1), open and
  stated below.

## The stated limits (from `ASSUMPTIONS.md`)

- **A pool emptied to its locked shares (S-1, open in the deployed code).** Every exit scales the hold basket down and rounds down. When
  every provider has left, only the 1,000 locked shares remain and the basket has 0 of the coin with few raw units per share (USDC in an
  ETH/USDC pool); the first-deposit check does not run again. A provider who joins such a pool can then pay the curator a fee on a price
  move alone: `test_FINDING_drainedToLockedShares_aPriceMoveAlonePaysTheCurator` measured 568137219555 fee shares (0.09% of supply) for a
  100-tick move, against 0 on a pool never emptied. None of the five open pools has been emptied; in each, every share but the locked
  1,000 is the deployer's first deposit. Before joining any pool, read `bookOf(poolId)`: `hold0` and `hold1` must both be above zero.
- **When the range moves**, as `ASSUMPTIONS.md` states it: With the fee curve on, the fees a move takes out arrive in both coins, so the pool counts as two coins. A two-coin pool that floats is first reset to Chainlink's price by the hook's own swap, and that reset is refused with PoolPriceOff (`0x324591dc`) when the asking swap's limit is at or short of Chainlink's price, which every arbitrage swap's limit is: on arbitrage flow alone the range does not move (`docs/EARNINGS.md`: 137 of 137 and 231 of 231 due moves skipped). It moves on a block's first swap whose limit lies past Chainlink's price (367 moves, 0 skipped, with one such 1-unit swap a block) or by the curator's signed width.
- The fourth read's L1: after Chainlink has moved D ticks since the range was last placed, a free push can make the bound on what
  stays idle grow by 1.0001^(D/2); it stays a bound and no principal moves.
- The second read's R2-6 and R2-7, a one-coin pool at the edge of the usable ticks, and open and join being two transactions in every
  kit: each said per function in `ASSUMPTIONS.md`.
- No earnings advantage is claimed for this build (`docs/EARNINGS.md`).

## Live today (from `docs/ON-CHAIN.md`)

- **Live since 2026-11-29, one address on four main networks:** the hook `0x0e35514B94E46FBd75Db57606173f72B3E0628c8` with its helpers, made by CREATE3 through CreateX.
  Kits: Ethereum nonces 96 to 103, Base 137 to 144, Unichain 55 to 61, Robinhood Chain 26 to 43; World ID's 4 transactions on each;
  every receipt status 1. Sourcify and each explorer verify every contract;
  `python3 script/hooklist-check.py <ethereum|base|unichain> 0x0e35514B94E46FBd75Db57606173f72B3E0628c8` printed 11 ok, 0 failed on each.
- **Pools open since 2026-11-29:** ETH/USDC on Ethereum (nonces 108 to 111), Base (149 to 152) and Unichain (66 to 69), each with its first deposit.
- **Robinhood Chain:** no pool of the hook is open; StockStarter (`0x9c9b0dA6D44a22019324fc70Cc4E7Ad34ca9964E`, live since 2026-12-01) opens a stock's pool for any holder with one coin in one transaction.
  **The daily draw:** the tip jar is live on all four networks for donations and tips; its VRF subscription and human check are unset (`subId()` and `human()` read zero on all four, 2026-12-01), so no draw runs.
- The kits sent before it, among them the first Ethereum deployment (2026-11-24) the first cold read faulted, are replaced and named in `docs/ON-CHAIN.md`.
- **The test pages, on Unichain Sepolia (from `deployments/1301.mandate.json`):** the fixed build's test kit, live since 2026-11-28:
  hook `0x93cF29D3B67b89382a2E92585E3B1D10b543a8c8`, its ETH/USDC pool `0xc86f6ee15e0f6a9e9d47e42ac09c2059113cb4e31040ae80a2360a67d01596ae` opened with its first deposit. That kit has no pot, no World ID check and no draw, so the
  pages at access0x1.com/hook show none of them. The earlier test deployment there is replaced and named in `docs/ON-CHAIN.md`.
