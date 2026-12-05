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
      {l.label}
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
        {shown.filter((l) => inBar(l) && !l.exit).map(link)}
        {rest.length > 0 && (
          <>
            <button type="button" className="menu-more" aria-expanded={more} aria-controls="site-nav-more" onClick={() => setMore((o) => !o)}>
              More
            </button>
            <div id="site-nav-more" className="menu-rest" data-open={more}>
              {rest.map(link)}
            </div>
          </>
        )}
        {shown.filter((l) => l.exit).map(link)}
      </nav>
    </>
  );
}
