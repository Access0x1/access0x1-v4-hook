// ON A PHONE NOTHING RUNS OFF THE PAGE: our screens draw their lists and tables with the template's own narrow-screen classes.
// Measured on access0x1.com/hook at 360 px wide, 2026-11-19 (toolkit tools/duo-check.mjs): /curators ran 41 px past the right edge (a bare
// <dl> whose value had no place to break) and /pool 3 px (the fee table, outside a scroll box). The template's `facts` list turns into one
// column on a narrow screen and breaks a long value inside it; its `table-scroll` box lets a wide table scroll inside the panel. So:
//   - every <dl> in extend/ carries className "facts";
//   - every <table> in extend/ is the first child of an element whose className is "table-scroll";
//   - the not-deployed notice is one whole sentence with no chip inside it (a chip as its last word wrapped onto its own line on a phone,
//     indented, after "The numbers below are a", and read as cut-off text).

import { describe, expect, it } from "vitest";
import { NotDeployed } from "../components/frame";
import { draw, ourFiles, readOurs, stripComments } from "./helpers";

type Miss = { file: string; what: string };

/** Every bare list and every table without its scroll box, in one file's text. */
export function narrowScreenMisses(file: string, text: string): Miss[] {
  const misses: Miss[] = [];
  for (const m of text.matchAll(/<dl\b([^>]*)>/g))
    if (!/className="[^"]*\bfacts\b[^"]*"/.test(m[1] ?? "")) misses.push({ file, what: `a <dl> without className "facts": ${m[0]}` });
  for (const m of text.matchAll(/<table\b/g)) {
    const before = text.slice(0, m.index).trimEnd();
    if (!/<[a-z]+\b[^>]*className="[^"]*\btable-scroll\b[^"]*"[^>]*>$/.test(before)) misses.push({ file, what: "a <table> that is not the first child of a table-scroll box" });
  }
  return misses;
}

describe("on a narrow screen, our screens", () => {
  const files = ourFiles(undefined, [".tsx"]);

  it("are all read (a screen file that is not looked at proves nothing)", () => {
    expect(files).toEqual(expect.arrayContaining(["screens/curators.tsx", "screens/exit.tsx", "screens/money.tsx", "screens/pool.tsx", "components/hook-check.tsx"]));
  });

  it("draw every list as the template's facts list and every table inside a table-scroll box", () => {
    const misses = files.flatMap((f) => narrowScreenMisses(f, stripComments(readOurs(f))));
    expect(misses).toEqual([]);
  });

  it("the check can fail: a bare list and a table with no scroll box are both named", () => {
    const planted = `<div className="panel"><dl><dt>a</dt><dd>1</dd></dl><table><tbody /></table></div>`;
    expect(narrowScreenMisses("planted.tsx", planted).map((m) => m.what)).toEqual([
      `a <dl> without className "facts": <dl>`,
      "a <table> that is not the first child of a table-scroll box",
    ]);
    expect(narrowScreenMisses("ok.tsx", `<dl className="facts"></dl><div className="table-scroll">\n  <table>`)).toEqual([]);
  });
});

describe("the not-deployed notice", () => {
  it("is whole sentences that end with a full stop, with no chip inside the text", () => {
    const html = draw(NotDeployed, { chainName: "Unichain Sepolia" });
    const text = html.replace(/<[^>]+>/g, "").trim();
    expect(html).not.toContain('class="chip"');
    expect(text).toMatch(/\.$/);
  });
});
