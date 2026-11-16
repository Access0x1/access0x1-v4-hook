// The contrast of every text and background pair of EVERY theme, in light and in dark, COMPUTED from the stylesheet (WCAG 2.x relative
// luminance). Not asserted by eye: a colour that is changed to something unreadable fails here, in whichever theme it was changed.

import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

import { contrastRatio } from "../lib/accent";
import { THEMES } from "../lib/design";
import { COLOR_TOKENS, themes, type Side } from "./css";

const hex = (h: string) => [1, 3, 5].map((i) => parseInt(h.slice(i, i + 2), 16) / 255);
/** The one formula of the kit: lib/accent.ts measures a business's colour with it, and this file measures the stylesheet with it, so the page and the test can never disagree about a ratio. */
export const ratio = contrastRatio;
/** `a` laid over `b` at `share` (0 to 1), as a colour: what color-mix(in srgb, a share%, b) paints, so a translucent track can be measured as the colour it makes. */
const mix = (a: string, b: string, share: number) => `#${hex(a).map((v, i) => Math.round((v * share + (hex(b)[i] as number) * (1 - share)) * 255).toString(16).padStart(2, "0")).join("")}`;
const vars = (css: string, prefix: string) => Object.fromEntries([...css.matchAll(new RegExp(`--${prefix}([a-z-]*):\\s*(#[0-9a-fA-F]{6})`, "g"))].map((m) => [m[1], m[2]])) as Record<string, string>;

const css = readFileSync("app/globals.css", "utf8");
const all = themes(css);

/** [what it is, foreground, background, the least ratio]: 4.5 for text, 3 for the parts of a control a person has to find. */
function pairs(c: Side): [string, string, string, number][] {
  const t = (k: string) => c[k] as string;
  return [
    ["text on the page", t("text"), t("bg"), 4.5],
    ["muted text on the page", t("muted"), t("bg"), 4.5],
    ["links on the page", t("accent"), t("bg"), 4.5],
    ["button text on the button", t("accent-text"), t("accent"), 4.5],
    ["status text, OK", t("ok"), t("ok-bg"), 4.5],
    ["status text, warning", t("warn"), t("warn-bg"), 4.5],
    ["status text, differs", t("bad"), t("bad-bg"), 4.5],
    ["borders on the page", t("border"), t("bg"), 3],
    // the raised look: panels sit on a surface, and everything that is read inside one must still be readable
    ["text on a panel", t("text"), t("surface"), 4.5],
    ["muted text on a panel", t("muted"), t("surface"), 4.5],
    ["links on a panel", t("accent"), t("surface"), 4.5],
    ["the accent on its own tint (the step numbers, the method chips, the neutral chip)", t("accent"), t("accent-soft"), 4.5],
    ["text on the accent tint", t("text"), t("accent-soft"), 4.5],
    ["the done button's text on its green face", t("ok-bg"), t("ok"), 4.5],
    ["the error button's text on its red face", t("bad-bg"), t("bad"), 4.5],
    ["a hint that says it is fine, on the page", t("ok"), t("bg"), 4.5],
    ["a hint that says what is wrong, on the page", t("bad"), t("bg"), 4.5],
    ["a hint that says what is wrong, on a panel", t("bad"), t("surface"), 4.5],
    ["the outline of a box people fill in, on a panel", t("border"), t("surface"), 3],
    // a track of choices (the theme and mode switch, the date range, the source of the sales) is the text colour at 8% over whatever it sits on; the options not chosen are muted text on it
    ["an option not chosen, muted on its track, on the page", t("muted"), mix(t("text"), t("bg"), 0.08), 4.5],
    ["an option not chosen, muted on its track, on a panel", t("muted"), mix(t("text"), t("surface"), 0.08), 4.5],
    ["the focus ring on the page", t("accent"), t("bg"), 3],
    ["the focus ring on a panel", t("accent"), t("surface"), 3],
  ];
}

describe("contrast", () => {
  it("the formula is right: black on white is 21, a colour on itself is 1", () => {
    expect(ratio("#000000", "#ffffff")).toBeCloseTo(21, 5);
    expect(ratio("#777777", "#777777")).toBeCloseTo(1, 5);
  });

  it("the themes in the stylesheet are the themes in lib/design.ts, the default one first", () => {
    expect(Object.keys(all)).toEqual(THEMES.map((t) => t.id));
  });

  for (const [id, theme] of Object.entries(all)) {
    it(`${id} sets every colour itself, so nothing of another theme's palette leaks into it`, () => {
      if (id === THEMES[0].id) return; // the default theme is the :root block, whose colours are all there is
      expect([...COLOR_TOKENS].filter((k) => !theme.own.includes(k))).toEqual([]);
    });

    for (const side of ["light", "dark"] as const) {
      it(`${id}, ${side}: text, muted text, links and buttons are at least 4.5:1; borders and rings at least 3:1`, () => {
        for (const k of COLOR_TOKENS) expect(theme[side][k], `${id} ${side} ${k}`).toMatch(/^#[0-9a-f]{6}$/i);
        const failing = pairs(theme[side])
          .filter(([, a, b, min]) => ratio(a, b) < min)
          .map(([label, a, b, min]) => `${label}: ${ratio(a, b).toFixed(2)} < ${min}`);
        expect(failing).toEqual([]);
      });
    }
  }

  it("a theme that breaks a pair is caught (the control): muted text turned to a near-background grey fails", () => {
    const broken = { ...all[THEMES[0].id]!.light, muted: "#d0d0d4" };
    expect(pairs(broken).some(([, a, b, min]) => ratio(a, b) < min)).toBe(true);
  });

  it("the static claim page, light and dark, meets the same bars", () => {
    const html = readFileSync("public/claim.html", "utf8");
    const style = (/<style>([\s\S]*?)<\/style>/.exec(html) as RegExpExecArray)[1] as string;
    const [lightBlock, darkBlock] = [style.slice(0, style.indexOf("@media")), style.slice(style.indexOf("@media"))];
    const l = vars(lightBlock, "");
    const d = { ...l, ...vars(darkBlock, "") };
    for (const c of [l, d]) {
      expect(ratio(c.fg as string, c.bg as string)).toBeGreaterThanOrEqual(4.5);
      expect(ratio(c.muted as string, c.bg as string)).toBeGreaterThanOrEqual(4.5);
      expect(ratio(c.accent as string, c.bg as string)).toBeGreaterThanOrEqual(4.5);
      expect(ratio(c["accent-fg"] as string, c.accent as string)).toBeGreaterThanOrEqual(4.5);
      expect(ratio(c.line as string, c.bg as string)).toBeGreaterThanOrEqual(3);
      expect(ratio(c.fg as string, c.surface as string)).toBeGreaterThanOrEqual(4.5); // the call sits on a raised panel
      expect(ratio(c.muted as string, c.surface as string)).toBeGreaterThanOrEqual(4.5);
      expect(ratio(c.accent as string, c.surface as string)).toBeGreaterThanOrEqual(4.5);
      expect(ratio(c["ok-bg"] as string, c.ok as string)).toBeGreaterThanOrEqual(4.5); // the "Sent" pose
      expect(ratio(c["bad-bg"] as string, c.bad as string)).toBeGreaterThanOrEqual(4.5); // the "Try again" pose
    }
  });
});
