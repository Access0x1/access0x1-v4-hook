"use client";

// THE PAGES MENU: on a wide screen the links sit in the bar; on a phone they fold behind one button drawn as two lines (owner, 2026-11-20:
// two lines, not three), which turns into a cross while open. The exit link is in it too, and every page also shows it under its title.
// Each link names this load's network (net-link.tsx NetA), so the pick goes with a person from page to page.

import { useState } from "react";
import { NetA } from "./net-link";

export type MenuLink = { href: string; label: string; exit?: boolean };

export function SiteMenu({ links }: { links: readonly MenuLink[] }) {
  const [open, setOpen] = useState(false);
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
        {links.map((l) => (
          <NetA key={l.href} href={l.href} {...(l.exit ? { "data-exit-link": "true" } : {})} onClick={() => setOpen(false)}>
            {l.label}
          </NetA>
        ))}
      </nav>
    </>
  );
}
