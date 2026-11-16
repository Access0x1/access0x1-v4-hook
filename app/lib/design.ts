// THE LIMITS THE DESIGN KEEPS, as data the pages are built from and the tests read. A rule that is only a sentence in a README is a wish.
//
//   Miller's law   people hold about seven things at once: the navigation has at most 7 items and any group on a page at most 5.
//   Hick's law     the time to choose grows with the number of choices: one decision never offers more than 3, and a page has ONE primary action.
//   Frequency      the most used action is the first page, the biggest button and the first item in its list (see NAV and the Merchant page).
//   Jakob's law    people expect this to work like the other sites they use: a header with the way to connect a wallet at the top right, a
//                  navigation that shows where you are, buttons that look like buttons, labels above fields.

import type { AreaId } from "./areas";

export const LIMITS = { nav: 7, group: 5, choices: 3, primaryPerPage: 1 } as const;

/** The icons the pages use, drawn inline (components/icons.tsx): no image file, no icon font, nothing to fetch. */
export type IconName =
  | "coin"
  | "store"
  | "code"
  | "shield"
  | "download"
  | "plus"
  | "eye"
  | "check"
  | "alert"
  | "help"
  | "copy"
  | "arrow"
  | "image"
  | "video"
  | "play"
  | "close"
  | "left"
  | "right"
  | "calendar"
  | "truck"
  | "receipt"
  | "table"
  | "steps"
  | "tag"
  | "bell"
  | "form"
  | "share"
  | "print"
  | "user"
  | "clock"
  | "pin"
  | "star"
  | "box"
  | "home"
  | "chart"
  | "plug"
  | "more"
  | "up"
  | "down"
  | "search"
  | "info"
  | "link"
  | "panel"
  | "mail"
  | "minus"
  | "qr"
  | "sliders";

/**
 * The navigation: one item per area (lib/areas.ts: Customer, Merchant, Features), the most used first (a person paying), then what only a careful
 * person reads. An area names its own pages in a second row (components/area-nav.tsx). `plain`: a static page, not a route. The static Claim page
 * is linked from the Merchant pages and the footer, not from here.
 */
export const NAV: readonly { href: string; label: string; area?: AreaId; plain?: true }[] = [
  { href: "/", label: "Customer", area: "customer" },
  { href: "/merchant", label: "Merchant", area: "merchant" },
  { href: "/features", label: "Features", area: "features" },
  { href: "/api", label: "API" },
  { href: "/verify", label: "Verify" },
];

/**
 * THE LOOKS. A theme is one block of variables in app/globals.css (tests/contrast.test.ts holds the stylesheet to this list and measures the
 * colours of every one of them, light and dark). The first is the default. A person's choice is a cookie, so the server renders their look
 * with the first byte and the page never flashes the wrong one.
 */
export const THEMES = [
  { id: "ledger", name: "Ledger", about: "White, one bold blue, big plain numbers. The default." },
  { id: "bloom", name: "Bloom", about: "Soft pink, very round cards, a swap card in the middle." },
  { id: "studio", name: "Studio", about: "Warm greys and one blue, in system type." },
  { id: "midnight", name: "Midnight", about: "Ink-blue darks and an indigo glow." },
  { id: "paper", name: "Paper", about: "Warm paper, serif headings, a terracotta accent." },
  { id: "mono", name: "Mono", about: "Black and white, monospaced, hard edges." },
] as const;
export type ThemeId = (typeof THEMES)[number]["id"];
export const DEFAULT_THEME: ThemeId = "ledger";
export const SCHEMES = ["auto", "light", "dark"] as const;
export type Scheme = (typeof SCHEMES)[number];
export const THEME_COOKIE = "kit-theme";
export const SCHEME_COOKIE = "kit-scheme";
export const isTheme = (value: unknown): value is ThemeId => THEMES.some((t) => t.id === value);
export const isScheme = (value: unknown): value is Scheme => SCHEMES.some((s) => s === value);

/** The record's checks as chunks a person can take in at once (each at most LIMITS.group), in the order they are read. */
export const CHECK_GROUPS: readonly { id: string; title: string; checks: readonly string[] }[] = [
  { id: "network", title: "Network", checks: ["chain", "wallet-chain"] },
  { id: "router", title: "Router", checks: ["router-code", "router-impl", "router-impl-code", "router-owner"] },
  { id: "lanes", title: "Lanes and USDC", checks: ["lanes-address", "lanes-code", "lanes-impl", "lanes-impl-code", "usdc-code"] },
  { id: "uniswap", title: "Uniswap", checks: ["uniswap-pm-code", "uniswap-pm-owner", "uniswap-quoter-code", "uniswap-quoter-pm"] },
];

export type ToolId = "register" | "read" | "claim";
export type Tool = { id: ToolId; open: boolean; primary: boolean };

/**
 * The merchant tools, in the order they are USED (frequency of use), with ONE of them primary at any time (staging, Hick).
 *   - A new merchant has one thing to do: register. The other two wait, closed, until there is a merchant.
 *   - A merchant reads what the router holds for it far more often than it registers, so Read comes first and Register goes last, closed.
 *   - A merchant that has just seen it is owed something has one thing to do next: claim it. Claim becomes the primary IN PLACE, so
 *     nothing moves under the reader's eyes after they press Read.
 * `owed` is null until the merchant has been read.
 */
export function orderTools(state: { configured: boolean; owed: bigint | null }): Tool[] {
  if (!state.configured) {
    return [
      { id: "register", open: true, primary: true },
      { id: "read", open: false, primary: false },
      { id: "claim", open: false, primary: false },
    ];
  }
  const owedSomething = state.owed !== null && state.owed > BigInt(0);
  return [
    { id: "read", open: true, primary: !owedSomething },
    { id: "claim", open: true, primary: owedSomething },
    { id: "register", open: false, primary: false },
  ];
}

/** Miller: a long hex value is shown as its first six and last four characters; the whole one is in its title and a press away (Copy). */
export const shortHex = (value: string): string => (/^0x[0-9a-fA-F]{12,}$/.test(value) ? value.slice(0, 6) + "\u2026" + value.slice(-4) : value);

/** The staggered entrance of a panel's children: the index is capped so the last one still shows within the Doherty threshold (tests/design.test.ts). */
export const STAGGER_MAX = 4;
export const stagger = (index: number): { "--i": number } => ({ "--i": Math.max(0, Math.min(STAGGER_MAX, Math.trunc(index))) });
