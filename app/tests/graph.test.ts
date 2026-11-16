// THE INDEX, READ SAFELY: the question it asks, rows believed only when they are shaped like payments and add up, a failure that gives a reason and never the
// address (which carries the key), and no rows at all rather than half of an index.

import { describe, expect, it } from "vitest";
import type { Address } from "viem";

import { GRAPH_MAX_ROWS, PAYMENTS_QUERY, graphMeta, readGraphSales, type GraphFetch } from "../lib/graph";

const URL_WITH_KEY = "https://index.invalid/api/SECRETKEY123/subgraphs/id/abc";
const TOKEN = "0x036CbD53842c5426634e7929541eC2318f3dCF7e" as Address;
const ASSET = { symbol: "USDC", decimals: 6 };
const row = (n: number, over: Record<string, unknown> = {}) => ({ id: `0xaa${n}-${n}`, transactionHash: `0xaa${n}`, blockTimestamp: String(1_794_753_718 - n * 60), buyer: `0x${"7".repeat(40)}`, gross: "1000301", fee: "10003", net: "990298", ...over });
const answering = (body: unknown, status = 200): GraphFetch & { calls: { url: string; body: { query: string; variables: Record<string, unknown> } }[] } => {
  const calls: { url: string; body: { query: string; variables: Record<string, unknown> } }[] = [];
  const f = (async (url: string, init: { body: string }) => {
    calls.push({ url, body: JSON.parse(init.body) });
    return { ok: status >= 200 && status < 300, status, json: async () => body };
  }) as unknown as GraphFetch & { calls: typeof calls };
  f.calls = calls;
  return f;
};

describe("the question", () => {
  it("asks for one merchant's payments in one token, newest first, and for how far the index has read", () => {
    expect(PAYMENTS_QUERY).toContain("merchantId: $merchant");
    expect(PAYMENTS_QUERY).toContain("token: $token");
    expect(PAYMENTS_QUERY).toContain("orderDirection: desc");
    expect(PAYMENTS_QUERY).toContain("_meta");
  });

  it("sends the merchant as digits and the token in lower case, to the address it was given", async () => {
    const f = answering({ data: { payments: [], _meta: { block: { number: 59_158_102 } } } });
    await readGraphSales(f, URL_WITH_KEY, 5n, TOKEN, ASSET);
    expect(f.calls).toHaveLength(1);
    expect(f.calls[0]?.url).toBe(URL_WITH_KEY);
    expect(f.calls[0]?.body.variables).toEqual({ merchant: "5", token: TOKEN.toLowerCase(), first: GRAPH_MAX_ROWS });
  });
});

describe("readGraphSales", () => {
  it("turns rows into payments, newest first as the index gave them, and says how far the index has read", async () => {
    const snap = await readGraphSales(answering({ data: { payments: [row(1), row(2)], _meta: { block: { number: 59_158_102 }, hasIndexingErrors: false } } }), URL_WITH_KEY, 5n, TOKEN, ASSET);
    expect(snap.source).toBe("graph");
    expect(snap.error).toBeUndefined();
    expect(snap.block).toBe("59158102");
    expect(snap.payments.map((p) => p.tx)).toEqual(["0xaa1", "0xaa2"]);
    expect(snap.payments[0]).toMatchObject({ gross: 1_000_301n, fee: 10_003n, net: 990_298n, at: new Date((1_794_753_718 - 60) * 1000).toISOString() });
    expect(snap.note).toMatch(/derived view that can lag/);
    expect(snap.note).toMatch(/block 59,158,102/);
  });

  it("says when the index reports errors, and when it only has the newest rows", async () => {
    const errors = await readGraphSales(answering({ data: { payments: [row(1)], _meta: { block: { number: 7 }, hasIndexingErrors: true } } }), URL_WITH_KEY, 5n, TOKEN, ASSET);
    expect(errors.note).toMatch(/it reports errors/);
    const many = Array.from({ length: GRAPH_MAX_ROWS }, (_, i) => row(i + 1));
    const cut = await readGraphSales(answering({ data: { payments: many, _meta: { block: { number: 7 } } } }), URL_WITH_KEY, 5n, TOKEN, ASSET);
    expect(cut.payments).toHaveLength(GRAPH_MAX_ROWS);
    expect(cut.note).toContain(`Only the newest ${GRAPH_MAX_ROWS} are shown.`);
  });

  it("refuses the whole answer when one row is not a payment that adds up (never half of an index)", async () => {
    const bad = await readGraphSales(answering({ data: { payments: [row(1), row(2, { net: "990299" })] } }), URL_WITH_KEY, 5n, TOKEN, ASSET);
    expect(bad.payments).toEqual([]);
    expect(bad.error).toMatch(/does not add up|not a payment/);
    for (const broken of [row(1, { gross: "12.5" }), row(1, { buyer: 7 }), row(1, { blockTimestamp: "-1" }), null, "x"]) {
      const snap = await readGraphSales(answering({ data: { payments: [broken] } }), URL_WITH_KEY, 5n, TOKEN, ASSET);
      expect(snap.payments).toEqual([]);
      expect(snap.error).toBeTruthy();
    }
  });

  it("gives a reason and no rows for an answer that is not a list", async () => {
    const snap = await readGraphSales(answering({ data: { payments: "nope" } }), URL_WITH_KEY, 5n, TOKEN, ASSET);
    expect(snap.payments).toEqual([]);
    expect(snap.error).toBe("The index answered something this page does not understand.");
  });

  it("says what kind of failure it was, and never prints the address (it carries the key)", async () => {
    const refused = await readGraphSales(answering({}, 401), URL_WITH_KEY, 5n, TOKEN, ASSET);
    expect(refused.error).toBe("The index refused the request (check its key).");
    const broken = await readGraphSales(answering({}, 500), URL_WITH_KEY, 5n, TOKEN, ASSET);
    expect(broken.error).toBe("The index answered with an error (500).");
    const gql = await readGraphSales(answering({ errors: [{ message: `bad query at ${URL_WITH_KEY}` }] }), URL_WITH_KEY, 5n, TOKEN, ASSET);
    expect(gql.error).toBe("The index could not answer that question.");
    const down = await readGraphSales((async () => { throw new Error(`connect ECONNREFUSED ${URL_WITH_KEY}`); }) as unknown as GraphFetch, URL_WITH_KEY, 5n, TOKEN, ASSET);
    expect(down.error).toBe("The index could not be reached.");
    const slow = await readGraphSales((async () => { throw Object.assign(new Error("timed out"), { name: "TimeoutError" }); }) as unknown as GraphFetch, URL_WITH_KEY, 5n, TOKEN, ASSET);
    expect(slow.error).toBe("The index did not answer in time.");
    for (const snap of [refused, broken, gql, down, slow]) {
      expect(JSON.stringify(snap)).not.toContain("SECRETKEY123");
      expect(snap.payments).toEqual([]);
    }
  });

  it("is off, with the setting named, when there is no address, and has no one to read for when there is no merchant", async () => {
    const f = answering({});
    const off = await readGraphSales(f, undefined, 5n, TOKEN, ASSET);
    expect(off.error).toBe("The Graph is not connected: set KIT_GRAPH_URL on the server.");
    expect(f.calls).toEqual([]);
    const nobody = await readGraphSales(f, URL_WITH_KEY, null, TOKEN, ASSET);
    expect(nobody.error).toMatch(/No merchant id/);
    expect(f.calls).toEqual([]);
  });
});

describe("graphMeta", () => {
  it("says how far the index has read", async () => {
    expect(await graphMeta(answering({ data: { _meta: { block: { number: 59_158_102 }, hasIndexingErrors: false } } }), URL_WITH_KEY)).toEqual({ ok: true, block: "59158102", errors: false });
    expect(await graphMeta(answering({ data: { _meta: { block: { number: "7" }, hasIndexingErrors: true } } }), URL_WITH_KEY)).toEqual({ ok: true, block: "7", errors: true });
  });

  it("gives the reason when it cannot, with no address in it", async () => {
    expect(await graphMeta(answering({ data: {} }), URL_WITH_KEY)).toEqual({ ok: false, reason: "The index did not say how far it has read." });
    const down = await graphMeta((async () => { throw new Error(URL_WITH_KEY); }) as unknown as GraphFetch, URL_WITH_KEY);
    expect(down).toEqual({ ok: false, reason: "The index could not be reached." });
  });
});
