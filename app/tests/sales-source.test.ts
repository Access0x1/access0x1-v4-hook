// WHERE THE NUMBERS COME FROM: the source is chosen from the address, then the environment, then the sample; the chain is read for one merchant in
// one token over a window a public node allows, and a read that fails is said, never replaced by the sample.

import { describe, expect, it } from "vitest";
import type { Address, Hex } from "viem";

import { CHAIN_MAX_LOGS, CHAIN_WINDOW_BLOCKS, SOURCES, chooseSource, isSource, readChainSales, sampleSnapshot, type LogReader, type SalesRecord } from "../lib/sales-source";

const ROUTER = "0x1111111111111111111111111111111111111111" as Address;
const USDC = "0x2222222222222222222222222222222222222222" as Address;
const OTHER = "0x3333333333333333333333333333333333333333" as Address;
const REC: SalesRecord = { name: "Base Sepolia", router: { address: ROUTER }, usdc: { address: USDC, decimals: 6 } };
const HEAD = 59_158_102n;
const hash = (n: number) => `0x${n.toString(16).padStart(64, "0")}` as Hex;

type Log = { args: { buyer: Address; token: Address; grossAmount: bigint; feeAmount: bigint; netAmount: bigint }; transactionHash: Hex; blockNumber: bigint; logIndex: number };
const log = (n: number, block: bigint, token = USDC, gross = 1_000_301n): Log => ({ args: { buyer: `0x${"7".repeat(40)}` as Address, token, grossAmount: gross, feeAmount: gross / 100n, netAmount: gross - gross / 100n }, transactionHash: hash(n), blockNumber: block, logIndex: n });

function reader(logs: Log[], over: Partial<LogReader> = {}): LogReader & { asked: { from: bigint; to: bigint; merchantId: bigint }[] } {
  const asked: { from: bigint; to: bigint; merchantId: bigint }[] = [];
  return {
    asked,
    async getBlockNumber() { return HEAD; },
    async getBlock({ blockNumber }) { return { timestamp: 1_794_753_718n - (HEAD - blockNumber) * 2n }; },
    async getLogs(args) { asked.push({ from: args.fromBlock, to: args.toBlock, merchantId: args.args.merchantId }); return logs; },
    ...over,
  };
}

describe("chooseSource", () => {
  it("takes the address first, then the environment, then the sample", () => {
    expect(chooseSource("chain", { KIT_SALES_SOURCE: "graph" })).toBe("chain");
    expect(chooseSource(undefined, { KIT_SALES_SOURCE: "graph" })).toBe("graph");
    expect(chooseSource(undefined, {})).toBe("sample");
  });

  it("ignores a value that is not a source, in either place, and takes the first of a repeated one", () => {
    expect(chooseSource("nonsense", { KIT_SALES_SOURCE: "chain" })).toBe("chain");
    expect(chooseSource(undefined, { KIT_SALES_SOURCE: "x" })).toBe("sample");
    expect(chooseSource(["graph", "chain"], {})).toBe("graph");
    expect(SOURCES.every(isSource)).toBe(true);
    expect(isSource("sampl")).toBe(false);
  });
});

describe("readChainSales", () => {
  it("reads one merchant's payments from the router over the last window of blocks", async () => {
    const r = reader([log(1, HEAD - 5n), log(2, HEAD - 100n)]);
    const snap = await readChainSales(r, REC, 5n);
    expect(r.asked).toEqual([{ from: HEAD - CHAIN_WINDOW_BLOCKS, to: HEAD, merchantId: 5n }]);
    expect(snap.source).toBe("chain");
    expect(snap.error).toBeUndefined();
    expect(snap.block).toBe(HEAD.toString());
    expect(snap.payments.map((p) => p.id)).toEqual([`${hash(1)}:1`, `${hash(2)}:2`]);
    expect(snap.payments[0]).toMatchObject({ tx: hash(1), gross: 1_000_301n, fee: 10_003n, net: 990_298n });
    expect(snap.note).toMatch(/last 9,000 blocks of Base Sepolia, about \d+ hours?, up to block 59,158,102/);
  });

  it("puts each payment at the time of its block, and puts the newest first", async () => {
    const snap = await readChainSales(reader([log(1, HEAD - 500n), log(2, HEAD - 5n)]), REC, 5n);
    expect(snap.payments.map((p) => p.tx)).toEqual([hash(2), hash(1)]);
    expect(snap.payments[0]?.at).toBe(new Date((1_794_753_718 - 10) * 1000).toISOString());
  });

  it("counts only the recorded token, and says how many were left out", async () => {
    const snap = await readChainSales(reader([log(1, HEAD - 5n), log(2, HEAD - 6n, OTHER), log(3, HEAD - 7n, OTHER)]), REC, 5n);
    expect(snap.payments).toHaveLength(1);
    expect(snap.note).toMatch(/2 payments in another token are not counted\./);
  });

  it("takes only the newest few hundred, and says so", async () => {
    const many = Array.from({ length: CHAIN_MAX_LOGS + 30 }, (_, i) => log(i + 1, HEAD - BigInt(i + 1)));
    const snap = await readChainSales(reader(many), REC, 5n);
    expect(snap.payments).toHaveLength(CHAIN_MAX_LOGS);
    expect(snap.note).toContain(`Only the newest ${CHAIN_MAX_LOGS} are shown.`);
  });

  it("does not search before the first block on a young chain", async () => {
    const r = reader([], { async getBlockNumber() { return 100n; } });
    await readChainSales(r, REC, 5n);
    expect(r.asked[0]?.from).toBe(0n);
  });

  it("says there is no one to read for when no merchant is set, and reads nothing", async () => {
    const r = reader([log(1, HEAD)]);
    const snap = await readChainSales(r, REC, null);
    expect(snap.payments).toEqual([]);
    expect(snap.error).toMatch(/No merchant id/);
    expect(r.asked).toEqual([]);
  });

  it("gives the reason and no payments when the chain cannot be read, and never the sample", async () => {
    const snap = await readChainSales(reader([], { async getBlockNumber() { throw new Error("HTTP request failed.\nURL: http://x"); } }), REC, 5n);
    expect(snap.source).toBe("chain");
    expect(snap.payments).toEqual([]);
    expect(snap.error).toBe("HTTP request failed.");
    expect(snap.note).toMatch(/could not be read/);
  });
});

describe("sampleSnapshot", () => {
  it("says in its own note that nothing in it happened", () => {
    const snap = sampleSnapshot("2026-11-15T14:00:00.000Z", { symbol: "USDC", decimals: 6 });
    expect(snap.source).toBe("sample");
    expect(snap.payments.length).toBeGreaterThan(60);
    expect(snap.note).toMatch(/Nothing here happened/);
  });
});
