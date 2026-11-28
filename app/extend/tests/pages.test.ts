// THE MONEY, CURATORS AND SIGN PAGES with the sample, and the checks they run before anything reaches a wallet.

import { describe, expect, it } from "vitest";
import { CuratorsPage, checkSteer } from "../screens/curators";
import { MoneyPage, nextStep, planJoin } from "../screens/money";
import { SignPage } from "../screens/sign";
import { sampleView } from "../pool-view";
import { SAMPLE_SETTINGS } from "../sample";
import { NOT_DEPLOYED, draw } from "./helpers";

const common = (html: string) => {
  expect(html).toContain("Not deployed yet");
  expect(html).toContain("Sample data");
  expect(html.match(/<h1\b/g)?.length).toBe(1);
  expect(html).toContain('data-exit-link="true"');
  const primaries = html.match(/<button[^>]*data-primary="true"[^>]*>/g) ?? [];
  expect(primaries.length).toBe(1);
  expect(primaries[0]).toContain("disabled");
  expect(html).not.toContain("Connected:");
};

describe("the money page", () => {
  it("renders the sample, labelled, with its one primary action disabled", () => {
    const html = draw(MoneyPage, { rec: NOT_DEPLOYED });
    common(html);
    expect(html).toContain("Putting money in needs a live price from Chainlink.");
    expect(html).toContain("2.5%"); // 25e18 of 1,000e18 shares
  });

  it("one typed amount becomes a join: the shares it pays for and both maxima, in exact units; refused when it cannot pass", () => {
    const v = sampleView();
    const q = planJoin(v, 0, "1.5");
    if ("problem" in q) throw new Error(q.problem);
    expect(q.max0).toBe(1_500_000_000_000_000_000n);
    expect(q.cost0 * 100n).toBeLessThanOrEqual(q.max0 * 99n);
    expect(q.max1).toBe((q.cost1 * 102n) / 100n + 1n);
    expect(q.shares).toBeGreaterThan(0n);
    const by1 = planJoin(v, 1, "2");
    if ("problem" in by1) throw new Error(by1.problem);
    expect(by1.max1).toBe(2_000_000_000_000_000_000n);
    expect(planJoin(v, 0, "")).toEqual({ problem: "Type how much SAMPLE-A to put in." });
    expect(planJoin(v, 0, "0")).toHaveProperty("problem");
    expect(planJoin(v, 0, "1.0000000000000000001")).toHaveProperty("problem");
    expect(planJoin(v, 0, "-1")).toHaveProperty("problem");
    expect(planJoin({ ...v, supply: { ...v.supply, value: 0n } }, 0, "1")).toEqual({ problem: "This pool has no shares yet: its curator makes the first deposit." });
    expect(planJoin({ ...v, settings: { ...v.settings, value: { ...v.settings.value, capacity: v.supply.value + 1n } } }, 0, "1")).toEqual({
      problem: "That is more than the pool can take: type a smaller amount.",
    });
  });

  it("the next step: read the wallet, then a coin it holds too little of, then a short approval (never for ETH), then the join", () => {
    const plan = { max0: 10n, max1: 20n };
    const full = { bal0: 10n, bal1: 20n, allow0: 10n, allow1: 20n };
    expect(nextStep(null, plan)).toBe("read");
    expect(nextStep({ ...full, bal0: 9n }, plan)).toBe("short0");
    expect(nextStep({ ...full, bal1: 19n }, plan)).toBe("short1");
    expect(nextStep({ ...full, allow0: 9n }, plan)).toBe("approve0");
    expect(nextStep({ ...full, allow1: 19n }, plan)).toBe("approve1");
    expect(nextStep(full, plan)).toBe("join");
    // ETH: no allowance at all, so no approval step for it
    expect(nextStep({ ...full, allow0: null }, plan)).toBe("join");
    expect(nextStep({ ...full, allow0: null, allow1: 0n }, plan)).toBe("approve1");
  });
});

describe("the curators page", () => {
  it("renders the sample curator record and both ways of steering", () => {
    const html = draw(CuratorsPage, { rec: NOT_DEPLOYED });
    common(html);
    expect(html).toContain("The curator record");
    expect(html).toContain("10% of the gain above the high-water mark");
    expect(html).toContain("The range moves by the rule");
    expect(html).toContain("A width the curator signed");
    expect(html).toContain("600 to 6000 ticks");
    expect(html).toContain("(the base fee in pips / 50)");
  });

  it("a signed width is checked against the bounds, the deadline and the price before it can be sent", () => {
    const ctx = { ...SAMPLE_SETTINGS, refTick: 120, spacing: 60, now: 1000n };
    const sig = "0x" + "ab".repeat(65);
    expect(checkSteer("1200", "2000", "", sig, ctx)).toMatchObject({ ok: true, width: 1200 });
    expect(checkSteer("1200", "999", "", sig, ctx)).toMatchObject({ ok: false }); // past its deadline
    expect(checkSteer("12000", "2000", "", sig, ctx)).toMatchObject({ ok: false }); // wider than widthMax
    expect(checkSteer("540", "2000", "", sig, ctx)).toMatchObject({ ok: false }); // narrower than widthMin
    expect(checkSteer("1210", "2000", "", sig, ctx)).toMatchObject({ ok: false }); // off the grid
    expect(checkSteer("-1200", "2000", "", sig, ctx)).toMatchObject({ ok: false }); // not a width
    expect(checkSteer("1200", "2000", "", sig, { ...ctx, refTick: null })).toMatchObject({ ok: false });
    expect(checkSteer("1200", "2000", "", "nope", ctx)).toMatchObject({ ok: false });
    // a width signed for one sender (02 F2 A6): carried into the call, refused from any other wallet, refused if not an address
    const bob = "0x00000000000000000000000000000000000000B0";
    expect(checkSteer("1200", "2000", bob, sig, { ...ctx, account: bob })).toMatchObject({ ok: true, sender: bob });
    expect(checkSteer("1200", "2000", bob, sig, { ...ctx, account: "0x00000000000000000000000000000000000000C0" })).toMatchObject({ ok: false });
    expect(checkSteer("1200", "2000", "bob", sig, ctx)).toMatchObject({ ok: false });
    expect(checkSteer("1200", "2000", "", sig, ctx)).toMatchObject({ ok: true, sender: "0x0000000000000000000000000000000000000000" });
  });
});

describe("the sign page", () => {
  it("shows exactly what is signed, with the digest, before anything is asked", () => {
    const html = draw(SignPage, { rec: NOT_DEPLOYED });
    common(html);
    expect(html).toContain("Exactly what is signed");
    expect(html).toContain("&quot;primaryType&quot;: &quot;Width&quot;");
    expect(html).toContain("&quot;name&quot;: &quot;Mandate&quot;");
    expect(html).toContain("&quot;nonce&quot;: &quot;3&quot;");
    expect(html).toMatch(/Digest \(what the hook recomputes\): <code>0x[0-9a-f]{64}<\/code>/);
    expect(html).toContain("A width the pool allows");
  });
});
