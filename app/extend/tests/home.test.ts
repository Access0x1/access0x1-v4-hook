// THE FRONT PAGE: one sentence, the live pool (labelled Sample while nothing is deployed), one primary action, the exit first, and a share
// text that never states a number it did not read.

import { describe, expect, it } from "vitest";
import { HomePage, headline, shareText } from "../screens/home";
import { sampleView } from "../pool-view";
import { NOT_DEPLOYED, draw } from "./helpers";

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
    expect(primaries[0]).toContain('href="/money/"');
  });

  it("says how it works in three steps and what it does not do", () => {
    expect(html).toContain("How it works");
    expect(html.match(/<li>/g)?.length).toBeGreaterThanOrEqual(6);
    expect(html).toContain("What it does not do");
  });

  it("shows the four live numbers", () => {
    for (const label of ["Chainlink&#x27;s price", "A swap pays", "The price is", "The pool&#x27;s money is"]) expect(html).toContain(label);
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
