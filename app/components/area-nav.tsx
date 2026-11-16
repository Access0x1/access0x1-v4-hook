"use client";

// THE PAGES OF THE AREA YOU ARE IN: a second row under the header, shown only where an area has pages of its own (Customer and Merchant;
// Features is one index of cards, and Merchant is a dashboard with a sidebar of its own: components/kit/dashboard/sidebar.tsx). At most five (Miller), in words only, the one you are on marked in weight and an underline (never colour
// alone). It is a different landmark from the header's (aria-label "Customer pages"), so a screen reader hears two short lists, not one long one.

import Link from "next/link";
import { usePathname } from "next/navigation";
import { AREAS, areaOf, pageOf, pagesOf } from "../lib/areas";

export function AreaNav() {
  const path = usePathname() ?? "/";
  const area = AREAS.find((a) => a.id === areaOf(path));
  if (!area || area.sidebar || pagesOf(area).length === 0) return null;
  const here = pageOf(path);
  return (
    <nav className="subnav" aria-label={`${area.label} pages`}>
      <div className="subnav-inner">
        {pagesOf(area).map((page) => (
          <Link key={page.href} href={page.href} aria-current={here?.href === page.href ? "page" : undefined}>
            {page.label}
          </Link>
        ))}
      </div>
    </nav>
  );
}
