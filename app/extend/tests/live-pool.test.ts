// THE PAGES' OWN COMPUTE ON WHAT THE LIVE POOL REALLY RETURNED (extend/tests/fixtures/live-pool-1301.json, recorded by
// live-pool.record.test.ts from Unichain Sepolia, decoded by viem as a live read is: chain-replay.ts). Until 2026-11-28 every test of these
// pages handed them values typed by hand, with the book's block numbers as bigints; viem returns the fixed build's uint40 fields as numbers,
// so access0x1.com/hook and /hook/pool crashed on "Cannot mix BigInt and other types" (fee.ts moveOf, `block - moveBlock`) while 2384 tests
// passed. Three pools: the live one as read (both coins in its range, nothing idle, never swapped in), and two cases derived from that
// same read, each saying which raw field it changes: the price moved to the range's edge (it holds one coin, the other 0), and a swap in the
// block before with coins left idle.

import { readFileSync } from "node:fs";
import { decodeFunctionResult, encodeAbiParameters, encodeFunctionResult, type Hex } from "viem";
import { describe, expect, it } from "vitest";
import { MANDATE_ABI } from "../calls";
import { mandate } from "../deployment";
import { decodeSlot0, type Book } from "../lens";
import { sqrtAtTick } from "../math";
import { joinBlocker, loadPoolView, priceAge, type PoolView } from "../pool-view";
import { restorePlan } from "../restore";
import { HomeBody, headline } from "../screens/home";
import { planJoin } from "../screens/money";
import { PoolBody, directionSentence, feeOf } from "../screens/pool";
import { FIXTURE, replayReader, type ChainFixture, type RawRead } from "./chain-replay";
import { draw } from "./helpers";

const fx = JSON.parse(readFileSync(FIXTURE, "utf8")) as ChainFixture;
const BLOCK = BigInt(fx.block);
const raw = (fn: string): RawRead => {
  const r = fx.reads.find((x) => x.fn === fn);
  if (!r) throw new Error(`no ${fn} in the fixture`);
  return r;
};
// the book as viem decodes the recorded bytes (its uint40 fields as numbers), to derive a case from
const liveBook = decodeFunctionResult({ abi: MANDATE_ABI, functionName: "bookOf", data: raw("bookOf").result } as never) as Record<string, unknown>;
const liveSlot0 = decodeSlot0(raw("extsload").result);
const slot0Word = (sqrtPriceX96: bigint, tick: number): Hex =>
  encodeAbiParameters(
    [{ type: "uint256" }],
    [sqrtPriceX96 | (BigInt(tick & 0xffffff) << 160n) | (BigInt(liveSlot0.protocolFee) << 184n) | (BigInt(liveSlot0.lpFee) << 208n)],
  );
const slot0Data = raw("extsload").data;
const bookData = raw("bookOf").data;

const CASES: { name: string; edit?: (r: RawRead) => Hex }[] = [
  { name: `the live pool as read at block ${fx.block} (two coins, zero idle, never swapped in)` },
  {
    // derived: slot0's word replaced by the price at the range's upper tick, where the position is all token1 (token0 0); the rest as read
    name: "one coin: the same read with the pool's price at the top of its range",
    edit: (r) => (r.data === slot0Data && r.fn === "extsload" ? slot0Word(sqrtAtTick(Number(liveBook.upper)), Number(liveBook.upper)) : r.result),
  },
  {
    // derived: bookOf with a swap in the block before (lookedBlock, moveBlock), a running move of 7 ticks, and coins left idle
    name: "a swap in the block before, with coins idle: the same read with the book's swap fields set",
    edit: (r) =>
      r.data === bookData && r.fn === "bookOf"
        ? encodeFunctionResult({
            abi: MANDATE_ABI,
            functionName: "bookOf",
            result: { ...liveBook, lookedBlock: Number(BLOCK - 1n), moveBlock: Number(BLOCK - 1n), moveTicks: 7, idle0: 1_000n, idle1: 2_000n },
          } as never)
        : r.result,
  },
];

describe("the pages on the live pool's real reads", () => {
  it("the fixture is the live pool of the record, read at one block, never swapped in and with nothing idle", () => {
    expect(fx.chainId).toBe(mandate.chainId);
    expect(raw("bookOf").to.toLowerCase()).toBe(mandate.hook?.toLowerCase());
    // what viem gives for the fixed build's uint40 fields: numbers. This is why the lens converts them.
    expect(typeof liveBook.moveBlock).toBe("number");
    expect(typeof liveBook.lookedBlock).toBe("number");
    expect(liveBook.idle0).toBe(0n);
    expect(liveBook.idle1).toBe(0n);
  });

  for (const c of CASES) {
    describe(c.name, () => {
      const load = (): Promise<PoolView> => loadPoolView(mandate, 0, replayReader(fx, c.edit));

      it("the book's block numbers and nonce reach the pages as bigints", async () => {
        const view = await load();
        const b: Book = view.book.value;
        for (const k of ["lookedBlock", "movedBlock", "nonce", "moveBlock"] as const) expect(typeof b[k], k).toBe("bigint");
        expect(view.block).toBe(BLOCK);
      });

      it("the pool page's fee, words and body", async () => {
        const view = await load();
        const live = priceAge(view).live;
        const fee = feeOf(view, live);
        expect(Number.isInteger(fee.fee)).toBe(true);
        expect(fee.fee).toBeLessThanOrEqual(view.settings.value.feeCap || fee.fee);
        directionSentence(view, live);
        const html = draw(PoolBody, { view });
        expect(html).toContain("This swap pays");
        expect(html).toMatch(/Range now \(lower to upper\)/);
      });

      it("the home page's headline and body", async () => {
        const view = await load();
        const h = headline(view, mandate.swapRouter);
        expect(h.fee).toMatch(/^\d+(\.\d+)?%/);
        expect(draw(HomeBody, { view, router: mandate.swapRouter })).toContain(h.pair);
      });

      it("the money page's quote for 0.001 ETH", async () => {
        const view = await load();
        joinBlocker(view, mandate.swapRouter);
        const r = restorePlan(view, mandate.swapRouter);
        const plan = planJoin(view, 0, "0.001", r.kind === "swap" ? r.swap : null);
        // the live pool and the idle case quote; the one-coin case holds no ETH at its price and says so in words
        if ("problem" in plan) expect(plan.problem).toMatch(/holds none of this coin/);
        else expect(plan.shares > 0n).toBe(true);
      });
    });
  }
});
