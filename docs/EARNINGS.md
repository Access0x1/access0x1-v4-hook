# What a provider earns per dollar: Mandate against plain positions

Uniswap's advice on the 2026-11-13 call was to measure what a provider earns per dollar against a passive position, and not to
assert it. This page is that measurement: one real price path replayed through four pools that start with the same dollars, six
times, each run changing one thing.

## The answer first

On this path, with the test's model of demand, **Mandate's provider ended above every plain position in all four runs where
Mandate charges its own fee curve. With Mandate's fee fixed at the plain fee (the control), Mandate ended below the re-centred plain
position and the full-range one.** Mandate's lead comes from its fee: arbitrage through Mandate paid 1675.439411 and 1652.464395
pips per USDC-weighted dollar, against 500 in every plain pool. It does not come from where the range sits: a plain position moved
by Mandate's own rule earns what Mandate's range earns before Mandate's curator fee and swap-fee share are taken out.

End value of each provider, USDC, fees included (copied from the output below):

| Run | Mandate | plain, never moved, same width | plain, full range | plain, re-centred by Mandate's rule |
|---|---|---|---|---|
| arbitrage stops where the fee eats the gain | 982196.324444 | 975965.930395 | 978969.123382 | 979738.431019 |
| arbitrage trades to Chainlink's price | 984026.614205 | 976470.470902 | 979000.000692 | 979824.443099 |
| CONTROL: Mandate's fee fixed at 500; arbitrage stops at the fee | 977919.836879 | 975965.930395 | 978969.123382 | 979738.431019 |
| CONTROL: Mandate's fee fixed at 500; arbitrage to Chainlink | 977965.866705 | 976470.470902 | 979000.000692 | 979824.443099 |
| an outside pool at 500 takes any dearer stream trade | 980636.072390 | 975965.930395 | 978969.123382 | 979738.431019 |
| Chainlink one round behind the market | 981467.611042 | 975965.930395 | 978969.123382 | 978799.092288 |

Every pool started with 991370.251446 USDC of value (991370.251445 for the full-range one). Every provider ended below its start,
because ETH fell from 1798.23000000 to 1734.60325397 USD over the path; every provider ended above holding its two coins (end / hold
above 1 in every column of every run).

## What was measured

One price path, 500 consecutive Chainlink ETH / USD rounds on Ethereum (round ids 129127208515966897255 to 129127208515966897754,
updatedAt 1794970319 to 1795754351, 2026-11-18 02:51:59 UTC to 2026-11-27 04:39:11 UTC). ETH went from 1798.23000000 to
1734.60325397 USD. The path's highest answer is 1839.58693806 (entry 322 of the file, counting from 0) and its lowest is
1548.21837978 (entry 199): it starts about 2% under its high, falls about 14% to entry 199, recovers past its start by entry 322, and
ends under its start.

Four pools, each on its own pair of the same two test coins, each starting with the same dollars, half in each coin:

| Pool | What it is |
|---|---|
| Mandate | The live Ethereum ETH/USDC pool's settings, taken from the deploy script that opened it (`MainnetKit.poolSettings`, width `WIDTH` 1200 ticks, spacing 10, fee 0.05% base, + 0.001% per tick of gap, + 0.002% per tick Chainlink moved, cap 1%, curator 20% of the gain above the high-water mark vesting over a day), with the swap-fee share at 1,000 bps. One provider holds every share but the 1,000 locked ones. |
| plain, never moved, same width | A v4 pool with no hook, fee 0.05%, spacing 10, one position on the 1,200 ticks Mandate opened with and the same liquidity, never moved: a never-moved position of the same width, not a passive position in general. |
| plain, full range | The same plain pool with one full-range position for the same dollars. |
| plain, re-centred by Mandate's rule | The same plain pool, a position on Mandate's opening ticks that the test moves with Mandate's own rule: on the first swap of a block, when the range is no longer inside the bounds around Chainlink's tick (`Compass.inside`), not when the pool's price is more than `offsetMax` (120 ticks) from Chainlink's (Mandate refuses that move with PoolPriceOff, so the test skips it too), centred on Chainlink's tick with the same width, its fees put back with it, what does not fit at the pool's price left beside it. No curator fee and no swap-fee share. |

Each of the 499 steps is two blocks. In the first, Chainlink's answer becomes the round's and an arbitrageur trades each pool. In
the second, a fixed stream crosses each pool: twice, sell 5,000 USDC worth of ETH, then sell back the USDC it gave. At the end every
provider leaves (Mandate's `exit`; the plain positions collect their fees, then remove their liquidity) and everything is valued in
USDC at the last round's price.

The six runs:

| Run | What changes |
|---|---|
| `test_earnings_arbitrageStopsAtTheFee` | The arbitrageur stops where the fee eats the gain: Chainlink's price times (1 - fee) or over (1 - fee), with Mandate's fee read from its own curve before each swap. |
| `test_earnings_arbitrageToChainlink` | The arbitrageur trades every pool all the way to Chainlink's price whatever the fee (as `test/utils/Fixture.sol` `_arbitrage`). |
| `test_earnings_feeFixedAtBase_arbitrageStopsAtTheFee` | Control: as the first run, with Mandate's gapSlope and moveSlope set to 0, so Mandate charges 500 pips on every swap like the plain pools. |
| `test_earnings_feeFixedAtBase_arbitrageToChainlink` | Control: as the second run, with the fee fixed the same way. |
| `test_earnings_streamGoesWhereTheFeeIsLower` | Demand that answers the fee: as the first run, but a stream trade that a pool would charge more than 500 pips goes to an outside pool instead. The outside pool is not a pool in the test: it answers at the market price less 0.05%, with no depth limit. |
| `test_earnings_chainlinkOneRoundBehindTheMarket` | The market is one round ahead of Chainlink: the arbitrageur trades to round i while the hook (and the re-centred plain position's rule) reads round i - 1. As the first run otherwise. |

## The command

```sh
forge test --match-path "test/measure/*" -vv
```

Run on 2026-11-27 at commit `4bda0146ee11fc7e878364b3246ad4a2bf281b7b` (branch `final-gaps`) with the test changes uncommitted;
`src/` and `script/` unchanged (`git diff --stat` of both was empty before and after, inside the same locked run), forge 1.8.3,
solc 0.8.38. The test is `test/measure/Earnings.t.sol`; the rounds are `test/measure/eth-usd-rounds.json`, compiled into
`test/measure/EthUsdRounds.sol` by `python3 test/measure/rounds_sol.py` (`--check` fails if the two differ). No fork, no network,
no key.

## What it printed

```
Ran 6 tests for test/measure/Earnings.t.sol:EarningsTest
[PASS] test_earnings_arbitrageStopsAtTheFee() (gas: 294163374)
Logs:
  EARNINGS, arbitrage stops where the fee eats the gain
  path: 500 Chainlink ETH / USD rounds 129127208515966897255 to 129127208515966897754, updatedAt 1794970319 to 1795754351
  path extremes: highest 1839.58693806 (entry 322 of the file, from 0), lowest 1548.21837978 (entry 199)
  price: start 1798.23000000 end 1734.60325397 USD per ETH; 499 steps; values in USDC: start at the first price, the rest at the last
  row | Mandate | plain, same width | plain, full range | plain, re-centred
  start value | 991370.251446 | 991370.251446 | 991370.251445 | 991370.251446
  end value (fees included) | 982196.324444 | 975965.930395 | 978969.123382 | 979738.431019
  hold value (the start coins held) | 973984.104960 | 973984.104960 | 973831.431826 | 973984.104960
  end minus start | -9173.927002 | -15404.321051 | -12401.128063 | -11631.820427
  end minus hold | +8212.219484 | +1981.825435 | +5137.691556 | +5754.326059
  end / start | 0.990746215161672415 | 0.984461586346240010 | 0.987490921736934932 | 0.988266926095438132
  end / hold | 1.008431574439643717 | 1.002034761578661892 | 1.005275750389742996 | 1.005908028713914505
  provider fees | 14048.855576 | 7325.463245 | 5295.609512 | 8375.932423
  provider fees per dollar of start | 0.014171149028840151 | 0.007389230445754421 | 0.005341707101137272 | 0.008448843820745046
  steps in range | 499 of 499 | 265 of 499 | 499 of 499 | 499 of 499
  arbitrage volume (USDC side) | 5955854.485178 | 9441026.637205 | 545962.508090 | 6662647.622362
  stream volume (USDC side) | 9964065.275652 | 5253478.608055 | 9872565.352250 | 9962627.372416
  stream legs traded of offered | 1996 of 1996 | 1059 of 1059 | 1996 of 1996 | 1996 of 1996
  fee on arbitrage, USDC-volume-weighted (pips) | 1675.439411 | 500.000000 | 500.000000 | 500.000000
  fee on the stream, USDC-volume-weighted (pips) | 556.311295 | 500.000000 | 500.000000 | 500.000000
  fee on all swaps, USDC-volume-weighted (pips) | 974.992061 | 500.000000 | 500.000000 | 500.000000
  fees charged on arbitrage (USDC side x fee) | 9978.673333 | 4720.513318 | 272.981254 | 3331.323811
  fees charged on the stream (USDC side x fee) | 5543.122058 | 2626.739304 | 4936.282676 | 4981.313686
  position moves (skipped) | 66 (6) | 0 (0) | 0 (0) | 66 (5)
  Mandate fees collected by the range, before the share list: 15609.839493; to the share list (1000 bps): 1560.983917
  Mandate after the provider left: supply 824120397321590 shares (1000 locked at the first join; curator-fee shares in escrow 824120397320590, with the curator 0), worth 2046.466819
  Mandate re-centres: 66; gas of the swaps that carried one: total 40173967, mean 608696, min 554871, max 657489
  Mandate first swaps of a block with no re-centre: 904, mean gas 266887 (gas in one test transaction, warm storage, router included)

[PASS] test_earnings_arbitrageToChainlink() (gas: 305799296)
Logs:
  EARNINGS, arbitrage trades to Chainlink's price
  path: 500 Chainlink ETH / USD rounds 129127208515966897255 to 129127208515966897754, updatedAt 1794970319 to 1795754351
  path extremes: highest 1839.58693806 (entry 322 of the file, from 0), lowest 1548.21837978 (entry 199)
  price: start 1798.23000000 end 1734.60325397 USD per ETH; 499 steps; values in USDC: start at the first price, the rest at the last
  row | Mandate | plain, same width | plain, full range | plain, re-centred
  start value | 991370.251446 | 991370.251446 | 991370.251445 | 991370.251446
  end value (fees included) | 984026.614205 | 976470.470902 | 979000.000692 | 979824.443099
  hold value (the start coins held) | 973984.104960 | 973984.104960 | 973831.431826 | 973984.104960
  end minus start | -7343.637241 | -14899.780544 | -12370.250753 | -11545.808347
  end minus hold | +10042.509245 | +2486.365942 | +5168.568866 | +5840.338139
  end / start | 0.992592437355984139 | 0.984970518812454408 | 0.987522067829885566 | 0.988353686899360323
  end / hold | 1.010310752705160861 | 1.002552778766448258 | 1.005307457427522731 | 1.005996338245417109
  provider fees | 15384.107378 | 7831.036350 | 5326.519737 | 8658.544557
  provider fees per dollar of start | 0.015518024023376672 | 0.007899204498599539 | 0.005372886395608683 | 0.008733916056458984
  steps in range | 499 of 499 | 264 of 499 | 499 of 499 | 499 of 499
  arbitrage volume (USDC side) | 7282817.014816 | 10498055.118672 | 607063.434659 | 7228701.867623
  stream volume (USDC side) | 9962166.309770 | 5210616.162627 | 9872499.721560 | 9962032.987694
  stream legs traded of offered | 1996 of 1996 | 1056 of 1056 | 1996 of 1996 | 1996 of 1996
  fee on arbitrage, USDC-volume-weighted (pips) | 1652.464395 | 500.000000 | 500.000000 | 500.000000
  fee on the stream, USDC-volume-weighted (pips) | 500.030022 | 500.000000 | 500.000000 | 500.000000
  fee on all swaps, USDC-volume-weighted (pips) | 986.720470 | 500.000000 | 500.000000 | 500.000000
  fees charged on arbitrage (USDC side x fee) | 12034.595812 | 5249.027559 | 303.531717 | 3614.350933
  fees charged on the stream (USDC side x fee) | 4981.382243 | 2605.308081 | 4936.249860 | 4981.016493
  position moves (skipped) | 66 (4) | 0 (0) | 0 (0) | 66 (4)
  Mandate fees collected by the range, before the share list: 17093.452609; to the share list (1000 bps): 1709.345230
  Mandate after the provider left: supply 1005955929472428 shares (1000 locked at the first join; curator-fee shares in escrow 1005955929471428, with the curator 0), worth 2502.671018
  Mandate re-centres: 66; gas of the swaps that carried one: total 40266273, mean 610095, min 561368, max 661883
  Mandate first swaps of a block with no re-centre: 932, mean gas 271206 (gas in one test transaction, warm storage, router included)

[PASS] test_earnings_chainlinkOneRoundBehindTheMarket() (gas: 298562280)
Logs:
  EARNINGS, Chainlink one round behind the market; arbitrage stops at the fee
  path: 500 Chainlink ETH / USD rounds 129127208515966897255 to 129127208515966897754, updatedAt 1794970319 to 1795754351
  path extremes: highest 1839.58693806 (entry 322 of the file, from 0), lowest 1548.21837978 (entry 199)
  price: start 1798.23000000 end 1734.60325397 USD per ETH; 499 steps; values in USDC: start at the first price, the rest at the last
  row | Mandate | plain, same width | plain, full range | plain, re-centred
  start value | 991370.251446 | 991370.251446 | 991370.251445 | 991370.251446
  end value (fees included) | 981467.611042 | 975965.930395 | 978969.123382 | 978799.092288
  hold value (the start coins held) | 973984.104960 | 973984.104960 | 973831.431826 | 973984.104960
  end minus start | -9902.640404 | -15404.321051 | -12401.128063 | -12571.159158
  end minus hold | +7483.506082 | +1981.825435 | +5137.691556 | +4814.987328
  end / start | 0.990011158404686710 | 0.984461586346240010 | 0.987490921736934932 | 0.987319410543473674
  end / hold | 1.007683396519399396 | 1.002034761578661892 | 1.005275750389742996 | 1.004943599493543833
  provider fees | 11067.507350 | 7325.463245 | 5295.609512 | 7093.139762
  provider fees per dollar of start | 0.011163848555932634 | 0.007389230445754421 | 0.005341707101137272 | 0.007154884617179138
  steps in range | 499 of 499 | 265 of 499 | 499 of 499 | 499 of 499
  arbitrage volume (USDC side) | 3536834.870572 | 9441026.637205 | 545962.508090 | 4123180.425795
  stream volume (USDC side) | 9946132.591170 | 5253478.608055 | 9872565.352250 | 9941758.647332
  stream legs traded of offered | 1996 of 1996 | 1059 of 1059 | 1996 of 1996 | 1996 of 1996
  fee on arbitrage, USDC-volume-weighted (pips) | 1524.157178 | 500.000000 | 500.000000 | 500.000000
  fee on the stream, USDC-volume-weighted (pips) | 685.252241 | 500.000000 | 500.000000 | 500.000000
  fee on all swaps, USDC-volume-weighted (pips) | 905.312717 | 500.000000 | 500.000000 | 500.000000
  fees charged on arbitrage (USDC side x fee) | 5390.692256 | 4720.513318 | 272.981254 | 2061.590212
  fees charged on the stream (USDC side x fee) | 6815.609656 | 2626.739304 | 4936.282676 | 4970.879323
  position moves (skipped) | 65 (1) | 0 (0) | 0 (0) | 65 (0)
  Mandate fees collected by the range, before the share list: 12297.230357; to the share list (1000 bps): 1229.723007
  Mandate after the provider left: supply 503788508875228 shares (1000 locked at the first join; curator-fee shares in escrow 503788508874228, with the curator 0), worth 1250.091887
  Mandate re-centres: 65; gas of the swaps that carried one: total 39006043, mean 600092, min 536417, max 658268
  Mandate first swaps of a block with no re-centre: 891, mean gas 277043 (gas in one test transaction, warm storage, router included)

[PASS] test_earnings_feeFixedAtBase_arbitrageStopsAtTheFee() (gas: 299208631)
Logs:
  EARNINGS, CONTROL, Mandate's fee fixed at the plain fee; arbitrage stops at the fee
  path: 500 Chainlink ETH / USD rounds 129127208515966897255 to 129127208515966897754, updatedAt 1794970319 to 1795754351
  path extremes: highest 1839.58693806 (entry 322 of the file, from 0), lowest 1548.21837978 (entry 199)
  price: start 1798.23000000 end 1734.60325397 USD per ETH; 499 steps; values in USDC: start at the first price, the rest at the last
  row | Mandate | plain, same width | plain, full range | plain, re-centred
  start value | 991370.251446 | 991370.251446 | 991370.251445 | 991370.251446
  end value (fees included) | 977919.836879 | 975965.930395 | 978969.123382 | 979738.431019
  hold value (the start coins held) | 973984.104960 | 973984.104960 | 973831.431826 | 973984.104960
  end minus start | -13450.414567 | -15404.321051 | -12401.128063 | -11631.820427
  end minus hold | +3935.731919 | +1981.825435 | +5137.691556 | +5754.326059
  end / start | 0.986432501330979624 | 0.984461586346240010 | 0.987490921736934932 | 0.988266926095438132
  end / hold | 1.004040858468795683 | 1.002034761578661892 | 1.005275750389742996 | 1.005908028713914505
  provider fees | 7535.331532 | 7325.463245 | 5295.609512 | 8375.932423
  provider fees per dollar of start | 0.007600925608781443 | 0.007389230445754421 | 0.005341707101137272 | 0.008448843820745046
  steps in range | 499 of 499 | 265 of 499 | 499 of 499 | 499 of 499
  arbitrage volume (USDC side) | 6656015.780988 | 9441026.637205 | 545962.508090 | 6662647.622362
  stream volume (USDC side) | 9962608.204120 | 5253478.608055 | 9872565.352250 | 9962627.372416
  stream legs traded of offered | 1996 of 1996 | 1059 of 1059 | 1996 of 1996 | 1996 of 1996
  fee on arbitrage, USDC-volume-weighted (pips) | 500.000000 | 500.000000 | 500.000000 | 500.000000
  fee on the stream, USDC-volume-weighted (pips) | 500.000000 | 500.000000 | 500.000000 | 500.000000
  fee on all swaps, USDC-volume-weighted (pips) | 500.000000 | 500.000000 | 500.000000 | 500.000000
  fees charged on arbitrage (USDC side x fee) | 3328.007890 | 4720.513318 | 272.981254 | 3331.323811
  fees charged on the stream (USDC side x fee) | 4981.304102 | 2626.739304 | 4936.282676 | 4981.313686
  position moves (skipped) | 66 (5) | 0 (0) | 0 (0) | 66 (5)
  Mandate fees collected by the range, before the share list: 8372.590563; to the share list (1000 bps): 837.259030
  Mandate after the provider left: supply 397429863418258 shares (1000 locked at the first join; curator-fee shares in escrow 397429863417258, with the curator 0), worth 982.610864
  Mandate re-centres: 66; gas of the swaps that carried one: total 40243348, mean 609747, min 557364, max 663067
  Mandate first swaps of a block with no re-centre: 907, mean gas 271431 (gas in one test transaction, warm storage, router included)

[PASS] test_earnings_feeFixedAtBase_arbitrageToChainlink() (gas: 306245261)
Logs:
  EARNINGS, CONTROL, Mandate's fee fixed at the plain fee; arbitrage trades to Chainlink's price
  path: 500 Chainlink ETH / USD rounds 129127208515966897255 to 129127208515966897754, updatedAt 1794970319 to 1795754351
  path extremes: highest 1839.58693806 (entry 322 of the file, from 0), lowest 1548.21837978 (entry 199)
  price: start 1798.23000000 end 1734.60325397 USD per ETH; 499 steps; values in USDC: start at the first price, the rest at the last
  row | Mandate | plain, same width | plain, full range | plain, re-centred
  start value | 991370.251446 | 991370.251446 | 991370.251445 | 991370.251446
  end value (fees included) | 977965.866705 | 976470.470902 | 979000.000692 | 979824.443099
  hold value (the start coins held) | 973984.104960 | 973984.104960 | 973831.431826 | 973984.104960
  end minus start | -13404.384741 | -14899.780544 | -12370.250753 | -11545.808347
  end minus hold | +3981.761745 | +2486.365942 | +5168.568866 | +5840.338139
  end / start | 0.986478931840602907 | 0.984970518812454408 | 0.987522067829885566 | 0.988353686899360323
  end / hold | 1.004088117788291344 | 1.002552778766448258 | 1.005307457427522731 | 1.005996338245417109
  provider fees | 7789.282273 | 7831.036350 | 5326.519737 | 8658.544557
  provider fees per dollar of start | 0.007857086957812837 | 0.007899204498599539 | 0.005372886395608683 | 0.008733916056458984
  steps in range | 499 of 499 | 264 of 499 | 499 of 499 | 499 of 499
  arbitrage volume (USDC side) | 7221189.438933 | 10498055.118672 | 607063.434659 | 7228701.867623
  stream volume (USDC side) | 9962011.486134 | 5210616.162627 | 9872499.721560 | 9962032.987694
  stream legs traded of offered | 1996 of 1996 | 1056 of 1056 | 1996 of 1996 | 1996 of 1996
  fee on arbitrage, USDC-volume-weighted (pips) | 500.000000 | 500.000000 | 500.000000 | 500.000000
  fee on the stream, USDC-volume-weighted (pips) | 500.000000 | 500.000000 | 500.000000 | 500.000000
  fee on all swaps, USDC-volume-weighted (pips) | 500.000000 | 500.000000 | 500.000000 | 500.000000
  fees charged on arbitrage (USDC side x fee) | 3610.594719 | 5249.027559 | 303.531717 | 3614.350933
  fees charged on the stream (USDC side x fee) | 4981.005743 | 2605.308081 | 4936.249860 | 4981.016493
  position moves (skipped) | 66 (4) | 0 (0) | 0 (0) | 66 (4)
  Mandate fees collected by the range, before the share list: 8654.758046; to the share list (1000 bps): 865.475773
  Mandate after the provider left: supply 402088913965572 shares (1000 locked at the first join; curator-fee shares in escrow 402088913964572, with the curator 0), worth 994.177113
  Mandate re-centres: 66; gas of the swaps that carried one: total 40287749, mean 610420, min 561478, max 662302
  Mandate first swaps of a block with no re-centre: 932, mean gas 271595 (gas in one test transaction, warm storage, router included)

[PASS] test_earnings_streamGoesWhereTheFeeIsLower() (gas: 286242887)
Logs:
  EARNINGS, an outside pool at the plain fee takes any dearer stream trade; arbitrage stops at the fee
  path: 500 Chainlink ETH / USD rounds 129127208515966897255 to 129127208515966897754, updatedAt 1794970319 to 1795754351
  path extremes: highest 1839.58693806 (entry 322 of the file, from 0), lowest 1548.21837978 (entry 199)
  price: start 1798.23000000 end 1734.60325397 USD per ETH; 499 steps; values in USDC: start at the first price, the rest at the last
  row | Mandate | plain, same width | plain, full range | plain, re-centred
  start value | 991370.251446 | 991370.251446 | 991370.251445 | 991370.251446
  end value (fees included) | 980636.072390 | 975965.930395 | 978969.123382 | 979738.431019
  hold value (the start coins held) | 973984.104960 | 973984.104960 | 973831.431826 | 973984.104960
  end minus start | -10734.179056 | -15404.321051 | -12401.128063 | -11631.820427
  end minus hold | +6651.967430 | +1981.825435 | +5137.691556 | +5754.326059
  end / start | 0.989172381317329964 | 0.984461586346240010 | 0.987490921736934932 | 0.988266926095438132
  end / hold | 1.006829646804424170 | 1.002034761578661892 | 1.005275750389742996 | 1.005908028713914505
  provider fees | 11619.816815 | 7325.463245 | 5295.609512 | 8375.932423
  provider fees per dollar of start | 0.011720965802687223 | 0.007389230445754421 | 0.005341707101137272 | 0.008448843820745046
  steps in range | 499 of 499 | 265 of 499 | 499 of 499 | 499 of 499
  arbitrage volume (USDC side) | 5489237.544158 | 9441026.637205 | 545962.508090 | 6662647.622362
  stream volume (USDC side) | 7331462.041247 | 5253478.608055 | 9872565.352250 | 9962627.372416
  stream legs traded of offered | 1467 of 1996 | 1059 of 1059 | 1996 of 1996 | 1996 of 1996
  fee on arbitrage, USDC-volume-weighted (pips) | 1670.027692 | 500.000000 | 500.000000 | 500.000000
  fee on the stream, USDC-volume-weighted (pips) | 500.000000 | 500.000000 | 500.000000 | 500.000000
  fee on all swaps, USDC-volume-weighted (pips) | 1000.952377 | 500.000000 | 500.000000 | 500.000000
  fees charged on arbitrage (USDC side x fee) | 9167.178712 | 4720.513318 | 272.981254 | 3331.323811
  fees charged on the stream (USDC side x fee) | 3665.731020 | 2626.739304 | 4936.282676 | 4981.313686
  position moves (skipped) | 66 (3) | 0 (0) | 0 (0) | 66 (5)
  Mandate fees collected by the range, before the share list: 12910.907537; to the share list (1000 bps): 1291.090722
  Mandate after the provider left: supply 669339608256383 shares (1000 locked at the first join; curator-fee shares in escrow 669339608255383, with the curator 0), worth 1659.481266
  Mandate re-centres: 66; gas of the swaps that carried one: total 39887810, mean 604360, min 551795, max 654785
  Mandate first swaps of a block with no re-centre: 865, mean gas 270109 (gas in one test transaction, warm storage, router included)

Suite result: ok. 6 passed; 0 failed; 0 skipped; finished in 5.33s (28.77s CPU time)
```

## What the numbers say, on this path

- **The fee is the difference.** With the fee curve on, arbitrage through Mandate paid 1675.439411 pips per USDC-weighted dollar
  when the arbitrageur stops at the fee and 1652.464395 when it trades to Chainlink, against 500.000000 in every plain pool; the
  stream paid 556.311295 and 500.030022. Mandate's arbitrage fees were 9978.673333 and 12034.595812 USDC, against 3331.323811 and
  3614.350933 for the re-centred plain position with almost the same arbitrage volume.
- **The control says the range's placement adds nothing by itself.** With Mandate's fee fixed at 500, Mandate's arbitrage volume
  (6656015.780988 and 7221189.438933) and stream volume (9962608.204120 and 9962011.486134) are within a few hundred dollars of
  the re-centred plain position's (6662647.622362, 7228701.867623; 9962627.372416, 9962032.987694), and Mandate ends 1818.594140
  and 1858.576394 USDC below it (differences of the printed end values). That gap is about what Mandate's management takes: the curator's escrowed shares (worth
  982.610864 and 994.177113) plus the swap-fee share (837.259030 and 865.475773). Added back, the first control gives
  977919.836879 + 982.610864 + 837.259030 = 979739.706773 against the re-centred plain position's 979738.431019 (this sum is
  arithmetic on the printed figures, not a printed figure).
- **Against the never-moved position of the same width,** Mandate (and the re-centred plain position) were in range 499 of 499
  steps where it was in range 265 of 499 (264 in the run to Chainlink), so it took the stream about half the time (1059 and 1056
  legs offered, against 1996). With the fee fixed, Mandate still ends above it (977919.836879 against 975965.930395, 977965.866705
  against 976470.470902): staying in range beat sitting out of range on this path.
- **When demand answers the fee,** Mandate kept 1467 of 1996 stream legs and its stream volume fell from 9964065.275652 to
  7331462.041247; its end value fell from 982196.324444 to 980636.072390, still above the re-centred plain position's
  979738.431019. The plain pools never charge more than 500, so their rows do not change.
- **When Chainlink is one round behind the market,** Mandate's arbitrage volume fell from 5955854.485178 to 3536834.870572 and its
  stream fee rose to 685.252241 pips (read from the curve, not measured apart: the gap term charges stream swaps that move away from a Chainlink price that is now late); it ended
  at 981467.611042, above the re-centred plain position (978799.092288), which reads the same late price to move. The never-moved
  and full-range positions do not read Chainlink, so their rows are those of the first run.
- **What Mandate's figures already have taken out:** the swap-fee share (1000 bps of the fees the range collected) and the
  curator's fee, which `exit` settles first (the shares stay in the pool, in escrow for the curator). The Mandate column is what
  the provider left with.
- **What the range moving costs:** 65 or 66 re-centres in each run. In the first run the swaps that carried one used 608696 gas on
  average against 266887 for a first swap of a block that did not re-centre. That gas is paid by the swapper whose swap triggers it,
  not by the provider, and it is not in the dollar figures. These are gas figures inside one test transaction with warm storage and
  the test router included; the cold figures from `snapshots/mandate.json` are the ones in the README. They are higher than the
  ones this page printed before the fourth pool and the per-swap checks were added (589039 and 248146 in the same run, with `src/`
  unchanged); the cause of that difference is not established, so neither set is a figure for a live swap.

## What this is, and what it is not

This IS a replay of one real price path (nine days of Chainlink ETH / USD rounds) through four pools in one local chain, with the
hook's own code, the live pool's settings, Uniswap's own PoolManager bytecode, an arbitrageur and a fixed stream of trades written
into the test, and two runs that change the test's two strongest assumptions one at a time.

It is NOT live trading, and its assumptions decide a lot:

- **Demand does not answer the fee, except in the fifth run.** In five runs every pool takes the whole stream whatever it charges,
  so a dearer pool loses no flow. The fifth run sends any stream trade Mandate would charge more than 500 pips to an outside pool
  with no depth limit; real routers compare quotes after price impact and gas, which the test does not model.
- **The market's price is Chainlink's answer, except in the sixth run.** In five runs the arbitrageur trades to the answer the hook
  reads, so Mandate's range is centred on the market's own price at every step. The sixth run puts Chainlink one round behind; a
  noisier or later feed was not run.
- **Compounding differs by design.** Mandate's range and the re-centred plain position put their fees back into the range at each
  move; the never-moved and full-range positions hold their fees outside the range until the end.
- **One path.** 499 steps in which ETH started near its high, fell about 14%, recovered and ended lower. Another path, longer,
  calmer or rising, can give another order. It says nothing about how much flow a live Mandate pool will attract.
- There is no gas market, no MEV and no other provider in any pool.

## What the test checks, and how it was tried

The test asserts, on every run:

- every swap's fee, read from the PoolManager's `Swap` event, equals the fee the test predicted from the outside before the swap
  (`settingsOf`, `bookOf`, the oracle, `FeeCurve.gap` and `FeeCurve.lpFee`), and every swap's sender is the router;
- every swap in a plain pool, and every Mandate swap in the control runs, charged exactly 500 pips;
- the never-moved same-width and full-range positions end on the ticks they opened with, with the liquidity they opened with, read
  from the PoolManager, and were never moved;
- in the run to Chainlink, every arbitrage reaches the market price exactly;
- the four pools start with the same dollars.

Each was tried by breaking the test's own model and running the suite (`python3 /tmp/claude-502/push/gaps-earn-sab.py S1|S2|S3`,
then restored):

| Break | Result |
|---|---|
| S1: take 1 liquidity out of the never-moved same-width position at step 250 | 6 of 6 runs fail: "a never-moved position's liquidity changed: 395532373188578973 != 395532373188578974" |
| S2: the outside fee prediction forgets the gap term | 4 runs fail ("the fee charged is not the fee read before the swap": 660 != 500, 510 != 500, 900 != 500, 660 != 500); the 2 control runs pass, as they should, since their gap slope is 0 |
| S3: the control keeps Mandate's move term | the 2 control runs fail: "a pool meant to charge the plain fee charged another: 1520 != 500" |

## Every modelling choice, one line each

- The price path is 500 consecutive Chainlink ETH / USD rounds read once on 2026-11-27 with `getRoundData` through the feed's proxy `0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419`, by `eth_call` at Ethereum block 26504402 through `https://ethereum-rpc.publicnode.com` (public, no key); the file records each round id, answer, startedAt and updatedAt.
- USDC is taken at exactly 1 USD: the test's price source answers ETH / USD alone (the live source divides by Chainlink's USDC / USD feed).
- The coins are test tokens with 18 and 6 decimals, ETH as currency0 as in the live pool; the live pool uses native ETH.
- Mandate's settings are `MainnetKit.poolSettings` and its `WIDTH`, `SPACING` and `FEE_BASE`, read from `script/MainnetKit.s.sol` through a contract that inherits it. Those lines are unchanged from commit `2d46345` (2026-11-24) to `4bda014` (`git diff 2d46345 HEAD -- script/MainnetKit.s.sol` touches none of them).
- That the live pool holds these settings is the author's read of the chain, not something the test proves: `test/measure/live-settings.sh` (read only, one `eth_call`, no key) printed `settingsOf` of the live pool on hook `0x77A34CD9FB3347b4af9894e83bb395c36F2428c8` at Ethereum block 26504906 on 2026-11-27, and every one of the 26 fields was the kit's value or one of `poolSettings`' three arguments (curator, source, shareBps 1000). Anyone can run it again; the split file that sets the share is private and not in this repository.
- The share list is one address at 10,000 bps of the slice; only the slice's size changes what the provider keeps.
- The plain pools charge 0.05% flat, the Mandate pool's base, at spacing 10.
- The same-width plain position sits on the exact ticks Mandate opened with and holds the same liquidity; the full-range position holds liquidity for the same dollars, half in each coin; the re-centred position starts as the same-width one.
- One step is two blocks 12 seconds apart; the first block's time is the round's updatedAt, or 12 seconds after the last block if that is later.
- Chainlink's answer is fresh at every swap (the source's updatedAt is the block's time), so no step runs on a stale price.
- Mandate's fee is predicted before each swap from its own settings and book as min(cap, base + gapSlope x gap + moveSlope x ticks Chainlink moved), with the gap measured from the pool's price before the swap and charged only to swaps moving away from Chainlink (flow 1), and the move carried to a block's later swaps; the prediction is asserted against the fee charged.
- The stream is the same for every pool and every step: twice, sell 5,000 USDC worth of ETH at the step's price, then sell back all the USDC it gave.
- A stream trade has a price limit 300 ticks from the pool's price, and a pool with no liquidity at its price gets no stream (a router that quotes first would send it nothing).
- Every swap is exact-input through Uniswap's `PoolSwapTest` router; no swap carries hook data, so no receipts are written.
- Nothing is parked to wait and no limit order is placed, so Mandate's matching and order fills never trade.
- Mandate's fees are summed from its own `FeesCollected` events, less its `ShareCredited` events; a plain position's fees are what a zero liquidity change collects (at the end, and at each move for the re-centred one).
- "Fees charged by source" is each swap's USDC side times its fee, summed by arbitrage and stream; the volume-weighted fee is that sum over the USDC side.
- Fees are valued at the last price, as is every end and hold value; the start value is the coins paid in at the first price.
- The curator never calls `settle` during the path; `exit` settles the curator's fee once, at the end, as the hook does for every exit.
- Gas is metered only around Mandate's first swap of each block (about 7,500 swaps do not fit the test's gas limit otherwise); it is measured with `gasleft()` around the router call.
- Nothing is written to disk; the tables are printed with `console2`.
