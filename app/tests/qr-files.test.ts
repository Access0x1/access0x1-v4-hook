// THE CODE AS A THING TO TAKE AWAY: the file writers of lib/qr.ts (the SVG file, the picture's squares, the printable card, the file names, the scan mark) and the row of buttons that uses them
// (components/kit/qr-actions.tsx). Each rule is held two ways: by what the function returns for the cases at both ends of its range, and, where a rule lives in how a part is written (no colour
// typed in a file, nothing fetched, no image loaded, the object address given up), by reading the source, with a control that proves the reading can fail.
//
// What a file holds is checked by reading it BACK: the path of a saved SVG is turned into squares again by a small reader written in this file (it shares nothing with the writer) and compared with
// the squares the encoder made. The scan of a saved file by a real decoder is in the browser run (the report's verification), because no decoder may be added to the kit.
//
// Characters that are invisible or reorder text are written here as String.fromCodePoint, never as themselves, so that nothing in this file can hide anything from a reader.

import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { createElement } from "react";
import { describe, expect, it } from "vitest";

import { QrDemo } from "../components/kit/demos/qr";
import { QR_ACTIONS_WORDS_EN, QR_ACTIONS_WORDS_ES, QrActions } from "../components/kit/qr-actions";
import {
  QR_CARD,
  QR_CARD_LINES,
  QR_MIN_CONTRAST,
  QR_PICTURE_MIN_SIDE,
  QR_PRINT_FALLBACK_MS,
  QR_QUIET_ZONE,
  SCAN_MARK,
  SVG_NAMESPACE,
  contrastOf,
  encodeQr,
  fileSlug,
  hasScanMark,
  letters,
  qrLineEm,
  parseColour,
  printable,
  qrCardLayout,
  qrCardLine,
  qrCardSvg,
  qrFileName,
  qrPalette,
  qrPath,
  qrPicturePlan,
  qrPrintStep,
  qrSvgFile,
  scanMarkPlan,
  withScanMark,
  wrapLines,
  xmlText,
  type QrKind,
} from "../lib/qr";

const { renderToStaticMarkup } = createRequire(import.meta.url)("react-dom/server") as { renderToStaticMarkup: (node: unknown) => string };
const read = (path: string) => readFileSync(new URL(`../${path}`, import.meta.url), "utf8");
/** Comments dropped, as the gates do: a sentence that explains a rule is not a break of it. */
const code = (text: string) => text.replace(/\/\*[\s\S]*?\*\//g, "").replace(/(^|\s)\/\/.*$/gm, "$1");
const ch = (point: number) => String.fromCodePoint(point);

const BLACK = "#000000";
const WHITE = "#ffffff";
const modulesOf = (text: string, ecc: "L" | "M" | "Q" | "H" = "M") => {
  const made = encodeQr(text, { ecc });
  if (!made.ok) throw new Error(made.reason);
  return made.modules;
};
const MODULES = modulesOf("https://northside.example/book?ref=qr");

/** Turn the path of a saved code ("M x y h n v1 h-n z" runs, in squares, the quiet zone counted) back into the squares of the code, without any of the writer's code. */
function squaresFromPath(d: string, size: number): boolean[][] {
  const grid = Array.from({ length: size }, () => Array.from({ length: size }, () => false));
  const runs = [...d.matchAll(/M(\d+) (\d+)h(\d+)v1h-(\d+)z/g)];
  expect(runs.map((m) => m[0]).join("")).toBe(d); // nothing in the path but runs
  for (const [, x, y, w, back] of runs) {
    expect(w).toBe(back);
    for (let i = 0; i < Number(w); i++) grid[Number(y) - QR_QUIET_ZONE]![Number(x) - QR_QUIET_ZONE + i] = true;
  }
  return grid;
}
const attr = (svg: string, name: string, from = 0): string | null => new RegExp(`${name}="([^"]*)"`).exec(svg.slice(from))?.[1] ?? null;
const pathOf = (svg: string): string => /<path d="([^"]*)"/.exec(svg)?.[1] ?? "";

describe("colours of a file: plain, readable, and rewritten, never passed through", () => {
  it("reads #rgb, #rrggbb and rgb() with commas or spaces, and nothing else", () => {
    expect(parseColour("#000")).toEqual([0, 0, 0]);
    expect(parseColour("#FfF")).toEqual([255, 255, 255]);
    expect(parseColour("#1a2B3c")).toEqual([26, 43, 60]);
    expect(parseColour("rgb(0, 0, 0)")).toEqual([0, 0, 0]);
    expect(parseColour("rgb(255 255 255)")).toEqual([255, 255, 255]);
    expect(parseColour("  rgb(12,34,56)  ")).toEqual([12, 34, 56]);
    // both ends of the range: 255 is a colour, 256 is not
    expect(parseColour("rgb(255, 255, 255)")).not.toBeNull();
    expect(parseColour("rgb(256, 0, 0)")).toBeNull();
    expect(parseColour("rgb(1000, 0, 0)")).toBeNull();
    for (const bad of ["", "black", "white", "transparent", "rgba(0, 0, 0, 0)", "rgba(0,0,0,1)", "#0000", "#00000000", "#12", "#12345", "#gggggg", "rgb(0, 0)", "rgb(0, 0, 0, 0)", "hsl(0, 0%, 0%)", "var(--qr-dark)", "red"]) {
      expect(parseColour(bad), bad).toBeNull();
    }
  });

  it("a colour that tries to add an attribute, close a tag or start a script is refused, and the palette writes only what it worked out", () => {
    for (const hostile of ['#000" onload="x', '#000"/><script>x</script>', "rgb(0,0,0)\" fill=\"red", "#000;background:url(x)", "rgb(0, 0, 0) !important"]) {
      expect(parseColour(hostile), hostile).toBeNull();
      expect(qrPalette({ dark: hostile, light: WHITE }).ok, hostile).toBe(false);
    }
    const ok = qrPalette({ dark: " #000 ", light: "rgb(255 255 255)" });
    expect(ok).toEqual({ ok: true, dark: "rgb(0,0,0)", light: "rgb(255,255,255)" });
  });

  it("the squares must be darker than the ground, and by at least 4.5 to 1", () => {
    expect(qrPalette({ dark: WHITE, light: BLACK }).ok).toBe(false); // inverted
    expect(qrPalette({ dark: BLACK, light: BLACK }).ok).toBe(false); // the same
    expect(contrastOf([0, 0, 0], [255, 255, 255])).toBeCloseTo(21, 5);
    expect(contrastOf([255, 255, 255], [255, 255, 255])).toBeCloseTo(1, 5);
    // the edge of the rule: the grey that is just under and just over 4.5 to 1 on white
    const under = qrPalette({ dark: "#797979", light: WHITE });
    const over = qrPalette({ dark: "#767676", light: WHITE });
    expect(contrastOf([0x79, 0x79, 0x79], [255, 255, 255])).toBeLessThan(QR_MIN_CONTRAST);
    expect(contrastOf([0x76, 0x76, 0x76], [255, 255, 255])).toBeGreaterThanOrEqual(QR_MIN_CONTRAST);
    expect(under.ok).toBe(false);
    expect(over.ok).toBe(true);
    expect(QR_MIN_CONTRAST).toBe(4.5);
    expect((qrPalette({ dark: BLACK, light: BLACK }) as { reason: string }).reason).toMatch(/darker|close/);
  });
});

describe("text that goes into a file", () => {
  it("xmlText writes & < > \" ' as names and drops what an XML file may not hold", () => {
    expect(xmlText(`a & b < c > d "e" 'f'`)).toBe("a &amp; b &lt; c &gt; d &quot;e&quot; &#39;f&#39;");
    expect(xmlText("x" + ch(0) + ch(8) + ch(0x0b) + ch(0x0c) + ch(0x1f) + ch(0xfffe) + ch(0xffff) + "y")).toBe("xy");
    expect(xmlText("tab\tnew\nline\r")).toBe("tab\tnew\nline\r"); // the three whitespace controls XML allows stay
    expect(xmlText("x" + ch(0xd800) + "y")).toBe("xy"); // a lone half of a pair
    expect(xmlText("\u{1F600}")).toBe("\u{1F600}"); // a whole pair stays
    expect(xmlText("&amp;")).toBe("&amp;amp;"); // never read as already escaped
  });

  it("printable removes what reorders or hides text and keeps the joiners real scripts need", () => {
    expect(printable("a" + ch(0x202e) + "b" + ch(0x202a) + ch(0x202b) + ch(0x202c) + ch(0x202d) + ch(0x2066) + ch(0x2067) + ch(0x2068) + ch(0x2069) + "c")).toBe("a b c".replace(/ /g, " ").replace("a b c", "a b c"));
    expect(printable("one" + ch(0x2028) + "two" + ch(0x2029) + "three\u0000four")).toBe("one two three four");
    expect(printable("  many   spaces\tand\nlines  ")).toBe("many spaces and lines");
    // a persian word needs its non-joiner, an emoji its joiner, and a mark that only sets direction is not an override
    const persian = "\u0645\u06CC" + ch(0x200c) + "\u062E\u0648\u0627\u0647\u0645";
    expect(printable(persian)).toBe(persian);
    const family = "\u{1F468}" + ch(0x200d) + "\u{1F469}" + ch(0x200d) + "\u{1F467}";
    expect(printable(family)).toBe(family);
    // a mark that only sets direction can still move what is round it, and a character that draws nothing hides: neither is printed (round two of the review)
    expect(printable(ch(0x200f) + "x" + ch(0x200e))).toBe("x");
  });

  it("printable removes the characters that draw nothing, and leaves no space where one was: a name cannot carry a hidden character onto paper", () => {
    expect(printable("Nor" + ch(0x200b) + "th" + ch(0x200b) + "side")).toBe("Northside");
    expect(printable("a" + ch(0x200b) + "b" + ch(0x200f) + "c" + ch(0x2060) + "d" + ch(0xfeff) + "e" + ch(0x061c) + "f")).toBe("abcdef");
    // the delete character and the C1 controls reorder nothing but break a line or hide: each becomes a space
    for (const control of [0x007f, 0x0080, 0x0085, 0x008d, 0x009f]) expect(printable("a" + ch(control) + "b"), control.toString(16)).toBe("a b");
    for (const hidden of [0x00ad, 0x061c, 0x180e, 0x200b, 0x200e, 0x200f, 0x2060, 0x2061, 0x2062, 0x2063, 0x2064, 0x206a, 0x206f, 0xfeff, 0xfff9, 0xfffa, 0xfffb]) {
      expect(printable("a" + ch(hidden) + "b"), hidden.toString(16)).toBe("ab");
    }
    // the two joiners that real scripts and emoji need are not hidden characters, and stay
    expect(printable("a" + ch(0x200c) + "b" + ch(0x200d) + "c")).toBe("a" + ch(0x200c) + "b" + ch(0x200d) + "c");
    // what is written on the card is what printable gives: no hidden character is in the file
    const card = (qrCardSvg(MODULES, { name: "Nor" + ch(0x200b) + "th" + ch(0x200f) + "side", line: "Scan to join", title: "t", dark: BLACK, light: WHITE }) as { svg: string }).svg;
    expect(card).toContain(">Northside</text>");
    for (const hidden of [0x200b, 0x200f, 0x2060, 0x061c]) expect(card.includes(ch(hidden))).toBe(false);
  });
});

describe("wrapping the name: letters, not code units, and never a cut inside one", () => {
  it("counts a letter as a person does: an accent, an emoji with joiners, a flag", () => {
    expect(letters("abc")).toEqual(["a", "b", "c"]);
    expect(letters("e\u0301")).toHaveLength(1); // e and a combining accent
    expect(letters("\u{1F468}" + ch(0x200d) + "\u{1F469}" + ch(0x200d) + "\u{1F467}")).toHaveLength(1);
    expect(letters("\u{1F1E9}\u{1F1F4}")).toHaveLength(1); // a flag is two code points
    expect(letters("")).toEqual([]);
  });

  it("wraps at 20 letters, keeps words whole, and says nothing was shortened when it all fits", () => {
    expect(wrapLines("Fade and Blade", 20, 3)).toEqual({ lines: ["Fade and Blade"], shortened: false });
    expect(wrapLines("Northside Barbers and Beauty Studio", 20, 3)).toEqual({ lines: ["Northside Barbers", "and Beauty Studio"], shortened: false });
    expect(wrapLines("   ", 20, 3)).toEqual({ lines: [], shortened: false });
    expect(wrapLines("", 20, 3)).toEqual({ lines: [], shortened: false });
    // exactly 20 letters is one line; 21 is two
    expect(wrapLines("a".repeat(20), 20, 3).lines).toEqual(["a".repeat(20)]);
    expect(wrapLines(`${"a".repeat(10)} ${"b".repeat(9)}`, 20, 3).lines).toHaveLength(1);
    expect(wrapLines(`${"a".repeat(10)} ${"b".repeat(10)}`, 20, 3).lines).toHaveLength(2);
  });

  it("cuts a word longer than a line at the line's edge, and ends the last of three lines in an ellipsis when more is left", () => {
    expect(wrapLines("x".repeat(45), 20, 3)).toEqual({ lines: ["x".repeat(20), "x".repeat(20), "x".repeat(5)], shortened: false });
    const many = wrapLines("x".repeat(70), 20, 3);
    expect(many.shortened).toBe(true);
    expect(many.lines).toHaveLength(3);
    expect(many.lines[2]).toBe(`${"x".repeat(19)}…`);
    expect(letters(many.lines[2] as string)).toHaveLength(20);
    // exactly three full lines is not shortened; one letter more is
    expect(wrapLines("x".repeat(60), 20, 3).shortened).toBe(false);
    expect(wrapLines("x".repeat(61), 20, 3).shortened).toBe(true);
  });

  it("never cuts inside an emoji or an accented letter, and drops what reorders before it counts", () => {
    const family = "\u{1F468}" + ch(0x200d) + "\u{1F469}" + ch(0x200d) + "\u{1F467}";
    const wrapped = wrapLines(family.repeat(25), 20, 3);
    expect(wrapped.lines[0]).toBe(family.repeat(20));
    for (const line of wrapped.lines) expect(line.replace(/…$/, "").length % family.length).toBe(0);
    const accent = "e\u0301";
    expect(wrapLines(accent.repeat(30), 20, 3).lines[0]).toBe(accent.repeat(20));
    expect(wrapLines(`Evil${ch(0x202e)}Name`, 20, 3).lines).toEqual(["Evil Name"]);
  });
});

describe("the file of the code", () => {
  const made = qrSvgFile(MODULES, { title: "Booking code for Northside", dark: BLACK, light: WHITE });

  it("is an SVG file with the standard's name for the language, one path and one ground, and nothing that loads or runs", () => {
    expect(made.ok).toBe(true);
    const svg = (made as { svg: string }).svg;
    expect(SVG_NAMESPACE).toBe("http://www.w3.org/2000/svg");
    expect(svg.startsWith('<?xml version="1.0" encoding="UTF-8"?>\n<svg xmlns="http://www.w3.org/2000/svg" ')).toBe(true);
    expect(svg.endsWith("</svg>\n")).toBe(true);
    for (const forbidden of ["<script", "<style", "<image", "<foreignObject", "<use", "<a ", "href", "xlink", "onload", "url(", "@import"]) expect(svg.includes(forbidden), forbidden).toBe(false);
    expect((svg.match(/<path /g) ?? []).length).toBe(1);
    expect((svg.match(/<rect /g) ?? []).length).toBe(1);
    expect(svg).toContain('shape-rendering="crispEdges"');
    expect(svg).toContain("<title>Booking code for Northside</title>");
    expect(svg).toContain('role="img"');
  });

  it("is the code square for square: the path read back gives the encoder's squares, and the quiet zone round them is light", () => {
    const svg = (made as { svg: string }).svg;
    const side = MODULES.length + 2 * QR_QUIET_ZONE;
    expect(attr(svg, "viewBox")).toBe(`0 0 ${side} ${side}`);
    expect(squaresFromPath(pathOf(svg), MODULES.length)).toEqual(MODULES);
    expect(pathOf(svg)).toBe(qrPath(MODULES));
    // no square drawn in the quiet zone: every run starts at or after it and ends before its far edge
    for (const [, x, y, w] of pathOf(svg).matchAll(/M(\d+) (\d+)h(\d+)v1/g)) {
      expect(Number(x)).toBeGreaterThanOrEqual(QR_QUIET_ZONE);
      expect(Number(y)).toBeGreaterThanOrEqual(QR_QUIET_ZONE);
      expect(Number(x) + Number(w)).toBeLessThanOrEqual(side - QR_QUIET_ZONE);
      expect(Number(y)).toBeLessThan(side - QR_QUIET_ZONE);
    }
  });

  it("paints the squares in the dark colour and the ground in the light one it was given, written as it worked them out", () => {
    const svg = (made as { svg: string }).svg;
    expect(/<rect [^>]*fill="rgb\(255,255,255\)"/.test(svg)).toBe(true);
    expect(/<path [^>]*fill="rgb\(0,0,0\)"/.test(svg)).toBe(true);
    const other = qrSvgFile(MODULES, { title: "t", dark: "rgb(10, 20, 30)", light: "#fefefe" }) as { svg: string };
    expect(/<rect [^>]*fill="rgb\(254,254,254\)"/.test(other.svg)).toBe(true);
    expect(/<path [^>]*fill="rgb\(10,20,30\)"/.test(other.svg)).toBe(true);
  });

  it("refuses with the reason: no squares, a ragged grid, a colour a scanner cannot use, and writes nothing then", () => {
    expect(qrSvgFile([], { title: "t", dark: BLACK, light: WHITE })).toMatchObject({ ok: false, reason: expect.stringMatching(/no code/i) });
    expect(qrSvgFile([[false, false], [false, false]], { title: "t", dark: BLACK, light: WHITE }).ok).toBe(false); // no dark square at all
    expect(qrSvgFile([[true, false], [true]], { title: "t", dark: BLACK, light: WHITE }).ok).toBe(false); // not square
    for (const [dark, light] of [[WHITE, BLACK], [BLACK, BLACK], ["red", WHITE], [BLACK, "rgba(255,255,255,0)"]] as const) {
      const refused = qrSvgFile(MODULES, { title: "t", dark, light });
      expect(refused.ok, `${dark} on ${light}`).toBe(false);
      expect((refused as { reason: string }).reason.length).toBeGreaterThan(10);
      expect("svg" in refused).toBe(false);
    }
  });

  it("escapes the title, shows what is hidden in it as marks, and sizes the picture within bounds", () => {
    const hostile = qrSvgFile(MODULES, { title: `A "quoted" <b>name</b> & more${ch(0x202e)}`, dark: BLACK, light: WHITE }) as { svg: string };
    expect(hostile.svg).toContain("&quot;quoted&quot; &lt;b&gt;name&lt;/b&gt; &amp; more‹U+202E›");
    expect(hostile.svg.includes(ch(0x202e))).toBe(false);
    expect(hostile.svg.includes("<b>")).toBe(false);
    const size = (px?: number) => attr((qrSvgFile(MODULES, { title: "t", dark: BLACK, light: WHITE, px }) as { svg: string }).svg, "width");
    expect(size()).toBe("512");
    expect(size(256)).toBe("256");
    expect(size(4096)).toBe("4096");
    expect(size(4097)).toBe("512"); // over the most: the default, not a huge picture
    expect(size(0)).toBe("512");
    expect(size(-5)).toBe("512");
    expect(size(12.5)).toBe("512");
  });
});

describe("the picture of the code: whole pixels, enough of them, and the same squares", () => {
  it("makes each square a whole number of pixels, at least 1024 across, for the smallest and the biggest code", () => {
    for (const text of ["a", "x".repeat(213)]) {
      const modules = modulesOf(text);
      const plan = qrPicturePlan(modules);
      expect(plan).not.toBeNull();
      const { cell, side, squares } = plan!;
      expect(Number.isInteger(cell)).toBe(true);
      expect(squares).toBe(modules.length + 2 * QR_QUIET_ZONE);
      expect(side).toBe(cell * squares);
      expect(side).toBeGreaterThanOrEqual(QR_PICTURE_MIN_SIDE);
      expect((cell - 1) * squares).toBeLessThan(QR_PICTURE_MIN_SIDE); // the least cell that reaches it, so no code is made bigger than it needs
    }
    expect(qrPicturePlan(modulesOf("a"))!.squares).toBe(29); // version 1: 21 + 8
    expect(qrPicturePlan(modulesOf("x".repeat(213)))!.squares).toBe(65); // version 10: 57 + 8
  });

  it("the runs, painted square by square, are the code with a light quiet zone: a bitmap built from them is the encoder's squares", () => {
    for (const text of ["a", "https://northside.example/join?business=northsidebarbers&ref=qr", "x".repeat(213)]) {
      const modules = modulesOf(text);
      const plan = qrPicturePlan(modules)!;
      const bitmap = Array.from({ length: plan.squares }, () => Array.from({ length: plan.squares }, () => 0));
      let painted = 0;
      for (const run of plan.runs) {
        expect(run.w).toBeGreaterThanOrEqual(1);
        for (let i = 0; i < run.w; i++) {
          bitmap[run.y]![run.x + i]! += 1;
          painted++;
        }
      }
      expect(bitmap.flat().every((n) => n <= 1)).toBe(true); // no square painted twice
      const dark = modules.flat().filter(Boolean).length;
      expect(painted).toBe(dark);
      for (let y = 0; y < plan.squares; y++) {
        for (let x = 0; x < plan.squares; x++) {
          const inside = y >= QR_QUIET_ZONE && y < plan.squares - QR_QUIET_ZONE && x >= QR_QUIET_ZONE && x < plan.squares - QR_QUIET_ZONE;
          expect(bitmap[y]![x] === 1, `${x},${y}`).toBe(inside ? modules[y - QR_QUIET_ZONE]![x - QR_QUIET_ZONE]! : false);
        }
      }
    }
  });

  it("makes no picture of no code", () => {
    expect(qrPicturePlan([])).toBeNull();
    expect(qrPicturePlan([[false]])).toBeNull();
    expect(qrPicturePlan([[true, false], [true]])).toBeNull();
  });
});

describe("the printable card: ClickReserv's 600 by 848 sheet, with the numbers it keeps", () => {
  const plan = (name: string, line = "Scan to join", rtl = false) => qrCardLayout({ name, line, rtl });
  const layout = (name: string, line?: string) => {
    const p = plan(name, line);
    if (!p.ok) throw new Error(p.reason);
    return p.layout;
  };

  it("keeps the sheet's shape and the rules of the name: up to 3 lines of 20 letters, 52 point type, 40 when it takes three lines or a line passes 14 letters", () => {
    expect(QR_CARD).toMatchObject({ width: 600, height: 848, code: 460, nameLetters: 20, nameLines: 3 });
    const one = layout("Fade and Blade");
    expect(one.name).toEqual([{ text: "Fade and Blade", x: 300, y: 120, size: 52 }]); // 14 letters: still 52
    expect(one.code).toEqual({ x: 70, y: 250, size: 460 });
    expect(one.line).toMatchObject({ text: "Scan to join", x: 300, y: 790, size: 56 });
    expect(layout("Fifteen letters!!").name[0]!.size).toBe(40); // more than 14 in a line
    const three = layout("Northside Barbers and Beauty Studio Neighbourhood Association");
    expect(three.name.map((l) => l.size)).toEqual([40, 40, 40]);
    expect(three.name.map((l) => l.y)).toEqual([120, 170, 220]); // 10 between lines of 40
    expect(three.code.y).toBe(270); // 50 under the last line of the name
    expect(three.line.y).toBe(270 + 460 + 80);
    const two = layout("Hair Salon Extraordinary");
    expect(two.name).toHaveLength(2);
    expect(two.name[0]!.size).toBe(52);
    expect(two.name[1]!.y).toBe(182);
    expect(two.code.y).toBe(250); // never above 250
  });

  it("types the name at 40 when it takes three lines even when no line is long, and at 52 when it takes two short ones", () => {
    // three words of 12 letters wrap to three lines of 12: no line passes 14, so only the three-line rule can make the type small
    const three = layout("Aaaaaaaaaaaa Bbbbbbbbbbbb Cccccccccccc");
    expect(three.name.map((l) => letters(l.text).length)).toEqual([12, 12, 12]);
    expect(three.name.map((l) => l.size)).toEqual([40, 40, 40]);
    // the same words in two lines stay at 52
    const two = layout("Aaaaaaaaaaaa Bbbbbbbbbbbb");
    expect(two.name.map((l) => letters(l.text).length)).toEqual([12, 12]);
    expect(two.name.map((l) => l.size)).toEqual([52, 52]);
    // exactly 14 in a line is still 52, 15 is 40
    expect(layout("Aaaaaaaaaaaaaa").name[0]!.size).toBe(52);
    expect(layout("Aaaaaaaaaaaaaaa").name[0]!.size).toBe(40);
  });

  it("never lets a line of wide capitals run off the sheet: the type is made smaller until the widest line, counted by the width of its letters, fits", () => {
    const worst = ["W".repeat(20), "M".repeat(20), "WM".repeat(10), "@".repeat(20), "MAMMOTH MUSEUM WORKS", "日本語".repeat(6) + "日本", "\u{1F600}".repeat(20)];
    for (const name of worst) {
      const l = layout(name);
      const widest = Math.max(...l.name.map((t) => qrLineEm(t.text)));
      expect(widest * l.name[0]!.size, name).toBeLessThanOrEqual(QR_CARD.nameFit);
      expect(l.name[0]!.size, name).toBeGreaterThanOrEqual(20);
    }
    // a run of the widest capital is smaller than the usual 40, and an ordinary name keeps its usual size
    expect(layout("W".repeat(20)).name[0]!.size).toBeLessThan(40);
    expect(layout("Northside Barbers").name[0]!.size).toBe(40); // 17 letters: past 14, so 40, and its width fits
    expect(layout("Fade and Blade").name[0]!.size).toBe(52);
    // a wider name is never typed bigger than a narrower one of the same length
    expect(layout("W".repeat(20)).name[0]!.size).toBeLessThanOrEqual(layout("i".repeat(20)).name[0]!.size);
  });

  it("measures the width of a letter by its kind: the widest capitals and a wide script count more than a lower-case letter, a space less", () => {
    expect(qrLineEm("")).toBe(0);
    expect(qrLineEm("W")).toBeGreaterThan(qrLineEm("E"));
    expect(qrLineEm("E")).toBeGreaterThan(qrLineEm("e"));
    expect(qrLineEm("e")).toBeGreaterThan(qrLineEm(" "));
    expect(qrLineEm("日")).toBeGreaterThan(qrLineEm("e"));
    expect(qrLineEm("\u{1F600}")).toBeGreaterThan(qrLineEm("W"));
    expect(qrLineEm("ab")).toBeCloseTo(qrLineEm("a") + qrLineEm("b"), 10);
  });

  it("everything fits the sheet, for the worst name and the longest line", () => {
    const worst = layout("W".repeat(100), "Escanea para reservar ya");
    expect(worst.shortened).toBe(true);
    const bottom = worst.line.y;
    expect(bottom).toBeLessThan(QR_CARD.height);
    expect(worst.code.y + worst.code.size).toBeLessThan(worst.line.y);
    // the words under the code stay inside 540 of the 600 wide sheet, counting a letter as 0.6 of the type size, for every length from one letter to the most
    for (let n = 1; n <= QR_CARD.lineLetters; n++) {
      const l = layout("Name", "x".repeat(n)).line;
      expect(l.size, `${n} letters`).toBeLessThanOrEqual(56);
      expect(n * l.size * 0.6, `${n} letters`).toBeLessThanOrEqual(540);
      expect(l.size, `${n} letters`).toBeGreaterThanOrEqual(30);
    }
    expect(layout("Name", "Scan to join").line.size).toBe(56);
    expect(layout("Name", "Escanea para reservar").line.size).toBe(42);
    expect(layout("Name", "x".repeat(24)).line.size).toBeLessThan(layout("Name", "x".repeat(12)).line.size);
  });

  it("tells when the name was shortened and refuses a card with nothing to print", () => {
    expect(layout("x".repeat(60)).shortened).toBe(false);
    expect(layout("x".repeat(61)).shortened).toBe(true);
    expect(layout("x".repeat(61)).name[2]!.text.endsWith("…")).toBe(true);
    expect(plan("   ")).toMatchObject({ ok: false, reason: expect.stringMatching(/name/i) });
    expect(plan(ch(0x202e) + ch(0x2028))).toMatchObject({ ok: false }); // nothing is left once what reorders is taken out
    expect(plan("Name", "  ")).toMatchObject({ ok: false, reason: expect.stringMatching(/line/i) });
    expect(QR_CARD.lineLetters).toBe(24);
    expect(plan("Name", "x".repeat(QR_CARD.lineLetters)).ok).toBe(true); // 24 letters: the most
    expect(plan("Name", "x".repeat(QR_CARD.lineLetters + 1))).toMatchObject({ ok: false, reason: expect.stringMatching(/24/) });
    expect(plan("Name", "Scan", true)).toMatchObject({ ok: true, layout: { rtl: true } });
    expect(layout("Name").rtl).toBe(false);
  });

  const svgOf = (name: string, opts: Partial<{ line: string; rtl: boolean; title: string; dark: string; light: string }> = {}) =>
    qrCardSvg(MODULES, { name, line: opts.line ?? "Scan to join", title: opts.title ?? "Card", rtl: opts.rtl, dark: opts.dark ?? BLACK, light: opts.light ?? WHITE });

  it("writes the card as one SVG: the name, the code on a light square and the line, dark on light, with the code's squares read back exactly", () => {
    const card = svgOf("Northside Barbers");
    expect(card.ok).toBe(true);
    const svg = (card as { svg: string }).svg;
    expect(svg.startsWith('<?xml version="1.0" encoding="UTF-8"?>\n<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 600 848" width="600" height="848"')).toBe(true);
    expect(svg).toContain(">Northside Barbers</text>");
    expect(svg).toContain(">Scan to join</text>");
    for (const forbidden of ["<script", "<style", "<image", "<foreignObject", "href", "xlink", "onload", "url("]) expect(svg.includes(forbidden), forbidden).toBe(false);
    // the inner code: placed where the layout says, holding the same path as the plain file
    const inner = svg.slice(svg.indexOf("<svg x="));
    expect(attr(inner, "x")).toBe("70");
    expect(attr(inner, "y")).toBe("250");
    expect(attr(inner, "width")).toBe("460");
    expect(squaresFromPath(pathOf(svg), MODULES.length)).toEqual(MODULES);
    // dark on light everywhere: the ground, the code's ground and the squares, the name and the line
    expect((svg.match(/fill="rgb\(255,255,255\)"/g) ?? []).length).toBe(2);
    expect((svg.match(/fill="rgb\(0,0,0\)"/g) ?? []).length).toBe(3); // the name's group, the path, the line
  });

  it("escapes every word, removes what reorders, sets the direction, and refuses what it cannot print", () => {
    const hostile = (svgOf(`<script>alert(1)</script> & "Co"${ch(0x202e)}`, { title: `T"><x`, line: `Go & <b>"${ch(0x2066)}` }) as { svg: string }).svg;
    expect(hostile.includes("<script")).toBe(false);
    expect(hostile.includes("<b>")).toBe(false);
    expect(hostile).toContain("&lt;script&gt;alert(1)&lt;/sc"); // the name is wrapped at 20 letters, so its end is on the next line, escaped too
    expect(hostile).toContain("&amp;");
    expect(hostile).toContain("&quot;Co&quot;");
    expect(hostile.includes(ch(0x202e))).toBe(false);
    expect(hostile.includes(ch(0x2066))).toBe(false);
    expect(hostile).toContain('aria-label="T&quot;&gt;&lt;x"');
    expect(((svgOf("Name", { rtl: true }) as { svg: string }).svg.match(/direction="rtl"/g) ?? []).length).toBe(1);
    expect((svgOf("Name") as { svg: string }).svg.includes("direction=")).toBe(false);
    for (const refused of [svgOf(" "), svgOf("Name", { line: "" }), svgOf("Name", { dark: "red" }), svgOf("Name", { dark: WHITE, light: BLACK })]) {
      expect(refused.ok).toBe(false);
      expect("svg" in refused).toBe(false);
    }
    expect(qrCardSvg([], { name: "Name", line: "Scan", title: "t", dark: BLACK, light: WHITE }).ok).toBe(false);
  });

  it("has the words under the code in English and Spanish for the three kinds, and another language reads the English", () => {
    expect(QR_CARD_LINES.en).toEqual({ join: "Scan to join", order: "Scan to order", book: "Scan to book" });
    expect(QR_CARD_LINES.es).toEqual({ join: "Escanea para unirte", order: "Escanea para pedir", book: "Escanea para reservar" });
    for (const kind of ["join", "order", "book"] as QrKind[]) {
      expect(qrCardLine(kind, "es")).toBe(QR_CARD_LINES.es[kind]);
      expect(qrCardLine(kind, "en")).toBe(QR_CARD_LINES.en[kind]);
      expect(qrCardLine(kind, "fr")).toBe(QR_CARD_LINES.en[kind]);
      expect(letters(QR_CARD_LINES.es[kind]).length).toBeLessThanOrEqual(QR_CARD.lineLetters);
    }
  });
});

describe("the names of the files", () => {
  it("are <slug>-booking-qr.svg, <slug>-join-qr.svg, <slug>-order-link.svg, and <slug>-<kind>-card.svg for the card, .png for a picture", () => {
    expect(qrFileName("northsidebarbers", "book", "svg")).toBe("northsidebarbers-booking-qr.svg");
    expect(qrFileName("northsidebarbers", "join", "svg")).toBe("northsidebarbers-join-qr.svg");
    expect(qrFileName("laesquina", "order", "svg")).toBe("laesquina-order-link.svg");
    expect(qrFileName("northsidebarbers", "join", "card")).toBe("northsidebarbers-join-card.svg");
    expect(qrFileName("northsidebarbers", "book", "card")).toBe("northsidebarbers-booking-card.svg");
    expect(qrFileName("laesquina", "order", "card")).toBe("laesquina-order-card.svg");
    expect(qrFileName("northsidebarbers", "book", "png")).toBe("northsidebarbers-booking-qr.png");
    expect(qrFileName("laesquina", "order", "png")).toBe("laesquina-order-link.png");
  });

  it("make a slug into letters, digits and single hyphens, and never into a path, a hidden file or a second extension", () => {
    expect(fileSlug("Northside Barbers")).toBe("northside-barbers");
    expect(fileSlug("  --a--b--  ")).toBe("a-b");
    expect(fileSlug("../../etc/passwd")).toBe("etc-passwd");
    expect(fileSlug("a.exe")).toBe("a-exe");
    expect(fileSlug("")).toBe("qr");
    expect(fileSlug("---")).toBe("qr");
    expect(fileSlug("日本語")).toBe("qr");
    expect(fileSlug("x".repeat(100))).toHaveLength(40);
    expect(fileSlug(`${"x".repeat(39)}-yyy`)).toBe("x".repeat(39)); // a cut that leaves a hyphen at the end drops it
    for (const slug of ["../x", "a/b", "a\\b", ".hidden", "name\u0000.svg", "C:\\x", "a b\tc", "x".repeat(500)]) {
      for (const kind of ["book", "join", "order"] as QrKind[]) {
        const name = qrFileName(slug, kind, "svg");
        expect(name, slug).toMatch(/^[a-z0-9]+(-[a-z0-9]+)*\.svg$/);
        expect(name.length).toBeLessThanOrEqual(40 + "-booking-card.svg".length);
      }
    }
  });
});

describe("the scan mark: ?ref=qr on the business's own link, once, and nothing else changes", () => {
  it("is ref=qr", () => {
    expect(SCAN_MARK).toEqual({ key: "ref", value: "qr" });
  });

  it("adds it to a link with no query, with a query, with a fragment, and with an empty query", () => {
    expect(withScanMark("https://northside.example/book")).toBe("https://northside.example/book?ref=qr");
    expect(withScanMark("https://northside.example")).toBe("https://northside.example?ref=qr");
    expect(withScanMark("https://northside.example/book?service=cut")).toBe("https://northside.example/book?service=cut&ref=qr");
    expect(withScanMark("https://northside.example/book#top")).toBe("https://northside.example/book?ref=qr#top");
    expect(withScanMark("https://northside.example/book?service=cut#top")).toBe("https://northside.example/book?service=cut&ref=qr#top");
    expect(withScanMark("https://northside.example/book?")).toBe("https://northside.example/book?ref=qr");
    expect(withScanMark("https://northside.example/book?&&")).toBe("https://northside.example/book?ref=qr");
    expect(withScanMark("http://localhost:3000/book")).toBe("http://localhost:3000/book?ref=qr");
    expect(withScanMark("HTTPS://northside.example/book")).toBe("HTTPS://northside.example/book?ref=qr");
  });

  it("never duplicates: a marked link stays as it is, and marking twice is marking once", () => {
    const marked = "https://northside.example/book?service=cut&ref=qr";
    expect(withScanMark(marked)).toBe(marked);
    expect(withScanMark(withScanMark("https://northside.example/book"))).toBe("https://northside.example/book?ref=qr");
    expect(withScanMark("https://northside.example/book?ref=qr&service=cut")).toBe("https://northside.example/book?ref=qr&service=cut"); // already marked, wherever it sits
    expect(withScanMark("https://northside.example/book?ref=qr&ref=qr&service=cut")).toBe("https://northside.example/book?ref=qr&service=cut"); // two of the same mark are one
    expect(withScanMark("https://northside.example/book?%72ef=qr&a=1")).toBe("https://northside.example/book?%72ef=qr&a=1"); // %72 is "r": still the key ref, still the mark
    for (const link of ["https://northside.example/book", "https://northside.example/b?c=1", "https://northside.example/b?a=1#f", "https://northside.example/b?ref=qr&ref=qr"]) {
      expect((withScanMark(link).match(/[?&]ref=/g) ?? []).length, link).toBe(1);
    }
  });

  it("never takes another person's code: a link that already carries a ref of its own (a rep's or a partner's code) is left exactly as it is", () => {
    for (const link of [
      "https://northside.example/book?ref=rep7&service=cut",
      "https://northside.example/book?ref=rep7",
      "https://northside.example/book?service=cut&ref=PARTNER-9#top",
      "https://northside.example/book?ref=a&ref=b",
      "https://northside.example/book?%72ef=x&a=1", // %72 is "r": still the key ref
      "https://northside.example/book?ref=QR", // not the mark: the mark is lower case
      "https://northside.example/book?ref=qr2",
      "https://northside.example/book?ref=qr&ref=rep7", // one of them is somebody's
    ]) {
      expect(withScanMark(link), link).toBe(link);
      expect(scanMarkPlan(link), link).toEqual({ link, mark: "foreign-ref" });
    }
    // an empty ref belongs to nobody, so there is nothing to lose: it is replaced by the mark
    expect(withScanMark("https://northside.example/book?ref")).toBe("https://northside.example/book?ref=qr");
    expect(withScanMark("https://northside.example/book?ref=&a=1")).toBe("https://northside.example/book?a=1&ref=qr");
  });

  it("says what it did, so a page can tell a business that its link already had a code of its own", () => {
    expect(scanMarkPlan("https://northside.example/book")).toEqual({ link: "https://northside.example/book?ref=qr", mark: "added" });
    expect(scanMarkPlan("https://northside.example/book?ref=qr")).toEqual({ link: "https://northside.example/book?ref=qr", mark: "already" });
    expect(scanMarkPlan("go.example/q7")).toEqual({ link: "go.example/q7", mark: "not-a-link" });
    expect(scanMarkPlan("https://northside.example/a b")).toEqual({ link: "https://northside.example/a b", mark: "not-a-link" });
  });

  it("leaves every other parameter exactly as written: its order, its spelling and its encoding", () => {
    expect(withScanMark("https://northside.example/book?note=a%20b&tag=x+y&z=%E2%82%AC&a=1&a=2")).toBe("https://northside.example/book?note=a%20b&tag=x+y&z=%E2%82%AC&a=1&a=2&ref=qr");
    expect(withScanMark("https://northside.example/book?reference=1&xref=2&REF=3&refs=4&ref2=5")).toBe("https://northside.example/book?reference=1&xref=2&REF=3&refs=4&ref2=5&ref=qr");
    expect(withScanMark("https://northside.example/book?next=https://x.example/?ref=1")).toBe("https://northside.example/book?next=https://x.example/?ref=1&ref=qr");
    expect(withScanMark("https://northside.example/book#a?b=c&ref=z")).toBe("https://northside.example/book?ref=qr#a?b=c&ref=z"); // a ? or & after the # belongs to the fragment
  });

  it("changes nothing else in the link, not even an empty piece in the middle of its query (round two of the review)", () => {
    expect(withScanMark("https://a.example?x=1&&y=2")).toBe("https://a.example?x=1&&y=2&ref=qr");
    expect(withScanMark("https://a.example/p?&x=1")).toBe("https://a.example/p?&x=1&ref=qr");
    expect(withScanMark("https://a.example/p?x=1&")).toBe("https://a.example/p?x=1&ref=qr"); // only a dangling "&" at the very end is dropped
    expect(withScanMark("https://a.example/p?x=1&&")).toBe("https://a.example/p?x=1&ref=qr");
    // for every link with no ref, the result is the link with "ref=qr" added and nothing taken away from the query's inside
    for (const link of ["https://a.example/p?a=1&b=&c", "https://a.example/p?=x&a=1", "https://a.example/p?a=1&&&b=2"]) {
      expect(withScanMark(link), link).toBe(`${link}&ref=qr`);
    }
  });

  it("gives back anything that is not a web address, or has a space or a control character, untouched", () => {
    for (const text of ["", "northside.example/book", "go.example/q7", "ftp://northside.example/x", "mailto:a@b.example", "javascript:alert(1)", "https://", "https:///x", "https://northside.example/a b", "https://northside.example/a\nb", "https://northside.example/a" + ch(0)]) {
      expect(withScanMark(text), text).toBe(text);
    }
  });

  it("knows a marked link: exactly one ref and it is qr", () => {
    expect(hasScanMark("https://northside.example/book?ref=qr")).toBe(true);
    expect(hasScanMark("https://northside.example/book?a=1&ref=qr#x")).toBe(true);
    expect(hasScanMark("https://northside.example/book")).toBe(false);
    expect(hasScanMark("https://northside.example/book?ref=rep7")).toBe(false);
    expect(hasScanMark("https://northside.example/book?ref=qr&ref=qr")).toBe(false);
    expect(hasScanMark("https://northside.example/book?ref=qr2")).toBe(false);
    expect(hasScanMark("https://northside.example/book#ref=qr")).toBe(false);
    expect(hasScanMark("https://northside.example/book?xref=qr")).toBe(false);
    expect(hasScanMark(withScanMark("https://northside.example/book?ref=z"))).toBe(false); // a rep's own ref is left alone, so it is not marked
    expect(hasScanMark(withScanMark("https://northside.example/book"))).toBe(true);
  });
});

describe("printing the card: one card at a time, never without a card, and the mark always comes off", () => {
  const idle = { marked: null as string | null };
  it("prints the card of the row pressed, and marks it", () => {
    expect(qrPrintStep(idle, { type: "press", id: "a", hasCard: true })).toEqual({ state: { marked: "a" }, print: true });
  });

  it("prints nothing when there is no card to print (otherwise the whole page would print while the note says the card alone)", () => {
    expect(qrPrintStep(idle, { type: "press", id: "a", hasCard: false })).toEqual({ state: idle, print: false, refused: "no-card" });
  });

  it("does nothing when pressed again while its card is marked, and does not mark a second card while another is: a press on a second row is refused", () => {
    const busy = { marked: "a" };
    expect(qrPrintStep(busy, { type: "press", id: "a", hasCard: true })).toEqual({ state: busy, print: false, refused: "busy" });
    expect(qrPrintStep(busy, { type: "press", id: "b", hasCard: true })).toEqual({ state: busy, print: false, refused: "busy" });
    // no card wins over busy: a row without a card says so whatever else is printing
    expect(qrPrintStep(busy, { type: "press", id: "b", hasCard: false }).refused).toBe("no-card");
  });

  it("takes the mark off when the browser says the print window is closed, whichever card was marked", () => {
    expect(qrPrintStep({ marked: "a" }, { type: "afterprint" })).toEqual({ state: { marked: null }, print: false });
    expect(qrPrintStep(idle, { type: "afterprint" })).toEqual({ state: idle, print: false });
  });

  it("takes the mark off the card that was marked when the fallback time ends or the row leaves the page, and never off another row's card", () => {
    expect(qrPrintStep({ marked: "a" }, { type: "timeout", id: "a" }).state).toEqual({ marked: null });
    expect(qrPrintStep({ marked: "a" }, { type: "timeout", id: "b" }).state).toEqual({ marked: "a" });
    expect(qrPrintStep({ marked: "a" }, { type: "leave", id: "a" }).state).toEqual({ marked: null });
    expect(qrPrintStep({ marked: "a" }, { type: "leave", id: "b" }).state).toEqual({ marked: "a" });
  });

  it("falls back after half a minute, no longer (a browser that never says afterprint must not leave the mark on for good)", () => {
    expect(QR_PRINT_FALLBACK_MS).toBe(30_000);
  });

  it("is a sequence a person can follow: press, press again, close, press again prints twice and never two at once", () => {
    let state = idle;
    const prints: string[] = [];
    const go = (event: Parameters<typeof qrPrintStep>[1]) => {
      const step = qrPrintStep(state, event);
      state = step.state;
      if (step.print && "id" in event) prints.push(event.id);
    };
    go({ type: "press", id: "a", hasCard: true });
    go({ type: "press", id: "a", hasCard: true });
    go({ type: "press", id: "b", hasCard: true });
    expect(prints).toEqual(["a"]);
    go({ type: "afterprint" });
    go({ type: "press", id: "b", hasCard: true });
    expect(prints).toEqual(["a", "b"]);
    go({ type: "timeout", id: "b" });
    expect(state).toEqual({ marked: null });
  });
});

describe("the row under a code (components/kit/qr-actions.tsx)", () => {
  const row = (props: Partial<Parameters<typeof QrActions>[0]> = {}) =>
    renderToStaticMarkup(createElement(QrActions, { id: "t", value: "https://northside.example/book?ref=qr", label: "Booking code", name: "Northside Barbers", slug: "northsidebarbers", kind: "book", ...props }));

  it("has its five buttons in two labelled groups of three and two, so no decision offers more than three choices", () => {
    const html = row();
    const groups = [...html.matchAll(/<div class="qr-action-row" role="group" aria-label="([^"]*)">([\s\S]*?)<\/div>/g)].map((m) => ({ label: m[1]!, buttons: [...m[2]!.matchAll(/<button[^>]*>([\s\S]*?)<\/button>/g)].map((b) => b[1]!.replace(/<[^>]*>/g, "")) }));
    expect(groups.map((g) => g.buttons)).toEqual([["Download SVG", "Save picture", "Show full screen"], ["Print the card", "Download the card"]]);
    for (const g of groups) expect(g.buttons.length, g.label).toBeLessThanOrEqual(3);
    expect(groups.map((g) => g.label)).toEqual([`${QR_ACTIONS_WORDS_EN.groupCode}: Booking code`, `${QR_ACTIONS_WORDS_EN.groupCard}: Booking code`]);
    expect(new Set(groups.map((g) => g.label)).size).toBe(2);
    // a language of its own for each group's name
    expect(QR_ACTIONS_WORDS_ES.groupCode).not.toBe(QR_ACTIONS_WORDS_EN.groupCode);
    expect(QR_ACTIONS_WORDS_ES.groupCard).not.toBe(QR_ACTIONS_WORDS_EN.groupCard);
  });

  it("has the five buttons in order and exactly one primary, which is Download SVG", () => {
    const html = row();
    const buttons = [...html.matchAll(/<button[^>]*>([\s\S]*?)<\/button>/g)].map((m) => ({ tag: m[0], text: m[1]!.replace(/<[^>]*>/g, "") }));
    const row5 = buttons.filter((b) => !/aria-label="Close"/.test(b.tag));
    expect(row5.map((b) => b.text)).toEqual(["Download SVG", "Save picture", "Show full screen", "Print the card", "Download the card"]);
    expect((html.match(/data-primary="true"/g) ?? []).length).toBe(1);
    expect(row5[0]!.tag).toContain('data-primary="true"');
    expect(row5[2]!.tag).toContain('aria-haspopup="dialog"');
    for (const b of row5) expect(b.tag).toContain('type="button"');
  });

  it("gives up its primary action to a page that has another one: two rows on a page are one primary, not two", () => {
    expect((row().match(/data-primary="true"/g) ?? []).length).toBe(1);
    expect((row({ primary: false }).match(/data-primary="true"/g) ?? []).length).toBe(0);
    expect(row({ primary: false })).toContain("Download SVG"); // still there, just not the page's one
    const two = row({ id: "one" }) + row({ id: "two", primary: false });
    expect((two.match(/data-primary="true"/g) ?? []).length).toBe(1);
    expect((row({ primary: false }).match(/data-primary="false"/g) ?? []).length).toBe(1);
  });

  it("makes no row for a text too long to be a code, and for no text", () => {
    expect(row({ value: "x".repeat(300) })).toBe("");
    expect(row({ value: "" })).toBe("");
  });

  it("has the card out of sight and out of the accessibility tree until it is printing, or as a described picture when asked to preview", () => {
    const hidden = row();
    expect(hidden).toContain('class="qr-print-card" data-printing="false" aria-hidden="true"');
    expect(hidden).not.toContain("data-preview");
    const shown = row({ preview: true });
    expect(shown).toContain('data-preview="true"');
    expect(shown).not.toContain('class="qr-print-card" data-printing="false" aria-hidden="true"');
    expect(shown).toContain(`aria-label="${QR_ACTIONS_WORDS_EN.preview}: Booking code"`);
    // the card holds the name and the line, and the code's own squares
    expect(shown).toContain("Northside Barbers");
    expect(shown).toContain("Scan to book");
    expect(shown).toContain(`d="${qrPath(modulesOf("https://northside.example/book?ref=qr"))}"`);
  });

  it("says in Spanish what the card says in Spanish, and reads the words the page gives", () => {
    const es = row({ locale: "es", kind: "order" });
    expect(es).toContain(QR_ACTIONS_WORDS_ES.download);
    expect(es).toContain(QR_ACTIONS_WORDS_ES.print);
    expect(es).toContain(QR_CARD_LINES.es.order);
    expect(row({ words: { ...QR_ACTIONS_WORDS_EN, download: "Get the file" } })).toContain("Get the file");
    expect(Object.keys(QR_ACTIONS_WORDS_ES).sort()).toEqual(Object.keys(QR_ACTIONS_WORDS_EN).sort());
  });

  it("warns, in words, when the name is longer than the card holds, and not otherwise", () => {
    expect(row({ name: "W".repeat(70) })).toContain(QR_ACTIONS_WORDS_EN.shortened.replace(/“|”/g, "“").slice(0, 30));
    expect(row()).not.toContain(QR_ACTIONS_WORDS_EN.shortened.slice(0, 30));
  });

  it("shows the name and the label as text, never as markup", () => {
    const html = row({ name: `<img src=x onerror=alert(1)>${ch(0x202e)}`, label: `"><script>x</script>` });
    expect(html.includes("<img")).toBe(false);
    expect(html.includes("<script")).toBe(false);
    expect(html.includes(ch(0x202e))).toBe(false);
  });

  it("is on the page of the QR demo in three rows, for a booking, an order in Spanish and a join code, and shows the too-long refusal without a row", () => {
    const html = renderToStaticMarkup(createElement(QrDemo));
    expect((html.match(/class="qr-action-row"/g) ?? []).length).toBe(6); // two groups to a row
    expect(html).toContain("Escanea para pedir");
    expect(html).toContain("Scan to join");
    expect(html).toContain("Scan to book");
    expect(html).toContain("Download SVG");
    expect(html).toContain("northside.example/join?business=northsidebarbers&amp;ref=qr");
    expect(html).toContain("No code was made");
  });
});

describe("the QR demo page has one primary action, the first row's, whatever the number of rows", () => {
  it("renders three rows and exactly one data-primary=true", () => {
    const html = renderToStaticMarkup(createElement(QrDemo));
    expect((html.match(/class="qr-actions"/g) ?? []).length).toBe(3);
    expect((html.match(/data-primary="true"/g) ?? []).length).toBe(1);
  });
});

describe("how the row is written (read from the source)", () => {
  const quiet = (path: string) => code(read(path));
  const actions = quiet("components/kit/qr-actions.tsx");
  const lib = quiet("lib/qr.ts");

  it("holds no colour of its own: the file writers take the two colours as arguments and the part reads the two fixed tokens", () => {
    for (const [name, text] of [["lib/qr.ts", lib], ["components/kit/qr-actions.tsx", actions]] as const) {
      expect(/#[0-9a-fA-F]{3,8}\b/.test(text), `${name} has a hex colour`).toBe(false);
      expect(/\brgba?\(\s*\d/.test(text), `${name} has an rgb colour`).toBe(false);
      expect(/\bhsla?\(/.test(text), `${name} has an hsl colour`).toBe(false);
      expect(/["'`](black|white)["'`]/.test(text), `${name} names a colour`).toBe(false);
    }
    expect(actions).toContain("--qr-dark");
    expect(actions).toContain("--qr-light");
    expect(actions).toMatch(/getComputedStyle/);
  });

  it("makes its files in the browser: a Blob and a download link, the address given up again, the picture painted by fillRect and saved by toBlob", () => {
    expect(actions).toMatch(/new Blob\(/);
    expect(actions).toMatch(/URL\.createObjectURL\(/);
    expect(actions).toMatch(/URL\.revokeObjectURL\(/);
    expect(actions).toMatch(/\.download\s*=/);
    expect(actions).toMatch(/\.fillRect\(/);
    expect(actions).toMatch(/\.toBlob\(/);
    expect(actions).toMatch(/"image\/png"/);
  });

  it("requests nothing and loads no picture: no fetch, no image, no frame, no socket, in the part or the file writers", () => {
    const NETWORK = /\bfetch\s*\(|XMLHttpRequest|sendBeacon|new\s+Image\s*\(|<img\b|<iframe|<link\b|<script|<embed|<object|new\s+WebSocket|new\s+EventSource|dangerouslySetInnerHTML|\beval\s*\(|window\.open/;
    for (const [name, text] of [["lib/qr.ts", lib], ["components/kit/qr-actions.tsx", actions]] as const) expect(NETWORK.test(text), name).toBe(false);
    expect(actions).not.toMatch(/\bnew\s+Image\b/);
    expect(actions).not.toMatch(/\.src\s*=/);
  });

  it("uses the kit's dialog for the full-screen view, puts focus back on the button that opened it, and prints through the browser", () => {
    expect(actions).toMatch(/import \{ Dialog \} from "\.\/dialog"/);
    expect(actions).toMatch(/fullButton\.current\?\.focus\(\)/);
    expect(actions).toMatch(/window\.print\(\)/);
    expect(actions).toMatch(/afterprint/);
  });

  it("asks lib/qr.ts's qrPrintStep before it prints, with whether there is a card, and reads which card is marked from the page, so a second row cannot mark a second card", () => {
    expect(actions).toMatch(/qrPrintStep\(/);
    expect(actions).toMatch(/type:\s*"press"[^}]*hasCard:\s*card\.ok/);
    expect(actions).toMatch(/refused/);
    expect(actions).toMatch(/\[data-printing="true"\]/); // the page's own mark, the one thing every row can see
    // window.print is only called inside the effect that runs when a press was allowed
    expect(actions.split("window.print()").length).toBe(2);
  });

  it("takes the mark off when the browser says afterprint, when the fallback time ends, and when the row leaves the page", () => {
    expect(actions).toMatch(/addEventListener\("afterprint"/);
    expect(actions).toMatch(/removeEventListener\("afterprint"/);
    expect(actions).toMatch(/setTimeout\([\s\S]*?QR_PRINT_FALLBACK_MS\)/);
    expect(actions).toMatch(/clearTimeout\(/);
    expect(actions).toMatch(/type:\s*"afterprint"/);
    expect(actions).toMatch(/type:\s*"timeout"/);
    expect(actions).toMatch(/type:\s*"leave"/);
  });

  it("the source checks can fail: they find planted breaks and leave a comment alone", () => {
    const NETWORK = /\bfetch\s*\(|new\s+Image\s*\(|<img\b/;
    for (const planted of ["await fetch(u)", "const i = new Image();", "<img src={x} />"]) expect(NETWORK.test(planted), planted).toBe(true);
    expect(NETWORK.test(code("// we never fetch( here\nconst a = 1;"))).toBe(false);
    for (const planted of ['ctx.fillStyle = "#000000";', 'fill: "rgb(0, 0, 0)"', 'const c = "white";']) {
      expect(/#[0-9a-fA-F]{3,8}\b/.test(planted) || /\brgba?\(\s*\d/.test(planted) || /["'`](black|white)["'`]/.test(planted), planted).toBe(true);
    }
  });
});
