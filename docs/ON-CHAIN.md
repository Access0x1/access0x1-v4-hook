# What is on chain

Every contract named here is immutable: nothing in this repository, and no key, can change or remove it. Each address is copied from
a chain record (`deployments/1.mandate.json` for Ethereum, `deployments/8453.mandate.json` for Base, `deployments/130.mandate.json` for Unichain, `deployments/4663.mandate.json` for Robinhood Chain, `deployments/1301.mandate.json`
for Unichain Sepolia) or from that file's
git history, never typed; `python3 script/on-chain-check.py` fails when this page lacks an address of any record.

## Ethereum (chain 1): the main network

**The fixed build's kit is live since 2026-11-28; its pool is not open yet.** This is the build the four in-house cold reads
of 2026-11-27 read (`docs/PROOF.md`, "The four cold reads"; the fourth found no high and no medium). The deployer sent 13
transactions at nonces 78 to 90 (blocks 26516234 to 26516252, all status 1) through a private send endpoint; their hashes are
`kitTransactions` in `deployments/1.mandate.json`, the record's commit is `329c327`, and the hook's code on chain is 23973 bytes,
the size of the build. All 12 contracts match on Sourcify; on Etherscan 9 were verified by the run, and the pot, the tip jar and the
floor helper read as verified by their likeness to the first deployment's, shown with this deployment's constructor arguments.
`python3 script/hooklist-check.py ethereum 0xBd5A8F88C5e55A84b030c4D14EA21DF4Da1CA8C8` printed `hooklist-check: 11 ok, 0 failed`.

| Contract | Address |
|---|---|
| Mandate (the hook, address bits `0x28C8`) | `0xBd5A8F88C5e55A84b030c4D14EA21DF4Da1CA8C8` |
| ChainlinkSource (the price source) | `0xfdE89667752BAE3435b6F3DAb0396263576D2224` |
| Curation (linked library, `src/libraries/Curation.sol`) | `0x06b95B98BB6Fa359193B065478c5dF562EA0fE29` |
| Money (linked library, `src/libraries/Money.sol`) | `0x5795e590366f58Dbed4883b39DDbCC80f481249E` |
| Opening (linked library, `src/libraries/Opening.sol`) | `0x60767f81C01396ec0acf751aBf061D7B1aE948C6` |
| Orders (linked library, `src/libraries/Orders.sol`) | `0x841e240463238662534DA0C280873fF3610f9a33` |
| Swapping (linked library, `src/libraries/Swapping.sol`) | `0x2FeA09f4963f862A7069A8fefA418fed931CD3B8` |
| Waits (linked library, `src/libraries/Waits.sol`) | `0x90dbc3A63630e85BF06f3613bdC7B34A501901f3` |
| MandateStats (the stats helper) | `0x310B69e9F2e729f955246e7350E131590718cC7e` |
| HumanRebate (the pot) | `0x791a9261e31Cb0fa15406086526aAb0914c218b3` |
| TipJar (donate; the draw once its human check and VRF subscription are named) | `0x81BA421066119C88C3d7109A447e1ae35caB871C` |
| FloorToDollars | `0xE74B03D481315d8De205fFda33ec93734C16d6C8` |
| The Safe (owner of the price source and of the pot's terms; the same Safe as the first deployment's) | `0x303dD8247D4F33E57564714e410cEdF66af65c12` |
| The deployer | `0xa121e1ef31bbf0826aa67dc01e7977e80af58d73` |
| Uniswap v4 PoolManager (Uniswap's own) | `0x000000000004444c5dc75cB358380D2e3dE08A90` |

**The pool follows a day later.** The price source counts a coin one day after it is listed, so the ETH/USDC pool and its first
deposit (stage 2: open, approve, join and the pot's terms through the Safe, in one run) go out about a day after the kit. Its id on the
fork rehearsal is `0xa622ac6ec3d1bb6af09a0a253846f32ee2a918d48d1d532f87c584b733c646c8` (rehearsed, not live); the record names the
pool once it is sent and read back.

**Not set up yet on this kit.** World ID's payback: the pot's `human()` reads `0x0000000000000000000000000000000000000000` (read at
block 26516365), so no swap through the pot is paid back until the Safe names a human check on it. The daily draw: the tip jar's
`human()` and `subId()` read 0 at the same block, so the draw cannot run and the site does not build its page; the jar takes donations.

## Base (chain 8453): a main network

**The one-address kit is live since 2026-11-29; its pool is not open yet.** The deployer sent 8 transactions at nonces 137 to 144 (blocks 63886415 to 63886481, every receipt status 1, 16149282 gas in all); their hashes are in `deployments/8453.mandate.json`. Every contract but the libraries and the Safe was created by CREATE3 through CreateX, so the hook has the same address on every main network, with no proxy in front of it and nothing upgradeable. Sourcify matches all 12 contracts. Basescan holds the source of all 12; for six of them it shows the constructor arguments of an earlier copy of the same code, and the exact arguments are in the record and on Sourcify. Read back from the chain on 2026-11-29.

| Contract | Address |
|---|---|
| Mandate (the hook, address bits `0x28C8`; the same address on Ethereum, Unichain and Robinhood Chain) | `0x0e35514B94E46FBd75Db57606173f72B3E0628c8` |
| ChainlinkSource (the price source) | `0x3A196208Dc29f3dB42A3E0AF50E6eFBAc00AA808` |
| Curation (linked library, `src/libraries/Curation.sol`) | `0x06b95B98BB6Fa359193B065478c5dF562EA0fE29` |
| Money (linked library, `src/libraries/Money.sol`) | `0x5795e590366f58Dbed4883b39DDbCC80f481249E` |
| Opening (linked library, `src/libraries/Opening.sol`) | `0x60767f81C01396ec0acf751aBf061D7B1aE948C6` |
| Orders (linked library, `src/libraries/Orders.sol`) | `0x841e240463238662534DA0C280873fF3610f9a33` |
| Swapping (linked library, `src/libraries/Swapping.sol`) | `0x2FeA09f4963f862A7069A8fefA418fed931CD3B8` |
| Waits (linked library, `src/libraries/Waits.sol`) | `0x90dbc3A63630e85BF06f3613bdC7B34A501901f3` |
| MandateStats (the stats helper) | `0x7B0E70356a7653451dF96a948F3eF0E2CA940317` |
| HumanRebate (the pot) | `0xaB93895aa49C50977aAe7fddB2780fD74D62F2a9` |
| TipJar (donate; the draw once its VRF subscription is named) | `0x90C479cD92DE3d0FDCC90fd4dE7b76642a3ab8EB` |
| FloorToDollars | `0xe15Aa833eDB31b0bc45547E272388De5aFb3920e` |
| CredentialSbt (World ID's badges) | `0x74Ee632b405B06b6b57832ecd4B800E2da5a6343` |
| HumanCheck (reads the badges) | `0xd18C5FeDC0F13AA912f57a1194e62D68987E5f7F` |
| The Safe (owner of the price source and of the pot's terms) | `0x303dD8247D4F33E57564714e410cEdF66af65c12` |
| The deployer | `0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73` |
| CreateX (the factory every contract but the libraries and the Safe went through, by CREATE3; not ours) | `0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed` |
| Uniswap v4 PoolManager (Uniswap's own) | `0x498581fF718922c3f8e6A244956aF099B2652b2b` |

**The pool follows an hour later.** The price source counts a coin one hour after it is listed (`MainnetKit.WAIT`), so the ETH/USDC pool and its first deposit (stage 2, in one run) can go out from 2026-11-29 16:54:31 UTC.

**World ID's payback is set up.** The deployer sent 4 transactions at nonces 145 to 148 (blocks 63900048 to 63900073, every receipt status 1): the badges, the Safe's grant of the issuer role to `0x39a5774e0d3f4c9c0b941bb0c1bdb0e11adafd4a`, the check, and the Safe's `setHuman` on the pot. The pot's `human()` reads `0xd18C5FeDC0F13AA912f57a1194e62D68987E5f7F` and can never be named again. The pot pays a wallet that holds the badge a tenth of the pool's lowest fee on its swaps through the pot. Both contracts are verified on Sourcify and Basescan.

**Not set up yet on this kit.** The daily draw: the tip jar names no VRF subscription, so the draw cannot run; DONATE works.

**Replaced.** The kit sent earlier on 2026-11-29 (hook `0xB78b06BBDCAA5797204FC1e32E4E15D86C32a8c8`, 15 transactions at nonces 121 to 135) stays on the network, unused: no pool was opened on it and it holds no funds. Its record is at git tag `kits-separate-addresses-2026-11-29`.

## Unichain (chain 130): a main network

**The fixed build's kit is live since 2026-11-29; its pool is not open yet.** The deployer sent 14 transactions at nonces 40 to 53 (blocks 65211378 to 65211409, every receipt status 1, 36499344 gas in all); their hashes are `kitTransactions` in `deployments/130.mandate.json`, the record's commit is `b0deec2`, and the hook's code on chain is 23973 bytes, the size of the build. All 11 contracts match on Sourcify and all 11 are verified on the explorer (`explorer: 11 of 11 verified`), read on 2026-11-29. The run's own tool verified 9 of 11 and ended on that before the record was written; `bash script/mainnet.sh unichain finish kit` (it sends nothing) checked every receipt, wrote the record, read the kit back and submitted the two left.

| Contract | Address |
|---|---|
| Mandate (the hook, address bits `0x28C8`) | `0x9941b43d1807E71D6fF6b7EBad8066Dedb7a28C8` |
| ChainlinkSource (the price source) | `0xc0007E820D410654ad038e2428f181849b9E4aC1` |
| Curation (linked library, `src/libraries/Curation.sol`) | `0x06b95b98bb6fa359193b065478c5df562ea0fe29` |
| Money (linked library, `src/libraries/Money.sol`) | `0x5795e590366f58dbed4883b39ddbcc80f481249e` |
| Opening (linked library, `src/libraries/Opening.sol`) | `0x60767f81c01396ec0acf751abf061d7b1ae948c6` |
| Orders (linked library, `src/libraries/Orders.sol`) | `0x841e240463238662534da0c280873ff3610f9a33` |
| Swapping (linked library, `src/libraries/Swapping.sol`) | `0x2fea09f4963f862a7069a8fefa418fed931cd3b8` |
| Waits (linked library, `src/libraries/Waits.sol`) | `0x90dbc3a63630e85bf06f3613bdc7b34a501901f3` |
| MandateStats (the stats helper) | `0x06dCAe57DA4E774748865D734097C69BF484B788` |
| HumanRebate (the pot) | `0x994011fF20DF033FB35E67FEdFb17F647Bf66635` |
| TipJar (donate; the draw once its human check and VRF subscription are named) | `0x60a4D48A982a28B288522e899669024f33F03314` |
| The Safe (owner of the price source and of the pot's terms; the same Safe as Ethereum's) | `0x303dD8247D4F33E57564714e410cEdF66af65c12` |
| The deployer | `0xa121e1ef31bbf0826aa67dc01e7977e80af58d73` |
| Uniswap v4 PoolManager (Uniswap's own) | `0x1F98400000000000000000000000000000000004` |

**The pool follows a day later.** The price source counts a coin one day after it is listed, so the ETH/USDC pool and its first deposit (stage 2, in one run) can go out from 2026-11-30 13:42:48 UTC at the earliest. The pool's id on the fork rehearsal is `0x9a4e01c1f1bf95c14f5958ed383318f21c13c99ac7231bb756bbfa2220cab732` (rehearsed, not live). There is no floor helper on this network (NFTX's flETH is not on it).

**Not set up yet on this kit.** World ID's payback: the pot's human check reads `0x0000000000000000000000000000000000000000`. The daily draw: the tip jar names no draw coordinator, no human check and no subscription, so the draw cannot run and the site does not build its page; the jar takes donations.

## Ethereum, replaced (still on chain, nothing points at it)

**The first deployment, live since 2026-11-24, is the build the first in-house cold read of 2026-11-27 faulted (2 high, 4 medium,
3 low).** The kit above replaced it. Its contracts cannot change; its pool `0xea94caa75dba33710235f42b3b767041bfeb4ea74b13e71ddb7c3dfcda853e6f`
(native ETH and Circle's USDC, a changing fee, tick spacing 10) is open and empty, and it is not seeded and not submitted for routing.
Built from commit `2d46345`, sent at the deployer's nonces 57 to 73 (the kit, then the empty pool and the pot's terms on 2026-11-26),
its human stage at nonces 74 to 77. Its record is at the git tag `ethereum-first-deployment-2026-11-24`. The Orders library is the same
code at the same address in both deployments, so it is named once, above.

| Contract (first deployment) | Address |
|---|---|
| Mandate (the hook, address bits `0x28C8`) | `0x77A34CD9FB3347b4af9894e83bb395c36F2428c8` |
| ChainlinkSource (the price source) | `0xFD714779A732770ca0eb14f95769B63542e3Ac9F` |
| Curation (linked library, `src/libraries/Curation.sol`) | `0x2D1d0C39Cbb0cCCb08E66E869a84Be1338424F27` |
| Money (linked library, `src/libraries/Money.sol`) | `0x2D60dbfB22835f61099A98Bef673221D546d5Ce1` |
| Opening (linked library, `src/libraries/Opening.sol`) | `0xe0a7ca57c90D541d35E6AcC0Da68e1E9602A35C8` |
| Swapping (linked library, `src/libraries/Swapping.sol`) | `0xE780F756834F4c167245885F0dbF9134f99C8E9D` |
| Waits (linked library, `src/libraries/Waits.sol`) | `0xC87eb1951a2902f7c4ffA8C6DA9FF89998116477` |
| MandateStats (the stats helper) | `0x6f7c77bc50Fe6e062390DDb50052D88b1fE9f2Cf` |
| HumanRebate (the pot) | `0x5fEC750b5cbaD073548B2d10ef40Af0Fc241C523` |
| TipJar (donate; the draw once its coordinator is named) | `0xb2467E28CA57987Cc4d58FD46902661D98bb951d` |
| FloorToDollars | `0x121D238f764f17211A4D1c8D147446150A89Af3b` |
| CredentialSbt (the human badges, the Safe as admin; human stage, nonces 74 to 77, blocks 26,502,106 to 26,502,116) | `0x4722726F0b42c4Ab1ff1E5BF4e9c479A91654F1b` |
| HumanCheck (named on the pot once, by the Safe's `setHuman`) | `0xcF210904cD132cCDdC563C3cd3aeD1C312Bae900` |

## Robinhood Chain (chain 4663): the main network for Stock Tokens

**The fixed build's kit is live since 2026-11-28; its two pools are not open yet.** The deployer sent 26 transactions at nonces 0 to
25 (blocks 125414348 to 125414800, every receipt status 1); their hashes are `kitTransactions` in `deployments/4663.mandate.json`, the
record's commit is `b7be800`, and the hook's code on chain is 23973 bytes, the size of the build. The gate is owned by the Safe and lists
NVDA, TSLA, USDG, native ETH and WETH, each on its Chainlink feed. All 16 contracts match on Sourcify. On Blockscout, the explorer the
hooklist reads on this chain, they are being verified: `python3 script/utils/explorer_verify.py status broadcast/RobinhoodChain.s.sol/4663/kit-latest.json 4663`
printed `explorer: 9 of 16 verified` on 2026-11-29 (the hook, the door, the pot, the tip jar, AgentFloat and the libraries Orders and
Money not yet).

| Contract | Address |
|---|---|
| Mandate (the hook, address bits `0x28C8`) | `0x5B9B08C8971D36683a28c740780b77B9D826e8c8` |
| StockDoor (one transaction in) | `0x1001dc04da8706D53b24389c3348Ca512A5bA6b7` |
| StockGate (the price source and the way in; owned by the Safe) | `0xBe1a9c1E8194928215045Cf186283d41470ABDcd` |
| MandateStats (the stats helper) | `0xF0056B52Df2CC2Aa3e80e607a0770b062Ba737D5` |
| HumanRebate (the pot) | `0xB90f34e22683D24b622a8CA32FB8cCEB8aB1d505` |
| TipJar | `0x8e933669A24Fa6BF05206A1C17e67d5822231c6a` |
| StockLens | `0x5b2c1857c65c7daa672985fc9c3aaf2050b42288` |
| StockShelf | `0x3af71b68612bc3facb0172eb6dcd980f50b51e86` |
| AgentFloat | `0xd682f77d0ae016838d89b4f673f17acd93102231` |
| FloatBook (linked library of AgentFloat, `src/helpers/FloatBook.sol`) | `0x220d6D48fabB1c9F699b2533A7ca61d2D4f9A713` |
| Curation, Money, Opening, Orders, Swapping, Waits (linked libraries) | the same addresses as Ethereum's, above |
| The Safe (owner of the gate; the same Safe as Ethereum's) | `0x303dD8247D4F33E57564714e410cEdF66af65c12` |
| The deployer | `0xa121e1ef31bbf0826aa67dc01e7977e80af58d73` |

**What the gate reads now** (read from the chain on 2026-11-29 at block 125484746): each coin counts from its `activeAt`, 2026-11-30
01:16:18 UTC (NVDA) to 01:16:35 UTC (WETH), one day after it was listed; the stocks' print limit is 43200 seconds (12 hours). The
pinned routes, each one live hookless pool to USDG: TSLA/USDG and USDG/NVDA at 0.30% and spacing 60, native ETH/USDG at 0.05% and
spacing 10, WETH/USDG at 0.30% and spacing 60. Enter and swap refuse 2% under Chainlink's price.

**The pools follow, not open yet.** The NVDA/USDG and TSLA/USDG pools and their first deposits go out in one run (stage 2) at least a
day after the kit, on a weekday while the stock feeds print; the deployer's next nonce reads 26, so nothing of stage 2 is sent. What the
fork rehearsal pinned (`deployments/4663.rehearsal.json`, rehearsed, not live): stage 2 at nonces 26 to 35, 2675156 gas, commit
`5520a26`. The two keys, a changing fee and spacing 60 on this hook, hash to `0xf045626a127569f062b7eb3056bf8b0c6fdd5c3d91c2bc902ff60b43c303b805`
(USDG/NVDA) and `0x5335dcdf56ffdd8bb991f86d7ee3633a034f3c7a6d9e2f247d0e82a93c4e2a79` (TSLA/USDG); neither pool exists until it is sent
and read back into the record.

## Unichain Sepolia (chain 1301): the test network, the hook the pages use

**The fixed build's test kit, sent by the owner on 2026-11-28.** Built from commit `77950e1` (the pin rehearsed on a fork at
`559ff13`). Deployer nonces 230 to 240 (block 69050179) sent the libraries, the price source, the hook, the strategy registry and the stats
helper; nonces 241 to 243 (blocks 69052254 to 69052260) opened the public test pool and made its first deposit. This kit has no pot, no
World ID check and no draw: the pages show none of those parts on this network.

| Contract | Address |
|---|---|
| Mandate (the hook, address bits `0x28C8`) | `0x93cF29D3B67b89382a2E92585E3B1D10b543a8c8` |
| ChainlinkSource (the price source: native ETH and Circle's test USDC) | `0xc1a6d246C2f3a4501790EE67d6B6B6a8a81487DD` |
| Curation (linked library, `src/libraries/Curation.sol`) | `0x06b95B98BB6Fa359193B065478c5dF562EA0fE29` |
| Money (linked library, `src/libraries/Money.sol`) | `0x5795e590366f58Dbed4883b39DDbCC80f481249E` |
| Opening (linked library, `src/libraries/Opening.sol`) | `0x60767f81C01396ec0acf751aBf061D7B1aE948C6` |
| Orders (linked library, `src/libraries/Orders.sol`) | `0x841e240463238662534DA0C280873fF3610f9a33` |
| Swapping (linked library, `src/libraries/Swapping.sol`) | `0x2FeA09f4963f862A7069A8fefA418fed931CD3B8` |
| Waits (linked library, `src/libraries/Waits.sol`) | `0x90dbc3A63630e85BF06f3613bdC7B34A501901f3` |
| StrategyRegistry | `0x6fBE0aDbb7CBF872212eE58a53a652B5b6AD9738` |
| MandateStats (the stats helper) | `0x52De383357635b16B841C09368e1ABfe285298b3` |
| Uniswap v4 PoolManager (Uniswap's own) | `0x00B036B58a818B1BC34d502D3fE730Db729e62AC` |

**The public test pool**: pool id `0xc86f6ee15e0f6a9e9d47e42ac09c2059113cb4e31040ae80a2360a67d01596ae`: native ETH and Circle's test USDC
(`0x31d0220469e10c4E71834a79b1f276d740d3768F`), a changing fee (`0x800000`), tick spacing 20, an opening range of 2,000 ticks (-203300 to
-201300), opened with its first deposit of 0.000581813480720474 ETH and 0.990000 USDC for 492203319561 shares, 1,000 of them locked for
ever (3 owner-signed transactions, all status 1; their hashes are `ethUsdc.transactions` in the record). The pages at
[access0x1.com/hook](https://access0x1.com/hook) and `app/deployment.json` point at this pool.

## Unichain Sepolia, replaced (still on chain, nothing points at it)

**The earlier test deployment, live 2026-11-21 to 2026-11-28, is the build before the fix round of 2026-11-27** (it places the range the old
way, and its STEER takes a signed range, not a width). The kit above replaced it; the pages cannot work with it. Built from commit `d42bacb`;
the sent bytes equal a rebuild of it and every contract is source-verified. Deployer nonces 201 to 208 (block 68409524) sent the hook, its
price source and its libraries; nonces 209 and 210 the strategy registry and the stats helper; nonces 214 to 216 (block 68419169) opened and
seeded its first spacing-20 pool. The Orders library is the same code at the same address in both deployments, so it is named once, above.

| Contract (earlier test deployment) | Address |
|---|---|
| Mandate (the hook, address bits `0x28C8`) | `0x2a66693F77B68fefAF8C4d4f5646FEa3618968C8` |
| ChainlinkSource (the price source: native ETH and Circle's test USDC) | `0xEb058222b2BA213696D1E03CC0B96a7849Db4970` |
| Curation (linked library, `src/libraries/Curation.sol`) | `0x2D1d0C39Cbb0cCCb08E66E869a84Be1338424F27` |
| Money (linked library, `src/libraries/Money.sol`) | `0xa4654bBd56D9452Aa17CED87fBbeDa765d38Da9A` |
| Opening (linked library, `src/libraries/Opening.sol`) | `0xe0a7ca57c90D541d35E6AcC0Da68e1E9602A35C8` |
| Swapping (linked library, `src/libraries/Swapping.sol`) | `0x29548395Dab84D5Fc3E72F11eCCc42b27bB7afBe` |
| Waits (linked library, `src/libraries/Waits.sol`) | `0xC81580d35bdA2845EED20221A63e6d24E8f8ce09` |
| StrategyRegistry | `0xbDfE238CDf0c5497Af008ba9CeC5dE8a1034f236` |
| MandateStats (the stats helper) | `0x3140fC44ab369853D633e39e10698Dc14AA5628F` |
| HumanRebate (the pot), owned by the Safe `0x303dD8247D4F33E57564714e410cEdF66af65c12` | `0xd11c2bD99Fff11C5C040c056776e05fa39c4316E` |
| HumanCheck (named on the pot since block 68554360, nonces 226 to 229) | `0x7f68c7ACf0D498C2476b1316ddDeFE0eEBdb43Cd` |
| The badges HumanCheck reads | `0x7a9ee6CD4705CE523454867d78A48C180c37B325` |
| The voucher issuer the Safe granted the role on those badges (access0x1.com's KMS key, the same key on every network) | `0x39a5774e0d3f4c9c0b941bb0c1bdb0e11adafd4a` |

**Its pot's pool**: pool id `0x60ab8c4b22144ca2af2160062505c7fefd4ef5ca996c2d14a6e278401c3b432f`: native ETH and Circle's test USDC, a
changing fee (`0x800000`), tick spacing 40, opened 2026-11-22 with the pot on its lists (7 owner-signed transactions, nonces 219 to 225).
It was built before the rule that waiting swaps never fill while the PoolManager charges a protocol fee in that direction (FIXES.md,
2026-11-21); its protocol fee read 0 in both directions at block 68,432,514.

## Superseded, still on chain (nothing points at them)

On the earlier test deployment's hook, above:

1. **The spacing-20 ETH/USDC test pool** on that hook: pool id `0x28c72b0e782b37cc59b91fae109b1aaec7e767ba38a6ba9a658a852349ad0150`, a changing fee,
   tick spacing 20, an opening range of 2,000 ticks, seeded with 0.002351447814999798 ETH and 4.045420 USDC (nonces 214 to 216); replaced on
   2026-11-22 by its pot's pool above.
1. **The first ETH/USDC test pool** on that hook: pool id `0x82c5b15645b1fd683408d2d14b3c48ce14b05de69fefc380d6b6a1861726e4a9`, tick spacing 10, a range of 400 ticks,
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
