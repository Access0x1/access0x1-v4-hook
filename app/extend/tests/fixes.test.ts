// FIXES.MD NAMES WHAT HOLDS EACH FIX (twelfth review of G-D4, 2026-11-25): the eleventh review's line said a fix was "sabotaged" while no
// entry of extend/sabotage.json broke it. Now every sabotage id FIXES.md names is an entry of sabotage.json, or was retired by name in
// FIXES.md itself; and every line about the app's pages (its vitest tests, app/extend, G-D4) that says "sabotaged" names the ids right
// after it, or says its breaks were not kept in app/extend/sabotage.json. No network.

import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

const FIXES = readFileSync(fileURLToPath(new URL("../../../FIXES.md", import.meta.url)), "utf8");
const BREAKS = new Set((JSON.parse(readFileSync(fileURLToPath(new URL("../sabotage.json", import.meta.url)), "utf8")) as { id: string }[]).map((b) => b.id));

/** sabotage.json's id shapes: S, SL, SJ, WV, WS, WL, FX, PG (twenty-fifth review: the pages' and checks' ids are held too), a number, an
 *  optional letter (S6b) */
const ID = String.raw`(?:SL|SJ|WV|WS|WL|FX|PG|S)\d+[a-z]?`;
const ONE = String.raw`${ID}(?:\s*[-–]\s*${ID})?`;
/** every id a text names, ranges (S93-S96, SL71–SL81) spelled out */
export function idsIn(text: string): string[] {
  const out: string[] = [];
  for (const m of text.matchAll(new RegExp(String.raw`\b(${ID})(?:\s*[-–]\s*(${ID}))?\b`, "g"))) {
    const [a, b] = [m[1]!, m[2]];
    const pa = a.match(/^([A-Z]+)(\d+)$/);
    const pb = b?.match(/^([A-Z]+)(\d+)$/);
    if (b && pa && pb && pa[1] === pb[1]) for (let n = Number(pa[2]); n <= Number(pb[2]); n++) out.push(`${pa[1]}${n}`);
    else out.push(a, ...(b ? [b] : []));
  }
  return out;
}
/** the ids FIXES.md says were retired: a list of ids right before the word "retired" */
export function retiredIn(text: string): Set<string> {
  const out = new Set<string>();
  for (const m of text.matchAll(new RegExp(String.raw`(${ONE}(?:(?:\s*,\s*|\s+and\s+)${ONE})*)\s+retired\b`, "g"))) for (const id of idsIn(m[1]!)) out.add(id);
  return out;
}
/** a line about the app's pages (sabotage.json drives their vitest tests) */
const aboutPages = (line: string) => /\.test\.ts|app\/extend|G-D4/.test(line);
const NOT_KEPT = "not kept in app/extend/sabotage.json";

describe("FIXES.md names only sabotage entries that exist", () => {
  it("every id it names is in extend/sabotage.json, or was retired by name in FIXES.md", () => {
    const retired = retiredIn(FIXES);
    const missing = [...new Set(idsIn(FIXES))].filter((id) => !BREAKS.has(id) && !retired.has(id));
    expect(missing).toEqual([]);
  });

  it("every line about the app's pages that says 'sabotaged' names the ids right after it (or says its breaks were not kept)", () => {
    const bare: string[] = [];
    for (const line of FIXES.split("\n").filter(aboutPages)) {
      for (const m of line.matchAll(/sabotaged/g)) {
        const after = line.slice(m.index!, m.index! + 250);
        if (idsIn(after).length === 0 && !after.includes(NOT_KEPT)) bare.push(line.slice(Math.max(0, m.index! - 80), m.index! + 60));
      }
    }
    expect(bare).toEqual([]);
  });

  it("the check itself: ranges are spelled out, retired lists are read, and a bare 'sabotaged' or a made-up id is caught", () => {
    expect(idsIn("S93-S96, SL71–SL73 and WV11b")).toEqual(["S93", "S94", "S95", "S96", "SL71", "SL72", "SL73", "WV11b"]);
    expect([...retiredIn("S85, S93-S95, S101 retired with the code; WV79 retired as its line is gone, WV92 kept")]).toEqual(["S85", "S93", "S94", "S95", "S101", "WV79"]);
    expect(BREAKS.has("WV9999")).toBe(false);
    expect(idsIn("tested and sabotaged.")).toEqual([]);
  });
});
