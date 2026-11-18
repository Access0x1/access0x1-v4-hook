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
    expect(html).toContain("A JOIN needs a live price.");
    expect(html).toContain("2.5%"); // 25e18 of 1,000e18 shares
  });

  it("a join is planned in exact units, and refused when it cannot pass", () => {
    const v = sampleView();
    expect(planJoin(v, "1000", "1.5", "0.000000000000000001")).toEqual({ shares: 1000n, max0: 1_500_000_000_000_000_000n, max1: 1n });
    expect(planJoin(v, "0", "1", "1")).toHaveProperty("problem");
    expect(planJoin(v, "10", "1.0000000000000000001", "1")).toHaveProperty("problem");
    expect(planJoin(v, "10", "-1", "1")).toHaveProperty("problem");
    expect(planJoin({ ...v, supply: { ...v.supply, value: 0n } }, "1000", "1", "1")).toEqual({ problem: "The first deposit must be more than the 1,000 shares it locks for ever." });
    expect(planJoin(v, (10n ** 31n).toString(), "1", "1")).toEqual({ problem: "That is more than the pool's capacity." });
  });

  it("the next step is the first approval that is short, then the join; nothing before the allowances are read", () => {
    const plan = { max0: 10n, max1: 20n };
    expect(nextStep(null, null, plan)).toBe("read");
    expect(nextStep(9n, 20n, plan)).toBe("approve0");
    expect(nextStep(10n, 19n, plan)).toBe("approve1");
    expect(nextStep(10n, 20n, plan)).toBe("join");
  });
});

describe("the curators page", () => {
  it("renders the sample curator record and both ways of steering", () => {
    const html = draw(CuratorsPage, { rec: NOT_DEPLOYED });
    common(html);
    expect(html).toContain("The curator record");
    expect(html).toContain("10% of the gain above the high-water mark");
    expect(html).toContain("Steer by the rule");
    expect(html).toContain("Steer by a signed range");
    expect(html).toContain("whose centre is between 0 and 240");
  });

  it("a signed range is checked against the bounds, the deadline and the price before it can be sent", () => {
    const ctx = { ...SAMPLE_SETTINGS, refTick: 120, spacing: 60, now: 1000n };
    const sig = "0x" + "ab".repeat(65);
    expect(checkSteer("-540", "660", "2000", "", sig, ctx)).toMatchObject({ ok: true, lower: -540, upper: 660 });
    expect(checkSteer("-540", "660", "999", "", sig, ctx)).toMatchObject({ ok: false });
    expect(checkSteer("-6000", "6000", "2000", "", sig, ctx)).toMatchObject({ ok: false }); // wider than widthMax
    expect(checkSteer("-530", "670", "2000", "", sig, ctx)).toMatchObject({ ok: false }); // off the grid
    expect(checkSteer("600", "1800", "2000", "", sig, ctx)).toMatchObject({ ok: false }); // centre 1200 ticks from Chainlink
    expect(checkSteer("-540", "660", "2000", "", sig, { ...ctx, refTick: null })).toMatchObject({ ok: false });
    expect(checkSteer("-540", "660", "2000", "", "nope", ctx)).toMatchObject({ ok: false });
    // a range signed for one sender (02 F2 A6): carried into the call, refused from any other wallet, refused if not an address
    const bob = "0x00000000000000000000000000000000000000B0";
    expect(checkSteer("-540", "660", "2000", bob, sig, { ...ctx, account: bob })).toMatchObject({ ok: true, sender: bob });
    expect(checkSteer("-540", "660", "2000", bob, sig, { ...ctx, account: "0x00000000000000000000000000000000000000C0" })).toMatchObject({ ok: false });
    expect(checkSteer("-540", "660", "2000", "bob", sig, ctx)).toMatchObject({ ok: false });
    expect(checkSteer("-540", "660", "2000", "", sig, ctx)).toMatchObject({ ok: true, sender: "0x0000000000000000000000000000000000000000" });
  });
});

describe("the sign page", () => {
  it("shows exactly what is signed, with the digest, before anything is asked", () => {
    const html = draw(SignPage, { rec: NOT_DEPLOYED });
    common(html);
    expect(html).toContain("Exactly what is signed");
    expect(html).toContain("&quot;primaryType&quot;: &quot;Range&quot;");
    expect(html).toContain("&quot;name&quot;: &quot;Mandate&quot;");
    expect(html).toContain("&quot;nonce&quot;: &quot;3&quot;");
    expect(html).toMatch(/Digest \(what the hook recomputes\): <code>0x[0-9a-f]{64}<\/code>/);
    expect(html).toContain("Inside the bounds");
  });
});
