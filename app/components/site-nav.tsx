"use client";

// THE AREAS, in words only (a navigation that has to be decoded is slower than one that is read), with the one you are in marked (aria-current,
// drawn as a filled tab and heavier type: Jakob, and never colour alone). The list is lib/design.ts NAV: at most seven items, the most used
// first. An item that names an area is current for every page of that area (Customer for /, /book, /track ...); the others by their path.
// An area's own pages are the second row (components/area-nav.tsx).

import Link from "next/link";
import { usePathname } from "next/navigation";
import { areaOf, clean } from "../lib/areas";
import { NAV } from "../lib/design";

export function SiteNav() {
  const path = clean(usePathname() ?? "/");
  const area = areaOf(path);
  return (
    <nav aria-label="Pages">
      {NAV.map((item) => {
        const here = item.area ? area === item.area : path === item.href || path.startsWith(`${item.href}/`);
        const current = here ? ("page" as const) : undefined;
        return item.plain ? (
          <a key={item.href} href={item.href} aria-current={current}>
            {item.label}
          </a>
        ) : (
          <Link key={item.href} href={item.href} aria-current={current}>
            {item.label}
          </Link>
        );
      })}
    </nav>
  );
}
