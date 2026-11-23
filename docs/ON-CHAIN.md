# What is on chain

Every contract named here is immutable: nothing in this repository, and no key, can change or remove it. Each address is copied from
`deployments/1301.mandate.json` or from that file's git history, never typed. Testnet only: nothing here holds real money.

## Unichain Sepolia (chain 1301): the hook in use

Built from commit `d42bacb`; the sent bytes equal a rebuild of it and every contract is source-verified. Deployer nonces 201 to 208
(block 68409524) sent the hook, its price source and its libraries; nonces 209 and 210 the strategy registry and the stats helper;
nonces 214 to 216 (block 68419169) opened and seeded the public test pool.

| Contract | Address |
|---|---|
| Mandate (the hook, address bits `0x28C8`) | `0x2a66693F77B68fefAF8C4d4f5646FEa3618968C8` |
| ChainlinkSource (the price source: native ETH and Circle's test USDC) | `0xEb058222b2BA213696D1E03CC0B96a7849Db4970` |
| Curation (linked library, `src/libraries/Curation.sol`) | `0x2D1d0C39Cbb0cCCb08E66E869a84Be1338424F27` |
| Money (linked library, `src/libraries/Money.sol`) | `0xa4654bBd56D9452Aa17CED87fBbeDa765d38Da9A` |
| Opening (linked library, `src/libraries/Opening.sol`) | `0xe0a7ca57c90D541d35E6AcC0Da68e1E9602A35C8` |
| Orders (linked library, `src/libraries/Orders.sol`) | `0x841e240463238662534DA0C280873fF3610f9a33` |
| Swapping (linked library, `src/libraries/Swapping.sol`) | `0x29548395Dab84D5Fc3E72F11eCCc42b27bB7afBe` |
| Waits (linked library, `src/libraries/Waits.sol`) | `0xC81580d35bdA2845EED20221A63e6d24E8f8ce09` |
| StrategyRegistry | `0xbDfE238CDf0c5497Af008ba9CeC5dE8a1034f236` |
| MandateStats (the stats helper) | `0x3140fC44ab369853D633e39e10698Dc14AA5628F` |
| Uniswap v4 PoolManager (Uniswap's own) | `0x00B036B58a818B1BC34d502D3fE730Db729e62AC` |

**The public test pool**: pool id `0x60ab8c4b22144ca2af2160062505c7fefd4ef5ca996c2d14a6e278401c3b432f`: native ETH and Circle's test USDC
(`0x31d0220469e10c4E71834a79b1f276d740d3768F`), a changing fee (`0x800000`), tick spacing 40, opened 2026-11-22 with the pot on its lists
(7 owner-signed transactions, nonces 219 to 225, all status 1; their hashes are `ethUsdc.transactions` in the record). **The pot**
(HumanRebate) `0xd11c2bD99Fff11C5C040c056776e05fa39c4316E`, owned by the Safe `0x303dD8247D4F33E57564714e410cEdF66af65c12`, names no
human check yet: it fills from its list share and pays nobody until the Safe names one. The pages at
[access0x1.com/hook](https://access0x1.com/hook) and `app/deployment.json` point at this pool.

**Known about this deployment.** It was built before the rule that waiting swaps never fill while the PoolManager charges a protocol
fee in that direction (FIXES.md, 2026-11-21). The rule changes nothing on this pool: its protocol fee read 0 in both directions at block 68,432,514.
A mainnet deployment is built from `main`, which has the rule.

## Superseded, still on chain (nothing points at them)

1. **The spacing-20 ETH/USDC test pool** on the same hook: pool id `0x28c72b0e782b37cc59b91fae109b1aaec7e767ba38a6ba9a658a852349ad0150`, a changing fee,
   tick spacing 20, an opening range of 2,000 ticks, seeded with 0.002351447814999798 ETH and 4.045420 USDC (nonces 214 to 216); replaced on
   2026-11-22 by the pot's pool above.
1. **The first ETH/USDC test pool** on the same hook: pool id `0x82c5b15645b1fd683408d2d14b3c48ce14b05de69fefc380d6b6a1861726e4a9`, tick spacing 10, a range of 400 ticks,
   opened and seeded at nonces 211 to 213 (block 68410251) with 0.002364196797539964 ETH and 4.182618 USDC. Chainlink's price moved out of its range on 2026-11-21
   (pool 1,655.24, Chainlink 1,698.45, 258 ticks apart, limit 60), so joins pause there until Chainlink's price comes back inside; leaving stays open, as on every pool.
2. **The 2026-11-20 deployment** (nonces 183 to 200): hook `0xAd281312445679356e73C34De46e36Bf77f628c8`, price source `0xa9C3AaA0bca5f894bD5099Ef0308E28881C21186`, demo coins
   tETH `0xC65975cbF84CF63541F9A512dB88dE6D03b3e2b1` and tUSDC `0xd3363D7417921a8dc96C1f5a89405a0C87a3DDAE`, pool `0x7de7d247fb38e9b873d6cdf784ecda99fd09355c62bd64635330df24bff2fdaa`. Built before that night's
   changes (a wait's limit and expiry, `placeFor` / `takeFor`, StockGate's fixes, AgentFloat). Curation and Opening did not change, so the
   deployment above reuses those two library addresses. Its record is in git history before `e4fb965`.
3. **The 2026-11-20 test send** (nonces 165 to 182): hook `0x8402c7cD80598F3ec21E7f700b27bbEd293168C8`, price source `0x103eA4b46C190396EE9582524aBA1E156b665344`, tETH
   `0x4de50047cBE0EE3fd7a488ba47D71E28b7849769`, tUSDC `0xc8fFD7D034752A5f071e2D67Db5F7F663cd4b4F7`, pool `0x5ddbb97837925e7c99a6461e7c21174b0bc6c0d54e1813a775f2713aa83e0c60`. Built from a half-edited
   `src/` before the static-analysis fixes; replaced the same day.
4. **The earlier two-hook kit** (2026-11-14, before this design): routed hook `0xFD1600C94658C1cBe3DDba293aafbb01b2A8E8C0` (bits `0x28C0`), CoW hook
   `0x5b6960Fa2DCfAbB8ff0692C02Bc0642e8A0da888` (bits `0x2888`), lens `0x82f7126f657A9FF55FE1607D9e2BA0E027470A41`, price source `0xF6e45bC345E05FEA3D53c1d14Ce4D10785aa7cf8`, registry
   `0xE204E9Efb9745400C7792068381c928077Cc7b66`, strategy `0xeB8e14d976daBb6B951B18bA352E5bb49bA32364`. Its source is the git tag `archive/two-hook-kit-2026-11-14`.
