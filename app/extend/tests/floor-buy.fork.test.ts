// THE FLOOR SALE'S BUY STEP ON A FORK OF ETHEREUM: the calls the panel builds (extend/components/floor-sale-panel.tsx buyCalls), checked by
// extend/calls.ts and sent by extend/wallet.ts sendOurCall, against NFTX's own flETH, PUNK pool and hook and the record's swap router; then
// the Sell step with exactly what the buy brought (afterBuy, from the buy's own receipt), at the helper's quote. Every number the page uses
// is the page's own read (extend/lens.ts) of the fork. Nothing here signs: anvil impersonates the wallet (extend/tests/fork-wallet.js).
// The wallet is a stand-in unless FLOOR_FORK_FROM names one (to check a hand-off from the owner's own address, on the fork only).
// Each call goes with the gas limit the panel gives it (gasFor: the node's estimate plus 30%). Sent at anvil's estimate as it was, the sale
// reverted in 9 of 14 runs, each of the 5 traced out of gas in USDC's transfer at the end (2026-12-06: limit 644,117, 624,109 used); with the
// room it landed in 8 of 8 runs.
//
//   anvil --fork-url https://ethereum-rpc.publicnode.com --auto-impersonate --port 8598
//   FLOOR_FORK_RPC=http://127.0.0.1:8598 npx vitest run extend/tests/floor-buy.fork.test.ts

import { createPublicClient, getAddress, http, keccak256, toBytes, type Address, type Hex } from "viem";
import { describe, expect, it, vi } from "vitest";
import { builderCode, floorBuyLimit, type Built, type Context } from "../calls";
import { afterBuy, BUY_DEFAULT, buyAmount, buyCalls, buyStep, dollarPoolsOf, floorOffers, gasFor, sellAmount, sellApproval, sellCall } from "../components/floor-sale-panel";
import { recordFor } from "../deployment";
import { allowanceOf, balanceOf, floorQuoteOf, gasOf, head, receiptOf, receivedIn, slot0Of, tokenOf, type Reader } from "../lens";
import { poolIdOf } from "../math";
import { ZERO_ADDRESS } from "../record";
import { DEADLINE_SECONDS, minOutOf } from "../screens/human";
import { runCheck } from "../use-partr";
import { sendOurCall } from "../wallet";
import { makeForkWallet } from "./fork-wallet.js";

vi.setConfig({ testTimeout: 300_000 }); // a fork reads the network the first time it is asked for a piece of state

const RPC = process.env.FLOOR_FORK_RPC;
const ON = Boolean(RPC);
const FROM = getAddress(process.env.FLOOR_FORK_FROM ?? `0x${keccak256(toBytes("mandate.floor-buyer")).slice(26)}`);
// NFTX's flETH on Ethereum, as the request named it; the test holds the floor sale's own flEth() to it
const FLETH = getAddress("0x000000000bB1f9944965c64066D10038a84F9af2");

const rpc = async (method: string, params: unknown[] = []) => {
  const r = await fetch(RPC!, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }) });
  const j = (await r.json()) as { result?: unknown; error?: { message: string } };
  if (j.error) throw new Error(`${method}: ${j.error.message}`);
  return j.result;
};

describe.skipIf(!ON)("the floor sale's Buy step on a fork of Ethereum, then the Sell of exactly what it bought", () => {
  it("wrap, approve, buy: each call the page builds passes its check and lands; the buy spends exactly the flETH and the Sell box then sells exactly what it brought", async () => {
    const c = createPublicClient({ transport: http(RPC) }) as unknown as Reader;
    const rec = recordFor("ethereum");
    const code = builderCode();
    const wallet = makeForkWallet({ rpc: RPC, from: FROM, batch: false });
    const snap = await rpc("evm_snapshot");
    try {
      if (!process.env.FLOOR_FORK_FROM) await rpc("anvil_setBalance", [FROM, "0xde0b6b3a7640000"]); // 1 ETH for the stand-in, on the fork only
      // the head as the page reads it (lens head: eth_getBlockByNumber(latest)); viem's getBlockNumber answers from a cache for seconds
      const blockNow = async () => (await head(c)).value.number;
      /** The receipt, as the panel waits for it (receiptOf until it answers), here every 200 ms for 30 s at most. */
      const landed = async (hash: Hex) => {
        for (let i = 0; i < 150; i++) {
          const r = await receiptOf(hash, c);
          if (r) return r;
          await new Promise((ok) => setTimeout(ok, 200));
        }
        throw new Error(`no receipt for ${hash} in 30 s`);
      };
      /** One call as the panel's send sends it: checked, with gasFor's limit (the fork's own estimate plus room), then its receipt. */
      const sendAsPage = async (what: string, call: Built, ctx: Context) => {
        const gas = await gasFor(FROM, call, (f, x) => gasOf(f, x, c as never));
        const hash = (await sendOurCall(wallet as never, rec, FROM, call, ctx, gas)) as Hex;
        const r = await landed(hash);
        const used = ((await c.getTransactionReceipt({ hash })) as { gasUsed: bigint }).gasUsed;
        console.log(`  ${what}: ${hash} block ${r.block} ${r.status}, gas limit ${gas}, used ${used}`);
        return { hash, r };
      };

      // the record check, live on the fork, gives the floor sale's own flETH
      const pr = await runCheck(rec, blockNow, c as never);
      expect(pr.check.live, JSON.stringify(pr.problem)).toBe(true);
      const flEth = pr.read?.floorToDollars?.flEth as Address;
      expect(getAddress(flEth)).toBe(FLETH);
      const offer = floorOffers(rec, flEth)[0]!;
      const pool = dollarPoolsOf(rec)[0]!;
      expect(offer.floorToken).toBe(getAddress("0x188B1eDa9982384a9E3Acc7A729415825618900B"));

      const amountIn = buyAmount(BUY_DEFAULT)!;
      expect(amountIn).toBe(50_000_000_000_000n);
      const holds = async (b: bigint) => ({
        eth: (await balanceOf(ZERO_ADDRESS, FROM, b, c)).value,
        flEth: (await balanceOf(flEth, FROM, b, c)).value,
        routerMay: (await allowanceOf(flEth, FROM, rec.swapRouter as Address, b, c)).value,
        floor: (await balanceOf(offer.floorToken, FROM, b, c)).value,
      });
      /** One press of the Buy button, as buyNext runs it: the step from what the wallet holds, the pool's price at the head, the calls. */
      const press = async () => {
        const b = await blockNow();
        const h = await holds(b);
        const step = buyStep({ flEthHeld: h.flEth, routerAllowance: h.routerMay, amount: amountIn });
        const s0 = await slot0Of(rec.poolManager as Address, poolIdOf(offer.key), b, c);
        const x = buyCalls(rec, offer, flEth, amountIn, s0.value.sqrtPriceX96, pr.check, code);
        const one = x[step];
        const { hash, r } = await sendAsPage(step, one.call, one.ctx);
        return { step, hash, r, before: h, sqrtBefore: s0.value.sqrtPriceX96, plan: x.plan };
      };

      const before = await holds(await blockNow());
      const wrap = await press();
      expect(wrap.step).toBe("wrap");
      expect(wrap.r.status).toBe("success");
      const afterWrap = await holds(wrap.r.block);
      expect(afterWrap.flEth - before.flEth).toBe(amountIn);

      const approve = await press();
      expect(approve.step).toBe("approve");
      expect(approve.r.status).toBe("success");
      expect((await holds(approve.r.block)).routerMay).toBe(amountIn);

      const buy = await press();
      expect(buy.step).toBe("buy");
      expect(buy.r.status).toBe("success");
      const afterBuyHolds = await holds(buy.r.block);
      // exact input: exactly the flETH shown went in, none left approved, and the price stayed inside the 1% limit
      expect(buy.before.flEth - afterBuyHolds.flEth).toBe(amountIn);
      expect(afterBuyHolds.routerMay).toBe(0n);
      const s1 = await slot0Of(rec.poolManager as Address, poolIdOf(offer.key), buy.r.block, c);
      // flETH is currency0 of NFTX's pool, so the buy lowers the price: below the price read, never past its limit
      expect(getAddress(offer.key.currency0)).toBe(FLETH);
      expect(s1.value.sqrtPriceX96 < buy.sqrtBefore).toBe(true);
      expect(s1.value.sqrtPriceX96 >= floorBuyLimit(buy.sqrtBefore, true)).toBe(true);

      // what it brought, from its own receipt, is what the wallet gained, and goes in the Sell box to the unit
      const coin = (await tokenOf(offer.floorToken, buy.r.block, c)).value;
      const after = await afterBuy(buy.hash, offer.floorToken, FROM, coin.decimals, (h, t, a) => receivedIn(h, t, a, c));
      expect(after.bought.amount).toBeGreaterThan(0n);
      expect(after.bought.amount).toBe(afterBuyHolds.floor - before.floor);
      const typed = sellAmount(after.sellText, coin)!;
      expect(typed).toBe(after.bought.amount);
      console.log(`  bought ${after.bought.amount} ${coin.symbol} (Sell box "${after.sellText}") for ${amountIn} flETH`);

      // then the Sell step with exactly that: the approval to the floor sale, the quote at one block, the sale at it less half a percent
      const ap = sellApproval(rec, offer, pool, typed, FROM, code);
      expect((await sendAsPage("sell approval", ap.call, { partR: pr.check, spender: "floorToDollars", forCall: ap.forCall, flEth })).r.status).toBe("success");
      const qb = (await head(c)).value;
      const q = await floorQuoteOf(rec.floorToDollars as Address, offer.key, pool.key, typed, qb.number, c);
      const usdc = pool.key.currency1;
      const usdBefore = (await balanceOf(usdc, FROM, qb.number, c)).value;
      const sale = sellCall(rec, offer, pool, { amountIn: typed, out: q.value.amountOut, deadline: qb.timestamp + DEADLINE_SECONDS }, FROM, code);
      console.log(`  quote at block ${qb.number}: ${q.value.amountOut} out, ${q.value.eth} wei of ETH between the pools`);
      const { hash: saleHash, r: sr } = await sendAsPage("sale", sale, { partR: pr.check });
      expect(sr.status).toBe("success");
      const got = (await balanceOf(usdc, FROM, sr.block, c)).value - usdBefore;
      console.log(`  sold: ${saleHash} block ${sr.block}, quote ${q.value.amountOut}, received ${got} (min ${minOutOf(q.value.amountOut)})`);
      expect(got >= minOutOf(q.value.amountOut)).toBe(true);
      expect(got).toBe(q.value.amountOut);
      expect((await balanceOf(offer.floorToken, FROM, sr.block, c)).value).toBe(before.floor);
    } finally {
      await rpc("evm_revert", [snap]);
    }
  });
});
