// OUR LOOK IS TOKENS ONLY: extend/theme.css declares custom properties and nothing else, writes no colour value of its own (so the template's
// measured contrast still holds), and every variable it points at exists in the template's stylesheet.

import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { readOurs } from "./helpers";

const css = readOurs("theme.css").replace(/\/\*[\s\S]*?\*\//g, "");
const globals = readFileSync(join(process.cwd(), "app/globals.css"), "utf8");

describe("extend/theme.css", () => {
  it("only :root blocks of custom properties", () => {
    const blocks = [...css.matchAll(/([^{}]+)\{([^}]*)\}/g)];
    expect(blocks.length).toBeGreaterThan(0);
    for (const [, selector, body] of blocks) {
      expect((selector as string).trim()).toMatch(/^:root(\[data-theme="\w+"\])?$/);
      for (const decl of (body as string).split(";").map((d) => d.trim()).filter(Boolean)) expect(decl, decl).toMatch(/^--[\w-]+\s*:/);
    }
  });

  it("no colour value: no hex, rgb, hsl or named colour function", () => {
    expect(css).not.toMatch(/#[0-9a-fA-F]{3,8}\b|\brgba?\(|\bhsla?\(|\boklch\(|\blab\(/);
  });

  it("every var() it uses is defined by the template", () => {
    for (const m of css.matchAll(/var\((--[\w-]+)\)/g)) expect(globals, m[1]).toContain(`${m[1]}:`);
  });

  it("the rule can fail: a planted hex is found", () => {
    expect("--x: #fff;").toMatch(/#[0-9a-fA-F]{3,8}\b/);
  });
});
