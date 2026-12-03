# What is on chain

Every contract named here is immutable: nothing in this repository, and no key, can change or remove it. Each address is copied from
a chain record (`deployments/1.mandate.json` for Ethereum, `deployments/8453.mandate.json` for Base, `deployments/130.mandate.json` for Unichain, `deployments/4663.mandate.json` for Robinhood Chain, `deployments/1301.mandate.json`
for Unichain Sepolia) or from that file's
git history, never typed; `python3 script/on-chain-check.py` fails when this page lacks an address of any record.

## The four main networks: one hook, one address

**Since 2026-11-29 the hook is `0x0e35514B94E46FBd75Db57606173f72B3E0628c8` on Ethereum, Base, Unichain and Robinhood Chain.** Every
contract but the linked libraries and the Safe was created by CREATE3 through CreateX, so each has the same address on every network
it is on, with no proxy in front of it and nothing upgradeable. The build is commit `56e6c60` on Ethereum, Unichain and Robinhood Chain
and `9588d1f` on Base (the same `src/`; the hook's code on chain is the size of the build). Each network's record holds every
transaction hash and each contract's constructor arguments. Every receipt below was read by hash on 2026-11-29 and is status 1.

| Contract | Address | On |
|---|---|---|
| Mandate (the hook, address bits `0x28C8`) | `0x0e35514B94E46FBd75Db57606173f72B3E0628c8` | all four |
| Hook (`src/Hook.sol`: the same hook without the swap returns-delta bit, address bits `0x28C0`; parking and dynamic-fee pools refused; linked to the same six libraries) | `0x26d74318430E761643E81B6434b9dC89b9a868c0` | Ethereum since 2026-12-02 (transaction `0x57ef4c645e7727c0bfc25a957884b02ec43973d91da9b0156da79ff2db04a97a`, block 26539428); Base (transaction `0x1ed4035c210c8c386892c2332fa07f1f28506f700eeed1e33836e2b6a4a0e920`), Unichain (`0x05b6e815f5ad26437d621cf7349690da0f9fc3c4fd0e16fba2fa54c14c1af298`) and Robinhood Chain (`0xa2467ee95db87ad3a8369ddcb663ce4815a96dc109e2208f7df930645785220d`); Sepolia (test) |
| Hook's first pool (ETH / USDC, fixed fee 0.05%, tick spacing 10, opened 2026-12-02 by `script/hook-pool.sh`; receipts, standing exits and a 10% swap-fee share on, manager's fee 10%; first deposit 7920 raw USDC and 4659622274326 wei) | pool id `0xffd4624d5e316b711b8ebd07c353b6959b4cb1c521633c0c7fa7e7e7b7c3e288`; its pot (`HumanRebate`) `0xd660599C835011D999A11F839598303bf7FdB5Be` | Ethereum, blocks 26539621 to 26539627; the pot is verified on Etherscan and Sourcify |
| MandateFill (the UniswapX filler: fills orders of $500 and up out of the hook's pools; no owner, holds nothing between fills) | `0x0df07De7B9a7d8f347a1C4928b6683fE0e396c80` | all four |
| ChainlinkSource (the price source; waits 3600 s before it counts a coin) | `0x3A196208Dc29f3dB42A3E0AF50E6eFBAc00AA808` | Ethereum, Base, Unichain |
| StockGate (the price source and the way in on Robinhood Chain; owned by the Safe) | `0x9a087eFd1fec79aF1E41F22BAA57967F5d095CeE` | Robinhood Chain |
| StockDoor (one transaction in) | `0x0afBFcDE7F151b714b10e61b84cD9eB43490E83c` | Robinhood Chain |
| StockLens | `0xC8e6E7B3192637Ce7b581deBF954B4b3426Dd2CF` | Robinhood Chain |
| StockShelf | `0x87Be1d7CF448D70046c2d345a42710bbF42DfD9c` | Robinhood Chain |
| AgentFloat | `0x44f545B4973222d04D8965063C34cbC9B4cf8c5e` | Robinhood Chain |
| StockStarter (one coin starts a stock's pool in one transaction; created 2026-12-01, transaction `0x4fa96736ea6aaa1c47d378aee5c956641ff20f09fcbbc5ce1f27967a7f6f97d7`, block 127550087, 12900 bytes; verified on Sourcify) | `0x9c9b0dA6D44a22019324fc70Cc4E7Ad34ca9964E` | Robinhood Chain |
| FloatBook (linked library of AgentFloat, `src/helpers/FloatBook.sol`) | `0x220d6D48fabB1c9F699b2533A7ca61d2D4f9A713` | Robinhood Chain |
| MandateStats (the stats helper) | `0x7B0E70356a7653451dF96a948F3eF0E2CA940317` | all four |
| HumanRebate (the pot) | `0xaB93895aa49C50977aAe7fddB2780fD74D62F2a9` | all four |
| TipJar (donate; its draw needs a VRF subscription and a human check, both unset on all four networks on 2026-12-01) | `0x90C479cD92DE3d0FDCC90fd4dE7b76642a3ab8EB` | all four |
| PrivateSwap (verified people only; a swap stays hidden until it runs, `docs/CONFIDENTIAL.md`; nonce 114, 2026-11-30, verified on Etherscan and Sourcify) | `0xbfCfA1D41a7117088d993a145ABcD2C6d332D433` | Ethereum |
| FloorToDollars (sells NFTX's flETH into the hook's pools) | `0xe15Aa833eDB31b0bc45547E272388De5aFb3920e` | Ethereum, Base |
| RangeDesk (the strategy that picks the range width of its desk pool: Ethereum `0x8407db57a4bef7a531817cb889b6864b62f39afd044d08201892b90329514f34`, Base `0x1eff438836dc63103c130a7b02feba31baaf6b35c84a9f8b803120fff0a446d0`; 7678 bytes on each) | `0x914f69453AC6e3644FBC62D1D0D6e7467c08a40F` | Ethereum, Base |
| CredentialSbt (World ID's badges) | `0x74Ee632b405B06b6b57832ecd4B800E2da5a6343` | all four |
| HumanCheck (reads the badges; named on the pot once, by the Safe's `setHuman`) | `0xd18C5FeDC0F13AA912f57a1194e62D68987E5f7F` | all four |
| Curation (linked library, `src/libraries/Curation.sol`) | `0x06b95B98BB6Fa359193B065478c5dF562EA0fE29` | all four |
| Money (linked library, `src/libraries/Money.sol`) | `0x5795e590366f58Dbed4883b39DDbCC80f481249E` | all four |
| Opening (linked library, `src/libraries/Opening.sol`) | `0x60767f81C01396ec0acf751aBf061D7B1aE948C6` | all four |
| Orders (linked library, `src/libraries/Orders.sol`) | `0x841e240463238662534DA0C280873fF3610f9a33` | all four |
| Swapping (linked library, `src/libraries/Swapping.sol`) | `0x2FeA09f4963f862A7069A8fefA418fed931CD3B8` | all four |
| Waits (linked library, `src/libraries/Waits.sol`) | `0x90dbc3A63630e85BF06f3613bdC7B34A501901f3` | all four |
| The Safe (owner of the price source or gate and of the pot's terms; one owner, threshold 1) | `0x303dD8247D4F33E57564714e410cEdF66af65c12` | all four |
| The deployer | `0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73` | all four |
| CreateX (the CREATE3 factory; not ours) | `0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed` | all four |
| Uniswap v4 PoolManager (Uniswap's own) | Ethereum `0x000000000004444c5dc75cB358380D2e3dE08A90`, Base `0x498581fF718922c3f8e6A244956aF099B2652b2b`, Unichain `0x1F98400000000000000000000000000000000004`, Robinhood Chain `0x8366a39cc670b4001a1121b8f6a443a643e40951` | |

**World ID's payback is set up on all four.** On each network the deployer sent 4 transactions (2654550 gas): the badges, the Safe's
grant of the issuer role to `0x39a5774e0d3f4c9c0b941bb0c1bdb0e11adafd4a`, the check, and the Safe's `setHuman` on the pot. The pot's
`human()` reads `0xd18C5FeDC0F13AA912f57a1194e62D68987E5f7F` and can never be named again. The pot takes 1000 of 10000 of each
payout list and pays a wallet that holds the badge a tenth of the pool's lowest fee on its swaps through the pot, at most the
day's cap per coin; it pays the swapper, not the pool's providers.

**The daily draw.** Each tip jar's `subId()` and `human()` read zero on Ethereum, Base, Unichain and Robinhood Chain (read 2026-12-01), so the draw does not run; donating works.

### The UniswapX filler, MandateFill (since 2026-12-01)

One creation through CreateX's CREATE3 on each network (`script/mandate-fill.sh`), so the filler is `0x0df07De7B9a7d8f347a1C4928b6683fE0e396c80`
on all four, 9386 bytes of code, built at commit `cea733f` (the same `src/` as the rehearsals). Each receipt was read by hash on 2026-12-01
and is status 1, and each immutable was read back from a public node: the hook, the hook's pool manager, that network's wrapped ether
and that network's UniswapX reactors (the addresses in Uniswap/UniswapX's README), and no other address counts as a reactor.

| Network | Transaction | Block | Nonce | Gas used | Reactors | Verified |
|---|---|---|---|---|---|---|
| Ethereum | `0x9a0da4ca2585062b8d68de89cb090e0feeeeef7024b7d5aeca70a12ea9328898` | 26536616 | 121 | 2170588 | V2 Dutch, V3 Dutch, Exclusive Dutch | Sourcify, Etherscan |
| Base | `0xf7fdd347aa4e1181fe91c6850fa83ef11848d0f46c82428e3352d924cc22524a` | 64766076 | 158 | 2166556 | V3 Dutch, Priority | Sourcify, Basescan |
| Unichain | `0x4061cdbb262f9f17f67ca641b0025f9844973efcfd572189f55c306e83f3496f` | 65395342 | 70 | 2162952 | V3 Dutch | Sourcify, Uniscan |
| Robinhood Chain | `0x5aaf50a3e342f0773db2b5f11d085eeb21eeb53b1f023cd2f15b0edfe817c589` | 127491162 | 49 | 2163168 | V3 Dutch | Sourcify (Blockscout answered its challenge page and was left) |

No job calls the filler today (the fleet's `scripts/mandate-filler` has no key), and each pool holds only its first deposit, so no UniswapX order has been filled on chain. On a fork of Ethereum and of Base, real signed orders were filled or refused
through the live reactors and the live pools (`test/fork/MandateFill.fork.t.sol`, `test/fork/MandateFillV3.fork.t.sol`); no fork test
fills an order on Unichain or Robinhood Chain themselves, which run the V3 Dutch reactor code that Base's test proves.

### Ethereum (chain 1)

Kit: 8 transactions at nonces 96 to 103 (blocks 26522335 to 26522357, 16151420 gas), sent through a private send endpoint. World ID:
nonces 104 to 107 (blocks 26522539 to 26522550). **The ETH/USDC pool is open:** pool `0x3690a121f1b83b01bfc50ed3bd68507976439231938a78a0cd95b906dcbc8fba`
(native ETH and Circle's USDC `0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48`, a changing fee, tick spacing 10), opened with its first
deposit at nonces 108 to 111 (blocks 26523305 to 26523309, 1249134 gas). `bash script/mainnet.sh ethereum read` printed
`2036120708896 shares (1,000 locked for ever)` and the pot's terms `1000 3003608876824477 5000712`. Verified: Sourcify 12 of 12,
Etherscan 12 of 12 for the kit and 2 of 2 for World ID's contracts (on Etherscan each reads verified by its likeness to the same code
at the same address on Base; the exact constructor arguments are in the record and on Sourcify).

### Base (chain 8453)

Kit: 8 transactions at nonces 137 to 144 (blocks 63886415 to 63886481, 16149282 gas). World ID: nonces 145 to 148 (blocks 63900048
to 63900073). **The ETH/USDC pool is open:** pool `0x382133c248f2906089a0034a88e702f5bdf46824d5aa27272e16b12ca022ebe9` (native ETH and
Circle's USDC `0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913`, a changing fee, tick spacing 10), opened with its first deposit at nonces
149 to 152 (blocks 63955962 to 63955991, 1274753 gas), 2037254255586 shares. Verified: Sourcify 12 of 12 and Basescan 12 of 12 for the
kit; Sourcify and Basescan for World ID's two.

### Unichain (chain 130)

Kit: 7 transactions at nonces 55 to 61 (blocks 65227529 to 65227546, 14416276 gas); the libraries were already at their addresses.
World ID: nonces 62 to 65 (blocks 65228910 to 65228918). **The ETH/USDC pool is open:** pool `0x72cb6863f2b965db1aac6f7e96a6449a5a68eb7e41d52353c8c4681e606d6926`
(native ETH and Circle's USDC `0x078D782b760474a361dDA0AF3839290b0EF57AD6`, a changing fee, tick spacing 10), opened with its first
deposit at nonces 66 to 69 (blocks 65241129 to 65241136, 1274841 gas). `bash script/mainnet.sh unichain read` printed
`2058645882034 shares (1,000 locked for ever)`. The price source reads the sequencer feed `0x495639D9914e7D270c5dCC641BfB1d807423F813`.
No floor helper here: the record's `floor` reads `0x0000000000000000000000000000000000000000` (NFTX's flETH is not on this network). Verified: Sourcify 11 of 11, the explorer 11 of 11, World ID's 2 of 2 on both.

### Robinhood Chain (chain 4663)

Kit: 18 transactions at nonces 26 to 43 (blocks 125944594 to 125944916, 30438485 gas); the libraries were already at their
addresses. World ID: nonces 44 to 47 (blocks 125961533 to 125961592). The gate lists NVDA, TSLA, USDG, native ETH and WETH, each on its
Chainlink feed, and since the Safe's batch of 2026-11-30 (transaction `0x3161...a731`, block 126506105, 34 CoinAdded and 53 RouteAdded) all 36 stock tokens, 27 of them with a pinned route to USDG; enter and swap refuse 2% under Chainlink's price. **No pool of the hook is open on Robinhood Chain.** StockStarter (`0x9c9b0dA6D44a22019324fc70Cc4E7Ad34ca9964E`, live since 2026-12-01) opens a stock's pool when a holder sends one coin in one transaction; each pool then holds its first deposit.
Stock Tokens are not offered in the US and some other countries. Verified: Sourcify 16 of 16 for the kit and 2 of 2 for World ID's contracts. Blockscout, the explorer the hooklist reads on this network, answered every request on 2026-11-29 with its challenge page (HTTP 403) and was left; the verification is on Sourcify.

## Replaced kits (still on chain, nothing points at them)

Each was replaced by the one-address kit above. None can change; none is seeded or submitted for routing. Their records are at git tag
`kits-separate-addresses-2026-11-29` (and `ethereum-first-deployment-2026-11-24` for Ethereum's first).

**Base, earlier on 2026-11-29:** hook `0xB78b06BBDCAA5797204FC1e32E4E15D86C32a8c8`, 15 transactions at nonces 121 to 135; no pool, no funds.

**Ethereum, the fixed build of 2026-11-28** (nonces 78 to 90, blocks 26516234 to 26516252; no pool was opened on it). The libraries are
the same code at the same addresses as above.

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

**Unichain, the fixed build of 2026-11-29** (nonces 40 to 53, blocks 65211378 to 65211409; no pool was opened on it).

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

**Robinhood Chain, the fixed build of 2026-11-28** (nonces 0 to 25, blocks 125414348 to 125414800; no pool was opened on it).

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

**Ethereum, the first deployment of 2026-11-24**, the build the first in-house cold read of 2026-11-27 faulted (2 high, 4 medium,
3 low). Built from commit `2d46345`, sent at nonces 57 to 73 (the kit, then the pool and the pot's terms on 2026-11-26), its human
stage at nonces 74 to 77. Its pool `0xea94caa75dba33710235f42b3b767041bfeb4ea74b13e71ddb7c3dfcda853e6f` is open and empty. Its Orders
library is the same code at the same address as above.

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
