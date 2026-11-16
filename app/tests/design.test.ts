// THE DESIGN RULES, MEASURED FROM THE STYLESHEET. The twelve animation principles and the usability laws are not taste here: each one is
// a rule that this file reads out of app/globals.css and fails the build on. `audit` returns every rule the stylesheet breaks; the last
// tests run it on deliberately broken copies, because a check that cannot fail proves nothing.

import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

import { STAGGER_MAX, THEMES } from "../lib/design";
import { decl, items, ms, parse, px, strip, themes, tokens, type Rule } from "./css";

const MOTION = "prefers-reduced-motion: no-preference";
const REDUCE = "prefers-reduced-motion: reduce";
const SQUASH_STRETCH = /scale\(\s*([\d.]+)\s*,\s*([\d.]+)\s*\)/g;

/** Every rule of the stylesheet that is broken, in words. Empty means the design keeps its principles. */
export function audit(source: string): string[] {
  const rules = parse(strip(source));
  const problems: string[] = [];
  const bad = (message: string) => problems.push(message);
  const rule = (selector: string, within?: string) => rules.find((r) => r.selector === selector && (within === undefined || r.context.some((c) => c.includes(within))));
  const inMotion = (r: Rule) => r.context.some((c) => c.includes(MOTION));
  const inReduce = (r: Rule) => r.context.some((c) => c.includes(REDUCE));
  const keyframes = rules.filter((r) => r.selector.startsWith("@keyframes"));
  const plain = rules.filter((r) => !r.selector.startsWith("@keyframes"));

  const root = rules.find((r) => r.selector === ":root" && r.context.length === 0);
  if (!root) return ["there is no :root block of tokens"];
  const t = tokens(root.body);

  // FITTS: the least height of anything pressed, and a primary action bigger than that
  if (!(px(t["--hit"]) >= 48)) bad(`--hit is ${t["--hit"]}: anything pressed must be at least 48 px`);
  if (!(px(t["--hit-primary"]) >= 56)) bad(`--hit-primary is ${t["--hit-primary"]}: the primary action must be at least 56 px`);
  if (!(px(t["--hit-primary"]) > px(t["--hit"]))) bad("the primary action must be bigger than every other target");
  for (const selector of ["button, .btn", "input", 'nav[aria-label="Pages"] a', "details > summary", ".brand", ".skip", ".status > a"]) {
    const r = rule(selector);
    if (!r) bad(`no rule for ${selector}`);
    else if (decl(r.body, "min-height") !== "var(--hit)") bad(`${selector} does not reach var(--hit) tall`);
  }
  const primary = rules.find((r) => r.selector.includes(".pay > button") && !r.selector.includes(":") && decl(r.body, "min-height"));
  if (!primary || decl(primary.body, "min-height") !== "var(--hit-primary)") bad("the primary button is not var(--hit-primary) tall");
  const copy = rule(".copy");
  const copyReach = rule(".copy::after");
  if (!copy || !copyReach) bad("the Copy button has no hit-area rule");
  else {
    const reach = px(decl(copy.body, "min-height") ?? undefined) + 2 * Math.abs(px(decl(copyReach.body, "inset") ?? undefined));
    if (!(reach >= 48)) bad(`the Copy button is pressed from ${reach} px, not 48`);
  }

  // DOHERTY and snappy timing: nothing over 400 ms, a press answered in 100 ms or less
  for (const [name, value] of Object.entries(t).filter(([k]) => k.startsWith("--dur-"))) if (!(ms(value) <= 400)) bad(`${name} is ${value}: over the 400 ms threshold`);
  if (!(ms(t["--dur-instant"]) <= 100)) bad("--dur-instant must answer a press in 100 ms or less");
  if (!(ms(t["--stagger-step"]) * STAGGER_MAX + ms(t["--dur-base"]) <= 400)) bad("the last staggered child would arrive after 400 ms");
  for (const r of plain) {
    for (const prop of ["animation", "transition"]) {
      const value = decl(r.body, prop);
      if (!value) continue;
      for (const m of value.matchAll(/(\d*\.?\d+)(ms|s)\b/g)) {
        const long = ms(`${m[1]}${m[2]}`) > 400;
        if (long && !/\binfinite\b/.test(value)) bad(`${r.selector}: ${prop} has a ${m[0]} step and is not a loop`);
      }
    }
  }

  // SLOW IN, SLOW OUT: four eased curves, and nothing moves linearly except a loop and the coin's hop (its keyframes ease each leg)
  for (const name of ["--ease-out", "--ease-in", "--ease-inout", "--ease-overshoot"]) {
    const m = /^cubic-bezier\(\s*([-\d.]+)\s*,\s*([-\d.]+)\s*,\s*([-\d.]+)\s*,\s*([-\d.]+)\s*\)$/.exec(t[name] ?? "");
    if (!m) bad(`${name} is not a cubic-bezier`);
    else {
      const [x1, y1, x2, y2] = m.slice(1).map(Number) as [number, number, number, number];
      if (x1 < 0 || x1 > 1 || x2 < 0 || x2 > 1) bad(`${name} has an x outside 0..1`);
      if (name === "--ease-overshoot" && !(y1 > 1 || y2 > 1)) bad("--ease-overshoot never goes past its mark: there is no follow-through");
      if (name !== "--ease-overshoot" && (y1 < 0 || y1 > 1 || y2 < 0 || y2 > 1)) bad(`${name} overshoots: only the settling curve may`);
    }
  }
  for (const r of plain) {
    for (const prop of ["animation", "transition"]) {
      const value = decl(r.body, prop);
      if (!value) continue;
      for (const item of items(value)) {
        const bare = item.replace(/var\([^)]*\)/g, "");
        const loop = /\binfinite\b/.test(item) || /^coin-y\b/.test(item);
        if (/\b(linear|ease|ease-in|ease-out|ease-in-out)\b/.test(bare) && !loop) bad(`${r.selector}: ${prop} uses a keyword easing (${item})`);
        if (!loop && !/var\(--ease-(out|in|inout|overshoot)\)/.test(item)) bad(`${r.selector}: ${prop} item "${item}" has no eased curve`);
      }
    }
  }

  // REDUCED MOTION: every transition, animation and keyframe lives in the no-preference block; the reduce block silences the rest
  for (const r of rules) {
    const moves = r.selector.startsWith("@keyframes") || decl(r.body, "transition") || decl(r.body, "animation") || /scroll-behavior:\s*smooth/.test(r.body);
    if (moves && !inMotion(r)) bad(`${r.selector} moves outside the prefers-reduced-motion: no-preference block`);
  }
  const reduce = rules.find((r) => inReduce(r) && r.selector === "*, *::before, *::after");
  if (!reduce || !/animation-duration:\s*0\.01ms\s*!important/.test(reduce.body) || !/transition-duration:\s*0\.01ms\s*!important/.test(reduce.body)) bad("there is no reduce block that silences animation and transition");
  if (keyframes.length < 8) bad(`only ${keyframes.length} keyframes: the poses, the shake, the pop, the rise, the orbit, the shimmer, the sheen, the coin and the burst need eight or more`);
  // what is only decoration of motion is invisible without it: the burst's sparks start at no opacity, so a reduced-motion page never shows them frozen
  const spark = rule(".burst i");
  if (!spark || decl(spark.body, "opacity") !== "0") bad("the burst's sparks are visible without their animation");

  // POSE TO POSE: the four key poses are drawn, each is entered with a move of its own, and no keyframe is orphaned
  for (const pose of ["busy", "done", "error"]) if (!plain.some((r) => r.selector.includes(`[data-state="${pose}"]`) && !inMotion(r))) bad(`the ${pose} pose has no look`);
  const animated = (name: string) => plain.some((r) => inMotion(r) && new RegExp(`(^|\\s)${name}\\s`).test(`${decl(r.body, "animation") ?? ""} `));
  for (const [name, why] of [["windup", "anticipation before waiting"], ["pop", "the success pop"], ["shake", "the error shake"], ["rise", "the staggered arrival"], ["orbit", "the spinner's arc"], ["shimmer", "the skeleton"], ["sheen", "the light across the primary button"], ["coin-x", "the coin's arc, across"], ["coin-y", "the coin's arc, up and down"], ["coin-spin", "the coin turning"], ["burst", "the sparks of a landed coin"]] as const) {
    if (!keyframes.some((k) => k.selector === `@keyframes ${name}`)) bad(`there is no @keyframes ${name} (${why})`);
    if (!animated(name)) bad(`@keyframes ${name} is never used (${why})`);
  }

  // SQUASH AND STRETCH: a pressed button is wider and shorter; a coin in the air is taller and thinner, and lands squashed
  const pressed = rule("button:active:not(:disabled), .btn:active");
  const press = pressed ? [...(decl(pressed.body, "transform") ?? "").matchAll(SQUASH_STRETCH)][0] : undefined;
  if (!press || !(Number(press[1]) > 1 && Number(press[2]) < 1)) bad("a pressed button is not squashed (scale x > 1, y < 1)");
  const hop = keyframes.find((k) => k.selector === "@keyframes coin-y");
  const scales = [...(hop?.body ?? "").matchAll(SQUASH_STRETCH)].map((m) => [Number(m[1]), Number(m[2])] as const);
  if (!scales.some(([x, y]) => x > 1 && y < 1)) bad("the coin never squashes");
  if (!scales.some(([x, y]) => x < 1 && y > 1)) bad("the coin never stretches");

  // ARCS: the coin's x and y are two different elements with two different curves, so its path bends
  const flight = plain.find((r) => inMotion(r) && r.selector === ".coin-flight");
  const hopper = plain.find((r) => inMotion(r) && r.selector === ".coin-hop");
  if (!flight || !/\bcoin-x\b/.test(decl(flight.body, "animation") ?? "") || !hopper || !/\bcoin-y\b/.test(decl(hopper.body, "animation") ?? "")) bad("the coin's x and y are not on separate elements: it would travel a straight line");

  // SOLID DRAWING IN 3D: one light source above (every shadow falls down), a thickness, a lit top edge on what is raised
  if (!(px(t["--edge"]) >= 3)) bad("--edge is under 3 px: a raised thing has no thickness");
  for (const name of ["--shadow-1", "--shadow-2", "--shadow-3"]) {
    for (const shadow of items(t[name] ?? "")) {
      const nums = shadow.match(/-?\d+(\.\d+)?px|\b0\b/g) ?? [];
      if (!(px(nums[1]) > 0)) bad(`${name}: "${shadow}" does not fall downward`);
    }
  }
  for (const selector of ["button, .btn", ".panel"]) {
    const shadow = decl(rule(selector)?.body ?? "", "box-shadow") ?? "";
    if (!shadow.includes("var(--highlight)")) bad(`${selector} has no lit top edge`);
  }
  if (!(decl(rule("button, .btn")?.body ?? "", "box-shadow") ?? "").includes("var(--edge)")) bad("a button has no thickness (var(--edge))");

  // STAGING: while one panel works the others step back; the panel in focus is raised higher
  const recede = plain.find((r) => r.selector.startsWith(".stage[data-recede]:has("));
  const dim = Number(decl(recede?.body ?? "", "opacity"));
  if (!recede || !(dim >= 0.4 && dim < 1)) bad("the panels of a group do not step back while one works");
  if (!(decl(rule(".panel[data-focus=\"true\"]")?.body ?? "", "box-shadow") ?? "").includes("var(--shadow-2)")) bad("the panel in focus is not raised higher");

  // APPEAL: one family of corners (a theme sets the family; no rule names a corner of its own)
  const corners = new Set(["var(--radius-1)", "var(--radius-2)", "var(--radius-3)", "var(--radius-btn)", "var(--radius-pill)", "50%", "0"]);
  for (const r of plain) {
    const value = decl(r.body, "border-radius")?.replace(/calc\(var\(--radius-[a-z0-9]+\)\s*[-+*/]\s*[\d.]+(px)?\)/g, "var(--radius-1)");
    if (value && !value.split(" ").every((v) => corners.has(v))) bad(`${r.selector}: border-radius ${value} is outside the family`);
  }

  return problems;
}

const css = readFileSync("app/globals.css", "utf8");

describe("the stylesheet keeps its design principles", () => {
  it("breaks none of them", () => {
    expect(audit(css)).toEqual([]);
  });

  it("is read correctly: the audit found the blocks it checks (the reader is not looking at an empty list)", () => {
    const rules = parse(strip(css));
    expect(rules.length).toBeGreaterThan(100);
    expect(rules.filter((r) => r.selector.startsWith("@keyframes")).length).toBeGreaterThanOrEqual(11);
    expect(rules.some((r) => r.context.some((c) => c.includes(MOTION)))).toBe(true);
    expect(rules.some((r) => r.context.some((c) => c.includes(REDUCE)))).toBe(true);
  });
});

describe("the themes: a theme changes the character, never the rules", () => {
  const all = themes(css);

  it("every theme is thick enough to be solid, rounder-inward than outward, and has the letters it needs", () => {
    for (const [id, theme] of Object.entries(all)) {
      const c = theme.character;
      expect(px(c["--edge"]), `${id} --edge`).toBeGreaterThanOrEqual(3);
      expect(px(c["--radius-1"]), `${id} radius 1`).toBeLessThanOrEqual(px(c["--radius-2"]));
      expect(px(c["--radius-2"]), `${id} radius 2`).toBeLessThanOrEqual(px(c["--radius-3"]));
      expect(c["--font-display"], `${id} display font`).toBeTruthy();
      expect(Number(c["--display-weight"]), `${id} display weight`).toBeGreaterThanOrEqual(600);
      expect(c["--display-track"], `${id} display tracking`).toMatch(/^-?[\d.]+em$/);
      expect(c["--gloss-top"], `${id} gloss`).toMatch(/^\d+%$/);
    }
  });

  it("each theme has a name, a reason to exist, and a block in the stylesheet", () => {
    for (const theme of THEMES) {
      expect(theme.name.length).toBeGreaterThan(2);
      expect(theme.about.length).toBeGreaterThan(15);
      expect(Object.keys(all)).toContain(theme.id);
    }
    expect(new Set(THEMES.map((t) => t.id)).size).toBe(THEMES.length);
  });

  it("the themes differ where they should: at least three different accents, two different radii, a serif and a monospace among the display fonts", () => {
    const accents = new Set(Object.values(all).map((t) => t.light.accent));
    const radii = new Set(Object.values(all).map((t) => t.character["--radius-btn"]));
    const display = Object.values(all).map((t) => t.character["--font-display"] ?? "");
    expect(accents.size).toBeGreaterThanOrEqual(3);
    expect(radii.size).toBeGreaterThanOrEqual(2);
    expect(display.some((f) => /serif|Georgia/.test(f))).toBe(true);
    expect(display.some((f) => /mono/.test(f))).toBe(true);
  });
});

describe("the audit can fail (a gate that cannot fail proves nothing): each break below is found", () => {
  const breakIt = (from: string | RegExp, to: string) => {
    const broken = css.replace(from, to);
    expect(broken, `the sabotage "${String(from)}" found nothing to change`).not.toBe(css);
    return audit(broken);
  };

  it("a step slower than 400 ms", () => {
    expect(breakIt("--dur-base: 220ms", "--dur-base: 900ms").join("\n")).toMatch(/over the 400 ms threshold/);
  });
  it("a target under 48 px", () => {
    expect(breakIt("--hit: 3rem", "--hit: 2rem").join("\n")).toMatch(/at least 48 px/);
  });
  it("a control without its minimum height", () => {
    expect(breakIt(/(nav\[aria-label="Pages"\] a \{[^}]*?)min-height: var\(--hit\);/, "$1").join("\n")).toMatch(/does not reach var\(--hit\)/);
  });
  it("a press that stretches instead of squashing", () => {
    expect(breakIt("scale(1.02, 0.96)", "scale(0.98, 1.04)").join("\n")).toMatch(/not squashed/);
  });
  it("a shadow that falls upward (the light from below)", () => {
    expect(breakIt("--shadow-2: 0 8px 18px -6px", "--shadow-2: 0 -8px 18px -6px").join("\n")).toMatch(/does not fall downward/);
  });
  it("motion outside the reduced-motion block", () => {
    // a transition added to the base button rule, which sits outside the block
    expect(breakIt("  cursor: pointer;\n  touch-action: manipulation;", "  cursor: pointer;\n  transition: color var(--dur-fast) var(--ease-out);\n  touch-action: manipulation;").join("\n")).toMatch(/moves outside the prefers-reduced-motion: no-preference block/);
  });
  it("a keyword easing instead of a curve", () => {
    expect(breakIt("transition: top var(--dur-fast) var(--ease-out);", "transition: top 140ms ease-in-out;").join("\n")).toMatch(/keyword easing|no eased curve/);
  });
  it("a settle that never goes past its mark", () => {
    expect(breakIt("--ease-overshoot: cubic-bezier(0.34, 1.56, 0.64, 1)", "--ease-overshoot: cubic-bezier(0.34, 1, 0.64, 1)").join("\n")).toMatch(/no follow-through/);
  });
  it("a coin whose arc is one straight line", () => {
    expect(breakIt(/\.coin-hop \{\s*animation: coin-y var\(--dur-slow\) linear both;\s*\}/, ".coin-hop { animation: coin-x var(--dur-slow) var(--ease-out) both; }").join("\n")).toMatch(/straight line|never used/);
  });
  it("a primary action no bigger than the rest", () => {
    expect(breakIt("--hit-primary: 3.5rem", "--hit-primary: 3rem").join("\n")).toMatch(/at least 56 px|bigger than every other/);
  });
  it("a corner a theme did not choose", () => {
    expect(breakIt("  border-radius: var(--radius-3);\n  box-shadow: var(--shadow-1), var(--highlight);", "  border-radius: 31px;\n  box-shadow: var(--shadow-1), var(--highlight);").join("\n")).toMatch(/outside the family/);
  });
  it("sparks that show without their animation", () => {
    expect(breakIt(/(\.burst i \{[^}]*?)opacity: 0;/, "$1opacity: 1;").join("\n")).toMatch(/visible without their animation/);
  });
});

describe("the static claim page keeps the same rules (its style is hashed into its own content policy, so it is read from the built file)", () => {
  const html = readFileSync("public/claim.html", "utf8");
  const style = (/<style>([\s\S]*?)<\/style>/.exec(html) as RegExpExecArray)[1] as string;
  const motionStart = style.indexOf("@media(prefers-reduced-motion:no-preference){");
  const reduceStart = style.indexOf("@media(prefers-reduced-motion:reduce)");
  const script = (/<script>([\s\S]*?)<\/script>/.exec(html) as RegExpExecArray)[1] as string;

  it("every pressed thing is 48 px tall, and a press squashes (wider, shorter)", () => {
    expect(style).toContain("--hit:3rem");
    expect(style).toMatch(/button\{[^}]*min-height:var\(--hit\)/);
    const m = /button:active:not\(:disabled\)\{[^}]*scale\(([\d.]+),([\d.]+)\)/.exec(style);
    expect(m, "no squash on press").not.toBeNull();
    expect(Number(m?.[1])).toBeGreaterThan(1);
    expect(Number(m?.[2])).toBeLessThan(1);
  });

  it("all motion sits in the no-preference block, and a block for reduced motion silences the rest", () => {
    expect(motionStart).toBeGreaterThan(0);
    expect(reduceStart).toBeGreaterThan(motionStart);
    const outside = style.slice(0, motionStart) + style.slice(reduceStart).replace(/^@media\(prefers-reduced-motion:reduce\)\{[^}]*\}\}/, "");
    expect(outside).not.toMatch(/\b(transition|animation)\b|@keyframes/);
    expect(style.slice(reduceStart)).toMatch(/animation-duration:\.01ms!important/);
  });

  it("no step is longer than 400 ms, and the four poses are drawn and set by the script", () => {
    const times = [...style.matchAll(/(?<![\w.-])(\d*\.?\d+)(ms|s)\b/g)].map((m) => Number(m[1]) * (m[2] === "s" ? 1000 : 1));
    expect(times.length).toBeGreaterThan(3);
    for (const t of times) expect(t).toBeLessThanOrEqual(400);
    for (const pose of ["busy", "done", "error"]) {
      expect(style).toContain(`button[data-state=${pose}]`);
      expect(script).toContain(`pose('${pose}'`);
    }
  });

  it("answers a press in the same instant: the busy pose is set before the wallet is asked", () => {
    expect(script.indexOf("pose('busy'")).toBeGreaterThan(-1);
    expect(script.indexOf("pose('busy'")).toBeLessThan(script.indexOf("eth.request"));
  });
});
