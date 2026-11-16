// A SMALL CSS READER for the tests that hold the stylesheet to its rules: rules with the at-rules they sit in, declarations by property,
// the variables of a block, and the colours of every theme in light and in dark. Not a general parser: it reads app/globals.css, which is
// written in plain CSS (no nesting), and fails loudly in the tests if that stops being true.

export type Rule = { selector: string; body: string; context: string[] };

export const strip = (css: string) => css.replace(/\/\*[\s\S]*?\*\//g, "");
export const norm = (text: string) => text.replace(/\s+/g, " ").trim();

export function parse(css: string, context: string[] = []): Rule[] {
  const rules: Rule[] = [];
  let i = 0;
  while (i < css.length) {
    const open = css.indexOf("{", i);
    if (open < 0) break;
    const head = norm(css.slice(i, open));
    let depth = 1;
    let j = open + 1;
    while (j < css.length && depth > 0) {
      if (css[j] === "{") depth++;
      else if (css[j] === "}") depth--;
      j++;
    }
    const inner = css.slice(open + 1, j - 1);
    if (head.startsWith("@media") || head.startsWith("@supports")) rules.push(...parse(inner, [...context, head]));
    else rules.push({ selector: head, body: inner, context });
    i = j;
  }
  return rules;
}

/** The value of a property in a rule body, or null. `animation` does not match `animation-delay`. */
export const decl = (body: string, prop: string): string | null => {
  const m = new RegExp(`(?:^|[;{\\s])${prop}\\s*:\\s*([^;]+)`).exec(body);
  return m ? norm(m[1] as string) : null;
};

/** The custom properties a block declares. */
export const tokens = (body: string) => Object.fromEntries([...body.matchAll(/(--[a-z0-9-]+)\s*:\s*([^;]+);/g)].map((m) => [m[1] as string, norm(m[2] as string)])) as Record<string, string>;

export const px = (value: string | undefined): number => {
  const m = /^(-?[\d.]+)(px|rem)$/.exec(value ?? "");
  return m ? Number(m[1]) * (m[2] === "rem" ? 16 : 1) : NaN;
};
export const ms = (value: string | undefined): number => {
  const m = /^([\d.]+)(ms|s)$/.exec(value ?? "");
  return m ? Number(m[1]) * (m[2] === "s" ? 1000 : 1) : NaN;
};

/** Splits on commas that are not inside parentheses: a transition list, a box-shadow list. */
export const items = (value: string): string[] => {
  const out: string[] = [];
  let depth = 0;
  let cur = "";
  for (const ch of value) {
    if (ch === "(") depth++;
    if (ch === ")") depth--;
    if (ch === "," && depth === 0) {
      out.push(norm(cur));
      cur = "";
    } else cur += ch;
  }
  return [...out, norm(cur)].filter(Boolean);
};

export const DEFAULT_THEME = "ledger";
/** Every colour token a theme must set itself, so none of one theme's palette leaks into another. */
export const COLOR_TOKENS = ["bg", "surface", "text", "muted", "border", "line", "accent", "accent-text", "accent-soft", "ok", "ok-bg", "warn", "warn-bg", "bad", "bad-bg"] as const;

export type Side = Record<string, string>;
export type ThemeColours = { own: string[]; light: Side; dark: Side; character: Record<string, string> };

/**
 * The colours of every theme, light and dark. The default theme is the :root block; another is :root[data-theme="x"]. A colour is
 * `light-dark(#aaaaaa, #bbbbbb)` or one hex for both. `own` lists the colour tokens the theme declares itself; `character` is every
 * non-colour variable the theme ends up with (its own, or the default's).
 */
export function themes(css: string): Record<string, ThemeColours> {
  const rules = parse(strip(css));
  const base = tokens((rules.find((r) => r.selector === ":root" && r.context.length === 0) as Rule).body);
  const blocks: [string, Record<string, string>][] = [[DEFAULT_THEME, base]];
  for (const r of rules) {
    const m = /^:root\[data-theme="([a-z]+)"\]$/.exec(r.selector);
    if (m && r.context.length === 0) blocks.push([m[1] as string, tokens(r.body)]);
  }
  const out: Record<string, ThemeColours> = {};
  for (const [name, own] of blocks) {
    const all = { ...base, ...own };
    const light: Side = {};
    const dark: Side = {};
    for (const [key, value] of Object.entries(all)) {
      if (!key.startsWith("--color-")) continue;
      const pair = /^light-dark\(\s*(#[0-9a-fA-F]{6})\s*,\s*(#[0-9a-fA-F]{6})\s*\)$/.exec(value);
      const single = /^(#[0-9a-fA-F]{6})$/.exec(value);
      const name2 = key.slice("--color-".length);
      if (pair) {
        light[name2] = pair[1] as string;
        dark[name2] = pair[2] as string;
      } else if (single) {
        light[name2] = single[1] as string;
        dark[name2] = single[1] as string;
      }
    }
    out[name] = {
      own: Object.keys(own).filter((k) => k.startsWith("--color-")).map((k) => k.slice("--color-".length)),
      light,
      dark,
      character: Object.fromEntries(Object.entries(all).filter(([k]) => !k.startsWith("--color-"))),
    };
  }
  return out;
}
