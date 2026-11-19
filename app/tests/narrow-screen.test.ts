// A NARROW PHONE (360 px): the page's column never grows past the screen. Found 2026-11-19 by the toolkit's duo check (tools/duo-check.mjs)
// on the Mandate hook's front end (access0x1.com/hook, built on this template): `.stack` was a grid with an automatic column, which takes
// the width of its widest unbreakable child, so a 31-digit share count on /curators and a table on /pool pushed the whole page 69 px and
// 58 px past the right edge.

import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { decl, norm, parse, strip } from "./css";

const rules = parse(strip(readFileSync("app/globals.css", "utf8")));
const top = (selector: string) => rules.find((r) => r.selector === selector && r.context.length === 0);

describe("on a narrow screen", () => {
  it("the stack's one column is at most the page's width (minmax(0, 1fr)), never sized by its widest child", () => {
    const stack = top(".stack");
    expect(stack, ".stack rule").toBeDefined();
    expect(norm(decl(stack!.body, "grid-template-columns") ?? "")).toBe("minmax(0, 1fr)");
  });

  it("a fact's value with no place to break (a raw amount, an address) breaks inside its column", () => {
    const dd = top(".facts dd");
    expect(dd, ".facts dd rule").toBeDefined();
    expect(decl(dd!.body, "overflow-wrap")).toBe("anywhere");
    expect(decl(dd!.body, "min-width")).toBe("0");
  });
});
