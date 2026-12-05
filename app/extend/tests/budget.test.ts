// THE WORD BUDGET (owner, 2026-11-29: "make sure too much text is not there ... gamify so its easier to click buttons"). Each customer page
// and each curator page, drawn with the test records, says no more words at rest than its budget: what a visitor reads without opening
// anything (a closed <details> counts only its summary). Each customer page holds exactly one element marked as its primary action.
//
// Measured on 2026-11-29 before the clean-up (git b0deec2) and after it; the budgets are the after numbers, rounded up a little, so a page
// that grows its words again fails here first. 2026-11-30: the net line names where Mandate is live (money before the read 62 to 64);
// pool and curators moved their numbers behind Details, and their budgets follow (290 to 160, 320 to 190). The cut is held on the page drawn with a pool (what a visitor reads once the pool is read).
// Before its read a page draws only its frame, and there the new chip, test-network line and path add words to the pool page (36 then).
// 2026-12-04: Ink joined the switch, one more word on every page that draws it.
// 2026-12-01: the network switch (extend/components/net-switch.tsx: "Test coins · Real money: Base · Unichain · Ethereum") added 7 words to
// the top of every page that follows it; the budgets it pushed over are the numbers measured with it (WORDS_OUT): pool 45 to 47 before the
// read, money 106 to 112 drawn and 64 to 71 before the read, exit 150 to 154 and 126 to 132, curators 32 to 36 before the read, sign 209 to
// 213 and 72 to 75. The cut below is held on the page's own words: the switch is a new part, counted from its own drawing, not words grown back.
// 2026-12-01, second review of the switch: the four budgets that still sat above what the pages draw are the counts measured with WORDS_OUT
// (home 235 to 233 drawn and 140 to 134 before the read, pool 160 to 146, curators 190 to 183), so the switch's words hide in no old slack.
// 2026-12-05: the home page gained the four steps in the order a person takes them, each a link (owner: "get those pages in order and
// organized"): 234 to 257 drawn, as measured.

import { appendFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import type { FunctionComponent } from "react";
import type { MandateRecord } from "../deployment";
import { NetSwitch } from "../components/net-switch";
import { CuratorsPage } from "../screens/curators";
import { ExitPage } from "../screens/exit";
import { HomePage } from "../screens/home";
import { MoneyPage } from "../screens/money";
import { PoolPage } from "../screens/pool";
import { SignPage } from "../screens/sign";
import { DEPLOYED, NOT_DEPLOYED, draw } from "./helpers";

const ENTITIES: Record<string, string> = { "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": '"', "&#x27;": "'", "&#39;": "'", "&nbsp;": " " };

/** The markup a visitor sees without opening anything: a closed <details> keeps only its <summary> (innermost first, so nested ones work). */
export function atRest(html: string): string {
  let out = html.replace(/<(script|style|template)\b[\s\S]*?<\/\1>/g, " ");
  for (;;) {
    const next = out.replace(/<details\b(?![^>]*\bopen\b)[^>]*>((?:(?!<details\b)[\s\S])*?)<\/details>/, (_m, inner: string) => {
      const summary = inner.match(/<summary\b[^>]*>[\s\S]*?<\/summary>/)?.[0] ?? "";
      return ` ${summary} `;
    });
    if (next === out) return out;
    out = next;
  }
}

/** The words in that markup: tags removed, entities read, a word is a run with a letter or a digit in it. */
export function restWords(html: string): number {
  const text = atRest(html)
    .replace(/<[^>]+>/g, " ")
    .replace(/&[#a-z0-9]+;/gi, (e) => ENTITIES[e] ?? " ");
  return text.split(/\s+/).filter((w) => /[\p{L}\p{N}]/u.test(w)).length;
}

/** Words at rest: `sample` is the page drawn with a pool (the sample record, NOT_DEPLOYED, draws every panel a read pool draws), `loading`
 *  the page with a deployed record before its read returns (DEPLOYED). `before` was measured on b0deec2, the tree before this clean-up. */
type Budget = { sample: number; loading: number; before: { sample: number; loading: number } };
type Page = { name: string; page: FunctionComponent<{ rec?: MandateRecord }>; customer: boolean; budget: Budget };
const PAGES: Page[] = [
  { name: "home", page: HomePage, customer: true, budget: { sample: 257, loading: 159, before: { sample: 950, loading: 834 } } },
  { name: "pool", page: PoolPage, customer: true, budget: { sample: 151, loading: 49, before: { sample: 615, loading: 36 } } }, // 147 to 151 (2026-12-05): the closed "Chainlink chose the width" panel, the CRE workflow's writes on Base
  { name: "money", page: MoneyPage, customer: true, budget: { sample: 113, loading: 73, before: { sample: 177, loading: 90 } } },
  { name: "exit", page: ExitPage, customer: true, budget: { sample: 155, loading: 134, before: { sample: 291, loading: 259 } } },
  { name: "curators", page: CuratorsPage, customer: false, budget: { sample: 184, loading: 37, before: { sample: 613, loading: 41 } } },
  { name: "sign", page: SignPage, customer: false, budget: { sample: 214, loading: 85, before: { sample: 279, loading: 141 } } }, // loading 76 to 85 (2026-12-05): the grey "Sign in my wallet" says why (connect the curator's wallet)
];

describe("the word counter", () => {
  it("counts a closed disclosure's summary only, an open one whole, and nested ones from the inside out", () => {
    expect(restWords("<p>one two</p><details><summary>three</summary><p>hidden words here</p></details>")).toBe(3);
    expect(restWords("<details open><summary>a</summary><p>b c</p></details>")).toBe(3);
    expect(restWords("<details><summary>a</summary><details><summary>b</summary>c</details>d</details><p>e</p>")).toBe(2);
    expect(restWords("<p>Chainlink&#x27;s price &amp; 0.05%</p>")).toBe(3);
  });
});

/** The network switch's own words at rest (added 2026-12-01), measured from its drawing. */
const SWITCH_WORDS = restWords(draw(NetSwitch, {}));

describe("words at rest", () => {
  for (const { name, page, customer, budget } of PAGES) {
    const sample = draw(page, { rec: NOT_DEPLOYED });
    const loading = draw(page, { rec: DEPLOYED });

    it(`${name}: at or under its budget (${budget.sample} drawn with a pool, ${budget.loading} before the read)`, () => {
      if (process.env.WORDS_OUT) appendFileSync(process.env.WORDS_OUT, `${name} loading=${restWords(loading)} sample=${restWords(sample)}\n`);
      expect(restWords(sample)).toBeLessThanOrEqual(budget.sample);
      expect(restWords(loading)).toBeLessThanOrEqual(budget.loading);
    });

    it(`${name}: the budget keeps the cut (${customer ? "40" : "25"}% fewer words than before, drawn with a pool, the network switch apart)`, () => {
      // the switch is on the page (it is counted in the budget above) and its words are measured from its own drawing, never typed
      expect(sample).toContain('aria-label="Network"');
      expect(SWITCH_WORDS).toBeLessThanOrEqual(8);
      expect(budget.sample - SWITCH_WORDS).toBeLessThanOrEqual(budget.before.sample * (customer ? 0.6 : 0.75));
    });

    if (customer) {
      it(`${name}: exactly one element is its primary action, and the required lines are visible at rest`, () => {
        for (const html of [sample, loading]) {
          expect(html.match(/<(a|button)\b[^>]*data-primary="true"/g) ?? []).toHaveLength(1);
          const rest = atRest(html);
          // owner, 2026-11-30: where Mandate is live comes first; the test coins are said as what these buttons use
          expect(rest).toContain("Live on Ethereum");
          expect(rest).toContain("Here: test coins only.");
          expect(rest).toMatch(/always open/);
        }
      });
    }
  }
});
