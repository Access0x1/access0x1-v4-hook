"use client";

// THE PAGES MENU: on a wide screen the bar holds the pool's own links, the exit, and one More button for the rest, so it stays one row
// (owner, 2026-12-05: ten links broke into three); on a phone everything folds behind one button drawn as two lines (owner, 2026-11-20:
// two lines, not three), which turns into a cross while open. The exit link is in it too, and every page also shows it under its title.
// Each link names this load's network (net-link.tsx NetA), so the pick goes with a person from page to page. WHICH LINKS follow it too
// (second review of the switch): given `byNet`, the menu draws the list of this load's network once the page runs (Verified humans only
// where a pot is named, Pay privately only where a privateSwap is), and `links` (the test network's list) before that.

import { useState } from "react";
import type { NetKey } from "../net";
import { NetA, useLoadNet } from "./net-link";

/** `realMoney`: a page that is real money by itself, whatever the switch names (components/site.ts ownMoneyMark): drawn beside its label. */
export type MenuLink = { href: string; label: string; exit?: boolean; realMoney?: string };

/** The pages that stay in the bar itself, in the order a person uses them (read the pool, put money in, lend or bring a stock; the exit
 *  closes the row); every other page is behind More. */
const IN_BAR = /\/(pool|money|lend)\/$/;
export const inBar = (l: MenuLink): boolean => l.exit === true || IN_BAR.test(l.href);

/** One thin outline icon per page (owner, 2026-12-05: the menu the way base.org draws it: a section heading, then each item one thin
 *  outline icon and its name, nothing else). Drawn here, 24 px grid, 1.5 stroke, in the text's own colour. */
const ICON_PATHS: [RegExp, string][] = [
  [/\/pool\/$/, "M3 15c3 0 3-2 6-2s3 2 6 2 3-2 6-2M3 19c3 0 3-2 6-2s3 2 6 2 3-2 6-2M12 3v7m-3-3 3 3 3-3"],
  [/\/money\/$/, "M12 8v8M8 12h8M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0Z"],
  [/\/lend\/$/, "M7 7h11l-3-3M17 17H6l3 3"],
  [/\/borrow\/$/, "M4 20h16M7 16V10M12 16V6M17 16v-3"],
  [/\/curators\/$/, "M9 11a3 3 0 1 0 0-6 3 3 0 0 0 0 6ZM3 20a6 6 0 0 1 12 0M16 5a3 3 0 0 1 0 6M18 14a5 5 0 0 1 3 6"],
  [/\/sign\/$/, "M4 7h10M18 7h2M4 17h4M12 17h8M16 5v4M10 15v4"],
  [/\/human\/$/, "M12 11a4 4 0 1 0 0-8 4 4 0 0 0 0 8ZM5 21a7 7 0 0 1 10-6.3M15 19l2 2 4-4"],
  [/\/private\/$/, "M6 11h12v10H6zM8.5 11V8a3.5 3.5 0 0 1 7 0v3"],
  [/\/share\/$/, "M21 3 10 14M21 3l-7 18-4-7-7-4 18-7Z"],
  [/\/exit\/$/, "M14 4h5v16h-5M10 8l-4 4 4 4M6 12h10"],
];
function Icon({ href }: { href: string }) {
  const d = ICON_PATHS.find(([re]) => re.test(href))?.[1];
  if (!d) return null;
  return (
    <svg className="menu-icon" viewBox="0 0 24 24" width="22" height="22" fill="none" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
      <path d={d} />
    </svg>
  );
}

export function SiteMenu({ links, byNet }: { links: readonly MenuLink[]; byNet?: Partial<Record<NetKey, readonly MenuLink[]>> }) {
  const [open, setOpen] = useState(false);
  const [more, setMore] = useState(false);
  const net = useLoadNet();
  const shown = (net !== null && byNet?.[net]) || links;
  const rest = shown.filter((l) => !inBar(l));
  const close = () => {
    setOpen(false);
    setMore(false);
  };
  const link = (l: MenuLink) => (
    <NetA key={l.href} href={l.href} {...(l.exit ? { "data-exit-link": "true" } : {})} onClick={close}>
      <Icon href={l.href} />
      <span className="menu-label">{l.label}</span>
      {l.realMoney && (
        <span className="muted" data-real-money="true">
          {" "}
          ({l.realMoney})
        </span>
      )}
    </NetA>
  );
  return (
    <>
      <button type="button" className="menu-toggle" aria-expanded={open} aria-controls="site-nav" onClick={() => setOpen((o) => !o)}>
        <span className="menu-lines" data-open={open} aria-hidden="true">
          <span />
          <span />
        </span>
        <span className="sr-only">{open ? "Close the menu" : "Open the menu"}</span>
      </button>
      <nav id="site-nav" aria-label="Pages" data-open={open} onKeyDown={(e) => e.key === "Escape" && setMore(false)}>
        <p className="menu-head" data-head="use">Use it</p>
        {shown.filter((l) => inBar(l) && !l.exit).map(link)}
        {rest.length > 0 && (
          <>
            <button type="button" className="menu-more" aria-expanded={more} aria-controls="site-nav-more" onClick={() => setMore((o) => !o)}>
              More
            </button>
            <div id="site-nav-more" className="menu-rest" data-open={more}>
              <p className="menu-head" data-head="more">More</p>
              {rest.map(link)}
            </div>
          </>
        )}
        {shown.filter((l) => l.exit).map(link)}
      </nav>
    </>
  );
}
