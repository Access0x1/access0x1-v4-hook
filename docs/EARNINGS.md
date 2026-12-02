# What a provider earns per dollar: the hook against plain positions

Uniswap's advice on the 2026-11-13 call was to measure what a provider earns per dollar against a passive position, and not to
assert it. This page is that measurement: one real price path replayed through four pools that start with the same dollars, seven
times, each run changing one thing.

## The answer first

**At this build (hook commit `ce7dd66`, after the fix round of 2026-11-27) this page claims no earnings order between the hook and
the plain positions that comes from the range's management: on arbitrage flow alone, with the fee curve on, the hook's range never
moved.** What was printed (`forge test --match-path "test/measure/*" -vv`):

| Run | The hook | plain, never moved, same width | plain, full range | plain, re-centred by the earlier rule | The hook's moves (skipped) | The hook in range |
|---|---|---|---|---|---|---|
| arbitrage stops where the fee eats the gain | 1023581.452166 | 975965.930395 | 978969.123382 | 979738.431019 | 0 (137) | 273 of 499 steps |
| arbitrage trades to Chainlink's price | 1080904.556269 | 976470.470902 | 979000.000692 | 979824.443099 | 0 (231) | 264 of 499 |
| arbitrage to Chainlink's price; a 1-unit swap past Chainlink's price opens block two | 1026278.133839 | 976470.470902 | 979000.000692 | 979824.443099 | 367 (0) | 131 of 499 |
| CONTROL: the hook's fee fixed at 500; arbitrage stops at the fee | 974294.405788 | 975965.930395 | 978969.123382 | 979738.431019 | 271 (0) | 131 of 499 |
| CONTROL: the hook's fee fixed at 500; arbitrage to Chainlink | 974481.132971 | 976470.470902 | 979000.000692 | 979824.443099 | 238 (0) | 131 of 499 |
| an outside pool at 500 takes any dearer stream trade | 977321.311958 | 975965.930395 | 978969.123382 | 979738.431019 | 219 (0) | 132 of 499 |
| Chainlink one round behind the market | 1021795.723950 | 975965.930395 | 978969.123382 | 978799.092288 | 25 (7) | 450 of 499 |

End values are USDC, fees included; every pool started with 991370.251446 USDC of value (991370.251445 for the full-range one).

- **Why the range does not move on arbitrage flow alone.** With the fee curve on, the fees a move takes out arrive in both coins, so
  the pool counts as two coins. A two-coin pool that floats (no liquidity at its price) is first reset to Chainlink's price by the
  hook's own swap, and that reset is refused when the asking swap's limit is at or short of Chainlink's price
  (`src/libraries/Curation.sol` `_reset`, `PoolPriceOff`), which every arbitrage swap's limit is. Only the first swap of a block
  asks, and in these runs it is the arbitrage swap; the stream block that follows gets no flow, since a router sends none to a pool
  with no liquidity at its price. So on arbitrage flow alone the range does not move: 137 of 137 and 231 of 231 due moves were
  skipped, every one with `PoolPriceOff` (`Mandate moves skipped with PoolPriceOff` in the output). The range sat where it was, in
  range 273 and 264 of 499 steps, while arbitrage paid near the 1% cap (8892.317245 and 9797.931100 pips, USDC-volume-weighted).
  The hook's higher end value in those two runs comes from those fees on a range that did not follow the price; it is not a result of
  the range's management, and this page does not claim it as one.
- **The range moves on a block's first swap whose limit lies past Chainlink's price, or by the curator's signed width.** The run
  `test_earnings_arbitrageToChainlink_withANudgeEachBlock` is the second run with one swap more: block two opens with a 1-unit swap on
  The hook's pool whose limit lies one tick past Chainlink's price (as `script/nudge.sh` sends). The range moved 367 times with 0
  skipped, and was in range 131 of 499 steps (264 without the nudge): the fixed build places the range next to the price on the side
  of the coin the pool holds. The hook ended at 1026278.133839, above the three plain positions (976470.470902, 979000.000692,
  979824.443099), with fees on all its swaps at 9511.485497 pips USDC-volume-weighted against their 500. In this run the stream takes
  every leg it is offered whatever the fee; it is offered 528 legs in the hook's pool against 1056 in the never-moved one, since a
  floating pool gets none. The run does not show that the range's management earns more: where demand answers the fee (the outside
  pool run) the hook ends at 977321.311958, below the full-range (978969.123382) and re-centred (979738.431019) positions.
- **With the fee fixed at the plain fee (the two controls), the range moved 271 and 238 times and the hook ended below every plain
  position**, in range 131 of 499 steps. With fees at 500 pips the pool holds one coin at each move and is never reset, so the move
  happens on the arbitrage swap itself.
- **The measure's fee row was wrong and is fixed.** The first run at this build printed the hook "provider fees" of 5832231.560591
  against 73951.152017 charged. The test reads the hook's events with `vm.getRecordedLogs`, which keeps the events of a call that
  later reverted: each skipped move had taken the range out first, so its `FeesCollected` and `ShareCredited` were counted although
  the move was undone, and the same unpaid fees came back at every skip. `test/measure/Earnings.t.sol` now holds those events until
  the router's swap that follows and drops them when a `RecentreSkipped` says their move was undone. The row now reads 66646.858436
  against 73951.152017 charged in the first run (fees collected before the share list 74052.064929, the list's 1,000 bps 7405.206492);
  no end value changed, since those come from balances, not events.
- **The plain position "re-centred by the earlier rule"** is moved by the test's own copy of the rule before the round (when the
  range is no longer inside the bounds around Chainlink's tick), not by the fixed build's rule.

The rest of this page describes the measure; its earlier conclusions (on commit `4bda014`, before the round) are not repeated, because
they are not true of this build.

## What was measured

One price path, 500 consecutive Chainlink ETH / USD rounds on Ethereum (round ids 129127208515966897255 to 129127208515966897754,
updatedAt 1794970319 to 1795754351, 2026-11-18 02:51:59 UTC to 2026-11-27 04:39:11 UTC). ETH went from 1798.23000000 to
1734.60325397 USD. The path's highest answer is 1839.58693806 (entry 322 of the file, counting from 0) and its lowest is
1548.21837978 (entry 199): it starts about 2% under its high, falls about 14% to entry 199, recovers past its start by entry 322, and
ends under its start.

Four pools, each on its own pair of the same two test coins, each starting with the same dollars, half in each coin:

| Pool | What it is |
|---|---|
| The hook | The live Ethereum ETH/USDC pool's settings, taken from the deploy script that opened it (`MainnetKit.poolSettings`, width `WIDTH` 1200 ticks, spacing 10, fee 0.05% base, + 0.001% per tick of gap, + 0.002% per tick Chainlink moved, cap 1%, curator 20% of the gain above the high-water mark vesting over a day), with the swap-fee share at 1,000 bps. One provider holds every share but the 1,000 locked ones. |
| plain, never moved, same width | A v4 pool with no hook, fee 0.05%, spacing 10, one position on the 1,200 ticks the hook opened with and the same liquidity, never moved: a never-moved position of the same width, not a passive position in general. |
| plain, full range | The same plain pool with one full-range position for the same dollars. |
| plain, re-centred by the earlier rule | The same plain pool, a position on the hook's opening ticks that the test moves with the rule the hook had before the fix round: on the first swap of a block, when the range is no longer inside the bounds around Chainlink's tick (`Compass.inside`), not when the pool's price is more than `offsetMax` (120 ticks) from Chainlink's (the hook refuses that move with PoolPriceOff, so the test skips it too), centred on Chainlink's tick with the same width, its fees put back with it, what does not fit at the pool's price left beside it. No curator fee and no swap-fee share. |

Each of the 499 steps is two blocks. In the first, Chainlink's answer becomes the round's and an arbitrageur trades each pool. In
the second, a fixed stream crosses each pool: twice, sell 5,000 USDC worth of ETH, then sell back the USDC it gave. At the end every
provider leaves (the hook's `exit`; the plain positions collect their fees, then remove their liquidity) and everything is valued in
USDC at the last round's price.

The seven runs:

| Run | What changes |
|---|---|
| `test_earnings_arbitrageStopsAtTheFee` | The arbitrageur stops where the fee eats the gain: Chainlink's price times (1 - fee) or over (1 - fee), with the hook's fee read from its own curve before each swap. |
| `test_earnings_arbitrageToChainlink` | The arbitrageur trades every pool all the way to Chainlink's price whatever the fee (as `test/utils/Fixture.sol` `_arbitrage`). |
| `test_earnings_feeFixedAtBase_arbitrageStopsAtTheFee` | Control: as the first run, with the hook's gapSlope and moveSlope set to 0, so the hook charges 500 pips on every swap like the plain pools. |
| `test_earnings_feeFixedAtBase_arbitrageToChainlink` | Control: as the second run, with the fee fixed the same way. |
| `test_earnings_streamGoesWhereTheFeeIsLower` | Demand that answers the fee: as the first run, but a stream trade that a pool would charge more than 500 pips goes to an outside pool instead. The outside pool is not a pool in the test: it answers at the market price less 0.05%, with no depth limit. |
| `test_earnings_chainlinkOneRoundBehindTheMarket` | The market is one round ahead of Chainlink: the arbitrageur trades to round i while the hook (and the re-centred plain position's rule) reads round i - 1. As the first run otherwise. |
| `test_earnings_arbitrageToChainlink_withANudgeEachBlock` | As the second run, with one swap more: block two opens with a 1-unit swap on the hook's pool (not the plain pools) whose price limit lies one tick past Chainlink's price in its own direction, before the stream. |

## The command

```sh
forge test --match-path "test/measure/*" -vv
```

Run on 2026-11-28 at hook commit `ce7dd66d57972714bd56dc7c52142ca052973f08` (branch `s9`, `src/` unchanged from main `ce7dd66`, the test with the S9 fix to its event reading),
forge 1.8.3, solc 0.8.38, under the machine's heavy-job lock, output to a file. The test is `test/measure/Earnings.t.sol`; the rounds are
`test/measure/eth-usd-rounds.json`, compiled into `test/measure/EthUsdRounds.sol` by `python3 test/measure/rounds_sol.py` (`--check`
fails if the two differ). No fork, no network, no key.

## What it printed

```
Ran 7 tests for test/measure/Earnings.t.sol:EarningsTest
[PASS] test_earnings_arbitrageStopsAtTheFee() (gas: 173105427)
Logs:
  EARNINGS, arbitrage stops where the fee eats the gain
  path: 500 Chainlink ETH / USD rounds 129127208515966897255 to 129127208515966897754, updatedAt 1794970319 to 1795754351
  path extremes: highest 1839.58693806 (entry 322 of the file, from 0), lowest 1548.21837978 (entry 199)
  price: start 1798.23000000 end 1734.60325397 USD per ETH; 499 steps; values in USDC: start at the first price, the rest at the last
  row | Mandate | plain, same width | plain, full range | plain, re-centred
  start value | 991370.251446 | 991370.251446 | 991370.251445 | 991370.251446
  end value (fees included) | 1023581.452166 | 975965.930395 | 978969.123382 | 979738.431019
  hold value (the start coins held) | 973984.104960 | 973984.104960 | 973831.431826 | 973984.104960
  end minus start | +32211.200720 | -15404.321051 | -12401.128063 | -11631.820427
  end minus hold | +49597.347206 | +1981.825435 | +5137.691556 | +5754.326059
  end / start | 1.032491595015098701 | 0.984461586346240010 | 0.987490921736934932 | 0.988266926095438132
  end / hold | 1.050922132048589114 | 1.002034761578661892 | 1.005275750389742996 | 1.005908028713914505
  provider fees | 66646.858436 | 7325.463245 | 5295.609512 | 8375.932423
  provider fees per dollar of start | 0.067227010633806837 | 0.007389230445754421 | 0.005341707101137272 | 0.008448843820745046
  steps in range | 273 of 499 | 265 of 499 | 499 of 499 | 499 of 499
  arbitrage volume (USDC side) | 2812387.379219 | 9441026.637205 | 545962.508090 | 6662647.622362
  stream volume (USDC side) | 5386632.280278 | 5253478.608055 | 9872565.352250 | 9962627.372416
  stream legs traded of offered | 1092 of 1092 | 1059 of 1059 | 1996 of 1996 | 1996 of 1996
  fee on arbitrage, USDC-volume-weighted (pips) | 8892.317245 | 500.000000 | 500.000000 | 500.000000
  fee on the stream, USDC-volume-weighted (pips) | 9085.920232 | 500.000000 | 500.000000 | 500.000000
  fee on all swaps, USDC-volume-weighted (pips) | 9019.511489 | 500.000000 | 500.000000 | 500.000000
  fees charged on arbitrage (USDC side x fee) | 25008.640794 | 4720.513318 | 272.981254 | 3331.323811
  fees charged on the stream (USDC side x fee) | 48942.511223 | 2626.739304 | 4936.282676 | 4981.313686
  position moves (skipped) | 0 (137) | 0 (0) | 0 (0) | 66 (5)
  Mandate moves skipped with PoolPriceOff: 137 of 137
  Mandate fees collected by the range, before the share list: 74052.064929; to the share list (1000 bps): 7405.206492
  Mandate after the provider left: supply 4684114930646913 shares (1000 locked at the first join; curator-fee shares in escrow 4684114930645913, with the curator 0), worth 12116.942021
  Mandate re-centres: 0; gas of the swaps that carried one: total 0, mean 0, min 0, max 0
  Mandate first swaps of a block with no re-centre: 508, mean gas 316064 (gas in one test transaction, warm storage, router included)

[PASS] test_earnings_arbitrageToChainlink() (gas: 269222573)
Logs:
  EARNINGS, arbitrage trades to Chainlink's price
  path: 500 Chainlink ETH / USD rounds 129127208515966897255 to 129127208515966897754, updatedAt 1794970319 to 1795754351
  path extremes: highest 1839.58693806 (entry 322 of the file, from 0), lowest 1548.21837978 (entry 199)
  price: start 1798.23000000 end 1734.60325397 USD per ETH; 499 steps; values in USDC: start at the first price, the rest at the last
  row | Mandate | plain, same width | plain, full range | plain, re-centred
  start value | 991370.251446 | 991370.251446 | 991370.251445 | 991370.251446
  end value (fees included) | 1080904.556269 | 976470.470902 | 979000.000692 | 979824.443099
  hold value (the start coins held) | 973984.104960 | 973984.104960 | 973831.431826 | 973984.104960
  end minus start | +89534.304823 | -14899.780544 | -12370.250753 | -11545.808347
  end minus hold | +106920.451309 | +2486.365942 | +5168.568866 | +5840.338139
  end / start | 1.090313689252230844 | 0.984970518812454408 | 0.987522067829885566 | 0.988353686899360323
  end / hold | 1.109776382144748712 | 1.002552778766448258 | 1.005307457427522731 | 1.005996338245417109
  provider fees | 138216.407795 | 7831.036350 | 5326.519737 | 8658.544557
  provider fees per dollar of start | 0.139419563572135951 | 0.007899204498599539 | 0.005372886395608683 | 0.008733916056458984
  steps in range | 264 of 499 | 264 of 499 | 499 of 499 | 499 of 499
  arbitrage volume (USDC side) | 10544067.948139 | 10498055.118672 | 607063.434659 | 7228701.867623
  stream volume (USDC side) | 5163216.401150 | 5210616.162627 | 9872499.721560 | 9962032.987694
  stream legs traded of offered | 1056 of 1056 | 1056 of 1056 | 1996 of 1996 | 1996 of 1996
  fee on arbitrage, USDC-volume-weighted (pips) | 9797.931100 | 500.000000 | 500.000000 | 500.000000
  fee on the stream, USDC-volume-weighted (pips) | 9668.568229 | 500.000000 | 500.000000 | 500.000000
  fee on all swaps, USDC-volume-weighted (pips) | 9755.407613 | 500.000000 | 500.000000 | 500.000000
  fees charged on arbitrage (USDC side x fee) | 103310.051278 | 5249.027559 | 303.531717 | 3614.350933
  fees charged on the stream (USDC side x fee) | 49920.910056 | 2605.308081 | 4936.249860 | 4981.016493
  position moves (skipped) | 0 (231) | 0 (0) | 0 (0) | 66 (4)
  Mandate moves skipped with PoolPriceOff: 231 of 231
  Mandate fees collected by the range, before the share list: 153573.786438; to the share list (1000 bps): 15357.378642
  Mandate after the provider left: supply 9496281558578377 shares (1000 locked at the first join; curator-fee shares in escrow 9496281558577377, with the curator 0), worth 25951.286657
  Mandate re-centres: 0; gas of the swaps that carried one: total 0, mean 0, min 0, max 0
  Mandate first swaps of a block with no re-centre: 763, mean gas 335468 (gas in one test transaction, warm storage, router included)

[PASS] test_earnings_arbitrageToChainlink_withANudgeEachBlock() (gas: 324264924)
Logs:
  EARNINGS, arbitrage trades to Chainlink's price; a 1-unit swap past Chainlink's price opens block two
  path: 500 Chainlink ETH / USD rounds 129127208515966897255 to 129127208515966897754, updatedAt 1794970319 to 1795754351
  path extremes: highest 1839.58693806 (entry 322 of the file, from 0), lowest 1548.21837978 (entry 199)
  price: start 1798.23000000 end 1734.60325397 USD per ETH; 499 steps; values in USDC: start at the first price, the rest at the last
  row | Mandate | plain, same width | plain, full range | plain, re-centred
  start value | 991370.251446 | 991370.251446 | 991370.251445 | 991370.251446
  end value (fees included) | 1026278.133839 | 976470.470902 | 979000.000692 | 979824.443099
  hold value (the start coins held) | 973984.104960 | 973984.104960 | 973831.431826 | 973984.104960
  end minus start | +34907.882393 | -14899.780544 | -12370.250753 | -11545.808347
  end minus hold | +52294.028879 | +2486.365942 | +5168.568866 | +5840.338139
  end / start | 1.035211750949843217 | 0.984970518812454408 | 0.987522067829885566 | 0.988353686899360323
  end / hold | 1.053690844247553335 | 1.002552778766448258 | 1.005307457427522731 | 1.005996338245417109
  provider fees | 67193.777790 | 7831.036350 | 5326.519737 | 8658.544557
  provider fees per dollar of start | 0.067778690849349184 | 0.007899204498599539 | 0.005372886395608683 | 0.008733916056458984
  steps in range | 131 of 499 | 264 of 499 | 499 of 499 | 499 of 499
  arbitrage volume (USDC side) | 5249886.607002 | 10498055.118672 | 607063.434659 | 7228701.867623
  stream volume (USDC side) | 2614531.210532 | 5210616.162627 | 9872499.721560 | 9962032.987694
  stream legs traded of offered | 528 of 528 | 1056 of 1056 | 1996 of 1996 | 1996 of 1996
  fee on arbitrage, USDC-volume-weighted (pips) | 9594.157290 | 500.000000 | 500.000000 | 500.000000
  fee on the stream, USDC-volume-weighted (pips) | 9345.483447 | 500.000000 | 500.000000 | 500.000000
  fee on all swaps, USDC-volume-weighted (pips) | 9511.485497 | 500.000000 | 500.000000 | 500.000000
  fees charged on arbitrage (USDC side x fee) | 50368.237867 | 5249.027559 | 303.531717 | 3614.350933
  fees charged on the stream (USDC side x fee) | 24434.058150 | 2605.308081 | 4936.249860 | 4981.016493
  position moves (skipped) | 367 (0) | 0 (0) | 0 (0) | 66 (4)
  Mandate moves skipped with PoolPriceOff: 0 of 0
  Mandate fees collected by the range, before the share list: 74659.753100; to the share list (1000 bps): 7465.975309
  Mandate after the provider left: supply 4960816599588272 shares (1000 locked at the first join; curator-fee shares in escrow 4960816599587272, with the curator 0), worth 12871.708986
  Mandate re-centres: 367; gas of the swaps that carried one: total 162175781, mean 441895, min 406145, max 700989
  Mandate first swaps of a block with no re-centre: 631, mean gas 242472 (gas in one test transaction, warm storage, router included)

[PASS] test_earnings_chainlinkOneRoundBehindTheMarket() (gas: 173370859)
Logs:
  EARNINGS, Chainlink one round behind the market; arbitrage stops at the fee
  path: 500 Chainlink ETH / USD rounds 129127208515966897255 to 129127208515966897754, updatedAt 1794970319 to 1795754351
  path extremes: highest 1839.58693806 (entry 322 of the file, from 0), lowest 1548.21837978 (entry 199)
  price: start 1798.23000000 end 1734.60325397 USD per ETH; 499 steps; values in USDC: start at the first price, the rest at the last
  row | Mandate | plain, same width | plain, full range | plain, re-centred
  start value | 991370.251446 | 991370.251446 | 991370.251445 | 991370.251446
  end value (fees included) | 1021795.723950 | 975965.930395 | 978969.123382 | 978799.092288
  hold value (the start coins held) | 973984.104960 | 973984.104960 | 973831.431826 | 973984.104960
  end minus start | +30425.472504 | -15404.321051 | -12401.128063 | -12571.159158
  end minus hold | +47811.618990 | +1981.825435 | +5137.691556 | +4814.987328
  end / start | 1.030690322268215930 | 0.984461586346240010 | 0.987490921736934932 | 0.987319410543473674
  end / hold | 1.049088705602606880 | 1.002034761578661892 | 1.005275750389742996 | 1.004943599493543833
  provider fees | 109887.792538 | 7325.463245 | 5295.609512 | 7093.139762
  provider fees per dollar of start | 0.110844351419380466 | 0.007389230445754421 | 0.005341707101137272 | 0.007154884617179138
  steps in range | 450 of 499 | 265 of 499 | 499 of 499 | 499 of 499
  arbitrage volume (USDC side) | 4105043.588034 | 9441026.637205 | 545962.508090 | 4123180.425795
  stream volume (USDC side) | 8862829.167199 | 5253478.608055 | 9872565.352250 | 9941758.647332
  stream legs traded of offered | 1799 of 1799 | 1059 of 1059 | 1996 of 1996 | 1996 of 1996
  fee on arbitrage, USDC-volume-weighted (pips) | 8837.362667 | 500.000000 | 500.000000 | 500.000000
  fee on the stream, USDC-volume-weighted (pips) | 9488.580359 | 500.000000 | 500.000000 | 500.000000
  fee on all swaps, USDC-volume-weighted (pips) | 9282.434211 | 500.000000 | 500.000000 | 500.000000
  fees charged on arbitrage (USDC side x fee) | 36277.758954 | 4720.513318 | 272.981254 | 2061.590212
  fees charged on the stream (USDC side x fee) | 84095.666763 | 2626.739304 | 4936.282676 | 4970.879323
  position moves (skipped) | 25 (7) | 0 (0) | 0 (0) | 65 (0)
  Mandate moves skipped with PoolPriceOff: 7 of 7
  Mandate fees collected by the range, before the share list: 122097.547262; to the share list (1000 bps): 12209.754724
  Mandate after the provider left: supply 4635089474757599 shares (1000 locked at the first join; curator-fee shares in escrow 4635089474756599, with the curator 0), worth 11969.110732
  Mandate re-centres: 25; gas of the swaps that carried one: total 13468338, mean 538733, min 405528, max 782453
  Mandate first swaps of a block with no re-centre: 578, mean gas 255144 (gas in one test transaction, warm storage, router included)

[PASS] test_earnings_feeFixedAtBase_arbitrageStopsAtTheFee() (gas: 206174342)
Logs:
  EARNINGS, CONTROL, Mandate's fee fixed at the plain fee; arbitrage stops at the fee
  path: 500 Chainlink ETH / USD rounds 129127208515966897255 to 129127208515966897754, updatedAt 1794970319 to 1795754351
  path extremes: highest 1839.58693806 (entry 322 of the file, from 0), lowest 1548.21837978 (entry 199)
  price: start 1798.23000000 end 1734.60325397 USD per ETH; 499 steps; values in USDC: start at the first price, the rest at the last
  row | Mandate | plain, same width | plain, full range | plain, re-centred
  start value | 991370.251446 | 991370.251446 | 991370.251445 | 991370.251446
  end value (fees included) | 974294.405788 | 975965.930395 | 978969.123382 | 979738.431019
  hold value (the start coins held) | 973984.104960 | 973984.104960 | 973831.431826 | 973984.104960
  end minus start | -17075.845658 | -15404.321051 | -12401.128063 | -11631.820427
  end minus hold | +310.300828 | +1981.825435 | +5137.691556 | +5754.326059
  end / start | 0.982775511335857224 | 0.984461586346240010 | 0.987490921736934932 | 0.988266926095438132
  end / hold | 1.000318589211486920 | 1.002034761578661892 | 1.005275750389742996 | 1.005908028713914505
  provider fees | 3259.860015 | 7325.463245 | 5295.609512 | 8375.932423
  provider fees per dollar of start | 0.003288236670653784 | 0.007389230445754421 | 0.005341707101137272 | 0.008448843820745046
  steps in range | 131 of 499 | 265 of 499 | 499 of 499 | 499 of 499
  arbitrage volume (USDC side) | 4681576.317623 | 9441026.637205 | 545962.508090 | 6662647.622362
  stream volume (USDC side) | 2617958.197312 | 5253478.608055 | 9872565.352250 | 9962627.372416
  stream legs traded of offered | 524 of 524 | 1059 of 1059 | 1996 of 1996 | 1996 of 1996
  fee on arbitrage, USDC-volume-weighted (pips) | 500.000000 | 500.000000 | 500.000000 | 500.000000
  fee on the stream, USDC-volume-weighted (pips) | 500.000000 | 500.000000 | 500.000000 | 500.000000
  fee on all swaps, USDC-volume-weighted (pips) | 500.000000 | 500.000000 | 500.000000 | 500.000000
  fees charged on arbitrage (USDC side x fee) | 2340.788158 | 4720.513318 | 272.981254 | 3331.323811
  fees charged on the stream (USDC side x fee) | 1308.979098 | 2626.739304 | 4936.282676 | 4981.313686
  position moves (skipped) | 271 (0) | 0 (0) | 0 (0) | 66 (5)
  Mandate moves skipped with PoolPriceOff: 0 of 0
  Mandate fees collected by the range, before the share list: 3622.066683; to the share list (1000 bps): 362.206667
  Mandate after the provider left: supply 31489919685751 shares (1000 locked at the first join; curator-fee shares in escrow 31489919684751, with the curator 0), worth 77.567488
  Mandate re-centres: 271; gas of the swaps that carried one: total 119801615, mean 442072, min 407507, max 588145
  Mandate first swaps of a block with no re-centre: 334, mean gas 232087 (gas in one test transaction, warm storage, router included)

[PASS] test_earnings_feeFixedAtBase_arbitrageToChainlink() (gas: 208435444)
Logs:
  EARNINGS, CONTROL, Mandate's fee fixed at the plain fee; arbitrage trades to Chainlink's price
  path: 500 Chainlink ETH / USD rounds 129127208515966897255 to 129127208515966897754, updatedAt 1794970319 to 1795754351
  path extremes: highest 1839.58693806 (entry 322 of the file, from 0), lowest 1548.21837978 (entry 199)
  price: start 1798.23000000 end 1734.60325397 USD per ETH; 499 steps; values in USDC: start at the first price, the rest at the last
  row | Mandate | plain, same width | plain, full range | plain, re-centred
  start value | 991370.251446 | 991370.251446 | 991370.251445 | 991370.251446
  end value (fees included) | 974481.132971 | 976470.470902 | 979000.000692 | 979824.443099
  hold value (the start coins held) | 973984.104960 | 973984.104960 | 973831.431826 | 973984.104960
  end minus start | -16889.118475 | -14899.780544 | -12370.250753 | -11545.808347
  end minus hold | +497.028011 | +2486.365942 | +5168.568866 | +5840.338139
  end / start | 0.982963863954596431 | 0.984970518812454408 | 0.987522067829885566 | 0.988353686899360323
  end / hold | 1.000510304027005052 | 1.002552778766448258 | 1.005307457427522731 | 1.005996338245417109
  provider fees | 3493.256915 | 7831.036350 | 5326.519737 | 8658.544557
  provider fees per dollar of start | 0.003523665260183851 | 0.007899204498599539 | 0.005372886395608683 | 0.008733916056458984
  steps in range | 131 of 499 | 264 of 499 | 499 of 499 | 499 of 499
  arbitrage volume (USDC side) | 5204840.735262 | 10498055.118672 | 607063.434659 | 7228701.867623
  stream volume (USDC side) | 2617902.341582 | 5210616.162627 | 9872499.721560 | 9962032.987694
  stream legs traded of offered | 524 of 524 | 1056 of 1056 | 1996 of 1996 | 1996 of 1996
  fee on arbitrage, USDC-volume-weighted (pips) | 500.000000 | 500.000000 | 500.000000 | 500.000000
  fee on the stream, USDC-volume-weighted (pips) | 500.000000 | 500.000000 | 500.000000 | 500.000000
  fee on all swaps, USDC-volume-weighted (pips) | 500.000000 | 500.000000 | 500.000000 | 500.000000
  fees charged on arbitrage (USDC side x fee) | 2602.420367 | 5249.027559 | 303.531717 | 3614.350933
  fees charged on the stream (USDC side x fee) | 1308.951170 | 2605.308081 | 4936.249860 | 4981.016493
  position moves (skipped) | 238 (0) | 0 (0) | 0 (0) | 66 (4)
  Mandate moves skipped with PoolPriceOff: 0 of 0
  Mandate fees collected by the range, before the share list: 3881.396571; to the share list (1000 bps): 388.139656
  Mandate after the provider left: supply 50426667692180 shares (1000 locked at the first join; curator-fee shares in escrow 50426667691180, with the curator 0), worth 124.237204
  Mandate re-centres: 238; gas of the swaps that carried one: total 105835014, mean 444684, min 411934, max 588623
  Mandate first swaps of a block with no re-centre: 392, mean gas 237788 (gas in one test transaction, warm storage, router included)

[PASS] test_earnings_streamGoesWhereTheFeeIsLower() (gas: 129559548)
Logs:
  EARNINGS, an outside pool at the plain fee takes any dearer stream trade; arbitrage stops at the fee
  path: 500 Chainlink ETH / USD rounds 129127208515966897255 to 129127208515966897754, updatedAt 1794970319 to 1795754351
  path extremes: highest 1839.58693806 (entry 322 of the file, from 0), lowest 1548.21837978 (entry 199)
  price: start 1798.23000000 end 1734.60325397 USD per ETH; 499 steps; values in USDC: start at the first price, the rest at the last
  row | Mandate | plain, same width | plain, full range | plain, re-centred
  start value | 991370.251446 | 991370.251446 | 991370.251445 | 991370.251446
  end value (fees included) | 977321.311958 | 975965.930395 | 978969.123382 | 979738.431019
  hold value (the start coins held) | 973984.104960 | 973984.104960 | 973831.431826 | 973984.104960
  end minus start | -14048.939488 | -15404.321051 | -12401.128063 | -11631.820427
  end minus hold | +3337.206998 | +1981.825435 | +5137.691556 | +5754.326059
  end / start | 0.985828766328716848 | 0.984461586346240010 | 0.987490921736934932 | 0.988266926095438132
  end / hold | 1.003426346468084357 | 1.002034761578661892 | 1.005275750389742996 | 1.005908028713914505
  provider fees | 7042.612077 | 7325.463245 | 5295.609512 | 8375.932423
  provider fees per dollar of start | 0.007103917095280734 | 0.007389230445754421 | 0.005341707101137272 | 0.008448843820745046
  steps in range | 132 of 499 | 265 of 499 | 499 of 499 | 499 of 499
  arbitrage volume (USDC side) | 2391029.976095 | 9441026.637205 | 545962.508090 | 6662647.622362
  stream volume (USDC side) | 279858.983758 | 5253478.608055 | 9872565.352250 | 9962627.372416
  stream legs traded of offered | 56 of 528 | 1059 of 1059 | 1996 of 1996 | 1996 of 1996
  fee on arbitrage, USDC-volume-weighted (pips) | 3227.988349 | 500.000000 | 500.000000 | 500.000000
  fee on the stream, USDC-volume-weighted (pips) | 500.000000 | 500.000000 | 500.000000 | 500.000000
  fee on all swaps, USDC-volume-weighted (pips) | 2942.146422 | 500.000000 | 500.000000 | 500.000000
  fees charged on arbitrage (USDC side x fee) | 7718.216905 | 4720.513318 | 272.981254 | 3331.323811
  fees charged on the stream (USDC side x fee) | 139.929491 | 2626.739304 | 4936.282676 | 4981.313686
  position moves (skipped) | 219 (0) | 0 (0) | 0 (0) | 66 (5)
  Mandate moves skipped with PoolPriceOff: 0 of 0
  Mandate fees collected by the range, before the share list: 7825.124529; to the share list (1000 bps): 782.512452
  Mandate after the provider left: supply 337291296243421 shares (1000 locked at the first join; curator-fee shares in escrow 337291296242421, with the curator 0), worth 833.413380
  Mandate re-centres: 219; gas of the swaps that carried one: total 93898675, mean 428761, min 388727, max 576760
  Mandate first swaps of a block with no re-centre: 119, mean gas 225444 (gas in one test transaction, warm storage, router included)

Suite result: ok. 7 passed; 0 failed; 0 skipped; finished in 5.56s (33.93s CPU time)

Ran 1 test suite in 5.58s (5.56s CPU time): 7 tests passed, 0 failed, 0 skipped (7 total tests)
```

## What the numbers say, on this path

See "The answer first". In the order printed, the hook's range moved 0, 0, 367, 25, 271, 238 and 219 times (skipped 137, 231, 0, 7,
0, 0 and 0, every skip `PoolPriceOff`) and was in range 273, 264, 131, 450, 131, 131 and 132 of 499 steps; the plain pools' rows are
the same as on the build before the round, since no plain pool reads the hook. No run shows the range's management earning more than
a plain position.

## What this is, and what it is not

This IS a replay of one real price path (nine days of Chainlink ETH / USD rounds) through four pools in one local chain, with the
hook's own code, the Ethereum kit's pool settings, Uniswap's own PoolManager bytecode, an arbitrageur and a fixed stream of trades written
into the test, and two runs that change the test's two strongest assumptions one at a time.

It is NOT live trading, and its assumptions decide a lot:

- **Demand does not answer the fee, except in the fifth run.** In six runs every pool takes the whole stream whatever it charges,
  so a dearer pool loses no flow. The fifth run sends any stream trade the hook would charge more than 500 pips to an outside pool
  with no depth limit; real routers compare quotes after price impact and gas, which the test does not model.
- **The market's price is Chainlink's answer, except in the sixth run.** In six runs the arbitrageur trades to the answer the hook
  reads (in three of them only as far as the fee lets it). The sixth run puts Chainlink one round behind; a
  noisier or later feed was not run.
- **Compounding differs by design.** the hook's range and the re-centred plain position put their fees back into the range at each
  move; the never-moved and full-range positions hold their fees outside the range until the end.
- **One path.** 499 steps in which ETH started near its high, fell about 14%, recovered and ended lower. Another path, longer,
  calmer or rising, can give another order. It says nothing about how much flow a live the hook pool will attract.
- There is no gas market, no MEV and no other provider in any pool.

## What the test checks, and how it was tried

The test asserts, on every run:

- every swap's fee, read from the PoolManager's `Swap` event, equals the fee the test predicted from the outside before the swap
  (`settingsOf`, `bookOf`, the oracle, `FeeCurve.gap` and `FeeCurve.lpFee`), and every swap's sender is the router;
- every swap in a plain pool, and every swap through the hook in the control runs, charged exactly 500 pips;
- the never-moved same-width and full-range positions end on the ticks they opened with, with the liquidity they opened with, read
  from the PoolManager, and were never moved;
- in the run to Chainlink, every arbitrage reaches the market price exactly;
- the four pools start with the same dollars.

Each was tried on commit `4bda014`, before the fix round, by breaking the test's own model and running the suite (`python3 /tmp/claude-502/push/gaps-earn-sab.py S1|S2|S3`,
then restored):

| Break | Result |
|---|---|
| S1: take 1 liquidity out of the never-moved same-width position at step 250 | 6 of 6 runs fail: "a never-moved position's liquidity changed: 395532373188578973 != 395532373188578974" |
| S2: the outside fee prediction forgets the gap term | 4 runs fail ("the fee charged is not the fee read before the swap": 660 != 500, 510 != 500, 900 != 500, 660 != 500); the 2 control runs pass, as they should, since their gap slope is 0 |
| S3: the control keeps the hook's move term | the 2 control runs fail: "a pool meant to charge the plain fee charged another: 1520 != 500" |

## Every modelling choice, one line each

- The price path is 500 consecutive Chainlink ETH / USD rounds read once on 2026-11-27 with `getRoundData` through the feed's proxy `0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419`, by `eth_call` at Ethereum block 26504402 through `https://ethereum-rpc.publicnode.com` (public, no key); the file records each round id, answer, startedAt and updatedAt.
- USDC is taken at exactly 1 USD: the test's price source answers ETH / USD alone (the live source divides by Chainlink's USDC / USD feed).
- The coins are test tokens with 18 and 6 decimals, ETH as currency0 as in the Ethereum kit's pool, which uses native ETH.
- The hook's settings are `MainnetKit.poolSettings` and its `WIDTH`, `SPACING` and `FEE_BASE`, read from `script/MainnetKit.s.sol` through a contract that inherits it. Their values are unchanged from commit `2d46345` (2026-11-24) to `ce7dd66` (`git diff 2d46345 HEAD -- script/MainnetKit.s.sol` adds a comment to `SPACING` and the fix round's checks before opening, and changes no value).
- That a pool the kit opened holds these settings is the author's read of the chain, not something the test proves: `test/measure/live-settings.sh` (read only, one `eth_call`, no key) printed `settingsOf` of the pool on the first Ethereum deployment's hook `0x77A34CD9FB3347b4af9894e83bb395c36F2428c8` (the build before the fix round, since replaced; `docs/ON-CHAIN.md`) at Ethereum block 26504906 on 2026-11-27, and every one of the 26 fields was the kit's value or one of `poolSettings`' three arguments (curator, source, shareBps 1000). Anyone can run it again; the split file that sets the share is private and not in this repository.
- The share list is one address at 10,000 bps of the slice; only the slice's size changes what the provider keeps.
- The plain pools charge 0.05% flat, the pool's base, at spacing 10.
- The same-width plain position sits on the exact ticks the hook opened with and holds the same liquidity; the full-range position holds liquidity for the same dollars, half in each coin; the re-centred position starts as the same-width one.
- One step is two blocks 12 seconds apart; the first block's time is the round's updatedAt, or 12 seconds after the last block if that is later.
- Chainlink's answer is fresh at every swap (the source's updatedAt is the block's time), so no step runs on a stale price.
- The hook's fee is predicted before each swap from its own settings and book as min(cap, base + gapSlope x gap + moveSlope x ticks Chainlink moved), with the gap measured from the pool's price before the swap and charged only to swaps moving away from Chainlink (flow 1), and the move carried to a block's later swaps; the prediction is asserted against the fee charged.
- The stream is the same for every pool and every step: twice, sell 5,000 USDC worth of ETH at the step's price, then sell back all the USDC it gave.
- A stream trade has a price limit 300 ticks from the pool's price, and a pool with no liquidity at its price gets no stream (a router that quotes first would send it nothing).
- Every swap is exact-input through Uniswap's `PoolSwapTest` router; no swap carries hook data, so no receipts are written.
- Nothing is parked to wait and no limit order is placed, so the hook's matching and order fills never trade.
- The hook's fees are summed from its own `FeesCollected` events, less its `ShareCredited` events; a plain position's fees are what a zero liquidity change collects (at the end, and at each move for the re-centred one).
- "Fees charged by source" is each swap's USDC side times its fee, summed by arbitrage and stream; the volume-weighted fee is that sum over the USDC side.
- Fees are valued at the last price, as is every end and hold value; the start value is the coins paid in at the first price.
- The curator never calls `settle` during the path; `exit` settles the curator's fee once, at the end, as the hook does for every exit.
- Gas is metered only around the hook's first swap of each block (about 7,500 swaps do not fit the test's gas limit otherwise); it is measured with `gasleft()` around the router call.
- Nothing is written to disk; the tables are printed with `console2`.
