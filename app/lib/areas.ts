// THE THREE FAMILIES OF PAGES, as data the navigation is built from and the tests read.
//
//   Customer   what a person paying, booking or ordering sees.
//   Merchant   what the business sees: a dashboard, with a sidebar of its hubs (grouped by what a business does: run the day, keep its catalog, look
//              at money, set things up). A hub is one page in the sidebar that holds up to five pages of its own as tabs under the title: that is how a
//              dashboard with many pages keeps a sidebar of seven.
//   Features   each part of the kit alone, in every state: the Customer and Merchant pages are built from these, so a person who has seen
//              one page knows the next. (The list of features is lib/features.ts; its pages are /features/<name>.)
//
// Miller's law holds at every level: the header names the areas (lib/design.ts NAV, at most seven), an area names its pages in groups of at most
// five, a sidebar shows at most seven pages in all, and a hub holds at most five tabs. A page of the kit is a tab of a hub, never a new sidebar page:
// there is no room for one (tests/areas.test.ts holds every one of these).

import type { IconName } from "./design";

export type AreaId = "customer" | "merchant" | "features";
/** A page inside a hub: shown as a tab under the page's title, and marked as the current one by aria-current. */
export type Tab = { href: string; label: string };
/**
 * `tabs`: the page is a hub. Its own `href` is the hub's address (a route that opens the first tab); each tab is a route under it. The sidebar links to
 * the first tab and marks the hub as the current page whichever tab is open.
 */
export type Page = { href: string; label: string; icon?: IconName; tabs?: readonly Tab[] };
/** A chunk of an area's pages (at most five). `title` is null for an untitled first group. */
export type Group = { title: string | null; pages: readonly Page[] };
/** `sidebar`: the pages are a sidebar down the left of a dashboard, not a second row under the header. */
export type Area = { id: AreaId; label: string; about: string; home: string; groups: readonly Group[]; sidebar?: true };

export const AREAS: readonly Area[] = [
  {
    id: "customer",
    label: "Customer",
    about: "What a person paying, booking or ordering sees.",
    home: "/",
    groups: [
      {
        title: null,
        pages: [
          { href: "/", label: "Pay" },
          { href: "/book", label: "Book" },
          { href: "/track", label: "Track" },
          { href: "/shop", label: "Shop" },
          { href: "/receipt", label: "Receipt" },
        ],
      },
    ],
  },
  {
    id: "merchant",
    label: "Merchant",
    about: "What the business sees: its money, its customers, its content and what it connects.",
    home: "/merchant",
    sidebar: true,
    groups: [
      { title: null, pages: [{ href: "/merchant", label: "Overview", icon: "home" }] },
      {
        title: "Run",
        pages: [
          {
            href: "/merchant/desk",
            label: "Desk",
            icon: "calendar",
            tabs: [
              { href: "/merchant/desk/calendar", label: "Calendar" },
              { href: "/merchant/desk/orders", label: "Orders" },
            ],
          },
          { href: "/merchant/catalog", label: "Catalog", icon: "box", tabs: [{ href: "/merchant/catalog/media", label: "Media" }] },
        ],
      },
      {
        title: "Earn",
        pages: [
          {
            href: "/merchant/money",
            label: "Money",
            icon: "coin",
            tabs: [
              { href: "/merchant/money/sales", label: "Sales" },
              { href: "/merchant/money/payouts", label: "Payouts" },
            ],
          },
        ],
      },
      { title: "Set up", pages: [{ href: "/merchant/settings", label: "Settings", icon: "sliders", tabs: [{ href: "/merchant/settings/connections", label: "Connections" }] }] },
    ],
  },
  {
    id: "features",
    label: "Features",
    about: "Each part of the kit alone, in every state.",
    home: "/features",
    groups: [],
  },
];

/** Every page of an area, in the order a person reads them. */
export const pagesOf = (area: Area): Page[] => area.groups.flatMap((group) => [...group.pages]);

/** A path without its query, its hash or a trailing slash ("/" stays "/"). */
export const clean = (raw: string): string => {
  const path = (raw.split(/[?#]/)[0] ?? "/").replace(/\/+$/, "");
  return path === "" ? "/" : path;
};

/** True when `path` is `base` or sits under it. "/" is only itself. */
const at = (path: string, base: string): boolean => path === base || (base !== "/" && path.startsWith(`${base}/`));

/** The area a path belongs to, or null (the API and Verify pages belong to none). */
export function areaOf(raw: string): AreaId | null {
  const path = clean(raw);
  if (at(path, "/merchant")) return "merchant";
  if (at(path, "/features")) return "features";
  const customer = AREAS.find((a) => a.id === "customer");
  return customer && pagesOf(customer).some((p) => at(path, p.href)) ? "customer" : null;
}

/** The page of an area that a path is on: the longest href that is the path or a parent of it, so /merchant/money/sales is the Money hub, not Overview. */
export function pageOf(raw: string): Page | null {
  const path = clean(raw);
  let best: Page | null = null;
  for (const area of AREAS) for (const page of pagesOf(area)) if (at(path, page.href) && (best === null || page.href.length > best.href.length)) best = page;
  return best;
}

/** The hub a path is in and the tab it is on, or null when the page is not a hub's (a tab is the longest tab address that is the path or a parent of it). */
export function tabOf(raw: string): { hub: Page; tab: Tab } | null {
  const path = clean(raw);
  const hub = pageOf(path);
  if (!hub?.tabs) return null;
  let best: Tab | null = null;
  for (const tab of hub.tabs) if (at(path, tab.href) && (best === null || tab.href.length > best.href.length)) best = tab;
  return best ? { hub, tab: best } : null;
}

/** Where a page's link in a sidebar goes: a hub opens on its first tab, any other page on itself. */
export const opensAt = (page: Page): string => page.tabs?.[0]?.href ?? page.href;
