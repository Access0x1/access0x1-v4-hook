// OUR LAYOUT USES THE TEMPLATE'S COLOURS ONLY: extend/look.css lays things out (the two-line menu, the opening, the steps) but writes no
// colour of its own, so the template's measured contrast still holds; every variable it reads exists in the template's stylesheet.

import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { readOurs } from "./helpers";

const css = readOurs("look.css").replace(/\/\*[\s\S]*?\*\//g, "");
const globals = readFileSync(join(process.cwd(), "app/globals.css"), "utf8");
const COLOUR = /#[0-9a-fA-F]{3,8}\b|\brgba?\(|\bhsla?\(|\boklch\(|\blab\(|\b(white|black|red|green|blue|gray|grey)\b/;

describe("extend/look.css", () => {
  it("writes no colour value: no hex, rgb, hsl, oklch, lab or named colour", () => {
    expect(css).not.toMatch(COLOUR);
  });

  it("every var() it uses is defined by the template", () => {
    const used = [...css.matchAll(/var\((--[\w-]+)\)/g)].map((m) => m[1] as string);
    expect(used.length).toBeGreaterThan(0);
    for (const v of used) expect(globals, v).toContain(`${v}:`);
  });

  it("declares no custom property of its own (tokens live in theme.css)", () => {
    expect(css).not.toMatch(/(^|[;{\s])--[\w-]+\s*:/);
  });

  it("the menu is drawn with two lines, not three", () => {
    expect(css).toContain(".menu-lines > span:first-child");
    expect(css).toContain(".menu-lines > span:last-child");
    expect(css).not.toMatch(/nth-child\(\s*(2|3)\s*\)/);
  });

  it("a text button in a sentence takes off every part of the template's raised button, at rest, on hover and when pressed", () => {
    // What the template's raised button puts on every <button> (app/globals.css): read from its rule, never typed here.
    const raised = globals.match(/\nbutton,\n\.btn \{([^}]*)\}/)?.[1] ?? "";
    for (const part of ["display: inline-flex", "min-height: var(--hit)", "border-radius:", "box-shadow:"]) expect(raised, part).toContain(part);
    const lift = globals.match(/button:hover:not\(:disabled\):not\(:active\)[^{]*\{([^}]*)\}/)?.[1] ?? "";
    expect(lift).toContain("transform:");
    // Ours: one rule for the three poses, each selector at least as specific as the template's for that pose, undoing each part.
    const ours = css.match(/\.link-button,\s*button\.link-button:hover:not\(:disabled\):not\(:active\),\s*button\.link-button:active:not\(:disabled\)\s*\{([^}]*)\}/)?.[1] ?? "";
    expect(ours, "the three poses in one rule").not.toBe("");
    for (const undo of ["display: inline;", "min-height: 0;", "border-radius: 0;", "box-shadow: none;", "transform: none;", "border: 0;", "background: none;", "font: inherit;"]) expect(ours, undo).toContain(undo);
    expect(ours).not.toContain("var(--hit)");
  });

  it("the rules can fail: a planted colour and an unknown variable are found", () => {
    expect("a { color: #fff }").toMatch(COLOUR);
    expect("a { color: white }").toMatch(COLOUR);
    expect(globals).not.toContain("--not-a-template-token:");
  });
});
