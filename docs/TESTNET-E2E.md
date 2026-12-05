# Testnet first, then mainnet (owner, 11-30)

Every new or changed contract (StockLend, LenderPot, RateFeed, any update of the hook) goes to **Ethereum Sepolia** and
**Robinhood Chain testnet (46630)** first. The page is run end to end in Chrome on the testnet. Only after that passes is
a mainnet command handed over. People bring their own tokens (testnet faucets); we buy nothing and seed nothing for them.
Every stock routes to USDG. The dollar side takes USDG, and also DAI, USDC and EURC.

## What each testnet has (read on chain 11-30, block time 1796062477)

### Ethereum Sepolia (11155111)

| Coin | Token | Chainlink feed (answer at read) |
|---|---|---|
| USDG (Paxos, listed in Paxos's own testnet table) | `0xfBb2A78CceEb415b00300925e464C3E44E6e06b0` (6 decimals) | USDG / USD `0x90E422f6B8cB0bD178C0F84764ad790715cbc2aa` (1.00005911) |
| USDC (Circle) | `0x1c7D4B196Cb0C7B01d743Fbc6116a902379C7238` | USDC / USD `0xA2F78ab2355fe2f984D808B5CeE7FD0A93D5270E` (0.99985073) |
| EURC (Circle) | `0x08210F9170F89Ab7658F0B5E3fF39b0E03C594D4` | EUR / USD `0x1a81afB8146aeFfCFc5E50e8479e826E7D55b910` (1.0889) |
| DAI (Aave's testnet faucet) | `0xFF34B3d4Aee8ddCd6F9AFFFB6Fe49bD371b8a357` (18 decimals) | DAI / USD `0x14866185B1962B63C3Ea9E03Bc1da838bab34C19` (0.99947855) |
| ETH | native | ETH / USD `0x694AA1769357215DE4FAC081bf1f309aDC325306` (1642.05590663) |

v4 PoolManager `0xE03A1074c86CFeDd5C142C4F04F1a1536e203543`. Deployer 1.502061817525088586 ETH, nonce 650 (read 2026-12-01). There are no stock tokens on
Sepolia: the stock side of StockLend is tested on Robinhood testnet (TSLA). BRING takes an ERC-20 only (it is not payable), so on
Sepolia a holder brings USDC or EURC to its USDG pool; ETH is lent WITH (swapped into USDG), never brought.

### Robinhood Chain testnet (46630)

| Coin | Token | Price |
|---|---|---|
| USDG (Paxos, listed in Paxos's own testnet table) | `0x7E955252E15c84f5768B83c41a71F9eba181802F` (6 decimals) | no Chainlink feed |
| TSLA, NFLX, AMD, AMZN, PLTR (Robinhood's faucet stock tokens, one beacon `0x1df3…6ca5`) | TSLA `0xC9f9c86933092BbbfFF3CCb4b105A4A94bf3Bd4E`, NFLX `0x3b8262A63d25f0477c4DDE23F83cfe22Cb768C93` | no Chainlink feed |

The v4 stack is at the mainnet addresses (PoolManager `0x8366…0951`). Deployer 0.067395253879800841 ETH, nonce 198 (read 2026-12-01). The explorer lists
several look-alike "USDG" and "TSLA" tokens: identity is the address above, never the symbol.

**Chainlink has no Data Feeds on 46630** (toolkit knowledge/chainlink, verified 09-11). Data Streams are there (VerifierProxy
`0x7279…Db64`) but paid only. So on 46630 the gate cannot be priced by Chainlink. The testnet run there uses a
**mirror feed**: a contract that answers exactly what Chainlink's mainnet feed on 4663 answered (same answer, same
`updatedAt`), named "TESTNET MIRROR of Chainlink 4663 <feed>" in its description. Every mirror the gate reads is kept by a
testnet-only keeper key (`0x99e8…497d`, Parameter Store `/mandate/testnet/mirror_keeper_pk`) that the always-on server runs every
minute (fleet `scripts/mirror-keeper`): it copies each new Chainlink 4663 round, never ahead of the chain and never the same round
twice. The first mirrors of 11-30 were pushed by the deployer by hand; the gate switched to the keeper's on 12-01 and nothing is pushed
by hand any more. So the testnet price is exactly as fresh as Chainlink's on mainnet, weekends included. The gate, StockLend,
LenderPot and RateFeed on the testnets are compiled from the source that goes to the main networks, and whenever that source
changes they are sent again here first (step 8): mainnet gets only code that passed E3 on a testnet. Only the feed address
differs, and the record says which feed is a mirror. Nothing on mainnet ever reads a mirror.

## Commands (`script/testnet.sh`, `script/TestnetKit.s.sol`)

Proven 11-30 on forks at the head, then sent (gates E1 to E2c); every stage read back: Sepolia block 12245402 (kit, 4 pools USDC/EURC/DAI/ETH against USDG,
4 routes) and Robinhood testnet block 159575811 (mirrors from 4663, kit, 2 pools TSLA/ETH against USDG, 2 routes). The hook lands at
the one address `0x0e35…28c8` on both. Every read, fork and send goes to one fixed node (Alchemy); the keyed URL is scrubbed from
forge's cache after each run.

| Step | Command | Needs |
|---|---|---|
| 1 | `bash script/testnet.sh sepolia rehearse` and `bash script/testnet.sh robinhood-testnet rehearse` | nothing sent |
| 2 | `bash script/testnet.sh sepolia live kit` | 27 creations and Safe calls; Sepolia charges 7.55 times mainnet's creation gas, so the limits are sized from the node (1000%); the largest is 59969280 against a block limit of 199804689 |
| 3 | `bash script/testnet.sh robinhood-testnet live kit` | the mirrors are read from Chainlink 4663 at the send |
| 4 | 10 minutes later: `bash script/testnet.sh <net> live pools` | the deployer's OWN faucet coins, 20 USDG a pool by default (`SEED_<COIN>`): Sepolia 80 USDG, 16.53 USDC, 17.71 EURC, 22.08 DAI, 0.0112 ETH; 46630: 30 USDG, 0.0549 TSLA, 0.0057 ETH |
| 5 | `bash script/testnet.sh <net> live routes` | after the pools; each route counts 10 minutes later |
| 6 | 46630: nothing. **Done 12-01**: the keeper's mirrors replaced the first ones on the gate (queued 11-30 by the Safe, applied by the keeper at 22:17 UTC once the one-day wait passed), and a new kit makes the keeper's mirrors from the start | the keeper holds testnet ETH for its pushes (0.004919312088384 ETH read 2026-12-01 22:25 UTC) |
| 7 | `bash script/testnet.sh <net> read` | nothing sent |
| 8 | after a change to StockLend or LenderPot: `bash script/testnet.sh <net> rehearse relend`, then `live relend`, then `python3 script/lend-record.py --app` | 2 creations from the deployer, no Safe call; the rehearsal reads every term, owner and check of the new pair against the pair it replaces and pins both addresses to the deployer's nonce |

Privacy, as the README's three layers: the pages' reads go over Tor once the visitor presses for it (`app/extend/anon.ts`, fail closed); Ethereum mainnet sends go
through Flashbots Protect. Flashbots Protect serves no Sepolia today (`rpc-sepolia.flashbots.net` has no DNS record, read 11-30; its
quick start lists mainnet only), so a Sepolia send goes to the one node; Robinhood Chain's sequencer has no public mempool.

## Gates

| Gate | Pass condition | If it fails |
|---|---|---|
| E1 Sepolia kit | **LIVE 11-30**: 27 transactions, nonces 604-630, every receipt read by hash (status true, from 0xA121), 4540877959 wei in all; hook `0x0e35…28c8`, gate `0x9a08…5CeE` lists USDG, USDC, EURC, DAI and ETH on their Chainlink feeds, StockLend `0xD809…9ad0` pays LenderPot `0x7321…40E5`, Safe `0x303d…5c12`; Sourcify 15 of 15. Addresses in `deployments/11155111.testnet.json` | Fix, redeploy at the next nonce |
| E1b Sepolia pools | **OPEN 11-30**: 14 transactions, nonces 631-644, every receipt read by hash (success, from 0xA121); USDC/USDG `0x9784…ed92` (liquidity 611948671, tick -3), EURC/USDG `0xaf6c…b6eb` (630549303, tick 851 = 1.0888 against Chainlink's 1.0889), ETH/USDG `0x0419…f696` (15399493632631, tick -202392 = about 1620 USDG); each liquidity equals the shares the script printed. DAI has no pool today (`SEED_DAI=0`) | Run `live pools` again; open pools are skipped |
| E2 Robinhood testnet kit | **LIVE 11-30**: 28 transactions, nonces 139-166, every receipt read by hash (success, from 0xA121); the same hook, door, gate and helpers at the same addresses as Sepolia; mirrors USDG `0xeB8e…2364`, TSLA `0xE204…7b66`, ETH `0xAF95…D912`, each described on chain as "TESTNET MIRROR of Chainlink 4663 …"; StockLend `0xF891…8Bfb` pays LenderPot `0xD1f6…D7b9`; Sourcify 24 of 24 and Blockscout 24 of 24. On Sepolia every contract of ours is on Sourcify and Etherscan (22 plus the Safe proxy; the nine unnamed creations are CreateX's 8-byte CREATE3 proxy `363d3d37363d34f0`, which has no source of ours) | as E1 |
| E2b Robinhood testnet pools | **OPEN 11-30**: 9 transactions, nonces 167-175, every receipt read by hash (success, from 0xA121); TSLA/USDG `0xcf2d…9703` (liquidity 35158215268575, tick 216097 = about 411.6 USDG a TSLA against the mirror's 412.54), ETH/USDG `0x0946…10c6` (7875557024609, tick -202406 = about 1622 against 1622.06); each liquidity read from the PoolManager's storage equals the shares printed | as E1b |
| E2c routes | **SET 11-30**: Sepolia USDC, EURC, ETH to USDG (3 Safe calls, nonces 645-647, counting from 1796072640); Robinhood testnet TSLA, ETH to USDG (2 Safe calls, nonces 176-177, counting from 1796073481); every receipt success from 0xA121 | — |
| E2d Lend page | **LIVE**: access0x1.com/hook/lend/ ("Lend and bring", testnets only), its record written by `python3 script/lend-record.py --app` from the chain and the kit files (StockLend's usdg, gate, hook and feeTo must equal the kit's; a coin is listed only while its route to USDG is active; Robinhood testnet block 159601512: TSLA, ETH, pool TSLA/USDG; Sepolia block 12245960: USDC, EURC, ETH, pools USDC/USDG and EURC/USDG). Reads over Tor; every call rehearsed from the visitor's own account first, its minimum half a percent under what the rehearsal got; no unlimited approval | Rerun `lend-record.py --app` after any new pool or route (DAI) |
| E2e fresh prices | **LIVE, switch applied 12-01**: keeper on the always-on server every minute (systemd `mirror-keeper.timer`, fleet 8e32bc767). `remirror` sent 11-30: 6 transactions, nonces 178-183, every receipt status 1 from 0xA121; keeper mirrors USDG `0x03FC…0961`, TSLA `0x5876…955a`, ETH `0xdFeE…Bda91`, each keeper `0x99e8…497d`, source the Chainlink 4663 feed; Sourcify and Blockscout 10 of 10. Keeper funded 0.005 ETH (tx `0x5e98…a04d`). The keeper applied the switch on 2026-12-01 at 22:17 UTC (applyCoin USDG `0x18d1…bcdf`, TSLA `0xfe0e…c282`, ETH `0x61d4…81b0`, blocks 159915566-159915578). Read 22:25 UTC: the gate's live feeds are the three keeper mirrors, nothing queued, and each mirror's updatedAt equals Chainlink 4663's (0 s behind). The deployer's by-hand push and the one-time `remirror` stage are removed from the scripts; the first mirrors (`0xeB8e…2364`, `0xE204…7b66`, `0xAF95…D912`) stay on chain, read by nothing | Fund the keeper if its balance runs low |
| E2f review-fix pair | **LIVE 12-01** (`hookathon/testnet-handoff/t3-relend-sepolia.sh`, `t4-relend-robinhood.sh`): the review fixes of 12-01 changed StockLend and LenderPot, so both testnets hold a new pair from commit 37a4d31 (`live relend`, 2 creations each, no Safe call): Sepolia StockLend `0x259A48542CFC0A2a33C517c728844c07b0D8f5Cd` and LenderPot `0x9e4a3ddeaDA817FD1Ab30CbB14047B558F878084`, Robinhood testnet StockLend `0x8b181c9505ee6fC56f613F99dbc08E0c8585eDD3` and LenderPot `0x02837A37815Ba9A41f92cd9FD7723aC0D0945Db4`. Fork rehearsals: Sepolia block 12248269, nonce 648, StockLend `0x259A…f5Cd`, LenderPot `0x9e4a…8084`; Robinhood testnet block 159719490, nonce 196, StockLend `0x8b18…eDD3`, LenderPot `0x0283…5Db4`; every term, owner and check equal to the pair each replaces. The pair of 11-30 stays on chain, owned by nobody; its lenders take their coins back there | Rehearse again if a nonce or the commit moved |
| E3 Chrome e2e | on access0x1.com/hook/lend/ in Chrome, a wallet that got its coins from the faucets: lend USDG, lend with USDC/EURC/ETH (DAI once its pool opens; swapped to USDG through the pinned route), bring TSLA (46630) or USDC/EURC (Sepolia) and borrow USDG, repay, exit, withdraw; every step read back on chain. **Robinhood testnet PASSED 11-30** (wallet 0xA121, every receipt status 1 from it, each approval exact and back to 0 after): lend 20 USDG (`0xca69…abbf`, block 159631416, 20000000000000 shares); bring 0.027402088161989277 TSLA with 9.990001 USDG borrowed (`0x089f…b86c`, block 159631706, position 1 worth 21.295803 USDG at the gate's price, the TSLA the pool did not take came back); repay 5 USDG (`0xf6ba…087c`, debt 9.990005 → 4.990023); exit (`0xd725…c238`: 0.027402088161989277 TSLA and 4.999977 USDG back, 4.990023 repaid from the pool, debt 0, position deleted); withdraw 20.000019 USDG (`0x408f…6805`, block 159634278: 20 lent plus interest). The run found one fault: "All I can take now" left 999998 shares behind (the amount rounded back up to shares); fixed in hook 28cde94, a test on these numbers failed first. The 11-30 pass ran on the pair that E2f replaced. | The mainnet command is not handed over |
| E4 mainnet | only after E3: `bash script/stock-lend.sh live` and the Safe batches, each through /tx-handoff | — |
