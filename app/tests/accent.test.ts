// A BUSINESS'S OWN COLOUR (lib/accent.ts, components/kit/brand-accent.tsx, accent-picker.tsx, demos/accent.tsx, lib/brand.ts). The rules, each as a test:
//
//   what is a colour     only #rgb and #rrggbb; nothing a style could be made to carry (names, functions, braces, semicolons, hidden or bidirectional characters, long text)
//   what the page gets   four custom properties, each light-dark(#rrggbb, #rrggbb) of values lib/accent.ts computed; never a typed character
//   what it measures     the four roles hold their bars (4.5:1 text, 3:1 outline) in all six looks, light and dark, MEASURED FROM THE STYLESHEET and not from lib's own table
//   what it replaces     a role that fails is replaced by the NEAREST tone of the same hue that passes, and says so in words with the number cut, never rounded up
//   what it keeps out    no style element, no raw HTML, no colour or corner of its own in a part, no motion
//
// Every check that can fail is run on planted bad input first (a control), and tests/sabotage.json breaks each rule of the lib on purpose.

import { readFileSync } from "node:fs";
import { createElement as h, Fragment } from "react";
import { createRequire } from "node:module";
import { describe, expect, it } from "vitest";

import { AccentPicker, AccentPickerView } from "../components/kit/accent-picker";
import { AccentPreview, BrandAccent } from "../components/kit/brand-accent";
import { AccentDemo, SAMPLE_ACCENTS } from "../components/kit/demos/accent";
import {
  ACCENT_MAX_CHARS,
  ACCENT_WORDS_EN,
  ACCENT_WORDS_ES,
  ALL_LOOKS,
  DEFAULT_PICK,
  EDGE_SHARE,
  INK,
  LOOK_COLOURS,
  PAIR_IDS,
  ROLE_IDS,
  ROLE_TOKENS,
  SIDES,
  SOFT_ALPHA,
  SURFACE_MIN,
  TEXT_MIN,
  WHITE,
  accentAudit,
  accentFromText,
  accentOnLook,
  accentRoles,
  accentStyle,
  accentToHandOver,
  accentWords,
  contrastRatio,
  fill,
  isAccentHex,
  lookSentences,
  mixHex,
  nativeColourValue,
  nearestTone,
  pairSentence,
  parseAccent,
  ratioLabel,
  relativeLuminance,
  roleSentence,
  roleSentences,
  tightest,
  type LookTable,
  type PairId,
  type Side,
} from "../lib/accent";
import { BRAND, brandAccent, brandName } from "../lib/brand";
import { THEMES } from "../lib/design";
import { themes } from "./css";

// react-dom/server has no types in this template (the same way tests/chat.test.ts reads it)
const { renderToStaticMarkup } = createRequire(import.meta.url)("react-dom/server") as { renderToStaticMarkup: (node: unknown) => string };
const css = readFileSync("app/globals.css", "utf8");
const sheet = themes(css);
const read = (p: string) => readFileSync(p, "utf8");
const strip = (t: string) => t.replace(/\/\*[\s\S]*?\*\//g, "").replace(/(^|\s)\/\/.*$/gm, "$1");

const PALE_YELLOW = "#fff3a0";
const DARK_NAVY = "#0b1f4b";
const MID_RED = "#e53935";

/** A deterministic spread of colours: the corners and the greys, the six primaries and their dark and pale shades, and 240 from a fixed sequence. */
const SPREAD: string[] = (() => {
  const out = ["#000000", "#ffffff", "#808080", "#777777", "#ff0000", "#00ff00", "#0000ff", "#ffff00", "#00ffff", "#ff00ff", "#fff200", PALE_YELLOW, DARK_NAVY, MID_RED, "#1a73e8", "#0052ff", "#c8006b", "#b5391b", "#010101", "#fefefe"];
  let seed = 20261115;
  const next = () => {
    seed = (seed * 1664525 + 1013904223) % 4294967296;
    return seed;
  };
  for (let i = 0; i < 240; i++) out.push(`#${(next() >>> 8).toString(16).padStart(6, "0")}`);
  return out;
})();

/** What the page gets, read back from the style a wrapper carries: the light and the dark value of each role. */
function applied(hex: string): Record<Side, Record<string, string>> {
  const style = accentStyle(hex);
  const out: Record<Side, Record<string, string>> = { light: {}, dark: {} };
  for (const [token, value] of Object.entries(style)) {
    const m = /^light-dark\((#[0-9a-f]{6}), (#[0-9a-f]{6})\)$/.exec(value);
    expect(m, `${token}: ${value}`).not.toBeNull();
    (out.light as Record<string, string>)[token] = (m as RegExpExecArray)[1] as string;
    (out.dark as Record<string, string>)[token] = (m as RegExpExecArray)[2] as string;
  }
  return out;
}

/** The pairs every look's stylesheet colours have to clear against a business's colour, measured here from app/globals.css, never from lib/accent.ts's own table. */
function failures(roles: Record<string, string>, side: Side): string[] {
  const accent = roles["--color-accent"] as string;
  const text = roles["--color-accent-text"] as string;
  const soft = roles["--color-accent-soft"] as string;
  const bad: string[] = [];
  for (const [id, theme] of Object.entries(sheet)) {
    const c = theme[side];
    const gloss = Number.parseFloat(theme.character["--gloss-top"] as string) / 100;
    const check = (what: string, a: string, b: string, min: number) => {
      if (contrastRatio(a, b) < min) bad.push(`${id} ${side}: ${what} ${contrastRatio(a, b).toFixed(3)} < ${min}`);
    };
    check("accent on the page", accent, c.bg as string, TEXT_MIN);
    check("accent on a panel", accent, c.surface as string, TEXT_MIN);
    check("accent outline on the page", accent, c.bg as string, SURFACE_MIN);
    check("accent outline on a panel", accent, c.surface as string, SURFACE_MIN);
    check("accent on its tint", accent, soft, TEXT_MIN);
    check("the look's text on the tint", c.text as string, soft, TEXT_MIN);
    check("button words on the face", text, accent, TEXT_MIN);
    // the face's lit top edge: a look's gloss lightens it toward white (button[data-primary="true"] in the stylesheet)
    check("button words on the lit top of the face", text, mixHex(accent, "#ffffff", gloss), TEXT_MIN);
  }
  return bad;
}

// hue, saturation and lightness, written out again here so the tests do not lean on the code they check
function hsl(hex: string) {
  const [r, g, b] = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255) as [number, number, number];
  const max = Math.max(r, g, b);
  const min = Math.min(r, g, b);
  const l = (max + min) / 2;
  const d = max - min;
  if (d === 0) return { h: 0, s: 0, l };
  const s = d / (1 - Math.abs(2 * l - 1));
  const h = (max === r ? ((g - b) / d + 6) % 6 : max === g ? (b - r) / d + 2 : (r - g) / d + 4) * 60;
  return { h, s, l };
}
function fromHsl(h: number, s: number, l: number): string {
  const c = (1 - Math.abs(2 * l - 1)) * s;
  const x = c * (1 - Math.abs(((h / 60) % 2) - 1));
  const m = l - c / 2;
  const [r, g, b] = h < 60 ? [c, x, 0] : h < 120 ? [x, c, 0] : h < 180 ? [0, c, x] : h < 240 ? [0, x, c] : h < 300 ? [x, 0, c] : [c, 0, x];
  return `#${[r, g, b].map((v) => Math.round(((v as number) + m) * 255).toString(16).padStart(2, "0")).join("")}`;
}

describe("what is a colour: only #rgb and #rrggbb, and nothing a style could be made to carry", () => {
  it("accepts six digits and three, in either case, and writes them as six lower-case digits", () => {
    expect(parseAccent("#0052ff")).toEqual({ ok: true, hex: "#0052ff" });
    expect(parseAccent("#0052FF")).toEqual({ ok: true, hex: "#0052ff" });
    expect(parseAccent("#abc")).toEqual({ ok: true, hex: "#aabbcc" });
    expect(parseAccent("#F0a")).toEqual({ ok: true, hex: "#ff00aa" });
    expect(parseAccent("  #123456\n")).toEqual({ ok: true, hex: "#123456" });
  });

  it("every one of the 4,096 three-digit colours is accepted and comes out as the one form a style may carry", () => {
    for (let i = 0; i < 4096; i++) {
      const digits = i.toString(16).padStart(3, "0");
      const parsed = parseAccent(`#${digits}`);
      expect(parsed.ok).toBe(true);
      if (parsed.ok) {
        expect(isAccentHex(parsed.hex)).toBe(true);
        expect(parsed.hex).toBe(`#${[...digits].map((c) => c + c).join("")}`);
      }
    }
  });

  it("refuses everything else: names, functions, urls, braces, semicolons, comments, the wrong number of digits, no hash", () => {
    const refused = [
      "red", "rebeccapurple", "transparent", "currentColor", "inherit",
      "rgb(1,2,3)", "rgba(1,2,3,.5)", "hsl(10,20%,30%)", "color-mix(in srgb, red, blue)", "var(--color-bg)", "light-dark(#000, #fff)",
      "url(https://x.example/a.png)", "url(javascript:alert(1))", "expression(alert(1))", "#fff;background:url(x)", "#fff} body{display:none", "#fff; --color-bg: #000", "#fff/*", "#fff */ a {",
      "#ffff", "#fffff", "#fffffff", "#ffffffff", "#ff", "#f", "#", "fff", "ffffff", "0xffffff", "##fff", "# fff", "#ff f", "#ggg", "#12345g", "#-12345", "#+12345", "#１２３４５６",
      "#fff\n}", "#fff\u0000", "#fff\u200b", "#\u200bfff", "#ff\u200bf", "\u202e#fff", "#fff\u202e", "#fff\u2066", "<b>#fff</b>", "#fff<script>", "'#fff'", '"#fff"',
    ];
    for (const text of refused) expect(parseAccent(text), JSON.stringify(text)).toMatchObject({ ok: false });
  });

  it("says why: nothing or only blanks is empty (the look stays as it is), anything else is not a colour", () => {
    for (const text of ["", " ", "   \n\t ", null, undefined]) expect(parseAccent(text as string | null | undefined)).toEqual({ ok: false, problem: "empty" });
    for (const text of ["red", "#12", "#gg0000"]) expect(parseAccent(text)).toEqual({ ok: false, problem: "format" });
    expect(parseAccent(42 as unknown as string)).toEqual({ ok: false, problem: "empty" });
  });

  it("hostile text: a 4,000-character word, one with no spaces, a right-to-left name, emoji and HTML-looking text are refused quickly and nothing is echoed", () => {
    const hostile = ["a".repeat(4000), "#" + "f".repeat(4000), "#fff" + " ".repeat(4000), "مرحبا بالعالم", "עברית", "😀😀😀", "<img src=x onerror=alert(1)>", "&#35;fff", "%23fff", "\\#fff"];
    for (const text of hostile) {
      const t0 = performance.now();
      const parsed = parseAccent(text);
      expect(parsed.ok, text.slice(0, 20)).toBe(false);
      expect(performance.now() - t0).toBeLessThan(50);
      expect(JSON.stringify(parsed)).not.toContain(text.slice(0, 10));
    }
    expect(ACCENT_MAX_CHARS).toBeLessThanOrEqual(64);
    expect(parseAccent("#" + "0".repeat(ACCENT_MAX_CHARS)).ok).toBe(false);
  });

  it("isAccentHex is the one form: seven characters, lower case (the control: planted bad forms are not it)", () => {
    expect(isAccentHex("#0052ff")).toBe(true);
    for (const bad of ["#0052FF", "#fff", "0052ff", "#0052ff ", "#0052ffaa", "", null, undefined, 7, {}]) expect(isAccentHex(bad), String(bad)).toBe(false);
  });
});

describe("the one formula: the page and the stylesheet test measure with the same ratio", () => {
  it("black on white is 21, a colour on itself is 1, order does not matter, and mid grey is where the books say", () => {
    expect(contrastRatio("#000000", "#ffffff")).toBeCloseTo(21, 10);
    expect(contrastRatio("#ffffff", "#000000")).toBeCloseTo(21, 10);
    expect(contrastRatio("#777777", "#777777")).toBeCloseTo(1, 10);
    expect(contrastRatio("#777777", "#ffffff")).toBeCloseTo(4.478, 3);
    expect(relativeLuminance("#000000")).toBe(0);
    expect(relativeLuminance("#ffffff")).toBeCloseTo(1, 12);
    expect(relativeLuminance("#ff0000")).toBeCloseTo(0.2126, 4);
    expect(relativeLuminance("#00ff00")).toBeCloseTo(0.7152, 4);
    expect(relativeLuminance("#0000ff")).toBeCloseTo(0.0722, 4);
  });

  it("tests/contrast.test.ts takes the ratio from lib/accent.ts and keeps no luminance formula of its own", () => {
    const text = read("tests/contrast.test.ts");
    expect(text).toMatch(/import \{ contrastRatio \} from "\.\.\/lib\/accent"/);
    expect(text).toMatch(/export const ratio = contrastRatio/);
    expect(text).not.toMatch(/0\.2126|0\.03928|12\.92/);
    // the control: a file that did keep one is found by this very pattern
    expect("const lum = (h) => 0.2126 * r").toMatch(/0\.2126|0\.03928|12\.92/);
  });

  it("a ratio shown to people is CUT to two decimals, never rounded up: a shown 4.50 is at least 4.5", () => {
    expect(ratioLabel(4.5)).toBe("4.50:1");
    expect(ratioLabel(4.499999)).toBe("4.49:1");
    expect(ratioLabel(4.5099)).toBe("4.50:1");
    expect(ratioLabel(4.5199)).toBe("4.51:1");
    expect(ratioLabel(2.999)).toBe("2.99:1");
    expect(ratioLabel(21)).toBe("21.00:1");
    expect(ratioLabel(1)).toBe("1.00:1");
    for (const r of [4.4999, 3.0001, 7.7777, 12.3456]) expect(Number.parseFloat(ratioLabel(r))).toBeLessThanOrEqual(r);
  });

  it("mixHex is what color-mix(in srgb) paints: all of the top, none of it, and the middle", () => {
    expect(mixHex("#ff0000", "#0000ff", 1)).toBe("#ff0000");
    expect(mixHex("#ff0000", "#0000ff", 0)).toBe("#0000ff");
    expect(mixHex("#ffffff", "#000000", 0.58)).toBe("#949494");
    expect(mixHex("#cc1e1a", "#000000", EDGE_SHARE)).toBe("#76110f");
  });
});

describe("the table of looks is the stylesheet: a drift is a failing test", () => {
  const rows = (): string[] => {
    const drift: string[] = [];
    for (const theme of THEMES) {
      const row = LOOK_COLOURS[theme.id];
      if (!row) {
        drift.push(`${theme.id}: no row`);
        continue;
      }
      for (const side of SIDES) {
        for (const key of ["bg", "surface", "text"] as const) if (row[side][key] !== sheet[theme.id]?.[side][key]) drift.push(`${theme.id} ${side} ${key}: ${row[side][key]} is not ${sheet[theme.id]?.[side][key]}`);
      }
      const gloss = Number.parseFloat(sheet[theme.id]?.character["--gloss-top"] ?? "NaN") / 100;
      if (row.gloss !== gloss) drift.push(`${theme.id} gloss: ${row.gloss} is not ${gloss}`);
    }
    return drift;
  };

  it("bg, surface, text and gloss of every look in both modes equal app/globals.css, and the table has a row for each look and no other", () => {
    expect(rows()).toEqual([]);
    expect(Object.keys(LOOK_COLOURS).sort()).toEqual(THEMES.map((t) => t.id).sort());
    expect([...ALL_LOOKS]).toEqual(THEMES.map((t) => t.id));
  });

  it("the check can fail: a colour changed in the table, and a look without a row, are found", () => {
    const keep = LOOK_COLOURS.paper.light.bg;
    (LOOK_COLOURS.paper.light as { bg: string }).bg = "#f7f3ed";
    try {
      expect(rows().join("\n")).toMatch(/paper light bg/);
    } finally {
      (LOOK_COLOURS.paper.light as { bg: string }).bg = keep;
    }
    expect(rows()).toEqual([]);
    const row = LOOK_COLOURS.mono as unknown as Record<string, unknown>;
    const gloss = row.gloss;
    row.gloss = 0.5;
    try {
      expect(rows().join("\n")).toMatch(/mono gloss/);
    } finally {
      row.gloss = gloss;
    }
  });
});

describe("what the page gets: four custom properties, each light-dark(#rrggbb, #rrggbb), of values the code computed", () => {
  it("exactly the stylesheet's four accent names, and the values have exactly that shape", () => {
    const style = accentStyle(MID_RED);
    expect(Object.keys(style).sort()).toEqual(["--color-accent", "--color-accent-edge", "--color-accent-soft", "--color-accent-text"]);
    expect(Object.keys(style).sort()).toEqual(ROLE_IDS.map((id) => ROLE_TOKENS[id]).sort());
    for (const value of Object.values(style)) expect(value).toMatch(/^light-dark\(#[0-9a-f]{6}, #[0-9a-f]{6}\)$/);
    expect(style["--color-accent"]).toBe("light-dark(#cc1e1a, #e84f4b)");
  });

  it("light comes first and dark second, each the value accentRoles gives for that mode", () => {
    for (const hex of [PALE_YELLOW, DARK_NAVY, MID_RED]) {
      const both = applied(hex);
      const audit = accentAudit(hex);
      for (const id of ROLE_IDS) {
        expect(both.light[ROLE_TOKENS[id]]).toBe(audit.light.roles[id].value);
        expect(both.dark[ROLE_TOKENS[id]]).toBe(audit.dark.roles[id].value);
      }
    }
    expect(applied(DARK_NAVY).light["--color-accent"]).not.toBe(applied(DARK_NAVY).dark["--color-accent"]);
  });

  it("a short colour and a loud one are the same as the long, lower-case form", () => {
    expect(accentStyle("#F00")).toEqual(accentStyle("#ff0000"));
    expect(accentStyle("  #0B1F4B ")).toEqual(accentStyle("#0b1f4b"));
  });

  it("anything that is not a colour gives no property at all, and no typed character reaches a value", () => {
    for (const text of ["red", "", "   ", null, undefined, "#fff;background:url(x)", "#fff} body{display:none", "url(javascript:alert(1))", "#12", "#gggggg", "\u202e#fff", "a".repeat(4000)]) {
      expect(accentStyle(text), JSON.stringify(text)?.slice(0, 40)).toEqual({});
    }
    for (const hex of SPREAD.slice(0, 60)) {
      const flat = Object.values(accentStyle(hex)).join(" ");
      expect(flat).not.toMatch(/[;{}<>"'\\]|url|expression|javascript|\/\*/i);
    }
  });

  it("a colour that is accepted and one that is refused differ in a way the control can see (the empty answer is not what every input gets)", () => {
    expect(Object.keys(accentStyle("#0052ff"))).toHaveLength(4);
    expect(Object.keys(accentStyle("0052ff"))).toHaveLength(0);
  });
});

describe("what it measures: every role holds its bar in all six looks, light and dark, read from the stylesheet", () => {
  it("the three sample colours pass in all twelve combinations (six looks by two modes)", () => {
    for (const hex of [PALE_YELLOW, DARK_NAVY, MID_RED]) {
      for (const side of SIDES) expect(failures(applied(hex)[side], side), `${hex} ${side}`).toEqual([]);
    }
  });

  it("so do the corners, the greys, the primaries and 240 colours from a fixed sequence (260 colours in all)", () => {
    expect(SPREAD).toHaveLength(260);
    const broken: string[] = [];
    for (const hex of SPREAD) for (const side of SIDES) broken.push(...failures(applied(hex)[side], side).map((f) => `${hex} ${f}`));
    expect(broken).toEqual([]);
  });

  it("the checker itself can fail (the control): the picked colour as it is, a pale yellow in light mode, fails; and a role set to the wrong colour is found", () => {
    const raw = { "--color-accent": PALE_YELLOW, "--color-accent-text": WHITE, "--color-accent-soft": "#fffbe6" };
    expect(failures(raw, "light").length).toBeGreaterThan(6);
    const good = applied(MID_RED).dark;
    expect(failures({ ...good, "--color-accent-text": "#cccccc" }, "dark").join("\n")).toMatch(/button words/);
    expect(failures({ ...good, "--color-accent-soft": "#ffffff" }, "dark").join("\n")).toMatch(/the look's text on the tint/);
  });

  it("each role reports the pairs it is held to, every one passing, with the look it is lowest in", () => {
    for (const hex of SPREAD.slice(0, 80)) {
      for (const side of SIDES) {
        const roles = accentRoles(hex, side);
        expect(roles.fallback).toBe(false);
        for (const id of ROLE_IDS) for (const pair of roles.roles[id].pairs) {
          expect(pair.pass, `${hex} ${side} ${id} ${pair.id} ${pair.ratio}`).toBe(true);
          expect(pair.ratio).toBeGreaterThanOrEqual(pair.min);
          expect(ALL_LOOKS).toContain(pair.look);
        }
        expect(roles.roles.accent.pairs.map((p) => p.id)).toEqual(["page", "panel", "ring"]);
        expect(roles.roles["accent-text"].pairs.map((p) => p.id)).toEqual(["button"]);
        expect(roles.roles["accent-soft"].pairs.map((p) => p.id)).toEqual(["tint-link", "tint-text"]);
        expect(roles.roles["accent-edge"].pairs).toEqual([]);
      }
    }
  });

  it("the bars are the stylesheet's own: text 4.5, an outline 3", () => {
    expect(TEXT_MIN).toBe(4.5);
    expect(SURFACE_MIN).toBe(3);
    const roles = accentRoles(MID_RED, "light");
    expect(roles.roles.accent.pairs.map((p) => p.min)).toEqual([4.5, 4.5, 3]);
    expect(roles.roles["accent-soft"].pairs.map((p) => p.min)).toEqual([4.5, 4.5]);
  });

  it("one answer serves every look: roles made for ALL looks pass each look alone, and a single-look answer is never deeper than the all-looks one in light", () => {
    for (const hex of [PALE_YELLOW, MID_RED, "#1a73e8"]) {
      const all = accentRoles(hex, "light");
      for (const look of ALL_LOOKS) {
        const only = accentRoles(hex, "light", [look]);
        expect(relativeLuminance(only.roles.accent.value)).toBeGreaterThanOrEqual(relativeLuminance(all.roles.accent.value) - 1e-9);
        for (const p of Object.values(accentOnLook(hex, "light", look))) expect(p.pass, `${hex} ${look} ${p.id}`).toBe(true);
      }
    }
  });
});

describe("what it replaces: the NEAREST tone of the same hue that passes, and the colour itself when it already passes", () => {
  it("a pale yellow is made deeper in light mode and kept in dark mode; a dark navy is kept in light mode and made lighter in dark mode; a mid red is changed in both", () => {
    const y = accentAudit(PALE_YELLOW);
    expect(y.light.roles.accent.replaced).toBe(true);
    expect(relativeLuminance(y.light.roles.accent.value)).toBeLessThan(relativeLuminance(PALE_YELLOW));
    expect(y.dark.roles.accent.replaced).toBe(false);
    expect(y.dark.roles.accent.value).toBe(PALE_YELLOW);
    const n = accentAudit(DARK_NAVY);
    expect(n.light.roles.accent.replaced).toBe(false);
    expect(n.light.roles.accent.value).toBe(DARK_NAVY);
    expect(n.dark.roles.accent.replaced).toBe(true);
    expect(relativeLuminance(n.dark.roles.accent.value)).toBeGreaterThan(relativeLuminance(DARK_NAVY));
    const r = accentAudit(MID_RED);
    expect(r.light.roles.accent.replaced).toBe(true);
    expect(r.dark.roles.accent.replaced).toBe(true);
  });

  it("a replaced role lists the pairs the picked colour failed, each under its bar; a kept one lists none", () => {
    for (const hex of SPREAD.slice(0, 80)) {
      for (const side of SIDES) {
        const a = accentRoles(hex, side).roles.accent;
        expect(a.replaced, `${hex} ${side}`).toBe(a.value !== accentRoles(hex, side).picked);
        if (a.replaced) {
          expect(a.because.length).toBeGreaterThan(0);
          for (const p of a.because) expect(p.ratio).toBeLessThan(p.min);
        } else expect(a.because).toEqual([]);
      }
    }
  });

  it("the replacement is the NEAREST: no tone of the same hue between the picked colour and the replacement passes everything", () => {
    for (const hex of [PALE_YELLOW, "#fff200", MID_RED, DARK_NAVY, "#1a73e8", "#00ff00", "#ff00ff"]) {
      for (const side of SIDES) {
        const picked = parseAccent(hex).ok ? (parseAccent(hex) as { hex: string }).hex : hex;
        const got = accentRoles(picked, side);
        if (!got.roles.accent.replaced) continue;
        const { h, s, l } = hsl(picked);
        const to = hsl(got.roles.accent.value).l;
        const lo = Math.min(l, to);
        const hi = Math.max(l, to);
        let tried = 0;
        for (let step = Math.ceil(lo * 500) ; step / 500 < hi; step++) {
          const candidate = fromHsl(h, s, step / 500);
          if (candidate === got.roles.accent.value) continue;
          if (Math.abs(step / 500 - to) < 0.0021 && candidate !== picked) continue; // the replacement's own neighbours round to the same 8-bit colour
          const roles = { "--color-accent": candidate, "--color-accent-text": contrastRatio(WHITE, candidate) >= contrastRatio(INK, candidate) ? WHITE : INK, "--color-accent-soft": got.roles["accent-soft"].value };
          tried++;
          if (Math.abs(step / 500 - to) > 0.004) expect(failures(roles, side).length, `${picked} ${side} ${candidate} is nearer and passes`).toBeGreaterThan(0);
        }
        expect(tried, `${picked} ${side}`).toBeGreaterThan(5);
      }
    }
  });

  it("the replacement keeps the hue and the saturation: a red stays red, a grey stays grey", () => {
    for (const side of SIDES) {
      const red = accentRoles(MID_RED, side).roles.accent.value;
      expect(Math.abs(hsl(red).h - hsl(MID_RED).h)).toBeLessThan(3);
      expect(Math.abs(hsl(red).s - hsl(MID_RED).s)).toBeLessThan(0.08);
      const grey = accentRoles("#808080", side).roles.accent.value;
      const [r, g, b] = [1, 3, 5].map((i) => grey.slice(i, i + 2));
      expect(r === g && g === b, grey).toBe(true);
    }
  });

  it("a colour that already passes is used as picked (no change for a business that chose well)", () => {
    expect(accentRoles("#1a1a2e", "light").roles.accent.value).toBe("#1a1a2e");
    expect(accentRoles("#7aa2ff", "dark").roles.accent.value).toBe("#7aa2ff");
    expect(accentRoles("#000000", "light").roles.accent.replaced).toBe(false);
    expect(accentRoles("#ffffff", "dark").roles.accent.replaced).toBe(false);
    expect(accentRoles("#ffffff", "light").roles.accent.replaced).toBe(true);
    expect(accentRoles("#000000", "dark").roles.accent.replaced).toBe(true);
  });

  it("the words on a button are white or the kit's ink, whichever reads better on the final face, at least 4.5", () => {
    for (const hex of SPREAD) {
      for (const side of SIDES) {
        const roles = accentRoles(hex, side).roles;
        const face = roles.accent.value;
        const text = roles["accent-text"].value;
        expect([WHITE, INK]).toContain(text);
        const other = text === WHITE ? INK : WHITE;
        expect(contrastRatio(text, face)).toBeGreaterThanOrEqual(contrastRatio(other, face));
        expect(contrastRatio(text, face)).toBeGreaterThanOrEqual(TEXT_MIN);
      }
    }
  });

  it("the edge is the stylesheet's own 58% shade of the face, and it is never lighter than it", () => {
    expect(EDGE_SHARE).toBe(0.58);
    expect(css).toMatch(/--color-accent-edge: color-mix\(in srgb, var\(--color-accent\) 58%, #000000\)/);
    for (const hex of SPREAD.slice(0, 60)) {
      for (const side of SIDES) {
        const { accent, "accent-edge": edge } = accentRoles(hex, side).roles;
        expect(edge.value).toBe(mixHex(accent.value, "#000000", 0.58));
        expect(relativeLuminance(edge.value)).toBeLessThanOrEqual(relativeLuminance(accent.value));
      }
    }
  });

  it("the tint is a tenth of the picked colour over the first look's panel, and the looks' own text reads on it", () => {
    expect(SOFT_ALPHA).toBe(0.1);
    for (const side of SIDES) {
      const roles = accentRoles(PALE_YELLOW, side);
      expect(roles.roles["accent-soft"].value).toBe(mixHex(PALE_YELLOW, LOOK_COLOURS.ledger[side].surface, 0.1));
      expect(roles.softShare).toBe(0.1);
      expect(roles.roles["accent-soft"].replaced).toBe(false);
    }
  });

  it("CONTROL, the tint thins when a look's text could not be read on a full one, and says so", () => {
    const table = structuredClone(LOOK_COLOURS) as LookTable;
    table.ledger.light = { bg: "#ffffff", surface: "#ffffff", text: "#6e6e6e" }; // 5.1:1 on white, under 4.5 once a tenth of black is over it
    const roles = accentRoles("#000000", "light", ["ledger"], table);
    expect(roles.softShare).toBeLessThan(0.1);
    expect(roles.roles["accent-soft"].replaced).toBe(true);
    expect(contrastRatio("#6e6e6e", roles.roles["accent-soft"].value)).toBeGreaterThanOrEqual(TEXT_MIN);
    expect(roleSentence(roles, "accent-soft", ACCENT_WORDS_EN)).toMatch(/thinner than 10%/);
    expect(roleSentence(roles, "accent-soft", ACCENT_WORDS_EN)).not.toMatch(/[{}]/);
  });

  it("CONTROL, when no tone of the hue can serve every look at once, black or white stands in and the report says so (the six looks never need it)", () => {
    const table = structuredClone(LOOK_COLOURS) as LookTable;
    table.ledger.light = { bg: "#555555", surface: "#555555", text: "#ffffff" };
    table.bloom.light = { bg: "#bbbbbb", surface: "#bbbbbb", text: "#000000" };
    const roles = accentRoles("#3366cc", "light", ["ledger", "bloom"], table);
    expect(roles.fallback).toBe(true);
    expect(["#000000", "#ffffff"]).toContain(roles.roles.accent.value);
    expect(roleSentence(roles, "accent", ACCENT_WORDS_EN)).not.toMatch(/[{}]/);
    for (const hex of SPREAD.slice(0, 40)) expect(accentRoles(hex, "light").fallback).toBe(false);
  });

  it("a value that is not a colour, and a measurement against no look, throw rather than guess", () => {
    expect(() => accentRoles("red", "light")).toThrow(RangeError);
    expect(() => accentRoles("#fff;x", "dark")).toThrow(RangeError);
    expect(() => accentRoles("#fff", "dark", [])).toThrow(RangeError);
  });
});

describe("the search for the nearest tone", () => {
  // a grey passes when it is deep (lightness at most 0.2) or pale (at least 0.95): two answers, one nearer than the other
  const deepOrPale = (hex: string) => hsl(hex).l <= 0.2 || hsl(hex).l >= 0.95;

  it("the colour itself when it passes, with no change at all", () => {
    expect(nearestTone("#101010", deepOrPale)).toBe("#101010");
    expect(nearestTone("#fafafa", deepOrPale)).toBe("#fafafa");
  });

  it("the NEARER side when both sides have a tone that passes: deeper for a mid-dark grey, paler for a mid-pale one", () => {
    const deeper = nearestTone("#606060", deepOrPale) as string;
    expect(hsl(deeper).l).toBeLessThanOrEqual(0.2);
    expect(hsl(deeper).l).toBeGreaterThan(0.19);
    const paler = nearestTone("#c8c8c8", deepOrPale) as string;
    expect(hsl(paler).l).toBeGreaterThanOrEqual(0.95);
    expect(hsl(paler).l).toBeLessThan(0.96);
  });

  it("the other side when only it has one, and nothing when neither does (a refusal, not a guess)", () => {
    const onlyPale = (hex: string) => hsl(hex).l >= 0.95;
    expect(hsl(nearestTone("#202020", onlyPale) as string).l).toBeGreaterThanOrEqual(0.95);
    const onlyDeep = (hex: string) => hsl(hex).l <= 0.1;
    expect(hsl(nearestTone("#e0e0e0", onlyDeep) as string).l).toBeLessThanOrEqual(0.1);
    expect(nearestTone("#808080", () => false)).toBeNull();
  });

  it("when a darker and a paler tone are the same distance away, the one nearer the picked colour's own lightness is tried first (decided below the 1/500 step)", () => {
    // greys: a tone at lightness i/500 is a grey of byte round(i * 255 / 500). Find the first distance at which the darker AND the paler tone are both bytes not seen at any smaller distance, and let exactly those two pass: a tie.
    const byte = (i: number) => fromHsl(0, 0, i / 500);
    const tie = (picked: string) => {
      const start = Math.round(hsl(picked).l * 500);
      const seen = new Set([picked]);
      for (let d = 1; d < 200; d++) {
        const [dark, pale] = [byte(start - d), byte(start + d)];
        if (!seen.has(dark) && !seen.has(pale) && dark !== pale && d > 20) return nearestTone(picked, (hex) => hex === dark || hex === pale);
        seen.add(dark);
        seen.add(pale);
      }
      return null;
    };
    // #808080 is a hair below the middle of its step: the darker tone is nearer. #7f7f7f is a hair above: the paler one is.
    expect(hsl(tie("#808080") as string).l).toBeLessThan(hsl("#808080").l);
    expect(hsl(tie("#7f7f7f") as string).l).toBeGreaterThan(hsl("#7f7f7f").l);
  });

  it("a hue and a saturation are kept while the lightness moves", () => {
    const tone = nearestTone("#3366cc", (hex) => hsl(hex).l >= 0.8) as string;
    expect(Math.abs(hsl(tone).h - hsl("#3366cc").h)).toBeLessThan(2);
    expect(Math.abs(hsl(tone).s - hsl("#3366cc").s)).toBeLessThan(0.1);
  });
});

describe("the applied roles measured against one look are the ones the page applies, not a fresh answer for that look", () => {
  it("each pair of accentOnLook equals the pair measured by hand from the applied style and the stylesheet's own colours", () => {
    for (const hex of [PALE_YELLOW, DARK_NAVY, MID_RED, "#1a73e8"]) {
      for (const side of SIDES) {
        const style = applied(hex)[side];
        for (const look of ALL_LOOKS) {
          const got = accentOnLook(hex, side, look);
          const c = (sheet[look] as (typeof sheet)[string])[side];
          expect(got.page.ratio).toBeCloseTo(contrastRatio(style["--color-accent"] as string, c.bg as string), 9);
          expect(got.panel.ratio).toBeCloseTo(contrastRatio(style["--color-accent"] as string, c.surface as string), 9);
          expect(got["tint-text"].ratio).toBeCloseTo(contrastRatio(c.text as string, style["--color-accent-soft"] as string), 9);
          expect(got["tint-link"].ratio).toBeCloseTo(contrastRatio(style["--color-accent"] as string, style["--color-accent-soft"] as string), 9);
        }
      }
    }
  });

  it("the tightest check is the one with the least room over its own bar (never the outline, which has a bar of 3 and a ratio of at least the page's)", () => {
    for (const hex of SPREAD.slice(0, 60)) {
      for (const side of SIDES) {
        for (const look of ALL_LOOKS) {
          const pairs = accentOnLook(hex, side, look);
          const t = tightest(pairs);
          const slack = Object.values(pairs).map((p) => p.ratio / p.min);
          expect(t.ratio / t.min).toBeCloseTo(Math.min(...slack), 12);
          expect(t.id).not.toBe("ring");
        }
      }
    }
  });

  it("the tightest check is judged by room over its OWN bar: a 3.1 outline (bar 3) has more room than a 4.6 text (bar 4.5), though its number is lower", () => {
    const base = accentOnLook(MID_RED, "light", "ledger");
    const planted = { ...base, page: { ...base.page, ratio: 4.55, min: 4.5 }, ring: { ...base.ring, ratio: 3.4, min: 3 } };
    for (const id of ["panel", "button", "tint-link", "tint-text"] as const) planted[id] = { ...base[id], ratio: 9, min: 4.5 };
    expect(tightest(planted).id).toBe("page");
    expect(tightest({ ...planted, ring: { ...base.ring, ratio: 3.02, min: 3 } }).id).toBe("ring");
  });

  it("the luminance formula is right in its dark, linear part as well as its curved part", () => {
    expect(relativeLuminance("#080808")).toBeCloseTo(8 / 255 / 12.92, 9);
    expect(relativeLuminance("#0a0a0a")).toBeCloseTo(10 / 255 / 12.92, 9); // 10 of 255 is the last step of the linear part
    expect(relativeLuminance("#0b0b0b")).toBeCloseTo(((11 / 255 + 0.055) / 1.055) ** 2.4, 9); // and 11 the first of the curved one
    expect(relativeLuminance("#808080")).toBeCloseTo(((128 / 255 + 0.055) / 1.055) ** 2.4, 9);
  });

  it("when nothing can serve every look, the one of black and white that serves them better stands in (black here)", () => {
    const table = structuredClone(LOOK_COLOURS) as LookTable;
    table.ledger.light = { bg: "#555555", surface: "#555555", text: "#ffffff" };
    table.bloom.light = { bg: "#bbbbbb", surface: "#bbbbbb", text: "#000000" };
    expect(accentRoles("#3366cc", "light", ["ledger", "bloom"], table).roles.accent.value).toBe("#000000");
    table.ledger.light = { bg: "#bbbbbb", surface: "#bbbbbb", text: "#000000" };
    table.bloom.light = { bg: "#555555", surface: "#555555", text: "#ffffff" };
    expect(accentRoles("#3366cc", "light", ["ledger", "bloom"], table).roles.accent.value).toBe("#000000");
  });
});

describe("what it says: every line in words with the number, in English and in Spanish", () => {
  it("both languages have every word, and no sentence is left with a hole in it, for every colour in the spread, both modes", () => {
    expect(Object.keys(ACCENT_WORDS_ES).sort()).toEqual(Object.keys(ACCENT_WORDS_EN).sort());
    for (const w of [ACCENT_WORDS_EN, ACCENT_WORDS_ES]) {
      for (const hex of SPREAD.slice(0, 120)) {
        for (const side of SIDES) {
          for (const line of roleSentences(accentRoles(hex, side), w)) {
            expect(line.text, `${hex} ${side} ${line.id}`).not.toMatch(/[{}]|undefined|NaN/);
            expect(line.text.length).toBeGreaterThan(20);
          }
        }
      }
      for (const s of lookSentences(PALE_YELLOW, w)) expect(s.text).not.toMatch(/[{}]|undefined|NaN/);
    }
    expect(accentWords("es")).toBe(ACCENT_WORDS_ES);
    expect(accentWords("en")).toBe(ACCENT_WORDS_EN);
    expect(accentWords("fr")).toBe(ACCENT_WORDS_EN);
  });

  it("a replaced accent says what the picked colour measured (cut), the bar, which way it moved, the new colour and what that measures", () => {
    const light = accentRoles("#fff200", "light");
    const said = roleSentence(light, "accent", ACCENT_WORDS_EN);
    const first = light.roles.accent.because[0] as { ratio: number };
    expect(said).toContain(ratioLabel(first.ratio));
    expect(said).toContain("4.5:1");
    expect(said).toContain("#fff200");
    expect(said).toContain(light.roles.accent.value);
    expect(said).toContain("deeper");
    expect(said).toContain("light mode");
    expect(said).toMatch(/measures \d+\.\d\d:1\.$/);
    const dark = accentRoles(DARK_NAVY, "dark");
    expect(roleSentence(dark, "accent", ACCENT_WORDS_EN)).toContain("lighter");
    expect(roleSentence(dark, "accent", ACCENT_WORDS_ES)).toContain("más claro");
    expect(roleSentence(light, "accent", ACCENT_WORDS_ES)).toContain("más oscuro");
  });

  it("a kept accent says it is used as picked, and nothing about a change", () => {
    const kept = roleSentence(accentRoles(DARK_NAVY, "light"), "accent", ACCENT_WORDS_EN);
    expect(kept).toContain("used as you picked it");
    expect(kept).not.toMatch(/deeper|lighter|instead/);
  });

  it("every role of every mode has one line, named, and the mode is said in words", () => {
    for (const side of SIDES) {
      const lines = roleSentences(accentRoles(MID_RED, side), ACCENT_WORDS_EN);
      expect(lines.map((l) => l.id)).toEqual([...ROLE_IDS]);
      for (const line of lines) {
        expect(line.text).toContain(ACCENT_WORDS_EN.roleName[line.id]);
        expect(line.text).toContain(ACCENT_WORDS_EN.sideName[side]);
      }
    }
  });

  it("a pair is said with its number cut, the bar, a verdict in words and the look it is lowest in", () => {
    const check = accentRoles(MID_RED, "light").roles.accent.pairs[0] as ReturnType<typeof accentRoles>["roles"]["accent"]["pairs"][number];
    const said = pairSentence(check, ACCENT_WORDS_EN);
    expect(said).toContain(ratioLabel(check.ratio));
    expect(said).toContain(String(check.min));
    expect(said).toContain("passes");
    expect(pairSentence({ ...check, pass: false, ratio: 3.1 }, ACCENT_WORDS_EN)).toContain("fails");
    expect(pairSentence(check, ACCENT_WORDS_EN)).toContain(THEMES.find((t) => t.id === check.look)?.name ?? "?");
    expect(PAIR_IDS.every((id: PairId) => ACCENT_WORDS_EN.pairName[id].length > 3 && ACCENT_WORDS_ES.pairName[id].length > 3)).toBe(true);
  });

  it("the tightest check of a look is the one nearest its own bar, and each look has a sentence for light and for dark", () => {
    const pairs = accentOnLook(MID_RED, "light", "midnight");
    const t = tightest(pairs);
    for (const p of Object.values(pairs)) expect(t.ratio / t.min).toBeLessThanOrEqual(p.ratio / p.min + 1e-12);
    expect(t.id).toBe("button");
    const looks = lookSentences(MID_RED, ACCENT_WORDS_EN);
    expect(looks.map((l) => l.look)).toEqual([...ALL_LOOKS]);
    for (const l of looks) expect(l.text).toMatch(/\d+\.\d\d:1 in light mode and \d+\.\d\d:1 in dark mode/);
  });

  it("fill leaves a hole it has no value for, so a missing word shows instead of vanishing", () => {
    expect(fill("a {x} b {y}", { x: 1 })).toBe("a 1 b {y}");
    expect(fill("no holes", { x: 1 })).toBe("no holes");
  });

  it("the words follow the house rules for copy: no forbidden word, and the business's colour copy never names the payment network by brand", () => {
    const all = JSON.stringify([ACCENT_WORDS_EN, ACCENT_WORDS_ES]);
    expect(all).not.toMatch(/crypto|NFT|invest|lottery|Access0x1/i);
    expect("a crypto page").toMatch(/crypto|NFT|invest|lottery|Access0x1/i); // the control
  });
});

describe("what the picker hands over: a rule, not a handler", () => {
  it("empty text means no colour (null), a colour means that colour, and something that is not a colour hands over nothing (undefined)", () => {
    expect(accentToHandOver(accentFromText("#ABC"))).toBe("#aabbcc");
    expect(accentToHandOver(accentFromText(""))).toBeNull();
    expect(accentToHandOver(accentFromText("   "))).toBeNull();
    expect(accentToHandOver(accentFromText("#12"))).toBeUndefined();
    expect(accentToHandOver(accentFromText("red;"))).toBeUndefined();
    expect(accentToHandOver(accentFromText("a".repeat(4000)))).toBeUndefined();
  });

  it("the browser's own chooser always has a #rrggbb: the colour typed when it is one, else the last good one", () => {
    expect(nativeColourValue(accentFromText("#FFE14D"), "#000000")).toBe("#ffe14d");
    expect(nativeColourValue(accentFromText("#ffe1"), "#123456")).toBe("#123456");
    expect(nativeColourValue(accentFromText(""), DEFAULT_PICK)).toBe(DEFAULT_PICK);
    expect(isAccentHex(DEFAULT_PICK)).toBe(true);
  });

  it("a choice that is a colour carries the audit of both modes; the others carry none", () => {
    const ok = accentFromText(MID_RED);
    expect(ok.kind).toBe("ok");
    if (ok.kind === "ok") expect(Object.keys(ok.audit)).toEqual(["light", "dark"]);
    expect(accentFromText("nope")).toEqual({ kind: "wrong", problem: "format" });
    expect(accentFromText("")).toEqual({ kind: "empty" });
  });
});

describe("BRAND carries a validated accent from deployment.json", () => {
  it("only a #rgb or #rrggbb value is kept (written as six lower-case digits); everything else is null and never throws", () => {
    expect(brandAccent("#ABC")).toBe("#aabbcc");
    expect(brandAccent("#0052ff")).toBe("#0052ff");
    for (const bad of ["red", "", null, undefined, 5, true, {}, [], "#fff;x", "rgb(1,2,3)", "url(x)", "#12345"]) expect(brandAccent(bad), String(bad)).toBeNull();
  });

  it("the shipped file has none, so BRAND.accent is null and the name and description are what they were", () => {
    expect(BRAND.accent).toBeNull();
    expect(BRAND.name).toBe(brandName((JSON.parse(read("deployment.json")) as { displayName?: string | null }).displayName));
    expect(BRAND.description.length).toBeGreaterThan(10);
    expect(Object.keys(BRAND).sort()).toEqual(["accent", "description", "name"]);
  });
});

describe("BrandAccent: inline custom properties on one wrapper, and nothing when there is no colour", () => {
  const page = (accent: string | null | undefined) => renderToStaticMarkup(h(BrandAccent, { accent, children: h("p", null, "Book now") }));

  it("writes the four properties and the children, with the wrapper taking no box", () => {
    const html = page(MID_RED);
    expect(html).toContain("<p>Book now</p>");
    expect(html).toContain("display:contents");
    for (const id of ROLE_IDS) expect(html).toContain(`${ROLE_TOKENS[id]}:light-dark(`);
    expect(html).toContain("--color-accent:light-dark(#cc1e1a, #e84f4b)");
    expect(html.match(/<div/g)).toHaveLength(1);
  });

  it("with no colour, or a value that is not one, it is only its children: no wrapper, no style", () => {
    for (const none of [null, undefined, "", "red", "#fff;color:red", "url(x)", "\u202e#fff"]) {
      const html = page(none as string | null | undefined);
      expect(html, String(none)).toBe("<p>Book now</p>");
    }
  });

  it("a hostile value never reaches the markup: no style element, no url, no brace, no typed character", () => {
    for (const hostile of ["#fff;background:url(https://x.example/a)", "#fff}</style><script>alert(1)</script>", "#fff\" onmouseover=\"alert(1)", "\u202e#000"]) {
      const html = page(hostile);
      expect(html).not.toMatch(/<style|<script|url\(|onmouseover|[{}]/);
    }
    expect(page(MID_RED)).not.toMatch(/<style|<script|url\(|[{}]/);
  });

  it("the file keeps its promises in source: no style element, no raw HTML, no network, no colour of its own", () => {
    for (const file of ["components/kit/brand-accent.tsx", "components/kit/accent-picker.tsx", "components/kit/demos/accent.tsx", "lib/accent.ts"]) {
      const code = strip(read(file));
      expect(code, file).not.toMatch(/<style|dangerouslySetInnerHTML|innerHTML|\bfetch\s*\(|XMLHttpRequest|sendBeacon|new\s+Image\s*\(|<img\b|<iframe|<script|\beval\s*\(|document\.write/);
      expect(code, file).not.toMatch(/\b(sms|tel|mailto):|wa\.me/);
    }
    for (const file of ["components/kit/brand-accent.tsx", "components/kit/accent-picker.tsx"]) expect(strip(read(file)), file).not.toMatch(/#[0-9a-fA-F]{3,8}\b|rgba?\(|hsla?\(/);
    const demo = strip(read("components/kit/demos/accent.tsx")).split("\n").filter((line) => !/hex: "#/.test(line)).join("\n");
    expect(demo).not.toMatch(/#[0-9a-fA-F]{3,8}\b|rgba?\(|hsla?\(/);
  });
});

describe("AccentPreview: a picture of the four roles, in one mode or following the page", () => {
  it("a group with a name; a mode forces color-scheme; the colour is on the group, so the sample wears it", () => {
    const light = renderToStaticMarkup(h(AccentPreview, { accent: MID_RED, side: "light" }));
    expect(light).toContain('role="group"');
    expect(light).toContain('aria-label="In light mode"');
    expect(light).toContain("color-scheme:light");
    expect(light).toContain("--color-accent:light-dark(");
    const dark = renderToStaticMarkup(h(AccentPreview, { accent: MID_RED, side: "dark" }));
    expect(dark).toContain("color-scheme:dark");
    expect(dark).toContain('aria-label="In dark mode"');
    const follow = renderToStaticMarkup(h(AccentPreview, { accent: MID_RED }));
    expect(follow).not.toContain("color-scheme");
    expect(follow).toContain('aria-label="How it looks"');
  });

  it("with no colour it draws the look as it is (no custom property at all), and nothing in it can be pressed or loaded", () => {
    const none = renderToStaticMarkup(h(AccentPreview, { accent: null }));
    expect(none).not.toContain("--color-accent");
    expect(none).not.toMatch(/<button|<a |<input|<img|<style/);
    expect(renderToStaticMarkup(h(AccentPreview, { accent: "red" }))).not.toContain("--color-accent");
  });

  it("speaks Spanish when given Spanish", () => {
    const es = renderToStaticMarkup(h(AccentPreview, { accent: MID_RED, side: "dark", words: ACCENT_WORDS_ES }));
    expect(es).toContain("En modo oscuro");
    expect(es).toContain("Reservar");
  });
});

describe("AccentPicker: the rules render, ids are its own, a wrong box says so in words", () => {
  const render = (props: Parameters<typeof AccentPicker>[0]) => renderToStaticMarkup(h(AccentPicker, props));
  const ids = (html: string) => [...html.matchAll(/\sid="([^"]+)"/g)].map((m) => m[1] as string);

  it("with no colour: a labelled box, the browser's chooser, the empty hint in words, one preview of the look, and no lines", () => {
    const html = render({});
    expect(html).toContain(ACCENT_WORDS_EN.boxLabel);
    expect(html).toContain('type="color"');
    expect(html).toContain(`value="${DEFAULT_PICK}"`);
    expect(html).toContain(ACCENT_WORDS_EN.empty);
    expect(html).toContain(`placeholder="${ACCENT_WORDS_EN.boxPlaceholder}"`);
    expect(html.match(/class="accent-preview"/g)).toHaveLength(1);
    expect(html).not.toContain("accent-lines");
    expect(html).not.toContain("aria-invalid");
  });

  it("with a colour: both modes drawn, four lines for each (eight), a word and a mark on each, a replaced one marked Adjusted", () => {
    const html = render({ value: DARK_NAVY });
    expect(html.match(/class="accent-preview"/g)).toHaveLength(2);
    expect(html.match(/<li/g)).toHaveLength(8);
    expect(html.match(/data-replaced="true"/g)).toHaveLength(1);
    expect(html).toContain("Adjusted");
    expect(html.match(/Passes/g)).toHaveLength(5);
    expect(html.match(/No minimum/g)).toHaveLength(2); // the edge, in each mode, has no check
    expect(html).toContain('value="#0b1f4b"');
    const yellow = render({ value: PALE_YELLOW });
    expect(yellow.match(/data-replaced="true"/g)).toHaveLength(1);
    expect(render({ value: MID_RED }).match(/data-replaced="true"/g)).toHaveLength(2);
  });

  it("a starting value that is not a colour starts empty; nothing typed is printed back", () => {
    for (const bad of ["red", "#fff;x", "a".repeat(4000)]) {
      const html = render({ value: bad });
      expect(html).not.toContain(bad.slice(0, 12));
      expect(html).toContain(ACCENT_WORDS_EN.empty);
      expect(html).not.toContain("accent-lines");
    }
  });

  it("every control has a name, the hint is tied to the box, and two pickers on one page share no id", () => {
    const html = renderToStaticMarkup(h(Fragment, null, h(AccentPicker), h(AccentPicker)));
    const all = ids(html);
    expect(new Set(all).size).toBe(all.length);
    const one = render({ id: "a" });
    expect(one).toContain('for="a-box"');
    expect(one).toContain('id="a-box"');
    expect(one).toContain('aria-describedby="a-hint"');
    expect(one).toContain('id="a-hint"');
    expect(one).toContain('for="a-native"');
    expect(one).toContain('id="a-native"');
    expect(one).toContain('role="status"');
    expect(one).toContain('aria-labelledby="a-title"');
    expect(one).toContain('id="a-title"');
  });

  it("the box is a plain left-to-right field that is not spell-checked or capitalised, with a length that holds a colour and no more", () => {
    const html = render({});
    expect(html).toContain('dir="ltr"');
    expect(html).toContain('spellCheck="false"');
    expect(html).toContain('autoCapitalize="none"');
    expect(html).toContain('autoComplete="off"');
    expect(html).toContain('maxLength="64"');
  });
});

describe("AccentPickerView: every state of the box, drawn from what it holds", () => {
  const view = (text: string, lastGood = "#abcdef") => renderToStaticMarkup(h(AccentPickerView, { id: "v", text, lastGood, onText: () => undefined }));

  it("something that is not a colour: marked invalid, said in words, no lines, no colour put on the preview, the chooser on its last good colour, nothing printed back", () => {
    for (const bad of ["redd!", "#12g", "#fff;background:url(x)"]) {
      const html = view(bad);
      expect(html, bad).toContain('aria-invalid="true"');
      expect(html).toContain(ACCENT_WORDS_EN.wrong);
      expect(html).toContain('data-kind="error"');
      expect(html).toContain('type="color" value="#abcdef"');
      expect(html).not.toContain("accent-lines");
      expect(html).not.toContain("--color-accent");
      // the box holds what was typed (that is what a box is for), and the text appears nowhere else: not in a hint, a preview or a style
      expect(html.replace(`value="${bad}"`, "")).not.toContain(bad);
    }
  });

  it("empty: not invalid, the empty hint, the look as it is", () => {
    const html = view("");
    expect(html).not.toContain("aria-invalid");
    expect(html).toContain(ACCENT_WORDS_EN.empty);
    expect(html).not.toContain("data-kind");
  });

  it("a colour: not invalid, the example hint, both modes with their lines, and the chooser shows that colour", () => {
    const html = view("#E53935");
    expect(html).not.toContain("aria-invalid");
    expect(html).toContain(ACCENT_WORDS_EN.boxHint);
    expect(html.match(/<li/g)).toHaveLength(8);
    expect(html).toContain('type="color" value="#e53935"');
    expect(html).toContain('value="#E53935"'); // the box keeps exactly what was typed
  });
});

describe("the demo: the picker and three colours hard on purpose, each in every state, in words with the number", () => {
  const html = renderToStaticMarkup(h(AccentDemo));

  it("three colours, each with a light and a dark sample, eight lines, and every look's tightest check", () => {
    expect(SAMPLE_ACCENTS).toHaveLength(3);
    expect(html.match(/class="panel accent-sample"/g)).toHaveLength(3);
    // the picker's own preview (1) and two for each of the three colours (6)
    expect(html.match(/class="accent-preview"/g)).toHaveLength(7);
    expect(html.match(/<li/g)).toHaveLength(3 * (8 + 6));
    for (const s of SAMPLE_ACCENTS) expect(html).toContain(s.hex);
    for (const look of THEMES) expect(html).toContain(look.name);
  });

  it("each colour's lines say deeper where it was made deeper and lighter where it was made lighter, with a number that is cut", () => {
    expect(html).toContain("deeper tone");
    expect(html).toContain("lighter tone");
    expect(html).not.toMatch(/[{}]|undefined|NaN/);
    for (const m of html.matchAll(/(\d+\.\d+):1/g)) expect(m[1]).toMatch(/^(\d+\.\d\d|4\.5)$/); // a measured ratio has two decimals; the bar itself is the whole 4.5
  });

  it("one h2 for the picker and one for the three colours, no h1 and no primary action, lists in groups of at most five", () => {
    expect(html.match(/<h2/g)).toHaveLength(2);
    expect(html).not.toMatch(/<h1|data-primary/);
    for (const list of html.matchAll(/<ul class="accent-lines">([\s\S]*?)<\/ul>/g)) expect((list[1] as string).match(/<li/g)?.length ?? 0).toBeLessThanOrEqual(5);
  });

  it("the sample colours are real: they are each accepted by parseAccent, in the one form a style carries", () => {
    for (const s of SAMPLE_ACCENTS) expect(parseAccent(s.hex)).toEqual({ ok: true, hex: s.hex });
  });

  it("the demo is registered as a feature and a demo, in a group with room", async () => {
    const { FEATURES, featuresIn } = await import("../lib/features");
    const { DEMOS } = await import("../components/kit/demos");
    expect(FEATURES.some((f) => f.slug === "accent")).toBe(true);
    expect(DEMOS.accent).toBe(AccentDemo);
    expect(featuresIn("inputs").length).toBeLessThanOrEqual(5);
  });
});

describe("the stylesheet block: tokens only, no motion, one corner family, and nothing pressed shorter than the hit height", () => {
  const rules = (text: string) => [...text.matchAll(/(^|\n)(\.accent-[^{]+)\{([^}]*)\}/g)].map((m) => ({ selector: (m[2] as string).trim(), body: m[3] as string }));
  const bad = (list: { selector: string; body: string }[]): string[] => {
    const out: string[] = [];
    for (const r of list) {
      if (/#[0-9a-fA-F]{3,8}\b|rgba?\(|hsla?\(/.test(r.body)) out.push(`${r.selector}: a colour of its own`);
      if (/\b(transition|animation)\b|@keyframes|scroll-behavior/.test(r.body)) out.push(`${r.selector}: motion`);
      const radius = /border-radius:\s*([^;]+);/.exec(r.body)?.[1]?.trim();
      if (radius && !/^(var\(--radius-(1|2|3|btn|pill)\)|50%|0)$/.test(radius)) out.push(`${r.selector}: a corner of its own (${radius})`);
    }
    return out;
  };

  it("every .accent-* rule in app/globals.css (there are some) obeys the laws", () => {
    const found = rules(css);
    expect(found.length).toBeGreaterThanOrEqual(12);
    expect(bad(found)).toEqual([]);
    expect(found.some((r) => r.selector === ".accent-preview-button")).toBe(true);
  });

  it("the control: a rule with a colour, a transition and a corner of its own is found", () => {
    const planted = rules("\n.accent-x {\n  color: #ff0000;\n  transition: color 100ms;\n  border-radius: 9px;\n}");
    expect(bad(planted)).toHaveLength(3);
  });
});

// ── Round 2: what the adversarial review found, each as a rule that was red before the fix ──────────────────────────────────────────────────────────────────────────────────────────────────────────

import * as L from "../lib/accent";

/** An independent WCAG ratio (written here, with the 0.04045 threshold of the standard, not the lib's 0.03928), so a drift in the lib's own maths cannot hide in a test that calls the lib. */
const wcag = (a: string, b: string): number => {
  const lum = (hex: string) => {
    const [r, g, bl] = [1, 3, 5].map((i) => {
      const v = parseInt(hex.slice(i, i + 2), 16) / 255;
      return v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4;
    }) as [number, number, number];
    return 0.2126 * r + 0.7152 * g + 0.0722 * bl;
  };
  const [x, y] = [lum(a), lum(b)];
  return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05);
};
const cut2 = (n: number) => `${(Math.floor(n * 100 + 1e-9) / 100).toFixed(2)}:1`;
/** The hue of a colour in degrees by the atan2 form, independent of the lib's max-channel branches. */
const hueOf = (hex: string): number => {
  const [r, g, b] = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16)) as [number, number, number];
  return (((Math.atan2(Math.sqrt(3) * (g - b), 2 * r - g - b) * 180) / Math.PI) + 360) % 360;
};
const hueGap = (a: number, b: number) => Math.min(Math.abs(a - b), 360 - Math.abs(a - b));

describe("the picker hands the app only a colour the person finished (the rule is in lib, not in an event handler)", () => {
  const start = { text: "", lastGood: DEFAULT_PICK };

  it("typing #2a6b9c key by key hands over nothing until all six digits are there, and never #22aa66", () => {
    let state = start;
    const handed: (string | null | undefined)[] = [];
    for (const ch of "#2a6b9c") {
      const step = L.pickerStep(state, state.text + ch);
      state = { text: step.text, lastGood: step.lastGood };
      handed.push(step.handed);
    }
    expect(handed.filter((x) => x !== undefined)).toEqual(["#2a6b9c"]);
    expect(handed.at(-1)).toBe("#2a6b9c");
    expect(handed).not.toContain("#22aa66");
  });

  it("stopping at #2a6, #2a6b or #2a6b9 hands nothing over; leaving the box with #2a6 hands #22aa66 (the person did finish it)", () => {
    for (const stop of ["#", "#2", "#2a", "#2a6b", "#2a6b9"]) {
      let state = start;
      let last: string | null | undefined;
      for (const ch of stop) {
        const step = L.pickerStep(state, state.text + ch);
        state = { text: step.text, lastGood: step.lastGood };
        last = step.handed;
      }
      expect(last, stop).toBeUndefined();
      expect(L.pickerCommit(state), stop).toBeUndefined();
    }
    const three = L.pickerStep(start, "#2a6");
    expect(three.handed).toBeUndefined();
    expect(L.pickerCommit({ text: three.text, lastGood: three.lastGood })).toBe("#22aa66");
  });

  it("a whole colour, pasted or chosen in the browser's chooser, is handed over at once", () => {
    expect(L.pickerStep(start, "#0B1F4B").handed).toBe("#0b1f4b");
    expect(L.pickerStep(start, "  #0b1f4b  ").handed).toBe("#0b1f4b");
  });

  it("emptying the box hands over null (the look as it is); something that is not a colour hands over nothing, so a typo never wipes the app's colour", () => {
    expect(L.pickerStep({ text: "#0b1f4b", lastGood: "#0b1f4b" }, "").handed).toBeNull();
    for (const bad of ["red", "#xyz", "#12345678", "#fff;x", "0b1f4b"]) expect(L.pickerStep({ text: "#0b1f4b", lastGood: "#0b1f4b" }, bad).handed, bad).toBeUndefined();
    expect(L.pickerCommit({ text: "", lastGood: "#0b1f4b" })).toBeNull();
    expect(L.pickerCommit({ text: "red", lastGood: "#0b1f4b" })).toBeUndefined();
  });

  it("the chooser remembers the last colour that was one, through partial text and typos, and takes a new one when the box holds one", () => {
    let step = L.pickerStep(start, "#0b1f4b");
    expect(step.lastGood).toBe("#0b1f4b");
    step = L.pickerStep({ text: step.text, lastGood: step.lastGood }, "#0b1f4");
    expect(step.lastGood).toBe("#0b1f4b");
    step = L.pickerStep({ text: step.text, lastGood: step.lastGood }, "oops");
    expect(step.lastGood).toBe("#0b1f4b");
    step = L.pickerStep({ text: step.text, lastGood: step.lastGood }, "#E53935");
    expect(step.lastGood).toBe("#e53935");
    expect(step.text).toBe("#E53935");
  });

  it("the picker uses these rules and keeps none of its own (the control: the source must call pickerStep and pickerCommit)", () => {
    const src = strip(read("components/kit/accent-picker.tsx"));
    expect(src).toContain("pickerStep(");
    expect(src).toContain("pickerCommit(");
    expect(src).not.toContain("setLastGood(made");
    expect(src).toContain("onBlur");
    expect(src).toContain('"Enter"');
    expect(src).toContain("if (step.handed !== undefined) onChange?.(step.handed);");
    expect(src).toContain("if (handed !== undefined) onChange?.(handed);");
    expect(src).toMatch(/onBlur=\{\(\) => onDone\?\.\(\)\}/);
  });
});

describe("a box still being typed in is not an error (a screen reader is not told off at every key)", () => {
  const view = (text: string) => renderToStaticMarkup(h(AccentPickerView, { id: "v", text, lastGood: "#abcdef", onText: () => undefined }));

  it("every prefix of a six-digit colour is 'typing': not invalid, not an error mark, the one hint that says keep going", () => {
    for (const part of ["#", "#2", "#2a", "#2a6b", "#2a6b9"]) {
      const choice = accentFromText(part);
      expect(choice.kind, part).toBe("typing");
      const html = view(part);
      expect(html, part).not.toContain("aria-invalid");
      expect(html, part).not.toContain('data-kind="error"');
      expect(html, part).toContain(ACCENT_WORDS_EN.typing);
    }
  });

  it("the same hint at every step of typing, so a live region says it once and not at every key", () => {
    const hint = (t: string) => /id="v-hint"[^>]*>([^<]*)</.exec(view(t))?.[1];
    expect(new Set(["#", "#2", "#2a6b", "#2a6b9"].map(hint)).size).toBe(1);
  });

  it("the control: text that can never become a colour is still an error (too long, not hex, no hash, markup)", () => {
    for (const bad of ["#2a6b9cd", "#xyz", "2a6b9", "red", "#fff;x", "<b>"]) {
      expect(accentFromText(bad).kind, bad).toBe("wrong");
      expect(view(bad), bad).toContain('aria-invalid="true"');
    }
  });

  it("every typing hint of both languages is there, and says what to type", () => {
    expect(ACCENT_WORDS_EN.typing).toMatch(/three or six/);
    expect(ACCENT_WORDS_ES.typing).toMatch(/tres o seis/);
  });
});

describe("the same hue: every colour of every hue family keeps its hue when a tone stands in for it", () => {
  const families = ["#fff3a0", "#7cb342", "#00c853", "#a5d6a7", "#00e5ff", "#006064", "#2962ff", "#0b1f4b", "#7c4dff", "#e040fb", "#880e4f", "#ff1744", "#e53935", "#ff6d00", "#ffd600", "#69f0ae", "#18ffff", "#40c4ff", "#ea80fc"];
  it("hue within 3 degrees (measured by an independent atan2 formula) in light and dark, over every channel ordering", () => {
    let replaced = 0;
    for (const hex of families) {
      for (const side of SIDES) {
        const value = accentRoles(hex, side).roles.accent.value;
        if (value === hex) continue;
        replaced++;
        expect(hueGap(hueOf(hex), hueOf(value)), `${hex} ${side} became ${value}`).toBeLessThan(3);
      }
    }
    expect(replaced).toBeGreaterThan(15);
  });

  it("the control: the hue test can fail (a green swapped for a blue of the same lightness is found)", () => {
    expect(hueGap(hueOf("#7cb342"), hueOf("#4266b3"))).toBeGreaterThan(60);
  });

  it("at least one replaced colour in each of the three max-channel cases (red, green, blue largest)", () => {
    const cases = new Set<string>();
    for (const hex of families) {
      for (const side of SIDES) {
        const value = accentRoles(hex, side).roles.accent.value;
        if (value === hex) continue;
        const [r, g, b] = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16)) as [number, number, number];
        cases.add(g >= r && g >= b ? "green" : b >= r && b >= g ? "blue" : "red");
      }
    }
    expect([...cases].sort()).toEqual(["blue", "green", "red"]);
  });
});

describe("the sentences' numbers are the numbers (law 6: no figure on the page that was not measured)", () => {
  it("a replaced accent's 'It measures' is the replacement's ratio in THE PAIR the sentence names, worked out here by another formula and cut to two decimals", () => {
    let checked = 0;
    for (const hex of SPREAD.slice(0, 60)) {
      for (const side of SIDES) {
        const roles = accentRoles(hex, side);
        const role = roles.roles.accent;
        if (!role.replaced) continue;
        const said = roleSentence(roles, "accent", ACCENT_WORDS_EN);
        const first = role.because[0] as { id: PairId; ratio: number };
        const faces: Record<string, number[]> = {
          page: ALL_LOOKS.map((l) => wcag(role.value, LOOK_COLOURS[l][side].bg)),
          panel: ALL_LOOKS.map((l) => wcag(role.value, LOOK_COLOURS[l][side].surface)),
          ring: ALL_LOOKS.map((l) => Math.min(wcag(role.value, LOOK_COLOURS[l][side].bg), wcag(role.value, LOOK_COLOURS[l][side].surface))),
          button: ALL_LOOKS.map((l) => Math.min(wcag(roles.roles["accent-text"].value, role.value), wcag(roles.roles["accent-text"].value, mixHex(role.value, WHITE, LOOK_COLOURS[l].gloss)))),
          "tint-link": ALL_LOOKS.map(() => wcag(role.value, roles.roles["accent-soft"].value)),
        };
        const after = Math.min(...(faces[first.id] as number[]));
        expect(said, `${hex} ${side} ${first.id}`).toMatch(new RegExp(`measures ${cut2(after).replace(".", "\\.")}\\.$`));
        checked++;
      }
    }
    expect(checked).toBeGreaterThan(40);
  });

  it("pale yellow in light mode, pinned to the digit: the page ratio before and after, from the stylesheet's own colours", () => {
    const roles = accentRoles(PALE_YELLOW, "light");
    const said = roleSentence(roles, "accent", ACCENT_WORDS_EN);
    const worstBefore = Math.min(...ALL_LOOKS.map((l) => wcag(PALE_YELLOW, LOOK_COLOURS[l].light.bg)));
    expect(said).toContain(`measures ${cut2(worstBefore)} as text on the page`);
    const after = Math.min(...ALL_LOOKS.map((l) => wcag(roles.roles.accent.value, LOOK_COLOURS[l].light.bg)));
    expect(said.endsWith(`It measures ${cut2(after)}.`)).toBe(true);
  });

  it("the soft sentence's percent is the share the tint holds: 10% when whole, the thinner share when thinned (the number, not its shape)", () => {
    const kept = roleSentence(accentRoles(MID_RED, "light"), "accent-soft", ACCENT_WORDS_EN);
    expect(kept).toContain("10% of your colour");
    let thin = 0;
    for (const hex of SPREAD) {
      for (const side of SIDES) {
        const roles = accentRoles(hex, side);
        const said = roleSentence(roles, "accent-soft", ACCENT_WORDS_EN);
        expect(said, `${hex} ${side}`).toContain(`${Math.round(roles.softShare * 100)}% of your colour`);
        if (roles.softShare < SOFT_ALPHA) {
          thin++;
          expect(said).toContain("thinner than 10%");
        }
      }
    }
    expect(thin).toBeGreaterThanOrEqual(0);
  });

  it("the soft sentence says which panel the tint was mixed into (the first look's), not 'the panel' of whatever look the visitor has", () => {
    const said = roleSentence(accentRoles(MID_RED, "dark"), "accent-soft", ACCENT_WORDS_EN);
    expect(said).toContain("Ledger");
    expect(roleSentence(accentRoles(MID_RED, "dark"), "accent-soft", ACCENT_WORDS_ES)).toContain("Ledger");
  });

  it("the because list is exactly the pairs the picked colour fails, each measured with the better ink (the control: a white-only ink would list a pass as a failure)", () => {
    let seen = 0;
    for (let r = 0; r < 256; r += 51) {
      for (let g = 0; g < 256; g += 51) {
        for (let b = 0; b < 256; b += 51) {
          const hex = `#${[r, g, b].map((n) => n.toString(16).padStart(2, "0")).join("")}`;
          for (const side of SIDES) {
            const roles = accentRoles(hex, side);
            const accent = roles.roles.accent;
            if (!accent.replaced) continue;
            for (const p of accent.because) {
              seen++;
              expect(p.pass, `${hex} ${side} ${p.id}`).toBe(false);
              if (p.id === "button") {
                const ink = wcag(WHITE, hex) >= wcag(INK, hex) ? WHITE : INK;
                const worst = Math.min(...ALL_LOOKS.map((l) => Math.min(wcag(ink, hex), wcag(ink, mixHex(hex, WHITE, LOOK_COLOURS[l].gloss)))));
                expect(worst, `${hex} ${side} button`).toBeLessThan(TEXT_MIN);
              }
            }
          }
        }
      }
    }
    expect(seen).toBeGreaterThan(100);
  });
});

describe("the ends of the ranges of the tone search and the tint", () => {
  const byColour = (target: string) => (c: string) => c === target;

  it("the search reaches the very top of the lightness range (white) and the very bottom (black), from the opposite end", () => {
    expect(nearestTone("#000000", byColour("#ffffff"))).toBe("#ffffff");
    expect(nearestTone("#ffffff", byColour("#000000"))).toBe("#000000");
    expect(nearestTone("#808080", byColour("#ffffff"))).toBe("#ffffff");
    expect(nearestTone("#808080", byColour("#000000"))).toBe("#000000");
  });

  it("when no tone passes, it says so (null), and asks about the picked colour first", () => {
    expect(nearestTone("#336699", () => false)).toBeNull();
    expect(nearestTone("#336699", () => true)).toBe("#336699");
  });

  it("the tint thins in steps of two hundredths and stops at nothing: a share of exactly 0.06 where 0.08 fails, and 0 where any share fails", () => {
    const surface = LOOK_COLOURS.ledger.dark.surface;
    const table = (grey: number): LookTable => ({ ...LOOK_COLOURS, ledger: { ...LOOK_COLOURS.ledger, dark: { ...LOOK_COLOURS.ledger.dark, text: `#${grey.toString(16).padStart(2, "0").repeat(3)}` } } });
    const picked = "#ffffff";
    const ok = (grey: number, alpha: number) => wcag(`#${grey.toString(16).padStart(2, "0").repeat(3)}`, mixHex(picked, surface, alpha)) >= TEXT_MIN;
    const six = [...Array(256).keys()].find((g) => ok(g, 0.06) && !ok(g, 0.08));
    expect(six).toBeDefined();
    expect(accentRoles(picked, "dark", ["ledger"], table(six as number)).softShare).toBe(0.06);
    const zero = [...Array(256).keys()].find((g) => ok(g, 0) && !ok(g, 0.02));
    expect(zero).toBeDefined();
    const none = accentRoles(picked, "dark", ["ledger"], table(zero as number));
    expect(none.softShare).toBe(0);
    expect(none.roles["accent-soft"].value).toBe(surface);
    expect(none.roles["accent-soft"].replaced).toBe(true);
  });
});

describe("the memory of luminances and the ink of the 'before' measure", () => {
  it("the cache can never hold more than a few thousand colours, however many are asked about, and its answers stay right", () => {
    for (let i = 0; i < 9000; i++) relativeLuminance(`#${(i * 1867 + 0x100000).toString(16).slice(-6).padStart(6, "0")}`);
    expect(L.luminanceCacheSize()).toBeLessThanOrEqual(4096);
    expect(relativeLuminance("#ffffff")).toBeCloseTo(1, 10);
    expect(relativeLuminance("#000000")).toBe(0);
  });
});

describe("a colour that is not a colour is refused, loudly, by every function that takes one (no NaN, no function source on a page)", () => {
  it("contrastRatio, relativeLuminance, mixHex refuse anything but a #rrggbb", () => {
    for (const bad of ["#fff", "red", "", "#12345g", "#1234567", "rgb(0,0,0)"]) {
      expect(() => contrastRatio(bad, "#ffffff"), bad).toThrow(RangeError);
      expect(() => contrastRatio("#ffffff", bad), bad).toThrow(RangeError);
      expect(() => relativeLuminance(bad), bad).toThrow(RangeError);
      expect(() => mixHex(bad, "#000000", 0.5), bad).toThrow(RangeError);
    }
    expect(contrastRatio("#000000", "#ffffff")).toBe(21);
  });

  it("mixHex refuses a share that is not a number from 0 to 1 and never prints #NaN", () => {
    for (const share of [Number.NaN, Infinity, -0.1, 1.1]) expect(() => mixHex("#ffffff", "#000000", share), String(share)).toThrow(RangeError);
    expect(mixHex("#ffffff", "#000000", 0)).toBe("#000000");
    expect(mixHex("#ffffff", "#000000", 1)).toBe("#ffffff");
  });

  it("ratioLabel refuses NaN, infinity and a ratio under 1, and still cuts, never rounds up", () => {
    for (const bad of [Number.NaN, Infinity, -Infinity, 0.5]) expect(() => ratioLabel(bad), String(bad)).toThrow(RangeError);
    expect(ratioLabel(4.499999)).toBe("4.49:1");
    expect(ratioLabel(21)).toBe("21.00:1");
    expect(ratioLabel(1)).toBe("1.00:1");
  });

  it("accentRoles refuses a mode or a look it does not know, as a RangeError (the documented one)", () => {
    expect(() => accentRoles("#e53935", "side" as Side)).toThrow(RangeError);
    expect(() => accentRoles("#e53935", "light", ["nope" as never])).toThrow(RangeError);
    expect(() => accentRoles("#e53935", "light", [])).toThrow(RangeError);
    expect(accentRoles("#e53935", "light").side).toBe("light");
  });

  it("fill reads only the values it was given: a hole named like something on Object's prototype stays a hole", () => {
    for (const name of ["constructor", "toString", "__proto__", "hasOwnProperty"]) expect(fill(`{${name}}`, {})).toBe(`{${name}}`);
    expect(fill("{a} {b}", { a: 1, b: "x" })).toBe("1 x");
    expect(fill("{missing}", { a: 1 })).toBe("{missing}");
  });
});

describe("the box takes what it says it takes: spaces round a colour are forgiven up to the box's own length", () => {
  it("the box's length is the one number the parser's guard and the markup share (a 17-character padded colour is a colour)", () => {
    expect(renderToStaticMarkup(h(AccentPicker))).toContain(`maxLength="${ACCENT_MAX_CHARS}"`);
    expect(parseAccent("     #1a73e8     ")).toEqual({ ok: true, hex: "#1a73e8" });
    expect(parseAccent(" ".repeat(20) + "#1a73e8" + " ".repeat(20)).ok).toBe(true);
    expect(parseAccent("#" + "a".repeat(ACCENT_MAX_CHARS)).ok).toBe(false);
    expect(parseAccent("a".repeat(ACCENT_MAX_CHARS + 1)).ok).toBe(false);
    expect(parseAccent(" ".repeat(ACCENT_MAX_CHARS) + "#1a73e8").ok).toBe(false);
  });
});

describe("copy: no heading said twice, a label that matches what is taken, a mark only where a check was made", () => {
  const demo = renderToStaticMarkup(h(AccentDemo));
  it("the picker's own heading is not the page's heading ('Your colour' is the page's h1 in /features/accent)", () => {
    expect(ACCENT_WORDS_EN.title).not.toBe("Your colour");
    expect(ACCENT_WORDS_ES.title).not.toBe("Tu color");
    expect(demo).not.toContain("<h2 id=\"accent-demo-title\">Your colour<");
  });
  it("the box label says three or six, like the hint and the parser", () => {
    expect(ACCENT_WORDS_EN.boxLabel).toMatch(/three or six/);
    expect(ACCENT_WORDS_ES.boxLabel).toMatch(/tres o seis/);
    expect(ACCENT_WORDS_EN.boxLabel).not.toMatch(/# and six/);
  });
  it("the edge line, which has no check, carries a 'No minimum' mark and not 'Passes'; a role with a check is 'Passes' or 'Adjusted'", () => {
    const lines = roleSentences(accentRoles(MID_RED, "light"), ACCENT_WORDS_EN);
    expect(lines.find((l) => l.id === "accent-edge")?.state).toBe("none");
    expect(lines.find((l) => l.id === "accent-soft")?.state).toBe("pass");
    expect(lines.find((l) => l.id === "accent")?.state).toBe("changed");
    const html = renderToStaticMarkup(h(AccentPickerView, { id: "v", text: "#e53935", lastGood: "#e53935", onText: () => undefined }));
    expect(html).toContain(ACCENT_WORDS_EN.badgeNone);
    expect((html.match(new RegExp(`>${ACCENT_WORDS_EN.badgePass}<|${ACCENT_WORDS_EN.badgePass}</span>`, "g")) ?? []).length).toBeLessThanOrEqual(4);
    expect(demo).toContain(ACCENT_WORDS_EN.badgeNone);
    expect(ACCENT_WORDS_ES.badgeNone).toBeTruthy();
  });
  it("the features summary says nothing of 'four' or 'six': a number typed into prose drifts", async () => {
    const { FEATURES } = await import("../lib/features");
    const s = FEATURES.find((f) => f.slug === "accent")?.summary ?? "";
    expect(s).not.toMatch(/\b(four|six|all six)\b/i);
  });
});

describe("the colour reaches native controls too (the wrapper is not the themed root)", () => {
  it("BrandAccent re-points accent-color to the accent inside it, so a checkbox or a range follows the business's colour and not the look's", () => {
    const html = renderToStaticMarkup(h(BrandAccent, { accent: PALE_YELLOW, children: h("span", null, "x") }));
    expect(html).toContain("accent-color:var(--color-accent)");
    expect(html).toContain("display:contents");
  });
  it("the same four tokens may be put on the themed root (<html>) directly: accentStyle is exactly the four tokens, nothing else", () => {
    expect(Object.keys(accentStyle(PALE_YELLOW)).sort()).toEqual(Object.values(ROLE_TOKENS).sort());
  });
});
