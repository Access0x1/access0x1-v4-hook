// THE FRONT PAGE: one sentence, the live pool (labelled Sample while nothing is deployed), one primary action, the exit first, and a share
// text that never states a number it did not read.

import { describe, expect, it } from "vitest";
import { FLAGS, HOOK_MASK } from "../record";
import { HomePage, headline, shareText, uniswapAdds, uniswapCalls } from "../screens/home";
import { sampleView } from "../pool-view";
import { DEPLOYED, NOT_DEPLOYED, draw } from "./helpers";

describe("the front page", () => {
  const html = draw(HomePage, { rec: NOT_DEPLOYED });

  it("has one h1, the exit link, and says the numbers are a sample", () => {
    expect(html.match(/<h1\b/g)?.length).toBe(1);
    expect(html).toContain('data-exit-link="true"');
    expect(html).toContain("Not deployed yet");
    expect(html).toContain("Sample data");
  });

  it("has exactly one primary action, and it leads to putting money in", () => {
    const primaries = html.match(/<(a|button)[^>]*data-primary="true"[^>]*>/g) ?? [];
    expect(primaries.length).toBe(1);
    expect(primaries[0]).toContain('href="/money/?net=test"');
  });

  it("says how it works in three steps and what it does not do", () => {
    expect(html).toContain("How it works");
    expect(html.match(/<li>/g)?.length).toBeGreaterThanOrEqual(6);
    expect(html).toContain("What it does not do");
  });

  it("shows the four live numbers", () => {
    for (const label of ["Chainlink&#x27;s price", "A swap pays", "Joining is", "The pool&#x27;s money is"]) expect(html).toContain(label);
  });

  it("the share text carries no number while the view is a sample", () => {
    expect(shareText(sampleView())).not.toMatch(/%|pays/);
    expect(shareText(null)).toBe(shareText(sampleView()));
  });

  it("the share text carries the computed fee when the view was read", () => {
    const read = { ...sampleView(), sample: false };
    const h = headline(read);
    expect(shareText(read)).toContain(h.fee);
    expect(shareText(read)).toContain(h.pair);
  });

  it("the share bar links to the live copy", () => {
    expect(html).toContain(encodeURIComponent("https://access0x1.com/hook/"));
  });
});

// THE FRONT PAGE LEADS WITH UNISWAP (owner, 2026-11-21: "mandate should focus on uniswap and the benefit of mandate"). What the page says
// Mandate adds to a v4 pool is tied to the hook's address: v4 calls a hook only for the bits its address carries, so a line about a callback
// the address lacks would be a claim the chain contradicts, and a granted callback with no line is a benefit left unsaid.
describe("the front page, about Uniswap", () => {
  const granted = FLAGS.filter(([, bit]) => (HOOK_MASK & bit) !== 0).map(([name]) => name);

  it("says first that this is a Uniswap v4 pool and hook", () => {
    const html = draw(HomePage, { rec: NOT_DEPLOYED });
    const h1 = html.match(/<h1\b[^>]*>([\s\S]*?)<\/h1>/)?.[1] ?? "";
    expect(h1).toContain("Uniswap");
    expect(html.indexOf("Uniswap v4")).toBeLessThan(html.indexOf("<h1"));
    expect(html).toContain("What Mandate adds to a Uniswap v4 pool");
  });

  it("names every callback the address grants, and no callback it does not", () => {
    const named = uniswapAdds(null).flatMap((a) => (a.by.kind === "callback" ? [a.by.name] : []));
    expect([...new Set(named)].sort()).toEqual([...granted].sort());
  });

  it("each thing it adds says what a plain v4 pool does instead, in whole sentences", () => {
    for (const a of uniswapAdds(null)) {
      expect(a.here).toMatch(/\.$/);
      expect(a.plain).toMatch(/\.$/);
      expect(a.title).toMatch(/\.$/);
    }
  });

  it("reads the callbacks from the hook's address, and says when there is no address", () => {
    expect(uniswapCalls(DEPLOYED.hook)).toEqual({ bits: "0x28C8", names: granted, fromAddress: true });
    expect(uniswapCalls(null)).toEqual({ bits: "0x28C8", names: granted, fromAddress: false });
    // a different address gives different callbacks: the panel follows the address, not a typed list
    expect(uniswapCalls("0x00000000000000000000000000000000000020c0").names).toEqual(["beforeInitialize", "beforeSwap", "afterSwap"]);
    const html = draw(HomePage, { rec: DEPLOYED });
    for (const name of granted) expect(html).toContain(name);
    expect(html).toContain("0x28C8");
  });

  it("uses the pool's own settings when they were read", () => {
    const s = { ...sampleView().settings.value, offsetMax: 60, feeCapBps: 2000, vestPeriod: 604_800 };
    const text = uniswapAdds(s).map((a) => a.here).join(" ");
    expect(text).toContain("60 ticks");
    expect(text).toContain("20%");
    expect(text).toContain("7 days");
  });
});
