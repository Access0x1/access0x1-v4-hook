"use client";

// THE PAGES MENU: on a wide screen the links sit in the bar; on a phone they fold behind one button drawn as two lines (owner, 2026-11-20:
// two lines, not three), which turns into a cross while open. The exit link is in it too, and every page also shows it under its title.
// Each link names this load's network (net-link.tsx NetA), so the pick goes with a person from page to page. WHICH LINKS follow it too
// (second review of the switch): given `byNet`, the menu draws the list of this load's network once the page runs (Verified humans only
// where a pot is named, Pay privately only where a privateSwap is), and `links` (the test network's list) before that.

import { useState } from "react";
import type { NetKey } from "../net";
import { NetA, useLoadNet } from "./net-link";

/** `realMoney`: a page that is real money by itself, whatever the switch names (components/site.ts ownMoneyMark): drawn beside its label. */
export type MenuLink = { href: string; label: string; exit?: boolean; realMoney?: string };

export function SiteMenu({ links, byNet }: { links: readonly MenuLink[]; byNet?: Partial<Record<NetKey, readonly MenuLink[]>> }) {
  const [open, setOpen] = useState(false);
  const net = useLoadNet();
  const shown = (net !== null && byNet?.[net]) || links;
  return (
    <>
      <button type="button" className="menu-toggle" aria-expanded={open} aria-controls="site-nav" onClick={() => setOpen((o) => !o)}>
        <span className="menu-lines" data-open={open} aria-hidden="true">
          <span />
          <span />
        </span>
        <span className="sr-only">{open ? "Close the menu" : "Open the menu"}</span>
      </button>
      <nav id="site-nav" aria-label="Pages" data-open={open}>
        {shown.map((l) => (
          <NetA key={l.href} href={l.href} {...(l.exit ? { "data-exit-link": "true" } : {})} onClick={() => setOpen(false)}>
            {l.label}
            {l.realMoney && (
              <span className="muted" data-real-money="true">
                {" "}
                ({l.realMoney})
              </span>
            )}
          </NetA>
        ))}
      </nav>
    </>
  );
}
