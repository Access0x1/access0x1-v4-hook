// WHAT EACH PAGE TELLS A SEARCH ENGINE (components/page-meta.tsx). Until 2026-11-23 all ten pages carried one description and no canonical:
// every page folder has its own description (70-170 characters, none shared), its own address on the live site, and uses them.

import { existsSync, readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { PAGE_META, canonicalOf, pageMetadata, type PageSlug } from "../components/page-meta";

const APP = join(__dirname, "../app");
// a page folder's file: page.tsx, or page.open.tsx (twenty-second review: the private page, a page only while the record names a privateSwap),
// or page.draw.tsx (twenty-fourth review: the draw page, a page only while the draw can run), or page.pot.tsx (2026-11-28: the Verified
// humans page, a page only while the record names a pot)
const pageFile = (dir: string) => ["page.tsx", "page.open.tsx", "page.draw.tsx", "page.pot.tsx"].map((f) => join(APP, dir, f)).find((f) => existsSync(f));
const folders = readdirSync(APP, { withFileTypes: true })
  .filter((d) => d.isDirectory() && pageFile(d.name))
  .map((d) => d.name);
const slugs = ["", ...folders] as PageSlug[];

describe("page descriptions and canonical addresses", () => {
  it("every page folder, and the front page, has an entry, and every entry is a page", () => {
    expect(Object.keys(PAGE_META).sort()).toEqual([...slugs].sort());
  });

  it("each description is 70-170 characters and no two pages share one", () => {
    const all = slugs.map((s) => PAGE_META[s].description);
    for (const [i, d] of all.entries()) {
      expect(d.length, slugs[i]).toBeGreaterThanOrEqual(70);
      expect(d.length, slugs[i]).toBeLessThanOrEqual(170);
    }
    expect(new Set(all).size).toBe(all.length);
  });

  it("each page's canonical is its own address on access0x1.com, with no trailing slash (the site sends /hook/x/ to /hook/x)", () => {
    expect(canonicalOf("")).toBe("https://access0x1.com/hook");
    for (const s of folders as PageSlug[]) expect(canonicalOf(s), s).toBe(`https://access0x1.com/hook/${s}`);
  });

  it("the metadata carries the page's description and leaves the canonical and og:url to <Canonical> (Next would add a slash)", () => {
    for (const s of slugs) {
      const m = pageMetadata(s);
      expect(m.description, s).toBe(PAGE_META[s].description);
      expect(m.alternates, s).toBeUndefined();
      expect((m.openGraph as { url?: string } | undefined)?.url, s).toBeUndefined();
    }
  });

  it("each page file exports its own metadata and renders its own canonical, by its own folder's name", () => {
    const home = readFileSync(join(APP, "page.tsx"), "utf8");
    expect(home).toContain('export const metadata: Metadata = pageMetadata("");');
    expect(home).toContain('<Canonical slug="" />');
    for (const f of folders) {
      const src = readFileSync(pageFile(f)!, "utf8");
      expect(src, f).toContain(`export const metadata: Metadata = pageMetadata("${f}");`);
      expect(src, f).toContain(`<Canonical slug="${f}" />`);
    }
  });
});
