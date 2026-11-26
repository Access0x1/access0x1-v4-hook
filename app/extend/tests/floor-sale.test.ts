// THE FLOOR SALE ON THE MONEY PAGE (plan 13 part M3c): the record lists floor pools only beside the floor sale and only whole; a listed pool
// is offered only as FloorToDollars._check would take it (flETH, read from the helper, on exactly one side and a token on the other); the
// dollars come only from an ETH pool of the record's hook; the number shown is quote() at one block, and the sale is sent with that less half
// a percent; the approval is exactly the amount, to the helper, checked against the sale; and nothing passes without the record check.

import { type Address } from "viem";
import { describe, expect, it } from "vitest";
import { assertOurCall, NotOurCall } from "../calls";
import { FloorSalePanel, dollarPoolsOf, floorOffers, floorSentence, sellAmount, sellApproval, sellBlocker, sellCall } from "../components/floor-sale-panel";
import { mandate, parseRecord } from "../deployment";
import { floorQuoteOf, type Reader } from "../lens";
import { ZERO_ADDRESS } from "../record";
import { minOutOf } from "../screens/human";
import { MoneyPage } from "../screens/money";
import { startOf } from "../use-partr";
import { draw } from "./helpers";
import { a, FLETH, FLOOR, goodRead, HOOK, liveFor, OTHER, partRRecord } from "./partr-fixture";

const USDC = a(0x0b);
const WETH = a(0x0c);
const PUNK = a(0x9a1);
const ME = a(0xe1);
const NFTX_HOOK = a(0x4e7);
const POOLS = [
  { id: "0x" + "22".repeat(32), label: "Made-up ETH pool", key: { currency0: ZERO_ADDRESS, currency1: USDC, fee: 8388608, tickSpacing: 20 } },
  { id: "0x" + "33".repeat(32), label: "Made-up token pool", key: { currency0: USDC, currency1: WETH, fee: 8388608, tickSpacing: 20 } },
];
const floorKey = (c0: Address, c1: Address) => ({ currency0: c0, currency1: c1, fee: 3000, tickSpacing: 60, hooks: NFTX_HOOK });
const FLOOR_POOLS = [
  { label: "Made-up floor pool, flETH first", key: floorKey(FLETH, PUNK) },
  { label: "Made-up floor pool, flETH second", key: floorKey(WETH, FLETH) },
];
const REC = partRRecord({ pools: POOLS, floorPools: FLOOR_POOLS });
const LIVE = liveFor(REC);
const checked = (rec: typeof REC) => ({ ...startOf(rec), checking: false, check: liveFor(rec), read: goodRead(rec), block: 7n });
const buttons = (html: string) => html.match(/<button\b[^>]*>/g) ?? [];

describe("the record's floor pools", () => {
  it("are read whole: a label and every field of the key, the hook included", () => {
    expect(REC.floorPools).toEqual([
      { label: "Made-up floor pool, flETH first", key: floorKey(FLETH, PUNK) },
      { label: "Made-up floor pool, flETH second", key: floorKey(WETH, FLETH) },
    ]);
    expect(partRRecord({ pools: POOLS }).floorPools).toEqual([]);
  });

  it("a pool with no label, a missing side or hook, or a fee that is not a whole number is a wrong record", () => {
    const bad = (p: unknown) => () => partRRecord({ floorPools: [p] });
    expect(bad({ label: " ", key: floorKey(FLETH, PUNK) })).toThrow(/needs a label and a key/);
    expect(bad({ label: "x" })).toThrow(/needs a label and a key/);
    expect(bad({ label: "x", key: { ...floorKey(FLETH, PUNK), hooks: undefined } })).toThrow(/hooks is missing/);
    expect(bad({ label: "x", key: { ...floorKey(FLETH, PUNK), currency1: "0x12" } })).toThrow();
    expect(bad({ label: "x", key: { ...floorKey(FLETH, PUNK), fee: 0.5 } })).toThrow(/fee is not a whole number/);
    expect(bad({ label: "x", key: { ...floorKey(FLETH, PUNK), tickSpacing: "60" } })).toThrow(/tickSpacing is not a whole number/);
  });

  it("floor pools listed with no floor sale named mean nothing: a wrong record", () => {
    expect(() => partRRecord({ floorToDollars: null, floorPools: FLOOR_POOLS })).toThrow(/lists floor pools but no floorToDollars/);
    expect(parseRecord({ mandate: { ...{ chainId: 1301, chainName: "Unichain Sepolia", deployed: false, poolManager: null, hook: null, lens: null, priceSource: null, mask: "0x28C8", pools: [] } } }).floorPools).toEqual([]);
  });
});

describe("which floor pools are offered", () => {
  it("only with flETH on exactly one side and a token on the other; the floor token is the other side", () => {
    expect(floorOffers(REC, FLETH).map((o) => [o.label, o.floorToken])).toEqual([
      ["Made-up floor pool, flETH first", PUNK],
      ["Made-up floor pool, flETH second", WETH],
    ]);
    const odd = partRRecord({
      floorPools: [
        { label: "both sides", key: floorKey(FLETH, FLETH) },
        { label: "neither side", key: floorKey(WETH, PUNK) },
        { label: "against ETH", key: floorKey(ZERO_ADDRESS, FLETH) },
        { label: "good", key: floorKey(PUNK, FLETH) },
      ],
    });
    expect(floorOffers(odd, FLETH).map((o) => o.label)).toEqual(["good"]);
    // a helper with no flETH offers nothing, even the pool whose other side is native ETH (address zero)
    expect(floorOffers(odd, ZERO_ADDRESS)).toEqual([]);
  });

  it("none while flETH is unknown, zero, or another coin than the pools quote in", () => {
    expect(floorOffers(REC, null)).toEqual([]);
    expect(floorOffers(REC, undefined)).toEqual([]);
    expect(floorOffers(REC, ZERO_ADDRESS)).toEqual([]);
    expect(floorOffers(REC, OTHER)).toEqual([]);
  });

  it("the dollars come only from the record's ETH pools, as full keys on the record's hook", () => {
    expect(dollarPoolsOf(REC)).toEqual([{ label: "Made-up ETH pool", key: { ...POOLS[0]!.key, hooks: HOOK } }]);
  });
});

describe("the panel before the check and its sentence", () => {
  it("the money page carries it after the join only when its record names the floor sale (a part that does not run is not on the page)", () => {
    const html = draw(MoneyPage, { rec: REC });
    expect(html).toContain("Sell a floor token for dollars");
    expect(html.indexOf("Sell a floor token for dollars")).toBeGreaterThan(html.indexOf("Put money in"));
    expect(draw(MoneyPage, { rec: partRRecord({ pools: POOLS, floorToDollars: null }) })).not.toContain("Sell a floor token for dollars");
    expect(draw(MoneyPage, { rec: mandate }).includes("Sell a floor token for dollars")).toBe(mandate.floorToDollars !== null);
  });

  it("the live test network's record names no floor sale: the panel says so and has nothing to press", () => {
    const html = draw(FloorSalePanel, { rec: mandate });
    expect(html).toContain("Sell a floor token for dollars");
    expect(html).toContain("Unichain Sepolia&#x27;s record names no floor sale: there is no sale here.");
    expect(buttons(html)).toEqual([]);
  });

  it("a record that names the floor sale shows only that it is checking: no amount, no approval, no sale, until the chain agrees", () => {
    const html = draw(FloorSalePanel, { rec: REC });
    expect(html).toContain("Checking these contracts on the chain before anything is shown");
    expect(buttons(html)).toEqual([]);
    expect(html).not.toContain("<input");
  });

  it("checked, with a pool to offer and an ETH pool for the dollars: live", () => {
    expect(floorSentence(checked(REC), REC).live).toBe(true);
    expect(floorSentence(startOf(REC), REC).live).toBe(false);
  });

  it("checked but nothing to offer: no floor sale named, no floor pool listed, or no ETH pool of the hook", () => {
    const noSale = partRRecord({ pools: POOLS, floorToDollars: null });
    expect(floorSentence(checked(noSale), noSale)).toEqual({
      live: false,
      tone: "info",
      words: "Unichain Sepolia's record names no floor sale: there is no sale here.",
    });
    const noPools = partRRecord({ pools: POOLS });
    expect(floorSentence(checked(noPools), noPools)).toMatchObject({ live: false, words: expect.stringMatching(/^No floor pool is listed on Unichain Sepolia:/) });
    const noEth = partRRecord({ pools: [POOLS[1]], floorPools: FLOOR_POOLS });
    expect(floorSentence(checked(noEth), noEth)).toMatchObject({ live: false, words: expect.stringMatching(/^No ETH pool of the hook/) });
    // flETH as the helper answers it decides: a helper that quotes in another coin offers none of the listed pools
    const elsewhere = { ...checked(REC), read: { ...goodRead(REC), floorToDollars: { ...goodRead(REC).floorToDollars!, flEth: OTHER } } };
    expect(floorSentence(elsewhere, REC).live).toBe(false);
  });
});

describe("the quote", () => {
  /** A made-up chain where quote() pays a different amount at each block. */
  const chain = (): { c: Reader; asked: unknown[] } => {
    const asked: unknown[] = [];
    const c = {
      async simulateContract(q: { address: Address; functionName: string; args: unknown[]; blockNumber: bigint }) {
        asked.push(q);
        return { result: [1_000_000n + q.blockNumber, 2n * q.blockNumber] };
      },
    } as unknown as Reader;
    return { c, asked };
  };
  const [floor] = floorOffers(REC, FLETH);
  const [dollar] = dollarPoolsOf(REC);

  it("TEST: the quote shown equals quote() at the block: the helper's own quote, of exactly these pools and this amount, at that block", async () => {
    const { c, asked } = chain();
    const r = await floorQuoteOf(FLOOR, floor!.key, dollar!.key, 40n, 77n, c);
    expect(r.value).toEqual({ amountOut: 1_000_077n, eth: 154n });
    expect(r.block).toBe(77n);
    expect(r.call).toMatch(/^FloorToDollars\.quote\(/);
    expect(asked).toEqual([expect.objectContaining({ address: FLOOR, functionName: "quote", args: [floor!.key, dollar!.key, 40n], blockNumber: 77n })]);
    const later = await floorQuoteOf(FLOOR, floor!.key, dollar!.key, 40n, 78n, c);
    expect(later.value.amountOut).toBe(1_000_078n);
  });

  it("the sale is sent with that quote less half a percent as its minimum, the quote's deadline, and the dollars to the wallet", async () => {
    const { c } = chain();
    const q = await floorQuoteOf(FLOOR, floor!.key, dollar!.key, 40n, 77n, c);
    const call = sellCall(REC, floor!, dollar!, { amountIn: 40n, out: q.value.amountOut, deadline: 999n }, ME, null);
    const d = assertOurCall(REC, call, { partR: LIVE });
    expect(d.name).toBe("sell");
    expect(call.to).toBe(FLOOR);
    expect(call.value).toBe(0n);
    expect(minOutOf(1_000_077n)).toBe(995_076n);
    expect(d.args.slice(2)).toEqual([40n, 995_076n, ME, 999n]);
  });
});

describe("what the panel sends", () => {
  const [floor, second] = floorOffers(REC, FLETH);
  const [dollar] = dollarPoolsOf(REC);
  const ctx = (forCall: ReturnType<typeof sellApproval>["forCall"]) => ({ partR: LIVE, spender: "floorToDollars" as const, forCall, flEth: FLETH });

  it("the approval is exactly the amount of the floor token, to the floor sale, checked against the sale itself", () => {
    const x = sellApproval(REC, floor!, dollar!, 40n, ME, null);
    expect(x.call.to).toBe(PUNK);
    expect(assertOurCall(REC, x.call, ctx(x.forCall)).args).toEqual([FLOOR, 40n]);
    const y = sellApproval(REC, second!, dollar!, 5n, ME, null);
    expect(y.call.to).toBe(WETH);
    expect(assertOurCall(REC, y.call, ctx(y.forCall)).args).toEqual([FLOOR, 5n]);
  });

  it("an approval checked against a sale of another amount, with no sale, or with no flETH is refused", () => {
    const x = sellApproval(REC, floor!, dollar!, 40n, ME, null);
    const other = sellApproval(REC, floor!, dollar!, 41n, ME, null).forCall;
    expect(() => assertOurCall(REC, x.call, ctx(other))).toThrow(/exact amount/);
    expect(() => assertOurCall(REC, x.call, { partR: LIVE, spender: "floorToDollars" })).toThrow(/goes with that call/);
    expect(() => assertOurCall(REC, x.call, { ...ctx(x.forCall), flEth: undefined })).toThrow(/flETH's address/);
  });

  it("a sale into a pool of another hook, or into a token pool, is refused before a wallet sees it", () => {
    const foreign = { label: "x", key: { ...dollar!.key, hooks: OTHER } };
    expect(() => sellCall(REC, floor!, foreign, { amountIn: 40n, out: 10n, deadline: 1n }, ME, null)).toThrow(/hook in the record only/);
    const tokens = { label: "x", key: { ...POOLS[1]!.key, hooks: HOOK } };
    expect(() => sellCall(REC, floor!, tokens, { amountIn: 40n, out: 10n, deadline: 1n }, ME, null)).toThrow(/ETH pool of the hook/);
  });

  it("a sale of nothing or to nobody is refused, and nothing of it passes without the record check", () => {
    expect(() => assertOurCall(REC, sellCall(REC, floor!, dollar!, { amountIn: 0n, out: 10n, deadline: 1n }, ME, null), { partR: LIVE })).toThrow(/more than nothing/);
    expect(() => assertOurCall(REC, sellCall(REC, floor!, dollar!, { amountIn: 1n, out: 10n, deadline: 1n }, ZERO_ADDRESS, null), { partR: LIVE })).toThrow(/never to nobody/);
    const call = sellCall(REC, floor!, dollar!, { amountIn: 40n, out: 10n, deadline: 1n }, ME, null);
    expect(() => assertOurCall(REC, call, {})).toThrow(NotOurCall);
    expect(() => assertOurCall(REC, call, {})).toThrow(/not checked on this network/);
    const x = sellApproval(REC, floor!, dollar!, 40n, ME, null);
    expect(() => assertOurCall(REC, x.call, { spender: "floorToDollars", forCall: x.forCall, flEth: FLETH })).toThrow(/not checked on this network/);
  });
});

describe("the Sell button", () => {
  it("says the first thing missing, in order, and nothing once it can be pressed", () => {
    const ok = { busy: false, account: ME, typed: 5n, balance: 10n, needsApproval: false, quoted: true };
    expect(sellBlocker(ok)).toBeNull();
    expect(sellBlocker({ ...ok, busy: true, account: null })).toBeNull();
    expect(sellBlocker({ ...ok, account: null, typed: null })).toMatch(/^Connect your wallet/);
    expect(sellBlocker({ ...ok, typed: null, balance: null })).toMatch(/not an amount/);
    expect(sellBlocker({ ...ok, typed: 0n, balance: null })).toMatch(/^Type how much/);
    // an empty box (the panel before anything is typed) asks for an amount, never "not an amount" (live check 11-22)
    expect(sellBlocker({ ...ok, typed: sellAmount("", { decimals: 18 }), balance: null })).toMatch(/^Type how much/);
    expect(sellBlocker({ ...ok, typed: sellAmount("x", { decimals: 18 }), balance: null })).toMatch(/not an amount/);
    expect(sellAmount("1", null)).toBeNull();
    expect(sellBlocker({ ...ok, balance: null, needsApproval: true })).toMatch(/^Reading what your wallet holds/);
    expect(sellBlocker({ ...ok, typed: 11n, needsApproval: true })).toMatch(/more than your wallet holds/);
    expect(sellBlocker({ ...ok, needsApproval: true, quoted: false })).toMatch(/^Approve exactly this amount/);
    expect(sellBlocker({ ...ok, quoted: false })).toMatch(/^Reading the quote/);
  });
});
