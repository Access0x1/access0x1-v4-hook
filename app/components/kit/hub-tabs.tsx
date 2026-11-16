"use client";

// THE PAGES OF A HUB, AS TABS UNDER ITS TITLE. A hub is one page in the dashboard's sidebar that holds up to five pages of its own (lib/areas.ts): the sidebar has no room for more than seven, so
// a business that does many things gets a few hubs and the things inside them, the way a settings screen is set out. Each tab is a page of its own (its own address, back and forward work, the
// page you are on is marked by aria-current and by an underline and heavier type, never colour alone). It shows only where the page belongs to a hub with two pages or more, and it is a landmark
// of its own ("Money pages"), so a screen reader hears it apart from the sidebar's. No data of its own: it reads the path and lib/areas.ts.

import Link from "next/link";
import { usePathname } from "next/navigation";
import { tabOf } from "../../lib/areas";

export function HubTabs() {
  const here = tabOf(usePathname() ?? "/");
  if (!here?.hub.tabs || here.hub.tabs.length < 2) return null;
  return (
    <nav className="hub-tabs" aria-label={`${here.hub.label} pages`}>
      <ul>
        {here.hub.tabs.map((tab) => (
          <li key={tab.href}>
            <Link href={tab.href} aria-current={tab.href === here.tab.href ? "page" : undefined}>
              {tab.label}
            </Link>
          </li>
        ))}
      </ul>
    </nav>
  );
}
