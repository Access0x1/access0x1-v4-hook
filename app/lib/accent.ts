// A BUSINESS'S OWN COLOUR, MEASURED INTO THE FOUR ACCENT ROLES OF EVERY LOOK. A port of ClickReserv's colour maths (apps/clickreserv-next/lib/branding.ts: TEXT_MIN, SURFACE_MIN, relativeLuminance,
// contrastRatio, ratioLabel and the nearest-tone search), fitted to this kit's looks. Every business picks one colour; this file turns it into the four values the stylesheet already reads
// (--color-accent, --color-accent-text, --color-accent-soft, --color-accent-edge), once for light and once for dark, and REPLACES a role with a deeper or lighter tone of the same hue when the
// picked colour cannot do that role's job. Nothing here is a second theme system: the six looks stay as they are, and a business's colour only re-points these four.
//
// The four roles, and the one bar each has to clear (the pairs are the ones tests/contrast.test.ts holds the stylesheet to, in the same words):
//
//   accent       links and buttons. As text on the page and on a panel 4.5:1 (WCAG 1.4.3); as the outline of a focused thing 3:1 against both (1.4.11); as a button's face it has to carry the button's text
//                (below) and its tint's text. When the picked colour fails any of these, the nearest tone of the SAME hue and saturation that passes all of them is used instead.
//   accent-text  the words on a button. White or the kit's ink, whichever reads better on the final accent, at least 4.5:1, measured at the face and at its lit top edge (a look's gloss lightens the top).
//   accent-soft  a light tint behind a label (step numbers, the neutral chip). A tenth of the picked colour over a panel, as a solid colour; the look's own text and the accent have to read on it, 4.5:1.
//   accent-edge  the thickness under a raised button: the stylesheet's own 58% shade of the accent. Nothing is written on it, so it has no bar, and it is derived, never chosen.
//
// WHY ONE ANSWER FOR ALL SIX LOOKS. A visitor can change the look in the footer after the server drew the page, so a value that is right for only the look that was drawn would be wrong a moment
// later. A role is therefore measured against the page, panel and text colours of EVERY look at once (LOOK_COLOURS, held equal to app/globals.css by a test), and the worst of the six decides. The
// result is written as light-dark(a, b), the way the stylesheet writes its own colours, so one inline value serves both modes.
//
// WHAT IT KEEPS OUT. A typed value never reaches a style: parseAccent accepts only #rgb or #rrggbb, and every value written to the page is a #rrggbb that THIS file computed (accentStyle), inside
// light-dark(...). There is no style element, no innerHTML and no way to add a property. Pure and client-safe: no clock, no randomness, no I/O. tests/accent.test.ts.

import { THEMES, type ThemeId } from "./design";

// ── The bars ─────────────────────────────────────────────────────────────────

/** WCAG 1.4.3: normal text. */
export const TEXT_MIN = 4.5;
/** WCAG 1.4.11: the outline of a focused thing, the parts of a control a person has to find. */
export const SURFACE_MIN = 3;
/** How much of the picked colour the soft tint holds, over the panel (ClickReserv's own tenth). */
export const SOFT_ALPHA = 0.1;
/** The share of the accent in the stylesheet's edge: color-mix(in srgb, var(--color-accent) 58%, #000000) (app/globals.css, --color-accent-edge). */
export const EDGE_SHARE = 0.58;
/** The colour the browser's own chooser shows before anything valid has been typed (it cannot show an empty one). Never applied: only a colour the person typed or chose is. */
export const DEFAULT_PICK = "#1a73e8";
/** The longest text the box takes (its maxLength, and the parser's guard: one number for both). Room for "#rrggbb" and spaces round it, as a pasted value often has; anything longer is refused without being looked at. */
export const ACCENT_MAX_CHARS = 64;

/** White, and the kit's ink (the dark look's own text-on-accent colour, --color-accent-text in ledger dark): the two colours a button's words are set in. */
export const WHITE = "#ffffff";
export const INK = "#0a0b0d";
const BLACK = "#000000";

export type Side = "light" | "dark";
export const SIDES: readonly Side[] = ["light", "dark"];

// ── Reading a colour a person typed ──────────────────────────────────────────

export type AccentProblem = "empty" | "format";
export type ParsedAccent = { ok: true; hex: string } | { ok: false; problem: AccentProblem };

/**
 * A colour a person typed or pasted, as `#rrggbb` in lower case, or the reason it is not one. Only `#rgb` and `#rrggbb` are colours here: no name, no rgb(), no url(), no braces, no semicolons,
 * no comment, no hidden or bidirectional character, because whatever is accepted may one day be written into a style. Spaces round it are forgiven (a pasted value often has them) and nothing inside it is.
 */
export function parseAccent(input: string | null | undefined): ParsedAccent {
  if (typeof input !== "string") return { ok: false, problem: "empty" };
  if (input.length > ACCENT_MAX_CHARS) return { ok: false, problem: "format" };
  const text = input.trim();
  if (text.length === 0) return { ok: false, problem: "empty" };
  const m = /^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6})$/.exec(text);
  if (!m) return { ok: false, problem: "format" };
  const digits = (m[1] as string).toLowerCase();
  return { ok: true, hex: `#${digits.length === 3 ? [...digits].map((c) => c + c).join("") : digits}` };
}

/** True when `value` is already the one form a style may carry: seven characters, a hash and six lower-case hex digits. */
export const isAccentHex = (value: unknown): value is string => typeof value === "string" && /^#[0-9a-f]{6}$/.test(value);

// ── Colour maths ─────────────────────────────────────────────────────────────

type Rgb = [number, number, number];

/** The 8-bit channels of a `#rrggbb`. Refuses anything else: a three-digit or misspelt colour read as NaN would pass every `ratio < min` filter without a word. */
const rgbOf = (hex: string): Rgb => {
  if (!isAccentHex(hex)) throw new RangeError("not a #rrggbb colour");
  return [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16)) as Rgb;
};
const hexOf = ([r, g, b]: Rgb): string => `#${[r, g, b].map((c) => Math.round(Math.min(255, Math.max(0, c))).toString(16).padStart(2, "0")).join("")}`;

function luminanceOf(rgb: Rgb): number {
  const [r, g, b] = rgb.map((c) => {
    const v = c / 255;
    return v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4;
  }) as Rgb;
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

/** Luminances already worked out: the tone search asks about the same few colours (the looks' own) thousands of times. Emptied when it grows, so it can never hold more than a few thousand. */
const LUMINANCES = new Map<string, number>();
const LUMINANCES_MAX = 4096;
/** How many luminances are remembered now (a test holds it under LUMINANCES_MAX however many colours are asked about). */
export const luminanceCacheSize = (): number => LUMINANCES.size;

/** WCAG relative luminance of a `#rrggbb` colour, 0 (black) to 1 (white). */
export function relativeLuminance(hex: string): number {
  const known = LUMINANCES.get(hex);
  if (known !== undefined) return known;
  if (LUMINANCES.size >= LUMINANCES_MAX) LUMINANCES.clear();
  const made = luminanceOf(rgbOf(hex));
  LUMINANCES.set(hex, made);
  return made;
}

const ratioOf = (a: number, b: number): number => (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);

/** WCAG contrast ratio of two `#rrggbb` colours, 1 to 21. The one formula of the kit: tests/contrast.test.ts measures the stylesheet with this very function. */
export const contrastRatio = (a: string, b: string): number => ratioOf(relativeLuminance(a), relativeLuminance(b));

/** A ratio for people, CUT (never rounded up) to two decimals: a shown 4.50 is at least 4.5, so a number on the page can never promise more than the colour has. */
export function ratioLabel(ratio: number): string {
  if (!Number.isFinite(ratio) || ratio < 1) throw new RangeError("not a contrast ratio");
  return `${(Math.floor(ratio * 100) / 100).toFixed(2)}:1`;
}

/** `share` (0 to 1) of `top` laid over `bottom`, as a colour: what color-mix(in srgb, top share%, bottom) paints. */
export function mixHex(top: string, bottom: string, share: number): string {
  if (!Number.isFinite(share) || share < 0 || share > 1) throw new RangeError("a share is a number from 0 to 1");
  const [t, b] = [rgbOf(top), rgbOf(bottom)];
  return hexOf([0, 1, 2].map((i) => (b[i] as number) + ((t[i] as number) - (b[i] as number)) * share) as Rgb);
}

function hslOf(hex: string): { h: number; s: number; l: number } {
  const [r, g, b] = rgbOf(hex).map((c) => c / 255) as Rgb;
  const max = Math.max(r, g, b);
  const min = Math.min(r, g, b);
  const l = (max + min) / 2;
  const d = max - min;
  if (d === 0) return { h: 0, s: 0, l };
  const s = d / (1 - Math.abs(2 * l - 1));
  const h = max === r ? ((g - b) / d + 6) % 6 : max === g ? (b - r) / d + 2 : (r - g) / d + 4;
  return { h: h * 60, s: Math.min(1, s), l };
}

/** The 8-bit colour of a hue at a lightness: what a browser would paint. */
function rgbOfHsl(h: number, s: number, l: number): Rgb {
  const c = (1 - Math.abs(2 * l - 1)) * s;
  const x = c * (1 - Math.abs(((h / 60) % 2) - 1));
  const m = l - c / 2;
  const [r, g, b] = h < 60 ? [c, x, 0] : h < 120 ? [x, c, 0] : h < 180 ? [0, c, x] : h < 240 ? [0, x, c] : h < 300 ? [x, 0, c] : [c, 0, x];
  return [r, g, b].map((v) => Math.round(Math.min(255, Math.max(0, ((v as number) + m) * 255)))) as Rgb;
}

const TONE_STEPS = 500;

/**
 * `hex` itself when it passes, else the tone of its hue (same hue and saturation, another lightness) nearest to it that does. `passes` is asked about a COLOUR, the 8-bit one a browser will paint,
 * never about a solved-for luminance: lightness steps of 1/500, walked outward from the picked colour's own, so the first tone that passes is the nearest. Null when no tone passes.
 */
export function nearestTone(hex: string, passes: (colour: string) => boolean): string | null {
  if (passes(hex)) return hex;
  const { h, s, l } = hslOf(hex);
  const start = Math.round(l * TONE_STEPS);
  const tone = (i: number): string | null => {
    if (i < 0 || i > TONE_STEPS) return null;
    const colour = hexOf(rgbOfHsl(h, s, i / TONE_STEPS));
    return passes(colour) ? colour : null;
  };
  for (let d = 0; d <= TONE_STEPS; d++) {
    // The two tones this far away, the nearer one first.
    const darkerIsNearer = l - (start - d) / TONE_STEPS <= (start + d) / TONE_STEPS - l;
    const found = darkerIsNearer ? (tone(start - d) ?? (d > 0 ? tone(start + d) : null)) : (tone(start + d) ?? tone(start - d));
    if (found) return found;
  }
  return null;
}

// ── The looks, as the stylesheet draws them ──────────────────────────────────

/** What an accent role meets in one look and one mode: the page, a panel, the look's text, and (the same in both modes) how glossy a button's face is. */
export type LookColours = { bg: string; surface: string; text: string };
export type LookTable = Record<ThemeId, { light: LookColours; dark: LookColours; gloss: number }>;

/**
 * The colours of the six looks that an accent has to be readable on, copied from app/globals.css (`--color-bg`, `--color-surface`, `--color-text` and `--gloss-top`, as a share from 0 to 1).
 * tests/accent.test.ts reads the stylesheet and fails when one of these drifts from it, and when a look is added to lib/design.ts without a row here.
 */
export const LOOK_COLOURS: LookTable = {
  ledger: { light: { bg: "#ffffff", surface: "#f7f8f9", text: "#0a0b0d" }, dark: { bg: "#0a0b0d", surface: "#141519", text: "#ffffff" }, gloss: 1 },
  bloom: { light: { bg: "#fff6fc", surface: "#ffffff", text: "#222222" }, dark: { bg: "#131313", surface: "#1b1b1b", text: "#f5f5f5" }, gloss: 0.92 },
  studio: { light: { bg: "#f5f5f7", surface: "#ffffff", text: "#1d1d1f" }, dark: { bg: "#000000", surface: "#1c1c1e", text: "#f5f5f7" }, gloss: 0.94 },
  midnight: { light: { bg: "#f5f6fb", surface: "#ffffff", text: "#0f172a" }, dark: { bg: "#0a0c14", surface: "#12151f", text: "#e7e9f4" }, gloss: 0.84 },
  paper: { light: { bg: "#f7f3ec", surface: "#fffdf9", text: "#231f1a" }, dark: { bg: "#171411", surface: "#1f1b17", text: "#f1ebe0" }, gloss: 1 },
  mono: { light: { bg: "#fafafa", surface: "#ffffff", text: "#000000" }, dark: { bg: "#000000", surface: "#0a0a0a", text: "#ededed" }, gloss: 1 },
};

export const ALL_LOOKS: readonly ThemeId[] = THEMES.map((t) => t.id);

// ── The checks ───────────────────────────────────────────────────────────────

export type RoleId = "accent" | "accent-text" | "accent-soft" | "accent-edge";
export const ROLE_IDS: readonly RoleId[] = ["accent", "accent-text", "accent-soft", "accent-edge"];
/** The custom property each role is written to: the stylesheet's own names. */
export const ROLE_TOKENS: Record<RoleId, `--color-${string}`> = {
  accent: "--color-accent",
  "accent-text": "--color-accent-text",
  "accent-soft": "--color-accent-soft",
  "accent-edge": "--color-accent-edge",
};

/** A pair of colours that has to clear a bar. `page`, `panel` and `ring` are the accent's; `button` the button's words; `tint-link` and `tint-text` the soft tint's. */
export type PairId = "page" | "panel" | "ring" | "button" | "tint-link" | "tint-text";
const PAIR_MIN: Record<PairId, number> = { page: TEXT_MIN, panel: TEXT_MIN, ring: SURFACE_MIN, button: TEXT_MIN, "tint-link": TEXT_MIN, "tint-text": TEXT_MIN };
export const PAIR_IDS: readonly PairId[] = ["page", "panel", "ring", "button", "tint-link", "tint-text"];
const ROLE_PAIRS: Record<RoleId, readonly PairId[]> = { accent: ["page", "panel", "ring"], "accent-text": ["button"], "accent-soft": ["tint-link", "tint-text"], "accent-edge": [] };

/** One pair as it measures: the LOWEST ratio of it across the looks that were asked, and the look it was lowest in. */
export type PairCheck = { id: PairId; ratio: number; min: number; pass: boolean; look: ThemeId };

type Colours = { accent: string; text: string; soft: string };

/** Every pair of a set of colours, each at its worst across `looks`. Pure arithmetic over the table: this is the one place a ratio is made. */
function measure(colours: Colours, side: Side, looks: readonly ThemeId[], table: LookTable): Record<PairId, PairCheck> {
  const out = {} as Record<PairId, PairCheck>;
  const lowest = (id: PairId, of: (look: ThemeId) => number) => {
    let worst: { ratio: number; look: ThemeId } | null = null;
    for (const look of looks) {
      const ratio = of(look);
      if (worst === null || ratio < worst.ratio) worst = { ratio, look };
    }
    const found = worst as { ratio: number; look: ThemeId };
    out[id] = { id, ratio: found.ratio, min: PAIR_MIN[id], pass: found.ratio >= PAIR_MIN[id], look: found.look };
  };
  const c = (look: ThemeId) => (table[look] as LookTable[ThemeId])[side];
  lowest("page", (look) => contrastRatio(colours.accent, c(look).bg));
  lowest("panel", (look) => contrastRatio(colours.accent, c(look).surface));
  lowest("ring", (look) => Math.min(contrastRatio(colours.accent, c(look).bg), contrastRatio(colours.accent, c(look).surface)));
  // the words on a button are read at the face and at its lit top edge, which a look's gloss lightens toward white
  lowest("button", (look) => Math.min(contrastRatio(colours.text, colours.accent), contrastRatio(colours.text, mixHex(colours.accent, WHITE, (table[look] as LookTable[ThemeId]).gloss))));
  lowest("tint-link", () => contrastRatio(colours.accent, colours.soft));
  lowest("tint-text", (look) => contrastRatio(c(look).text, colours.soft));
  return out;
}

/** The ink for a button's words: white or the kit's ink, whichever reads better on `face` (measured on the face alone: the lit edge is a further check). */
const betterText = (face: string): string => (contrastRatio(WHITE, face) >= contrastRatio(INK, face) ? WHITE : INK);

// ── The roles ────────────────────────────────────────────────────────────────

export type Role = {
  id: RoleId;
  token: string;
  /** What this role is on the page: a `#rrggbb`. */
  value: string;
  /** True when the colour the business picked could not do this role's job and another tone stands in for it. */
  replaced: boolean;
  /** The pairs the picked colour failed, which are why it was replaced. Empty when nothing was replaced. */
  because: PairCheck[];
  /** The pairs this role's value is held to, each at its worst across the looks, as the page ends up (they all pass, except in the one case `fallback` names). */
  pairs: PairCheck[];
};

export type AccentRoles = {
  side: Side;
  /** The colour as picked, `#rrggbb`. */
  picked: string;
  /** The looks every role was held against. */
  looks: readonly ThemeId[];
  /** How much of the picked colour the soft tint holds, from 0 to 1: SOFT_ALPHA, or thinner when the looks' own text could not be read on a full tint. */
  softShare: number;
  roles: Record<RoleId, Role>;
  /** Every pair as the page ends up, each at its worst across the looks: what a sentence about ANY pair (even one that belongs to another role) quotes. */
  measured: Record<PairId, PairCheck>;
  /** True when no tone of the picked hue could pass at once and black or white stands in (only a table of looks that no single colour can serve makes this happen; the six looks never do). */
  fallback: boolean;
};

/**
 * The four roles for one mode, from a picked colour. The soft tint is made first (a tenth of the colour over the panel, thinned only if the look's own text could not be read on it), then the
 * accent is the nearest tone of the picked colour that reads on the page, a panel and the tint, outlines at 3:1, and carries the words of a button. The words are set in whichever of white and
 * ink reads better, the edge is the stylesheet's own shade. `looks` and `table` default to the six looks as the stylesheet draws them; a test passes a table of its own to prove the search.
 */
export function accentRoles(hex: string, side: Side, looks: readonly ThemeId[] = ALL_LOOKS, table: LookTable = LOOK_COLOURS): AccentRoles {
  const parsed = parseAccent(hex);
  if (!parsed.ok) throw new RangeError(`not a colour: ${parsed.problem}`);
  if (looks.length === 0) throw new RangeError("no look to measure against");
  if (side !== "light" && side !== "dark") throw new RangeError("a mode is light or dark");
  if (looks.some((look) => table[look] === undefined)) throw new RangeError("a look the table does not know");
  const picked = parsed.hex;
  const first = (table[looks[0] as ThemeId] as LookTable[ThemeId])[side];

  // the tint: a tenth of the colour over the panel, thinned in steps of a fiftieth until the text of every look reads on it (a tint of nothing is the panel itself, which the looks already clear)
  const textOnSoft = (soft: string) => looks.every((look) => contrastRatio((table[look] as LookTable[ThemeId])[side].text, soft) >= TEXT_MIN);
  let alpha = SOFT_ALPHA;
  let soft = mixHex(picked, first.surface, alpha);
  while (alpha > 0 && !textOnSoft(soft)) {
    alpha = Math.max(0, Math.round((alpha - 0.02) * 100) / 100);
    soft = mixHex(picked, first.surface, alpha);
  }

  // the accent: the nearest tone of the picked colour for which every pair that depends on it passes (the tint's own text does not depend on it)
  const clears = (face: string) => Object.values(measure({ accent: face, text: betterText(face), soft }, side, looks, table)).every((p) => p.id === "tint-text" || p.pass);
  let accent: string | null = nearestTone(picked, clears);
  let fallback = false;
  if (accent === null) {
    // no tone of this hue serves every look at once: the one of black and white that measures best (a table of looks no single colour can serve; never the six looks)
    fallback = true;
    const worst = (face: string) => Math.min(...Object.values(measure({ accent: face, text: betterText(face), soft }, side, looks, table)).map((p) => p.ratio / p.min));
    accent = worst(BLACK) >= worst(WHITE) ? BLACK : WHITE;
  }

  const text = betterText(accent);
  const edge = mixHex(accent, BLACK, EDGE_SHARE);
  const now = measure({ accent, text, soft }, side, looks, table);
  const before = measure({ accent: picked, text: betterText(picked), soft }, side, looks, table);

  const make = (id: RoleId, value: string, replaced: boolean, failedBefore: readonly PairId[]): Role => ({
    id,
    token: ROLE_TOKENS[id],
    value,
    replaced,
    because: replaced ? failedBefore.map((p) => before[p]).filter((p) => !p.pass) : [],
    pairs: ROLE_PAIRS[id].map((p) => now[p]),
  });
  const accentChanged = accent !== picked;
  return {
    side,
    picked,
    looks,
    softShare: alpha,
    fallback,
    measured: now,
    roles: {
      accent: make("accent", accent, accentChanged, ["page", "panel", "ring", "button", "tint-link"]),
      "accent-text": make("accent-text", text, false, []),
      "accent-soft": make("accent-soft", soft, alpha < SOFT_ALPHA, ["tint-text"]),
      "accent-edge": make("accent-edge", edge, false, []),
    },
  };
}

/** Both modes at once: what a business sees in light and in dark. */
export function accentAudit(hex: string, looks: readonly ThemeId[] = ALL_LOOKS, table: LookTable = LOOK_COLOURS): Record<Side, AccentRoles> {
  return { light: accentRoles(hex, "light", looks, table), dark: accentRoles(hex, "dark", looks, table) };
}

/**
 * The values a wrapper element carries: each of the four tokens as `light-dark(<light>, <dark>)`, the way the stylesheet writes its own colours. An empty object for anything that is not a
 * colour (a business with no colour of its own keeps the look exactly as it is). Every value is built from `#rrggbb` this file computed, never from the typed text, so no input can add a property.
 */
export function accentStyle(hex: string | null | undefined): Record<string, string> {
  const parsed = parseAccent(hex);
  if (!parsed.ok) return {};
  const { light, dark } = accentAudit(parsed.hex);
  const style: Record<string, string> = {};
  for (const id of ROLE_IDS) style[ROLE_TOKENS[id]] = `light-dark(${light.roles[id].value}, ${dark.roles[id].value})`;
  return style;
}

/** The applied roles measured against ONE look, in one mode: what a visitor sees after choosing that look. `hex` is picked once for all the looks, as the page applies it. */
export function accentOnLook(hex: string, side: Side, look: ThemeId, table: LookTable = LOOK_COLOURS): Record<PairId, PairCheck> {
  const applied = accentRoles(hex, side, ALL_LOOKS, table);
  return measure({ accent: applied.roles.accent.value, text: applied.roles["accent-text"].value, soft: applied.roles["accent-soft"].value }, side, [look], table);
}

/** The pair of a measurement that is tightest against its own bar (the least ratio over its minimum): the one number to say for a look. */
export function tightest(pairs: Record<PairId, PairCheck>): PairCheck {
  return PAIR_IDS.map((id) => pairs[id]).reduce((a, b) => (b.ratio / b.min < a.ratio / a.min ? b : a));
}

// ── What the picker says ─────────────────────────────────────────────────────

/**
 * What the box holds: nothing (use the look as it is), the beginning of a colour still being typed (a # and up to five digits that are not yet a colour: not an error), something that can never be a
 * colour (and why), or a colour (and how it measures).
 */
export type AccentChoice = { kind: "empty" } | { kind: "typing" } | { kind: "wrong"; problem: AccentProblem } | { kind: "ok"; hex: string; audit: Record<Side, AccentRoles> };

/** True for a # and nought to five hex digits other than three: text a person is on the way to making into a colour. (Three digits is already a colour.) */
const isBeginning = (text: string): boolean => /^#[0-9a-fA-F]{0,5}$/.test(text.trim());

export function accentFromText(text: string): AccentChoice {
  const parsed = parseAccent(text);
  if (parsed.ok) return { kind: "ok", hex: parsed.hex, audit: accentAudit(parsed.hex) };
  if (parsed.problem === "empty") return { kind: "empty" };
  return isBeginning(text) ? { kind: "typing" } : { kind: "wrong", problem: parsed.problem };
}

/** What the picker hands to the app when the person is done with the box: the colour when it holds one, null when it was emptied (the look stays), and undefined while it holds something that is not a colour (nothing is handed over). */
export function accentToHandOver(choice: AccentChoice): string | null | undefined {
  return choice.kind === "ok" ? choice.hex : choice.kind === "empty" ? null : undefined;
}

/** What a picker remembers between keys: the text in its box and the last colour that box held (what the browser's chooser shows while the text is not a colour). */
export type PickerState = { text: string; lastGood: string };

/**
 * One edit of the box, as a pure step: the new state and what to hand the app. A whole `#rrggbb` is handed at once (pasted, or from the browser's chooser); an emptied box hands null; anything
 * else hands nothing, so a half-typed colour (`#2a6` on the way to `#2a6b9c`, which would read as `#22aa66`) never reaches the app, and a typo never wipes the app's colour. Leaving the box
 * (pickerCommit) hands over a three-digit colour the person finished.
 */
export function pickerStep(state: PickerState, next: string): PickerState & { handed: string | null | undefined } {
  const made = accentFromText(next);
  const lastGood = made.kind === "ok" ? made.hex : state.lastGood;
  const whole = made.kind === "ok" && next.trim().length === 7;
  return { text: next, lastGood, handed: whole ? made.hex : made.kind === "empty" ? null : undefined };
}

/** What to hand the app when the person leaves the box or presses Enter: the colour if the box holds one (three digits too), null if it is empty, else nothing. */
export const pickerCommit = (state: PickerState): string | null | undefined => accentToHandOver(accentFromText(state.text));

/** The value the browser's own colour box is given: always a #rrggbb it can show (the last good colour while the typed text is not one). */
export function nativeColourValue(choice: AccentChoice, lastGood: string): string {
  return choice.kind === "ok" ? choice.hex : lastGood;
}

export type AccentWords = {
  title: string;
  boxLabel: string;
  boxHint: string;
  /** An example of what to type, shown in the empty box (a colour, so it is the same in every language). */
  boxPlaceholder: string;
  pickLabel: string;
  empty: string;
  /** Shown while a colour is still being typed: not an error. */
  typing: string;
  wrong: string;
  previewTitle: string;
  previewButton: string;
  previewLink: string;
  previewChip: string;
  previewLabels: Record<Side, string>;
  sideName: Record<Side, string>;
  roleName: Record<RoleId, string>;
  pairName: Record<PairId, string>;
  deeper: string;
  lighter: string;
  passes: string;
  fails: string;
  /** The word on a role's mark when it passes, and when a tone had to stand in for the picked colour. */
  badgePass: string;
  badgeChanged: string;
  /** The word on a role's mark when it has no check at all (the edge: nothing is written on it). */
  badgeNone: string;
  /** {role} {side} {value} */
  kept: string;
  /** {role} {side} {picked} {value} {direction} {pair} {before} {min} {after} */
  changed: string;
  /** {role} {side} {value} {ratio} {look} */
  text: string;
  /** {role} {side} {value} {percent} */
  soft: string;
  /** {role} {side} {value} {percent} {from} */
  softThinned: string;
  /** {role} {side} {value} */
  edge: string;
  /** {pair} {ratio} {min} {verdict} {look} */
  pairLine: string;
  /** {look} {light} {dark} */
  lookLine: string;
  looksTitle: string;
};

const EN: AccentWords = {
  title: "Try a colour",
  boxLabel: "Your colour, as a # and three or six letters or digits",
  boxPlaceholder: DEFAULT_PICK,
  boxHint: "For example #1a73e8. Leave it empty to keep the look as it is.",
  pickLabel: "Pick a colour",
  empty: "No colour of your own: the look is shown as it is.",
  typing: "Keep typing: a colour is a # and three or six letters or digits.",
  wrong: "That is not a colour. Type a # and three or six letters or digits from 0 to 9 and a to f, like #1a73e8.",
  previewTitle: "How it looks",
  previewButton: "Book now",
  previewLink: "A link",
  previewChip: "Label",
  previewLabels: { light: "In light mode", dark: "In dark mode" },
  sideName: { light: "light mode", dark: "dark mode" },
  roleName: { accent: "Links and buttons", "accent-text": "Words on a button", "accent-soft": "Tint behind a label", "accent-edge": "Edge under a button" },
  pairName: { page: "as text on the page", panel: "as text on a panel", ring: "as an outline", button: "button words on the button", "tint-link": "as text on its tint", "tint-text": "the look's own text on the tint" },
  deeper: "deeper",
  lighter: "lighter",
  passes: "passes",
  fails: "fails",
  badgePass: "Passes",
  badgeChanged: "Adjusted",
  badgeNone: "No minimum",
  kept: "{role}, {side}: your colour {value} is used as you picked it.",
  changed: "{role}, {side}: your colour {picked} measures {before} {pair}, and needs {min}:1, so a {direction} tone of the same hue, {value}, is used instead. It measures {after}.",
  text: "{role}, {side}: {value}, whichever of white and ink reads better on the button. It measures {ratio}, lowest in {look}.",
  soft: "{role}, {side}: {value}, {percent}% of your colour mixed into the {look} panel colour.",
  softThinned: "{role}, {side}: {value}, {percent}% of your colour mixed into the {look} panel colour, thinner than {from}% so the look's own text stays readable on it.",
  edge: "{role}, {side}: {value}, the button's own darker shade of the colour. Nothing is written on it, so it has no minimum.",
  pairLine: "{pair}: {ratio}, needs {min}:1, {verdict}, lowest in {look}.",
  lookLine: "{look}: the tightest check is {light} in light mode and {dark} in dark mode.",
  looksTitle: "Every look, measured",
};

const ES: AccentWords = {
  title: "Prueba un color",
  boxLabel: "Tu color, con # y tres o seis letras o dígitos",
  boxPlaceholder: DEFAULT_PICK,
  boxHint: "Por ejemplo #1a73e8. Déjalo vacío para dejar el estilo como está.",
  pickLabel: "Elige un color",
  empty: "Sin color propio: se muestra el estilo tal como es.",
  typing: "Sigue escribiendo: un color es un # y tres o seis letras o dígitos.",
  wrong: "Eso no es un color. Escribe # y tres o seis letras o dígitos del 0 al 9 y de la a a la f, como #1a73e8.",
  previewTitle: "Así se ve",
  previewButton: "Reservar",
  previewLink: "Un enlace",
  previewChip: "Etiqueta",
  previewLabels: { light: "En modo claro", dark: "En modo oscuro" },
  sideName: { light: "modo claro", dark: "modo oscuro" },
  roleName: { accent: "Enlaces y botones", "accent-text": "Texto de un botón", "accent-soft": "Tinte detrás de una etiqueta", "accent-edge": "Borde bajo un botón" },
  pairName: { page: "como texto en la página", panel: "como texto en un panel", ring: "como contorno", button: "el texto del botón sobre el botón", "tint-link": "como texto sobre su tinte", "tint-text": "el texto del estilo sobre el tinte" },
  deeper: "más oscuro",
  lighter: "más claro",
  passes: "cumple",
  fails: "no cumple",
  badgePass: "Cumple",
  badgeChanged: "Ajustado",
  badgeNone: "Sin mínimo",
  kept: "{role}, {side}: se usa tu color {value} tal como lo elegiste.",
  changed: "{role}, {side}: tu color {picked} mide {before} {pair} y necesita {min}:1, así que se usa en su lugar un tono {direction} del mismo matiz, {value}. Mide {after}.",
  text: "{role}, {side}: {value}, el blanco o la tinta que mejor se lee sobre el botón. Mide {ratio}, lo más bajo en {look}.",
  soft: "{role}, {side}: {value}, el {percent}% de tu color mezclado con el color del panel de {look}.",
  softThinned: "{role}, {side}: {value}, el {percent}% de tu color mezclado con el color del panel de {look}, más fino que el {from}% para que el texto del estilo se lea sobre él.",
  edge: "{role}, {side}: {value}, el tono más oscuro de tu color que lleva el botón por debajo. No lleva texto, así que no tiene mínimo.",
  pairLine: "{pair}: {ratio}, necesita {min}:1, {verdict}, lo más bajo en {look}.",
  lookLine: "{look}: la comprobación más justa es {light} en modo claro y {dark} en modo oscuro.",
  looksTitle: "Cada estilo, medido",
};

export const ACCENT_WORDS_EN: AccentWords = EN;
export const ACCENT_WORDS_ES: AccentWords = ES;
/** The picker's words in a language: Spanish, else English. */
export const accentWords = (locale: string): AccentWords => (locale === "es" ? ES : EN);

/** Fills `{name}` holes in a sentence. A hole with no value is left as it is, so a missing word shows. */
export const fill = (template: string, values: Record<string, string | number>): string => template.replace(/\{(\w+)\}/g, (hole, key: string) => (Object.prototype.hasOwnProperty.call(values, key) ? String(values[key]) : hole));

const lookName = (id: ThemeId): string => THEMES.find((t) => t.id === id)?.name ?? id;
const minLabel = (min: number): string => `${min}`;

/** One pair, in a sentence with its number. */
export function pairSentence(check: PairCheck, words: AccentWords): string {
  return fill(words.pairLine, { pair: capital(words.pairName[check.id]), ratio: ratioLabel(check.ratio), min: minLabel(check.min), verdict: check.pass ? words.passes : words.fails, look: lookName(check.look) });
}

const capital = (text: string): string => text.charAt(0).toUpperCase() + text.slice(1);

/** One role in one mode, in a sentence that says what is used and, when it is not the picked colour, why and what it measures now. */
export function roleSentence(roles: AccentRoles, id: RoleId, words: AccentWords): string {
  const role = roles.roles[id];
  const base = { role: words.roleName[id], side: words.sideName[roles.side], value: role.value, look: lookName(roles.looks[0] as ThemeId) };
  if (id === "accent") {
    if (!role.replaced) return fill(words.kept, base);
    const first = role.because[0] as PairCheck;
    const direction = relativeLuminance(role.value) < relativeLuminance(roles.picked) ? words.deeper : words.lighter;
    // what the sentence says the replacement measures is its ratio in the SAME pair it names, never the lowest of some other
    return fill(words.changed, { ...base, picked: roles.picked, direction, pair: words.pairName[first.id], before: ratioLabel(first.ratio), min: minLabel(first.min), after: ratioLabel(roles.measured[first.id].ratio) });
  }
  if (id === "accent-text") return fill(words.text, { ...base, ratio: ratioLabel(role.pairs[0]?.ratio ?? 0), look: lookName((role.pairs[0] as PairCheck).look) });
  if (id === "accent-soft") {
    const percent = Math.round(roles.softShare * 100);
    return role.replaced ? fill(words.softThinned, { ...base, percent, from: Math.round(SOFT_ALPHA * 100) }) : fill(words.soft, { ...base, percent });
  }
  return fill(words.edge, base);
}

/** The lines the picker and the demo show for one mode: one sentence for each of the four roles. */
export const roleSentences = (roles: AccentRoles, words: AccentWords): { id: RoleId; replaced: boolean; state: LineState; text: string }[] =>
  ROLE_IDS.map((id) => ({ id, replaced: roles.roles[id].replaced, state: ROLE_PAIRS[id].length === 0 ? "none" : roles.roles[id].replaced ? "changed" : "pass", text: roleSentence(roles, id, words) }));

/** What a role's mark says: it passed its checks, a tone stood in for the colour, or it has no check (the edge). */
export type LineState = "pass" | "changed" | "none";

/** The applied roles in every look, one sentence for each: the tightest check in light and in dark. */
export function lookSentences(hex: string, words: AccentWords, table: LookTable = LOOK_COLOURS): { look: ThemeId; text: string }[] {
  return ALL_LOOKS.map((look) => {
    const light = tightest(accentOnLook(hex, "light", look, table));
    const dark = tightest(accentOnLook(hex, "dark", look, table));
    return { look, text: fill(words.lookLine, { look: lookName(look), light: ratioLabel(light.ratio), dark: ratioLabel(dark.ratio) }) };
  });
}
