// THE AREAS, THE BRAND AND THE WORDS ABOUT MONEY: the structure every page hangs on, held to the laws it is built from (Miller: at most seven in the
// header and five in an area; Jakob: the page you are on is the one marked), and the sentence under the pay button held to the two facts it depends on.

import { describe, expect, it } from "vitest";

import { BRAND, brandName } from "../lib/brand";
import { payNote, percentOf } from "../lib/copy";
import { LIMITS, NAV } from "../lib/design";
import { AREAS, areaOf, clean, opensAt, pageOf, pagesOf, tabOf } from "../lib/areas";
import { FEATURES, FEATURE_GROUPS, featureBySlug, featuresIn } from "../lib/features";
import { DEMOS } from "../components/kit/demos";

describe("the areas", () => {
  it("each group has at most five pages and an area at most seven, each an absolute path, none twice", () => {
    const seen = new Set<string>();
    for (const area of AREAS) {
      expect(pagesOf(area).length, area.id).toBeLessThanOrEqual(LIMITS.nav);
      for (const group of area.groups) {
        expect(group.pages.length, `${area.id} ${group.title}`).toBeLessThanOrEqual(LIMITS.group);
        for (const page of group.pages) {
          expect(page.href.startsWith("/"), page.href).toBe(true);
          expect(seen.has(page.href), `${page.href} is listed twice`).toBe(false);
          seen.add(page.href);
        }
      }
    }
  });

  it("only an area with a sidebar has more than five pages (a row under the header holds five), and every sidebar group after the first has a title", () => {
    for (const area of AREAS) {
      if (!area.sidebar) expect(pagesOf(area).length, area.id).toBeLessThanOrEqual(LIMITS.group);
      else area.groups.slice(1).forEach((g) => expect(g.title, `${area.id} group`).toBeTruthy());
    }
    expect(AREAS.find((a) => a.id === "merchant")?.sidebar).toBe(true);
  });

  it("every page of a sidebar has an icon, and a page of the merchant sidebar says what it is for in one word", () => {
    for (const area of AREAS.filter((a) => a.sidebar)) for (const page of pagesOf(area)) {
      expect(page.icon, page.href).toBeTruthy();
      expect(page.label, page.href).toMatch(/^[A-Z][a-z]+$/);
    }
  });

  it("the header has one item for each area, pointing at the area's home, and fits the limit", () => {
    expect(AREAS.map((a) => a.id)).toEqual(["customer", "merchant", "features"]);
    for (const area of AREAS) expect(NAV.find((n) => n.area === area.id)?.href, area.id).toBe(area.home);
    expect(NAV.length).toBeLessThanOrEqual(LIMITS.nav);
  });

  it("an area's home is its first page (or the area has none: an index of its own)", () => {
    for (const area of AREAS) if (pagesOf(area).length > 0) expect(pagesOf(area)[0]?.href, area.id).toBe(area.home);
  });

  it("every page belongs to the area that lists it; the API and Verify belong to none", () => {
    for (const area of AREAS) for (const page of pagesOf(area)) expect(areaOf(page.href), page.href).toBe(area.id);
    expect(areaOf("/features/picture")).toBe("features");
    expect(areaOf("/api")).toBeNull();
    expect(areaOf("/verify")).toBeNull();
    expect(areaOf("/claim")).toBeNull();
  });

  it("the page of a path is the longest match: /merchant/money/sales is the Money hub, not Overview, and / is only itself", () => {
    expect(pageOf("/merchant/money/sales")?.label).toBe("Money");
    expect(pageOf("/merchant")?.label).toBe("Overview");
    expect(pageOf("/merchant/money/payouts")?.label).toBe("Money");
    expect(pageOf("/merchant/desk/orders")?.label).toBe("Desk");
    expect(pageOf("/")?.label).toBe("Pay");
    expect(pageOf("/book/anything")?.label).toBe("Book");
    expect(pageOf("/nowhere")).toBeNull();
    expect(areaOf("/nowhere")).toBeNull();
  });

  it("a query, a hash and a trailing slash change nothing", () => {
    expect(clean("/merchant/?tab=1#x")).toBe("/merchant");
    expect(clean("")).toBe("/");
    expect(areaOf("/merchant/desk/orders/?status=open")).toBe("merchant");
    expect(tabOf("/merchant/money/sales/?source=chain#x")?.tab.label).toBe("Sales");
    expect(pageOf("/track/?id=5")?.label).toBe("Track");
  });
});

describe("the hubs of the dashboard: a sidebar of seven holds the rest as tabs", () => {
  const hubs = AREAS.flatMap((area) => pagesOf(area).filter((page) => page.tabs).map((page) => ({ area, page })));

  it("there are hubs, each with two to five tabs (a hub with one is just a page), every one an address under its hub's own, none listed twice anywhere", () => {
    expect(hubs.length).toBeGreaterThan(0);
    const seen = new Set<string>(AREAS.flatMap((area) => pagesOf(area).map((page) => page.href)));
    for (const { page } of hubs) {
      const tabs = page.tabs ?? [];
      expect(tabs.length, page.href).toBeGreaterThanOrEqual(1);
      expect(tabs.length, page.href).toBeLessThanOrEqual(LIMITS.group);
      expect(new Set(tabs.map((t) => t.label)).size, `${page.href} labels`).toBe(tabs.length);
      for (const tab of tabs) {
        expect(tab.href.startsWith(`${page.href}/`), `${tab.href} is under ${page.href}`).toBe(true);
        expect(seen.has(tab.href), `${tab.href} is listed twice`).toBe(false);
        seen.add(tab.href);
        expect(tab.label, tab.href).toMatch(/^[A-Z][A-Za-z ]+$/);
      }
    }
  });

  it("a hub opens on its first tab, a page that is not a hub opens on itself, and the sidebar marks the hub for every one of its tabs", () => {
    for (const { area, page } of hubs) {
      expect(opensAt(page), page.href).toBe(page.tabs?.[0]?.href);
      for (const tab of page.tabs ?? []) {
        expect(pageOf(tab.href)?.href, tab.href).toBe(page.href);
        expect(areaOf(tab.href), tab.href).toBe(area.id);
        expect(tabOf(tab.href)).toEqual({ hub: page, tab });
      }
    }
    expect(opensAt({ href: "/merchant", label: "Overview" })).toBe("/merchant");
  });

  it("only the Merchant dashboard has hubs, and a page of a hub is never also a sidebar page (a tab is not one of the seven)", () => {
    for (const { area } of hubs) expect(area.sidebar).toBe(true);
    for (const area of AREAS) if (!area.sidebar) for (const page of pagesOf(area)) expect(page.tabs, page.href).toBeUndefined();
    expect(tabOf("/merchant")).toBeNull();
    expect(tabOf("/book")).toBeNull();
    expect(tabOf("/merchant/money")).toBeNull();
    expect(tabOf("/merchant/money/nowhere")).toBeNull();
  });
});

describe("the name of the app", () => {
  it("is trimmed, has its spaces collapsed, is at most 40 characters, and falls back to the default", () => {
    expect(brandName("  Fresh   Cuts ")).toBe("Fresh Cuts");
    expect(brandName("x".repeat(80)).length).toBe(40);
    expect(brandName(null)).toBe("Kit pages");
    expect(brandName("   ")).toBe("Kit pages");
    expect(brandName(undefined)).toBe("Kit pages");
  });

  it("the running copy has a name (deployment.json's, or the default)", () => {
    expect(BRAND.name.length).toBeGreaterThan(0);
    expect(BRAND.name.length).toBeLessThanOrEqual(40);
  });
});

describe("the features list and the demos are one list", () => {
  it("each group has at most five features, slugs are lowercase words with hyphens and unique, groups are known", () => {
    const groups = new Set<string>(FEATURE_GROUPS.map((g) => g.id));
    for (const group of FEATURE_GROUPS) expect(featuresIn(group.id).length, group.id).toBeLessThanOrEqual(LIMITS.group);
    const slugs = new Set<string>();
    for (const feature of FEATURES) {
      expect(feature.slug, feature.slug).toMatch(/^[a-z]+(-[a-z]+)*$/);
      expect(slugs.has(feature.slug), `${feature.slug} twice`).toBe(false);
      slugs.add(feature.slug);
      expect(groups.has(feature.group), feature.slug).toBe(true);
      expect(featureBySlug(feature.slug)).toBe(feature);
    }
  });

  it("every listed feature has a demo and every demo has a listed feature", () => {
    expect(Object.keys(DEMOS).sort()).toEqual(FEATURES.map((f) => f.slug).sort());
  });
});

describe("what the Pay page says about the money (truth in copy)", () => {
  it("names the lane and the fee where the router keeps payments in lanes (as the recorded test router does)", () => {
    const note = payNote({ lanes: true, feeBps: 100 });
    expect(note).toMatch(/lane until the merchant claims it/);
    expect(note).toMatch(/platform fee first \(1%/);
    expect(note).not.toMatch(/keeps none|same transaction/);
  });

  it("says the money moves in the same transaction only where there are no lanes, and still names the fee", () => {
    const note = payNote({ lanes: false, feeBps: 100 });
    expect(note).toMatch(/same transaction/);
    expect(note).toMatch(/1%/);
    expect(note).not.toMatch(/lane/);
  });

  it("says no number when the fee could not be read, never a wrong one", () => {
    const note = payNote({ lanes: true, feeBps: null });
    expect(note).toMatch(/platform fee first\./);
    expect(note).not.toMatch(/\d%/);
  });

  it("writes basis points as the percentage a person reads", () => {
    expect(percentOf(100)).toBe("1%");
    expect(percentOf(250)).toBe("2.5%");
    expect(percentOf(25)).toBe("0.25%");
    expect(percentOf(0)).toBe("0%");
    expect(percentOf(1000)).toBe("10%");
  });
});
