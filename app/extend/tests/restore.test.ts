// PUTTING THE PRICE BACK BEFORE A JOIN (owner, 2026-11-21: "make it so nothing fails"). A join is let in only while the pool's tick is within
// offsetMax of Chainlink's (Money.sol `_near`); when the pool is more than half that away, the money page first sends one exact-input swap
// whose price limit is Chainlink's (extend/restore.ts). These tests hold the plan's rules, its amounts against nudge.sh's own formula, the
// join priced as the pool stands after the swap, the order of the calls, and the words when the chain would refuse.

import { describe, expect, it } from "vitest";
import { fullKey, mandate } from "../deployment";
import { amount0Delta, amount1Delta, sqrtAtTick, tickAtSqrt } from "../math";
import { joinBlocker, joinBlockerNow, joinInputs, sampleView, type PoolView } from "../pool-view";
import { feeCeiling, restoreFrom, restorePlan, restoredInputs, type RestoreSwap } from "../restore";
import { batchSteps, joinSteps, nextStep, planJoin, preflightStop, rehearsalWords } from "../screens/money";
import { headline } from "../screens/home";

// the live record (deployment.json): its pool key (native ETH / USDC) and its swap router, read, never typed here
const ROUTER = mandate.swapRouter!;
const KEY = fullKey(mandate, mandate.pools[0]!.key);
const Q96 = 1n << 96n;
// the live pool's shape: a 2,000-tick range, limit 60 ticks, fee cap 1% (10,000 pips), flow 1, every tick on the record's own spacing
// (20 until 2026-11-22, 40 since the pot's pool): a range off the spacing is one the hook never holds, and the plan rightly refuses it
const SPACING = KEY.tickSpacing;
const onGrid = (t: number) => Math.round(t / SPACING) * SPACING;
const REF_TICK = onGrid(-202060);
const LOWER = REF_TICK - onGrid(1000);
const UPPER = REF_TICK + onGrid(1000);
const LIQUIDITY = 13_768_721_795_610n; // the active liquidity nudge.sh measured on the fork of block 68,416,330
const NOW = 1_795_267_922n;

/** A read view of the live pool's shape, the pool `gap` ticks from Chainlink's, the range [lower, upper]. */
function view(gap: number, o: { lower?: number; upper?: number; refTick?: number; updatedAgo?: bigint; feeCap?: number; fee?: number; sample?: boolean } = {}): PoolView {
  const v = sampleView();
  const refTick = o.refTick ?? REF_TICK;
  const refSqrt = sqrtAtTick(refTick) + 12_345n; // inside the tick, not on its edge: a real Chainlink price is never on a tick
  const tick = refTick + gap;
  const key = { ...KEY, ...(o.fee !== undefined ? { fee: o.fee } : {}) };
  return {
    ...v,
    sample: o.sample ?? false,
    key,
    now: { ...v.now, value: NOW },
    settings: { ...v.settings, value: { ...v.settings.value, offsetMax: 60, widthMin: 200, widthMax: 2000, maxAge: 172_800, feeCap: o.feeCap ?? 10_000, flow: 1 } },
    book: { ...v.book, value: { ...v.book.value, lower: o.lower ?? LOWER, upper: o.upper ?? UPPER, idle0: 1_000n, idle1: 2_000n } },
    slot0: { ...v.slot0, value: { ...v.slot0.value, tick, sqrtPriceX96: sqrtAtTick(tick) + 7n } },
    ref: { ...v.ref, value: { sqrtPriceX96: refSqrt, updatedAt: NOW - (o.updatedAgo ?? 100n) } },
    refTick: tickAtSqrt(refSqrt),
    liquidity: { ...v.liquidity, value: LIQUIDITY },
    supply: { ...v.supply, value: 10n ** 18n },
    token0: { ...v.token0, value: { symbol: "ETH", decimals: 18 } },
    token1: { ...v.token1, value: { symbol: "USDC", decimals: 6 } },
  };
}
const swapOf = (v: PoolView): RestoreSwap => {
  const r = restorePlan(v, ROUTER);
  if (r.kind !== "swap") throw new Error(`no swap planned: ${JSON.stringify(r)}`);
  return r.swap;
};

/** nudge.sh's plan in plain integers (script/nudge.sh, the planner): what the range needs to reach Chainlink's price, rounded up once. */
function nudgeNeed(v: PoolView): bigint {
  const sqrt = v.slot0.value.sqrtPriceX96;
  const ref = v.ref.value.sqrtPriceX96;
  const sl = sqrtAtTick(v.book.value.lower);
  const su = sqrtAtTick(v.book.value.upper);
  const L = v.liquidity.value;
  const ceil = (a: bigint, b: bigint) => a / b + (a % b === 0n ? 0n : 1n); // a, b > 0: Python's -(-a // b)
  if (sqrt < ref) {
    const a = sqrt > sl ? sqrt : sl;
    const z = ref < su ? ref : su;
    return z > a ? ceil(L * (z - a), Q96) : 0n;
  }
  const a = ref > sl ? ref : sl;
  const z = sqrt < su ? sqrt : su;
  return z > a ? ceil(L * (z - a) * Q96, z * a) : 0n;
}

describe("when a join puts the price back first", () => {
  it("from more than half the limit: 30 ticks away is joined as it is, 31 puts the price back, both sides", () => {
    expect(restoreFrom(60)).toBe(30);
    expect(restoreFrom(61)).toBe(30);
    for (const gap of [0, 30, -30, 29, -29]) expect(restorePlan(view(gap), ROUTER), String(gap)).toEqual({ kind: "none" });
    for (const gap of [31, -31, 60, -60, 61, -61, 73, -73, 400, -400]) expect(restorePlan(view(gap), ROUTER).kind, String(gap)).toBe("swap");
  });

  it("the direction: a pool that prices ETH above Chainlink takes ETH in, one below takes USDC in", () => {
    expect(swapOf(view(73)).zeroForOne).toBe(true);
    expect(swapOf(view(-73)).zeroForOne).toBe(false);
    expect(swapOf(view(73)).gap).toBe(73);
    expect(swapOf(view(-73)).gap).toBe(-73);
  });

  it("its price limit is Chainlink's own square-root price, so the swap stops there and the pool lands on Chainlink's tick", () => {
    for (const gap of [73, -73, 45, -45]) {
      const v = view(gap);
      const s = swapOf(v);
      expect(s.limit).toBe(v.ref.value.sqrtPriceX96);
      expect(tickAtSqrt(s.limit)).toBe(v.refTick);
      // after it the pool is near, with all of the limit to spare
      expect(Math.abs(tickAtSqrt(s.limit) - v.refTick!)).toBe(0);
    }
  });

  it("what the range needs is v4's own rounding of nudge.sh's formula: never less, at most one unit more", () => {
    for (const gap of [31, -31, 73, -73, 258, -258, 999, -999]) {
      const v = view(gap);
      const s = swapOf(v);
      const n = nudgeNeed(v);
      expect(s.need >= n, String(gap)).toBe(true);
      expect(s.need - n <= 1n, String(gap)).toBe(true);
      // and the same as SqrtPriceMath over the same two prices, rounded up
      const sqrt = v.slot0.value.sqrtPriceX96;
      const want = s.zeroForOne ? amount0Delta(v.ref.value.sqrtPriceX96, sqrt, LIQUIDITY, true) : amount1Delta(sqrt, v.ref.value.sqrtPriceX96, LIQUIDITY, true);
      expect(s.need, String(gap)).toBe(want);
    }
  });

  it("the most it may take: twice the need grossed up by the fee cap, plus 100 units; the most fee is that times the cap, rounded up", () => {
    const s = swapOf(view(-73));
    const divUp = (a: bigint, b: bigint) => (a + b - 1n) / b;
    expect(s.maxIn).toBe(divUp(s.need * 2n * 1_000_000n, 990_000n) + 100n);
    expect(s.feeMost).toBe(divUp(s.maxIn * 10_000n, 1_000_000n));
    // twice the need at least, so waiting swaps the other way may fill part of it and the price still reaches Chainlink's
    expect(s.maxIn > 2n * s.need).toBe(true);
    expect(s.need > 0n).toBe(true);
  });

  it("the fee ceiling is the curve's cap; a fixed-fee key gives its fee; a changing-fee key with no curve cannot be known", () => {
    expect(feeCeiling(view(73))).toBe(10_000);
    expect(feeCeiling(view(73, { feeCap: 0, fee: 3000 }))).toBe(3000);
    expect(feeCeiling(view(73, { feeCap: 0 }))).toBeNull();
    // far, with no known fee: refused (nothing can be sized); near: the join goes as it is
    expect(restorePlan(view(73, { feeCap: 0 }), ROUTER)).toEqual({ kind: "refused", reason: "cannot-swap" });
    expect(restorePlan(view(45, { feeCap: 0 }), ROUTER)).toEqual({ kind: "none" });
  });

  it("no router in the record: a far pool is refused (it waits, as before), a near one joins as it is", () => {
    expect(restorePlan(view(73), null)).toEqual({ kind: "refused", reason: "cannot-swap" });
    expect(restorePlan(view(45), null)).toEqual({ kind: "none" });
  });

  it("Chainlink above the range is refused; Chainlink below it is swapped to, sized only down to the range's lower end (proven on copies of Ethereum and Base, test/fork/Restore.fork.t.sol)", () => {
    const v = view(-400, { refTick: UPPER + 200, lower: LOWER, upper: UPPER });
    expect(restorePlan(v, ROUTER)).toEqual({ kind: "refused", reason: "outside-range" });
    const w = view(400, { refTick: LOWER - 200, lower: LOWER, upper: UPPER });
    const s = swapOf(w);
    expect(s.zeroForOne).toBe(true);
    expect(s.limit).toBe(w.ref.value.sqrtPriceX96);
    const toEdge = amount0Delta(sqrtAtTick(LOWER), w.slot0.value.sqrtPriceX96, LIQUIDITY, true);
    expect(s.need).toBe(toEdge);
  });

  it("the pool's tick outside the hook's range: no swap (the first swap of a block may move the range under the join, Curation `_due`)", () => {
    const off = { lower: REF_TICK + onGrid(100), upper: REF_TICK + onGrid(1100) }; // the pool's tick (Chainlink's + 45 or + 73) is below the range
    expect(restorePlan(view(45, off), ROUTER)).toEqual({ kind: "none" });
    // far: refused, the range may move in that swap, so nothing is sized on it
    expect(restorePlan(view(73, off), ROUTER)).toEqual({ kind: "refused", reason: "range-moves" });
    expect(joinBlocker(view(73, off), ROUTER)).toMatch(/outside the hook's range, so the next swap may first move the range/);
    // far and UNDER Chainlink's price, both below the range: USDC in through no liquidity, proven on a fork 2026-12-06
    const up = restorePlan(view(-73, off), ROUTER);
    expect(up.kind).toBe("swap");
    if (up.kind === "swap") {
      expect(up.swap.zeroForOne).toBe(false);
      expect(up.swap.need).toBe(0n);
    }
    expect(joinBlocker(view(-73, off), ROUTER)).toBeNull();
    // the same below the range but the pool ABOVE the range: refused (that way the rule may still move the range)
    const over = { lower: REF_TICK - onGrid(1100), upper: REF_TICK - onGrid(100) };
    expect(restorePlan(view(-73, over), ROUTER)).toEqual({ kind: "refused", reason: "range-moves" });
    // the tick inside the range, its centre away from Chainlink's: the rule is never due, so the swap is planned on the range as it stands
    const aside = { lower: REF_TICK - onGrid(800), upper: REF_TICK + onGrid(1200) };
    expect(restorePlan(view(73, aside), ROUTER).kind).toBe("swap");
  });

  it("no live price, or the sample: nothing is planned (the price rule says why)", () => {
    expect(restorePlan(view(73, { updatedAgo: 172_801n }), ROUTER)).toEqual({ kind: "none" });
    expect(restorePlan(view(73, { updatedAgo: -5n }), ROUTER)).toEqual({ kind: "none" });
    expect(restorePlan(view(73, { sample: true }), ROUTER)).toEqual({ kind: "none" });
  });
});

describe("the join after the swap", () => {
  it("is priced at Chainlink's price on the same range and liquidity, with the most fee added to idle on the side that went in", () => {
    for (const gap of [73, -73]) {
      const v = view(gap);
      const s = swapOf(v);
      const after = restoredInputs(v, s);
      expect(after.sqrtPriceX96).toBe(v.ref.value.sqrtPriceX96);
      expect(after.tick).toBe(v.refTick);
      expect([after.lower, after.upper, after.liquidity, after.supply]).toEqual([LOWER, UPPER, LIQUIDITY, 10n ** 18n]);
      expect(after.idle0).toBe(1_000n + (s.zeroForOne ? s.feeMost : 0n));
      expect(after.idle1).toBe(2_000n + (s.zeroForOne ? 0n : s.feeMost));
    }
  });

  it("the plan for a typed amount uses the restored price when a swap is planned, and the pool's own when not", () => {
    const v = view(-73);
    const s = swapOf(v);
    const before = planJoin(v, 0, "0.001");
    const after = planJoin(v, 0, "0.001", s);
    expect("shares" in before && "shares" in after).toBe(true);
    expect(after).not.toEqual(before);
    expect(joinInputs(v).sqrtPriceX96).toBe(v.slot0.value.sqrtPriceX96);
  });
});

describe("the calls, in order", () => {
  const plan = { max0: 10n, max1: 20n };
  const usdcIn = { zeroForOne: false, maxIn: 5n } as RestoreSwap;
  const ethIn = { zeroForOne: true, maxIn: 5n } as RestoreSwap;
  const full = { bal0: 99n, bal1: 99n, allow0: null, allow1: 0n, allowR0: null, allowR1: 0n };

  it("USDC in: its approval to the router, the swap, the approval to the hook, the join", () => {
    expect(joinSteps(full, plan, usdcIn)).toEqual(["approveR", "restore", "approve1", "join"]);
    expect(joinSteps({ ...full, allowR1: 5n, allow1: 20n }, plan, usdcIn)).toEqual(["restore", "join"]);
    expect(nextStep(full, plan, usdcIn)).toBe("approveR");
  });

  it("ETH in: no approval for the swap (the ETH is sent with it), never one to the router", () => {
    expect(joinSteps(full, plan, ethIn)).toEqual(["restore", "approve1", "join"]);
  });

  it("the wallet must hold the join's most and the swap's most of the coin that goes in", () => {
    expect(joinSteps({ ...full, bal1: 24n }, plan, usdcIn)).toBe("short1");
    expect(joinSteps({ ...full, bal1: 25n }, plan, usdcIn)).not.toBe("short1");
    expect(joinSteps({ ...full, bal0: 14n }, plan, ethIn)).toBe("short0");
    expect(joinSteps({ ...full, bal0: 15n }, plan, ethIn)).not.toBe("short0");
  });

  it("no swap: exactly as before (the approvals still needed, then the join)", () => {
    expect(joinSteps(full, plan)).toEqual(["approve1", "join"]);
    expect(batchSteps({ ...full, allow1: 20n }, plan)).toBeNull();
    expect(batchSteps({ ...full, allow1: 20n }, plan, ethIn)).toEqual(["restore", "join"]);
  });
});

describe("the chain says no before the wallet is asked", () => {
  const steps = ["approveR", "restore", "approve1", "join"] as const;

  it("a revert that carries the hook's refusal is said in the hook's words", () => {
    const words = rehearsalWords({ ok: false, index: 3, revert: "0x324591dc", message: "execution reverted" }, steps);
    expect(words).toContain("too far from Chainlink's");
    expect(words).toContain("Nothing was sent");
    // wrapped by v4 (WrappedError carries the hook's revert as bytes): still found
    const wrapped = `0x90bfb865${"00".repeat(32)}${"00".repeat(28)}324591dc${"00".repeat(28)}`;
    expect(rehearsalWords({ ok: false, index: 1, revert: wrapped as `0x${string}`, message: "" }, steps)).toContain("too far from Chainlink's");
  });

  it("a refused pre-flight stops the send with those words; a passed one, or a node without the method, sends", () => {
    const refused = { ok: false as const, index: 1, revert: "0x324591dc" as `0x${string}`, message: "execution reverted" };
    expect(preflightStop(refused, steps)).toBe(rehearsalWords(refused, steps));
    expect(preflightStop({ ok: true, block: 68_428_853n }, steps)).toBeNull();
    expect(preflightStop(null, steps)).toBeNull();
  });

  it("anything else names the call the chain would refuse, and says nothing was sent", () => {
    const words = rehearsalWords({ ok: false, index: 1, revert: "0xdeadbeef", message: "execution reverted\nmore" }, steps);
    expect(words).toContain("the swap that puts the price back would be refused");
    expect(words).toContain("(execution reverted)");
    expect(words).toContain("Nothing was sent");
  });
});

describe("what the pages say", () => {
  it("a far pool with a swap planned is not paused, and the front page says a join puts it back first", () => {
    const far = view(-73);
    expect(joinBlocker(far, ROUTER)).toBeNull();
    expect(joinBlocker(far, null)).toContain("Joining is paused");
    expect(headline(far, ROUTER).join).toEqual({ open: true, hint: "the pool is 0.73% from Chainlink's price; a join puts it back first" });
    expect(headline(far).join.open).toBe(false);
  });

  it("outside the range it stays paused, and says why in words", () => {
    const v = view(-400, { refTick: UPPER + 200 });
    const why = joinBlocker(v, ROUTER);
    expect(why).toContain("outside the pool's range");
    expect(why).toContain("Leaving is always open");
  });

  it("a fresh reading at the chain's head carries the plan, so the press builds from it", async () => {
    const now = await joinBlockerNow(mandate, 0, async () => view(-73));
    expect(now.blocked).toBeNull();
    expect(now.restore.kind).toBe("swap");
  });
});
