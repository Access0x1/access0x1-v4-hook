// THE FLOOR SALE ON THE MONEY PAGE (plan 13 part M3c): the record lists floor pools only beside the floor sale and only whole; a listed pool
// is offered only as FloorToDollars._check would take it (flETH, read from the helper, on exactly one side and a token on the other); the
// dollars come only from an ETH pool of the record's hook; the number shown is quote() at one block, and the sale is sent with that less half
// a percent; the approval is exactly the amount, to the helper, checked against the sale; and nothing passes without the record check.

import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { decodeFunctionData, encodeAbiParameters, encodeEventTopics, encodeFunctionData, parseAbi, type Address, type Hex } from "viem";
import { describe, expect, it } from "vitest";
import { assertOurCall, buildWrapFlEth, ERC20_ABI, FLETH_ABI, floorBuyLimit, isqrt, NotOurCall, SWAP_ROUTER_ABI } from "../calls";
import { afterBuy, BUY_DEFAULT, buyAmount, gasFor, buyBlocker, buyCalls, buyLabel, buyStep, FloorSalePanel, dollarPoolsOf, floorOffers, floorSentence, sellAmount, sellApproval, sellBlocker, sellCall } from "../components/floor-sale-panel";
import { mandate, parseRecord, recordFor, type PoolKey } from "../deployment";
import { floorQuoteOf, receivedIn, type Reader } from "../lens";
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
const EVENTS = parseAbi(["event Transfer(address indexed from, address indexed to, uint256 value)", "event Approval(address indexed owner, address indexed spender, uint256 value)"]);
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

// THE BUY STEP (owner, 2026-12-06): three calls from the wallet, each checked against one plan: WRAP (flETH's deposit(0), the ETH as the
// value), an approval of exactly that flETH to the record's router, and the router's swap in a listed floor pool, flETH in, exact input,
// its price limit 1% past the price read. Then the floor token the buy brought, read from its own receipt, goes in the Sell box.
describe("the Buy step", () => {
  const ROUTER = a(0x7f0e);
  const BUY_REC = partRRecord({ pools: POOLS, floorPools: FLOOR_POOLS, swapRouter: ROUTER });
  const BUY_LIVE = liveFor(BUY_REC);
  const [first, second] = floorOffers(BUY_REC, FLETH);
  // NFTX's PUNK / flETH pool on Ethereum, read on a fork at block 26568317 (2026-12-06), and the limit worked out there by python's math.isqrt
  const SQRT = 15036137857507171910888387324n;
  const FORK_LIMIT = 14960768270822884526482041962n;
  const AMOUNT = 50_000_000_000_000n;
  const calls3 = (offer = first!, amount = AMOUNT, sqrt = SQRT) => buyCalls(BUY_REC, offer, FLETH, amount, sqrt, BUY_LIVE, null);
  const swapArgs = (data: Hex) => decodeFunctionData({ abi: SWAP_ROUTER_ABI, data }).args as unknown as [PoolKey, { zeroForOne: boolean; amountSpecified: bigint; sqrtPriceLimitX96: bigint }, { takeClaims: boolean; settleUsingBurn: boolean }, Hex];
  const swapData = (k: PoolKey, p: { zeroForOne: boolean; amountSpecified: bigint; sqrtPriceLimitX96: bigint }, t = { takeClaims: false, settleUsingBurn: false }, hookData: Hex = "0x") =>
    encodeFunctionData({ abi: SWAP_ROUTER_ABI, functionName: "swap", args: [k, p, t, hookData] });

  it("opens at 0.00005 ETH, read as 5e13 wei; an empty box is 0, a word is not an amount", () => {
    expect(BUY_DEFAULT).toBe("0.00005");
    expect(buyAmount(BUY_DEFAULT)).toBe(AMOUNT);
    expect(buyAmount("")).toBe(0n);
    expect(buyAmount("x")).toBeNull();
    expect(buyAmount("0.0000000000000000001")).toBeNull();
  });

  it("the limit is 1% of the price past the price read, as a square root, floor: the fork's own number, and both ways", () => {
    const lo = floorBuyLimit(SQRT, true);
    expect(lo).toBe(FORK_LIMIT);
    expect(lo * lo <= (SQRT * SQRT * 99n) / 100n && (SQRT * SQRT * 99n) / 100n < (lo + 1n) * (lo + 1n)).toBe(true);
    const hi = floorBuyLimit(SQRT, false);
    expect(hi * hi <= (SQRT * SQRT * 101n) / 100n && (SQRT * SQRT * 101n) / 100n < (hi + 1n) * (hi + 1n)).toBe(true);
    // a price at the edge v4 allows leaves no room for the limit: no buy
    expect(() => floorBuyLimit(4295128740n, true)).toThrow(/edge of what v4 allows/);
  });

  it("isqrt is the floor square root on 3,000 seeded numbers up to 2^320, and on the edges", () => {
    let s = 0x5eedn;
    const next = () => (s = (s * 6364136223846793005n + 1442695040888963407n) & ((1n << 64n) - 1n));
    for (let i = 0; i < 3000; i++) {
      const bits = BigInt(1 + (i % 320));
      let n = 0n;
      for (let w = 0n; w < bits; w += 64n) n = (n << 64n) | next();
      n &= (1n << bits) - 1n;
      const r = isqrt(n);
      expect(r * r <= n && n < (r + 1n) * (r + 1n), n.toString()).toBe(true);
    }
    expect([0n, 1n, 2n, 3n, 4n, 99n, 100n].map(isqrt)).toEqual([0n, 1n, 1n, 1n, 2n, 9n, 10n]);
    expect(() => isqrt(-1n)).toThrow();
  });

  it("the three calls: wrap is deposit(0) to the floor sale's flETH with exactly the ETH; the approval exactly that flETH to the router; the buy flETH in, exact input, the limit", () => {
    const x = calls3();
    expect(x.wrap.call).toMatchObject({ name: "wrapFlEth", to: FLETH, value: AMOUNT });
    expect(decodeFunctionData({ abi: FLETH_ABI, data: x.wrap.call.data }).args).toEqual([0n]);
    expect(x.wrap.call.data.slice(0, 10)).toBe("0xb6b55f25");
    expect(x.approve.call).toMatchObject({ name: "approve", to: FLETH, value: 0n });
    expect(decodeFunctionData({ abi: ERC20_ABI, data: x.approve.call.data }).args).toEqual([ROUTER, AMOUNT]);
    expect(x.buy.call).toMatchObject({ name: "swap", to: ROUTER, value: 0n });
    const [k, p, t, hookData] = swapArgs(x.buy.call.data);
    expect(k).toEqual(first!.key);
    expect(p).toEqual({ zeroForOne: true, amountSpecified: -AMOUNT, sqrtPriceLimitX96: FORK_LIMIT });
    expect(t).toEqual({ takeClaims: false, settleUsingBurn: false });
    expect(hookData).toBe("0x");
    expect(x.buy.call.words).toMatch(/^BUY A FLOOR TOKEN/);
    expect(x.wrap.call.words).toMatch(/^WRAP ETH INTO flETH/);
    for (const c of [x.wrap, x.approve, x.buy]) expect(assertOurCall(BUY_REC, c.call, c.ctx).name).toBe(c.call.name);
  });

  it("in a floor pool with flETH second, the buy puts flETH in all the same: zeroForOne false, its limit 1% above", () => {
    const x = calls3(second!);
    const [, p] = swapArgs(x.buy.call.data);
    expect(p).toEqual({ zeroForOne: false, amountSpecified: -AMOUNT, sqrtPriceLimitX96: floorBuyLimit(SQRT, false) });
    expect(p.sqrtPriceLimitX96 > SQRT).toBe(true);
    expect(assertOurCall(BUY_REC, x.buy.call, x.buy.ctx).name).toBe("swap");
  });

  it("a buy that is not exactly the plan is refused before a wallet sees it", () => {
    const x = calls3();
    const ctx = x.buy.ctx;
    const k = first!.key;
    const p = { zeroForOne: true, amountSpecified: -AMOUNT, sqrtPriceLimitX96: FORK_LIMIT };
    const call = (data: Hex, more: { to?: Address; value?: bigint } = {}) => ({ to: more.to ?? ROUTER, data, value: more.value ?? 0n });
    expect(assertOurCall(BUY_REC, call(swapData(k, p)), ctx).name).toBe("swap");
    expect(() => assertOurCall(BUY_REC, call(swapData(k, { ...p, sqrtPriceLimitX96: FORK_LIMIT - 1n })), ctx)).toThrow(/price limit is 1%/);
    expect(() => assertOurCall(BUY_REC, call(swapData(k, { ...p, sqrtPriceLimitX96: 4295128740n })), ctx)).toThrow(/price limit is 1%/);
    expect(() => assertOurCall(BUY_REC, call(swapData(k, { ...p, amountSpecified: -AMOUNT - 1n })), ctx)).toThrow(/exactly the flETH shown/);
    expect(() => assertOurCall(BUY_REC, call(swapData(k, { ...p, amountSpecified: AMOUNT })), ctx)).toThrow(/exactly the flETH shown/);
    expect(() => assertOurCall(BUY_REC, call(swapData(k, { ...p, zeroForOne: false })), ctx)).toThrow(/puts flETH in/);
    expect(() => assertOurCall(BUY_REC, call(swapData(k, p), { to: OTHER }), ctx)).toThrow(/swap router in the record/);
    expect(() => assertOurCall(BUY_REC, call(swapData(k, p), { value: 1n }), ctx)).toThrow(/carries no value/);
    expect(() => assertOurCall(BUY_REC, call(swapData(k, p, { takeClaims: true, settleUsingBurn: false })), ctx)).toThrow(/never in claims/);
    expect(() => assertOurCall(BUY_REC, call(swapData(k, p, undefined, "0x01")), ctx)).toThrow(/no data for the hook/);
    expect(() => assertOurCall(BUY_REC, call(swapData(second!.key, p)), ctx)).toThrow(/pool it was planned for/);
    // a pool the record does not list, even planned as one: refused when built and when checked
    const foreign = { ...k, hooks: OTHER };
    expect(() => buyCalls(BUY_REC, { ...first!, key: foreign }, FLETH, AMOUNT, SQRT, BUY_LIVE, null)).toThrow(/floor pool the record lists/);
    expect(() => assertOurCall(BUY_REC, call(swapData(foreign, p)), { ...ctx, floorBuy: { ...ctx.floorBuy!, key: foreign } })).toThrow(/floor pool the record lists/);
    // nothing passes without the record check or flETH's address; and without its plan the same bytes are no floor buy (only a restore is)
    expect(() => assertOurCall(BUY_REC, x.buy.call, { ...ctx, partR: undefined })).toThrow(/not checked on this network/);
    expect(() => assertOurCall(BUY_REC, x.buy.call, { ...ctx, flEth: undefined })).toThrow(/flETH's address/);
    expect(() => assertOurCall(BUY_REC, x.buy.call, { partR: BUY_LIVE, flEth: FLETH })).toThrow(/put the pool's price back/);
    // a record with no router, or no floor sale, builds no buy
    expect(() => buyCalls(partRRecord({ pools: POOLS, floorPools: FLOOR_POOLS }), first!, FLETH, AMOUNT, SQRT, BUY_LIVE, null)).toThrow(/names no swap router/);
    expect(() => buyCalls(BUY_REC, first!, FLETH, 0n, SQRT, BUY_LIVE, null)).toThrow(/more than nothing/);
  });

  it("a wrap that is not exactly the buy's is refused: argument 0, exactly its ETH, to the floor sale's own flETH, after the check", () => {
    const x = calls3();
    const ctx = x.wrap.ctx;
    const dep = (arg: bigint) => encodeFunctionData({ abi: FLETH_ABI, functionName: "deposit", args: [arg] });
    expect(assertOurCall(BUY_REC, { to: FLETH, data: dep(0n), value: AMOUNT }, ctx).name).toBe("wrapFlEth");
    expect(() => assertOurCall(BUY_REC, { to: FLETH, data: dep(AMOUNT), value: AMOUNT }, ctx)).toThrow(/takes 0 as its argument/);
    expect(() => assertOurCall(BUY_REC, { to: FLETH, data: dep(0n), value: AMOUNT + 1n }, ctx)).toThrow(/exactly the ETH the floor buy spends/);
    expect(() => assertOurCall(BUY_REC, { to: FLETH, data: dep(0n), value: 0n }, ctx)).toThrow(/exactly the ETH the floor buy spends/);
    expect(() => assertOurCall(BUY_REC, { to: OTHER, data: dep(0n), value: AMOUNT }, ctx)).toThrow(/floor sale's own flETH/);
    expect(() => assertOurCall(BUY_REC, x.wrap.call, { ...ctx, partR: undefined })).toThrow(/not checked on this network/);
    expect(() => assertOurCall(BUY_REC, x.wrap.call, { ...ctx, floorBuy: undefined })).toThrow(/goes with the floor buy/);
    const noPools = partRRecord({ pools: POOLS, swapRouter: ROUTER });
    expect(() => assertOurCall(noPools, x.wrap.call, { ...ctx, partR: liveFor(noPools) })).toThrow(/lists no floor pool/);
    expect(() => buildWrapFlEth(partRRecord({ pools: POOLS, floorToDollars: null }), FLETH, AMOUNT, null)).toThrow(/names no floorToDollars/);
    expect(() => buildWrapFlEth(BUY_REC, FLETH, 0n, null)).toThrow(/more than nothing/);
  });

  it("an approval that is not exactly the buy's flETH, to the router, is refused", () => {
    const x = calls3();
    const ctx = x.approve.ctx;
    const approve = (token: Address, spender: Address, amount: bigint) => ({ to: token, data: encodeFunctionData({ abi: ERC20_ABI, functionName: "approve", args: [spender, amount] }), value: 0n });
    expect(assertOurCall(BUY_REC, approve(FLETH, ROUTER, AMOUNT), ctx).name).toBe("approve");
    expect(() => assertOurCall(BUY_REC, approve(FLETH, ROUTER, AMOUNT + 1n), ctx)).toThrow(/exact amount the buy puts in/);
    expect(() => assertOurCall(BUY_REC, approve(FLETH, ROUTER, 2n ** 256n - 1n), ctx)).toThrow(/exact amount the buy puts in/);
    expect(() => assertOurCall(BUY_REC, approve(FLETH, HOOK, AMOUNT), ctx)).toThrow(/swap router in the record as the spender/);
    expect(() => assertOurCall(BUY_REC, approve(PUNK, ROUTER, AMOUNT), ctx)).toThrow(/for flETH, the coin it puts in/);
    expect(() => assertOurCall(BUY_REC, x.approve.call, { ...ctx, forCall: undefined })).toThrow(/goes with the buy it is for/);
    const sale = sellCall(BUY_REC, first!, dollarPoolsOf(BUY_REC)[0]!, { amountIn: 40n, out: 10n, deadline: 1n }, ME, null);
    expect(() => assertOurCall(BUY_REC, x.approve.call, { ...ctx, forCall: sale })).toThrow(/goes with the buy it is for/);
    // the buy it goes with must pass itself: an approval checked against a buy of another limit is refused with that buy's reason
    const off = { ...x.buy.call, data: swapData(first!.key, { zeroForOne: true, amountSpecified: -AMOUNT, sqrtPriceLimitX96: FORK_LIMIT + 1n }) };
    expect(() => assertOurCall(BUY_REC, x.approve.call, { ...ctx, forCall: off })).toThrow(/price limit is 1%/);
    expect(() => assertOurCall(BUY_REC, x.approve.call, { ...ctx, partR: undefined })).toThrow(/not checked on this network/);
  });

  it("one press sends the next call, from what the wallet holds: wrap, then approve, then buy", () => {
    expect(buyStep({ flEthHeld: 0n, routerAllowance: 0n, amount: AMOUNT })).toBe("wrap");
    expect(buyStep({ flEthHeld: AMOUNT - 1n, routerAllowance: AMOUNT, amount: AMOUNT })).toBe("wrap");
    expect(buyStep({ flEthHeld: AMOUNT, routerAllowance: AMOUNT - 1n, amount: AMOUNT })).toBe("approve");
    expect(buyStep({ flEthHeld: AMOUNT, routerAllowance: AMOUNT, amount: AMOUNT })).toBe("buy");
    expect(buyLabel("wrap", "0.00005", "PUNK")).toBe("1 of 3: Wrap 0.00005 ETH into flETH");
    expect(buyLabel("approve", "0.00005", "PUNK")).toBe("2 of 3: Approve exactly 0.00005 flETH to the swap router");
    expect(buyLabel("buy", "0.00005", "PUNK")).toBe("3 of 3: Buy PUNK with 0.00005 flETH");
  });

  it("the Buy button says the first thing missing, in order, and nothing once it can be pressed", () => {
    const ok = { busy: false, account: ME, typed: AMOUNT, eth: AMOUNT * 4n, step: "wrap" as const };
    expect(buyBlocker(ok)).toBeNull();
    expect(buyBlocker({ ...ok, busy: true, account: null })).toBeNull();
    expect(buyBlocker({ ...ok, account: null, typed: null })).toMatch(/^Connect your wallet/);
    expect(buyBlocker({ ...ok, typed: null, eth: null })).toMatch(/not an amount/);
    expect(buyBlocker({ ...ok, typed: 0n, eth: null })).toMatch(/^Type how much ETH/);
    expect(buyBlocker({ ...ok, eth: null })).toMatch(/^Reading what your wallet holds/);
    expect(buyBlocker({ ...ok, step: null })).toMatch(/^Reading what your wallet holds/);
    expect(buyBlocker({ ...ok, eth: AMOUNT - 1n })).toMatch(/more ETH than your wallet holds/);
    // past the wrap, the ETH held no longer limits the step (the flETH is already there)
    expect(buyBlocker({ ...ok, eth: 0n, step: "approve" })).toBeNull();
  });

  it("what the buy brought is read from its own receipt: only the floor token's Transfer logs to the wallet, summed", async () => {
    const log = (token: Address, eventName: "Transfer" | "Approval", x: Address, y: Address, value: bigint) => ({
      address: token,
      topics: encodeEventTopics({ abi: EVENTS, eventName, args: eventName === "Transfer" ? { from: x, to: y } : { owner: x, spender: y } } as never),
      data: encodeAbiParameters([{ type: "uint256" }], [value]),
    });
    const c = {
      async getTransactionReceipt() {
        return {
          blockNumber: 88n,
          logs: [
            log(PUNK, "Transfer", OTHER, ME, 1_782_881_525_155n),
            log(PUNK, "Transfer", ME, OTHER, 5n),
            log(PUNK, "Approval", OTHER, ME, 7n),
            log(USDC, "Transfer", OTHER, ME, 9n),
          ],
        };
      },
    } as unknown as Reader;
    const r = await receivedIn("0x" + "ab".repeat(32) as Hex, PUNK, ME, c);
    expect(r.value).toBe(1_782_881_525_155n);
    expect(r.block).toBe(88n);
  });

  it("the Sell box then holds exactly what the buy brought, in the floor token's decimals, and the Sell step reads it back to the unit", async () => {
    const HASH = ("0x" + "cd".repeat(32)) as Hex;
    const asked: unknown[][] = [];
    const read = (async (...a: unknown[]) => {
      asked.push(a);
      return { value: 1_782_881_525_155n, unit: "token units", call: "x", block: 88n };
    }) as unknown as typeof receivedIn;
    const a = await afterBuy(HASH, PUNK, ME, 18, read);
    // the receipt of this buy, for the floor token, to this wallet: nothing else is asked
    expect(asked).toEqual([[HASH, PUNK, ME]]);
    expect(a.bought).toEqual({ amount: 1_782_881_525_155n, block: 88n });
    expect(a.sellText).toBe("0.000001782881525155");
    expect(sellAmount(a.sellText, { decimals: 18 })).toBe(1_782_881_525_155n);
    // the decimals are the floor token's, not ETH's
    expect((await afterBuy(HASH, PUNK, ME, 6, read)).sellText).toBe("1782881.525155");
    // the panel's buy puts exactly that text in the Sell box, from the buy's own hash, the floor token and the wallet
    const src = readFileSync(fileURLToPath(new URL("../components/floor-sale-panel.tsx", import.meta.url)), "utf8");
    expect(src).toMatch(/const after = await afterBuy\(r\.hash, offer\.floorToken, account as Address, floorDecimals\);\s*setBought\(after\.bought\);\s*setAmount\(after\.sellText\);/);
    expect(src).toMatch(/const floorDecimals = reads\.floorCoin\.decimals;/);
  });

  it("every call of the panel is sent with the node's estimate plus 30% as its gas limit, checked before the estimate is asked", async () => {
    const asked: unknown[][] = [];
    const estimate = (async (...a: unknown[]) => {
      asked.push(a);
      return 644_117n;
    }) as never;
    const call = buildWrapFlEth(BUY_REC, FLETH, AMOUNT, null);
    // the fork's own numbers (2026-12-06): anvil's estimate for the sale, 644,117, ran out of gas at 624,109; with room the limit is 837,353
    expect(await gasFor(ME, call, estimate)).toBe(837_353n);
    expect(asked).toEqual([[ME, call]]);
    const src = readFileSync(fileURLToPath(new URL("../components/floor-sale-panel.tsx", import.meta.url)), "utf8");
    expect(src).toMatch(/assertOurCall\(rec, call, ctx\);\s*const gas = await gasFor\(account as Address, call\);\s*setPhase\("wallet"\);\s*try \{\s*const hash = await sendOurCall\(walletOrError\(\), rec, account as Address, call, ctx, gas\);/);
    // the panel's only sends go through that one function
    expect(src.match(/sendOurCall\(/g)?.length).toBe(1);
  });

  it("Ethereum's record names the floor sale, NFTX's PUNK pool and the router, so the panel there waits for the check and then offers the buy", () => {
    const eth = recordFor("ethereum");
    expect(eth.floorToDollars).not.toBeNull();
    expect(eth.swapRouter).not.toBeNull();
    expect(eth.floorPools.length).toBe(1);
    const flEth = eth.floorPools[0]!.key.currency0;
    expect(floorOffers(eth, flEth).map((o) => o.floorToken)).toEqual([eth.floorPools[0]!.key.currency1]);
    expect(dollarPoolsOf(eth).length).toBe(1);
    const html = draw(FloorSalePanel, { rec: eth });
    expect(html).toContain("Checking these contracts on the chain before anything is shown");
    expect(buttons(html)).toEqual([]);
  });
});
