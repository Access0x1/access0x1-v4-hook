# Bring a stock, keep it, earn Uniswap fees: StockLend

`src/helpers/StockLend.sol` · tests `test/StockLend.t.sol` (42, one fuzz at 10000 runs, six checks sabotaged) · fork proof `test/fork/StockLend.fork.t.sol` (4, Robinhood Chain at the live head, real TSLA and USDG).

## What it does

1. **Lenders** put USDG in the pot, or any coin the gate lists (`lendWith`: ETH, a stock, syrupUSDG once listed), which is
   swapped into USDG through the gate's pinned Uniswap route. They get lend shares (an ERC-20, `mLEND`) and earn the
   interest that holders pay.
2. **A holder brings a stock** (TSLA, NVDA, any Stock Token with a pool of the hook against USDG) through the same page as
   anyone: `bring`. StockLend lends USDG against it from the pot, and puts the stock and the borrowed USDG together
   into the stock's pool on the hook. The pool's shares are held in StockLend for the holder.
3. The borrowed USDG is both the debt and the dollar half of the position, so the two cancel: **the holder stays long
   the stock** and earns the pool's swap fees without selling.
4. **Exit** (`exit`): the shares leave the pool through the hook, the debt is repaid from the USDG that comes out, and
   the stock and the rest go back to the holder. It needs no price, so it works on a weekend or with the oracle paused.
5. **If the stock falls** so far that the debt passes 80% of the position's value, anyone may close it (`liquidate`): they
   repay the whole debt and take shares worth the debt plus 5%. The holder keeps every other share. If it fell so far
   that the shares are worth less than the debt plus 5% (under water), the closer pays what the shares are worth less 5%
   and takes them all, and the pot writes the rest of the debt off at once (event `WrittenOff`): a loss the lenders share
   through the lend share price, never a debt nobody will repay (test
   `test_liquidate_underwater_closerPaysTheValue_andThePotWritesTheRestOff`).

There is no deployer seed and no special path for us: our own stock comes in through `bring`, like everyone's.

## Why each part is there, for Uniswap

| Part | Its reason for Uniswap |
|---|---|
| `bring` | Stock that sits idle in wallets becomes Uniswap v4 liquidity, both sides at once, without the holder selling. The stock/USDG pair gets deeper, so Uniswap's router sends more swaps to it. |
| The lenders' pot | Lenders' USDG becomes the dollar side of Uniswap stock pools instead of sitting outside Uniswap. The pot is lent only into pools of the hook: no dollar of it leaves Uniswap. |
| `lendWith` any coin | Money held anywhere (ETH, stocks, syrupUSDG) comes in through a Uniswap swap on the gate's pinned route, with a pool of the hook on the way filling first, and then becomes Uniswap liquidity. |
| The fee to a LenderPot (World ID) | A tenth of the interest is minted as lend shares to the existing LenderPot: nine tenths to the owners, one tenth streamed to verified humans (World ID) who stake their lend shares. Real people get more for keeping their money in Uniswap pools. |
| Valuing at Chainlink, amounts at Chainlink's price | Pushing a Uniswap pool's price either way leaves a position's value, what it may borrow and when it may be closed where they were. Nobody gains by moving a Uniswap pool (test `test_value_isNotMovedByPushingThePool_eitherWay`, which fails at 1.56% when the contract values at the pool's price). |
| Shares are plain the hook shares | A holder's exit and a closer's exit go through the hook's own exit: no gate, no pause, never blocked. |
| ETH holders | Someone holding ETH turns it into USDG at access0x1.com/buy, which routes through the hook's ETH/USDG pool first, and lends that. The ETH side also pays the swap fees of a Uniswap pool. |
| Arrakis | Its private vaults can run their own range on the same pools of the hook (checked in `ARRAKIS-ROBINHOOD.md`): more depth on the same pair. StockLend does not depend on it. |
| syrupUSDG | **Brought back to Uniswap, never the other way.** The pot never parks cash in Maple. syrupUSDG holders lend it through `lendWith`: it is swapped to USDG through Uniswap (the syrupUSDG/USDG v4 pool Arrakis runs) and lent into pools of the hook. Listing it on the gate needs a dollar price: Chainlink's "syrupUSDG / USDG Exchange Rate" feed (`0xDd19…1cF0`) times USDG / USD. That listing is a Safe batch (see the gates). |

## Against holding syrupUSDG (measured 11-30, not promised)

syrupUSDG's yield is read from Chainlink's own "syrupUSDG / USDG Exchange Rate" feed (`0xDd19…1cF0`): from 1.008949745969910580
to 1.020997793871653011 over 90.02 days, **4.9307% a year** (7 days: 4.9600%; 30 days: 4.8817%).

A StockLend lender earns the borrow rate times the share of the pot lent, less the tenth that goes to the LenderPot:

| Pot lent | Holders pay | Lender earns | Against syrupUSDG's 4.93% |
|---|---|---|---|
| 25% | 6.50% | 1.4625% | lower |
| 50% | 11.00% | 4.9500% | about even |
| 75% | 15.50% | 10.4625% | about 2.1 times |
| 90% | 18.20% | 14.7420% | about 3 times |

**One holder's year, worked through (the fork's own numbers, 11-30).** 1000 syrupUSDG is worth 1020.99741 dollars at Chainlink's
price. Kept as syrupUSDG at 4.9307% it earns about 50.34 dollars in a year. Brought to the hook with `lendWith`, it is swapped through
Uniswap and arrives as 1019.025735 USDG: the swap costs 1.97 dollars (0.19%), so the move itself is not a better price. What wins
is what the USDG then earns as the dollar half of the hook stock pools:

| Pot lent | A year on 1019.025735 USDG | Against keeping syrupUSDG (50.34) |
|---|---|---|
| 50% | 50.44 | about even (+0.10) |
| 75% | 106.62 | +56.27 |
| 90% | 150.22 | +99.88 |

(lender rate times 1019.025735; `rateBps` at that share lent, less the LenderPot's tenth; simple interest, before gas.)

So lending through the hook pays more than holding syrupUSDG only once more than about half the pot is lent: that is, when enough
stock holders bring their stock. A verified human (World ID) who stakes lend shares in the LenderPot also receives a share of the
pot's tenth on top. These figures are the contract's formula (`rateBps`), not a measurement of a pot on a main network: StockLend is live on Sepolia and Robinhood Chain testnet and on no main network.
Swap fees from the pools go to the holders who brought the stock, not to lenders.

## The numbers it is built with (fixed at deployment, no owner)

| Setting | Value | Why |
|---|---|---|
| `openBps` | 6000 | A centred position borrows about half its value (the dollar half); 60% leaves room for rounding and a range that is not centred. |
| `liqBps` | 8000 | Reached when the stock falls about 40% from where it was brought, inside the hook's range width of 1200 ticks. |
| `bonusBps` | 500 | Pays a closer for the gas and the stock risk; `liqBps × (1 + bonus)` stays under the whole value, so a close always has shares to pay from (the constructor refuses otherwise). |
| `baseRateBps`, `slopeBps` | 200, 1800 | 2% a year with nothing lent, up to 20% with the whole pot lent. |
| `maxAge` | the gate's stock print limit (12 hours) plus an hour | No new borrowing and no closing on a price older than that. Exit never needs one. |
| `feeBps`, `feeTo` | 1000, the LenderPot | A tenth of the interest; the pot's address is known before deployment (the next address of the deployer), so nothing is set afterwards. |

## Time is Chainlink's

Every age StockLend checks is the age of a Chainlink answer (`updatedAt`, through the gate), never a clock of ours. The gate
prices stocks from Chainlink's market-hours feeds ("RHTSLA / USD", 12-hour print limit). So outside market hours and on
weekends a new position cannot open and a falling one cannot be closed until Chainlink prints again; exit still works.
Chainlink also publishes 24/7 feeds for these stocks ("Robinhood TSLA (24/7)", `0x39eD…BC37`, measured 11-30 printing within
seconds of the market feed). Moving the gate's stocks to those feeds is a queued feed replacement the Safe signs; it would
let the pools and StockLend run at night and on weekends. It is listed below as gate T1.

## What it does not do (stated, not hidden)

- It does not open a pool. A stock's pool is started by `StockStarter` (one coin, one transaction).
- A paused Stock Token cannot leave a pool (the token refuses the transfer): exit waits until the issuer lifts the pause.
  A close moves shares, not the token, so it still works.
- Interest is simple between actions and compounds at each action.
- A lender withdraws only from cash not lent. When the pot is fully lent, the rate is at its highest, which brings
  repayment and new lenders.
- One position may borrow up to all of the pot's cash (bounded by `openBps` of its own value); there is no per-pool cap.
- USDG and the stock are credited at the amount sent, not a measured balance change: a coin that takes a fee on transfer is
  not supported (Stock Tokens and USDG take none).
- Any the hook pool of a gate-priced stock against USDG can be used, whatever its curator. A position's value counts the
  range and idle coins, not a curator fee accrued but not yet settled (it settles at the next join or exit), so a value can
  read high by at most that unsettled fee.

## Gates for the main network, Robinhood Chain

| Gate | Pass condition | If it fails |
|---|---|---|
| L1 fork proof | **PASSED 11-30** at the live head: 0.01 TSLA brought, 4.479553 USDG borrowed against a position worth 8.578114, a swap each way, a week of interest; exit gave back 0.009945 TSLA and 0.017028 USDG, the pot whole with interest. | — |
| L2 fall proof | **PASSED 11-30**: TSLA down 45%, debt 4.479553 over value 4.796427; the closer repaid exactly 4.479553 and the holder kept 138778106661 shares. | — |
| L2b any coin | **PASSED 11-30**: 0.01 TSLA lent through the gate's live route; 4.091488 USDG arrived in the pot. | — |
| S1 syrupUSDG listed | **PASSED 11-30 on a fork** (`test/fork/Syrup.fork.t.sol`): `RateFeed` (`src/helpers/RateFeed.sol`, Chainlink's rate times the gate's USDG / USD feed, the older time) listed on the live gate by the Safe with its route through Arrakis's syrupUSDG/USDG v4 pool (fee 800, spacing 5, no hook); 1000 syrupUSDG lent with `lendWith` arrived as 1019.025735 USDG against Chainlink's 1020.99741. Live: RateFeed is the deploy's third creation, then the Safe's two calls. | syrupUSDG holders swap at /buy first. |
| T1 24/7 | Chainlink has 24/7 feeds for four stocks only (TSLA, NVDA, GOOGL, SNDK; 24-hour heartbeat, 0.5% move). Measured on chain for TSLA over the 11-28 weekend: the market feed printed nothing from Fri 18:46 to Mon 01:40 UTC; the 24/7 feed printed Sat 18:41, Sun 06:10, 11:15, 13:42, 15:14, Mon 00:57. The gate caps a stock's print limit at 12 hours, so with the 24/7 feeds those four have a price for most of the weekend (not Saturday daytime). The Safe queues `replaceCoin` for the four; after one day anyone calls `applyCoin`. | Market hours only, as now. |
| L3 deploy | **Proven 11-30** on a fork of 4663 at block 126733892 (gas used 6568643, every verification payload matching the build); that run pinned StockLend to deployer nonce 49 and the deployer's nonce is now 51 (StockStarter took 50), so the main-network addresses are the ones `check` prints at the send. Testnets are live (`docs/TESTNET-E2E.md`, gates E1-E2f); for the main network the commands are `bash script/stock-lend.sh check / rehearse / live / verify / read`: StockLend, LenderPot and RateFeed, verified on Sourcify and Blockscout in the same run. | Nothing goes live unverified. |
| L4 page | access0x1.com/hook/lend/ ("Lend and bring"): bring, exit, lend, withdraw, live on the two test networks; the main-network record is written from the chain after L3. | The page reads no main-network contract until L3. |
