# What a submission form asks, and where each answer comes from

Every fact below is copied from the file named beside it; when that file changes, this page follows it. Addresses are read from
`deployments/1.mandate.json` and `deployments/4663.mandate.json`, never typed.

## The hook

- **Name:** Mandate. Hookathon project HK-UHI11-1185 (Uniswap Hook Incubator, cohort 11). Source: `README.md`.
- **What it does:** one Uniswap v4 hook for curated liquidity. A curator opens a pool and signs a range width inside bounds fixed when
  the pool opens; the hook places the range by what the pool holds; providers join and hold shares of that one range; Chainlink is
  the only price the hook trusts; the hook has no owner, no pause and no upgrade, and an exit needs nothing but the shares. Source:
  `README.md`.
- **Its flags (the low 14 bits of its address, `0x28C8`):** five flags, four callbacks and one return-delta bit. Source:
  `src/Mandate.sol` `getHookPermissions()` and the callbacks below it; `test/Mandate.address.t.sol` checks the bits.
  - `beforeInitialize` (`1 << 13`): refuses every caller, so a pool starts only through `open`, at Chainlink's price.
  - `beforeAddLiquidity` (`1 << 11`): refuses outside liquidity in a gated or close-only pool, and accepts it otherwise.
  - `beforeSwap` (`1 << 7`): runs the range rule (when the range may move is the stated limit below), sets a changing-fee pool's
    fee, and matches waiting swaps.
  - `afterSwap` (`1 << 6`): fills the limit orders the swap crossed, and writes a receipt when the swap asks for one.
  - `beforeSwapReturnDelta` (`1 << 3`): carries the part of a swap that waiting swaps filled; zero otherwise.
  - No remove-liquidity callback (nothing can hold an exit) and no `afterSwapReturnDelta` (nothing can be taken from a swap's output).

## Where it is

- **Chain:** Ethereum (chain id 1).
- **Hook address:** `0xBd5A8F88C5e55A84b030c4D14EA21DF4Da1CA8C8`. Source: `deployments/1.mandate.json` `hook`; every contract of the kit is in `docs/ON-CHAIN.md`.
- **Source, on Etherscan:** https://etherscan.io/address/0xBd5A8F88C5e55A84b030c4D14EA21DF4Da1CA8C8#code
- **Source, on Sourcify:** https://repo.sourcify.dev/1/0xBd5A8F88C5e55A84b030c4D14EA21DF4Da1CA8C8 (match on creation and runtime code).
- **Also live, Robinhood Chain (chain id 4663):** hook `0x5B9B08C8971D36683a28c740780b77B9D826e8c8` (`deployments/4663.mandate.json` `hook`),
  with the Stock Token helpers; source on Sourcify (16 of 16 match) and being verified on Blockscout, the explorer the hooklist reads
  there: https://robinhoodchain.blockscout.com/address/0x5B9B08C8971D36683a28c740780b77B9D826e8c8
- **Repository:** github.com/Access0x1/access0x1-v4-hook, private and proprietary (`LICENSE`); judges have read access.
- **Start and end commit:** start `311d999` (tag `HK-UHI11-1185`, 2026-11-15, `README.md`). The end commit is the commit of the git tag
  `uhi11-submission`. That tag is made at submission, so it does not exist before then; after that, `git rev-parse 'uhi11-submission^{commit}'` prints it.

## Partner integrations (from `README.md`, "Integrations")

- **Live:** Chainlink Data Feeds (the only price the hook trusts; Ethereum and Unichain Sepolia) and Safe (owner of the price source
  and of the pot on Ethereum). World ID: the pot that pays its rebate is deployed on Ethereum, and its human check is not named yet on
  this kit.
- **Proven on forks of the live networks, not live:** both ran at hook commit `69491d2` on 2026-11-29, against the partners' real contracts.
  - Arrakis: `test/fork/Arrakis.fork.t.sol` passed 2 of 2 (Ethereum block 26521487, Base block 63859212). A private Arrakis vault
    holds a position beside the hook's range in a Mandate pool, earns at the same rate, and moves nothing of the hook's. Arrakis also
    ships its own v4 hook, so Arrakis is a peer as well as an integration.
  - NFTX: `test/fork/FloorToDollars.fork.t.sol` passed 2 of 2 (Ethereum block 26521487, Base block 63859236). `FloorToDollars` sells a
    floor token in its NFTX v4 pool for flETH, unwraps it and sells the ETH for USDC in a Mandate pool, in one transaction, at its quote.

## The proof (from `docs/PROOF.md`)

- `forge test`: 930 tests passed, 0 failed, 0 skipped, in 97 suites (2026-11-29, at `afacc09` with that slice's two tests).
- Mutations: `ANCHORS_ONLY=1 bash script/sabotage.sh` printed `sabotage: 709 red, 0 not caught or not applied`: all 709 rows apply.
  The whole run in one go on 2026-11-29 printed `sabotage: 705 red, 4 not caught or not applied`; two of the four were tests that no longer
  reached their line and were repaired the same day (no change under `src/`), so 707 of 709 are caught and `docs/PROOF.md` names the two that are not.
- Coverage of `src/`: lines 2,847 of 2,848, branches 695 of 706, functions 424 of 424 (at `ce7dd66`, with the 922 tests of
  2026-11-27; not run again after the later tests).
- Four in-house cold reads on 2026-11-27, each by a reader who had not written the code:
  - first, of `2d46345`: 2 high, 4 medium, 3 low; fixed in S2 to S8.
  - second, of `77a3c71`: 0 high, 3 medium, 4 low; fixed in S11, two not changed and said in `ASSUMPTIONS.md`.
  - third, of `1e5c1b3`: 0 high, 1 medium, 0 low; fixed in S13.
  - fourth, of `4e8da1f`: 0 high, 0 medium, 1 low; code not changed, the words corrected and a test added in S15.

## The stated limits (from `ASSUMPTIONS.md`)

- **When the range moves**, as `ASSUMPTIONS.md` states it: With the fee curve on, the fees a move takes out arrive in both coins, so the pool counts as two coins. A two-coin pool that floats is first reset to Chainlink's price by the hook's own swap, and that reset is refused with PoolPriceOff (`0x324591dc`) when the asking swap's limit is at or short of Chainlink's price, which every arbitrage swap's limit is: on arbitrage flow alone the range does not move (`docs/EARNINGS.md`: 137 of 137 and 231 of 231 due moves skipped). It moves on a block's first swap whose limit lies past Chainlink's price (367 moves, 0 skipped, with one such 1-unit swap a block) or by the curator's signed width.
- The fourth read's L1: after Chainlink has moved D ticks since the range was last placed, a free push can make the bound on what
  stays idle grow by 1.0001^(D/2); it stays a bound and no principal moves.
- The second read's R2-6 and R2-7, a one-coin pool at the edge of the usable ticks, and open and join being two transactions in every
  kit: each said per function in `ASSUMPTIONS.md`.
- No earnings advantage is claimed for this build (`docs/EARNINGS.md`).

## Live today, and what follows (from `docs/ON-CHAIN.md`)

- **Live since 2026-11-28, Ethereum:** the hook, its price source, six linked libraries, the stats helper, the pot, the tip jar and the floor
  helper: 13 transactions at the deployer's nonces 78 to 90, blocks 26516234 to 26516252, all status 1. Sourcify 12 of 12 match;
  `python3 script/hooklist-check.py ethereum 0xBd5A8F88C5e55A84b030c4D14EA21DF4Da1CA8C8` printed 11 ok, 0 failed.
- **Live since 2026-11-28, Robinhood Chain:** the fixed build's kit: the hook, the door, the gate owned by the Safe with NVDA, TSLA,
  USDG, ETH and WETH on their Chainlink feeds, the stats helper, the pot, the tip jar, StockLens, StockShelf, AgentFloat and the
  linked libraries: 26 transactions at the deployer's nonces 0 to 25, blocks 125414348 to 125414800, all status 1. Sourcify 16 of 16
  match; on Blockscout 9 of 16 were verified on 2026-11-29, the hook not yet (being verified).
- **Next, Robinhood Chain:** the NVDA/USDG and TSLA/USDG pools, each with its first deposit in the same run, at least a day after the
  kit and on a weekday while the stock feeds print. Their run passed on a fork (`deployments/4663.rehearsal.json`); not live yet.
- **Next, Ethereum, about a day later:** the ETH/USDC pool and its first deposit, in one run (the price source counts a coin one day after it is
  listed). Its rehearsed pool id is `0xa622ac6ec3d1bb6af09a0a253846f32ee2a918d48d1d532f87c584b733c646c8`; it is not live yet.
- **Not set up yet on this kit:** World ID's payback (the pot names no human check) and the daily draw (the tip jar names no human
  check and no VRF subscription).
- The first Ethereum deployment (2026-11-24) is the build the first cold read faulted; it is replaced and named in `docs/ON-CHAIN.md`.
- **The test pages, on Unichain Sepolia (from `deployments/1301.mandate.json`):** the fixed build's test kit, live since 2026-11-28:
  hook `0x93cF29D3B67b89382a2E92585E3B1D10b543a8c8`, its ETH/USDC pool `0xc86f6ee15e0f6a9e9d47e42ac09c2059113cb4e31040ae80a2360a67d01596ae` opened with its first deposit. That kit has no pot, no World ID check and no draw, so the
  pages at access0x1.com/hook show none of them. The earlier test deployment there is replaced and named in `docs/ON-CHAIN.md`.
