// A PART THAT DOES NOT RUN IS NOT ON THE PAGE (owner, 2026-11-25). Two laws of the deployed record, read from the pages' own server render
// (renderToStaticMarkup is what the static export writes before any script runs):
//  1. When the record names a deployed pool, no page shows the sample's numbers or the Sample tag, not before the read returns and not when
//     it fails: it says it is reading the record's network, then shows the reading, or says the read failed with a way to read again.
//     Only a record with nothing deployed shows the sample, always tagged.
//  2. While the record has no privateSwap, the private page does not exist: its route is a 404, the menu has no "Pay privately", no page
//     links to it and its description says nothing about "not open yet". With a privateSwap, the page and the link are back as before.

import { join } from "node:path";
import { createElement, type FunctionComponent } from "react";
import { describe, expect, it, vi } from "vitest";
import { OfferCard } from "../components/offer-card";
import { PAGE_META } from "../components/page-meta";
import { NAV, navOf, privateOpen } from "../components/site";
import { mandate } from "../deployment";
import { CuratorsPage } from "../screens/curators";
import { ExitPage } from "../screens/exit";
import { HomePage, offerOf } from "../screens/home";
import { MoneyPage } from "../screens/money";
import { PoolPage } from "../screens/pool";
import { SignPage } from "../screens/sign";
import { sampleView } from "../pool-view";
import { DEPLOYED, NOT_DEPLOYED, draw, renderToStaticMarkup } from "./helpers";

// what only the sample shows: its tag, its banner, its made-up coins, its Source line, and the share part it holds (25 of 1,000 shares)
const SAMPLE_MARKS = ["Sample data", "Not deployed yet", "SAMPLE-A", "SAMPLE-B", "sample: not read from any chain", "2.5%"];
const sampleIn = (html: string) => SAMPLE_MARKS.filter((m) => html.includes(m));

const POOL_PAGES: [string, FunctionComponent<{ rec?: typeof mandate }>][] = [
  ["home", HomePage],
  ["pool", PoolPage],
  ["money", MoneyPage],
  ["curators", CuratorsPage],
  ["sign", SignPage],
  ["exit", ExitPage],
];

describe("a deployed record never shows the sample", () => {
  it("the live record names a deployed pool (the law applies to it)", () => {
    expect(mandate.deployed).toBe(true);
    expect(mandate.pools.length).toBeGreaterThan(0);
  });

  for (const [name, Page] of POOL_PAGES) {
    for (const [which, rec] of [
      ["the live record", mandate],
      ["a made-up deployed record", DEPLOYED],
    ] as const) {
      it(`${name}, ${which}: no sample number and no Sample tag before the read returns`, () => {
        expect(sampleIn(draw(Page, { rec }))).toEqual([]);
      });
    }
  }

  for (const [name, Page] of POOL_PAGES.filter(([n]) => n !== "exit")) {
    it(`${name}: while the read is out it says which network it is reading, with no number`, () => {
      const html = draw(Page, { rec: mandate });
      expect(html).toContain(`<p role="status">Reading ${mandate.chainName}…</p>`);
    });
  }

  it("the home card people send is not tagged Sample while the deployed pool is being read, and invents no pair or fee", () => {
    const offer = offerOf(null, mandate.chainName);
    expect(offer.sample).toBe(false);
    expect(offer.fee).toBeNull();
    const html = draw(OfferCard, { offer });
    expect(html).not.toContain("Sample data");
    expect(html).toContain(`Test pool · ${mandate.chainName}`);
    expect(html).toMatch(/<h2 id="offer-title">Mandate pool<\/h2>/);
  });

  it("the card is tagged Sample when (and only when) its view is the sample", () => {
    expect(offerOf(sampleView(), "Unichain Sepolia").sample).toBe(true);
    expect(draw(OfferCard, { offer: offerOf(sampleView(), "Unichain Sepolia") })).toContain("Sample data");
    expect(offerOf({ ...sampleView(), sample: false }, "Unichain Sepolia").sample).toBe(false);
  });

  it("a record with nothing deployed still shows the sample, tagged, on home, pool and money", () => {
    for (const Page of [HomePage, PoolPage, MoneyPage]) {
      const html = draw(Page, { rec: NOT_DEPLOYED });
      expect(html).toContain("Sample data");
      expect(html).toContain("Not deployed yet");
    }
  });

  it("the front page as the static export renders it (the app's page file, the live record) has no Sample anywhere", async () => {
    const Home = (await import("../app/page")).default as FunctionComponent;
    const html = renderToStaticMarkup(createElement(Home));
    expect(html).not.toMatch(/sample/i);
    expect(html).toContain(`Reading ${mandate.chainName}…`);
  });
});

describe("a read that fails says so and offers to read again", () => {
  // the pool's reader held failed (no reading ever returned): every page that reads the pool says so, shows no number and no Sample,
  // and draws a Read again button
  it("home, pool, money, curators and sign: 'Could not read', a Read again button, no sample", async () => {
    vi.resetModules();
    vi.doMock("../use-pool", () => ({
      usePool: () => ({ view: null, status: "failed", problem: "the node did not answer", readAt: null, live: true, refresh: () => {} }),
    }));
    try {
      const pages = {
        home: (await import("../screens/home")).HomePage,
        pool: (await import("../screens/pool")).PoolPage,
        money: (await import("../screens/money")).MoneyPage,
        curators: (await import("../screens/curators")).CuratorsPage,
        sign: (await import("../screens/sign")).SignPage,
      } as Record<string, FunctionComponent<{ rec?: typeof mandate }>>;
      for (const [name, Page] of Object.entries(pages)) {
        const html = renderToStaticMarkup(createElement(Page, { rec: mandate }));
        expect(html, name).toContain("Could not read: the node did not answer");
        expect(html, name).toMatch(/<button type="button"[^>]*>Read again<\/button>/);
        expect(html, name).not.toContain(`Reading ${mandate.chainName}…`);
        expect(sampleIn(html), name).toEqual([]);
      }
    } finally {
      vi.doUnmock("../use-pool");
      vi.resetModules();
    }
  });

  it("a deployed record that lists no pool says so, and draws no Read again (nothing would be read again)", () => {
    const noPools = { ...DEPLOYED, pools: [] };
    for (const Page of [HomePage, PoolPage, MoneyPage, CuratorsPage, SignPage]) {
      const html = draw(Page, { rec: noPools });
      expect(html, Page.name).toContain("Could not read: The record lists no pools yet.");
      expect(html, Page.name).not.toContain(">Read again<");
      expect(sampleIn(html), Page.name).toEqual([]);
    }
  });
});

const appPage = async (dir: string) => (await import(join(__dirname, "..", "app", dir, "page.tsx"))).default as FunctionComponent;
const PAGE_DIRS = ["", "pool", "money", "curators", "sign", "human", "draw", "share", "exit"];

describe("no private page while the record has no privateSwap", () => {
  it("the live record has no privateSwap (the law applies to it)", () => {
    expect(mandate.privateSwap).toBeNull();
    expect(privateOpen(mandate)).toBe(false);
  });

  it("the private route is a 404 (notFound), so the static export writes no private page", async () => {
    const Private = await appPage("private");
    expect(() => renderToStaticMarkup(createElement(Private))).toThrow(/NEXT_HTTP_ERROR_FALLBACK;404/);
  });

  it("the menu has no 'Pay privately' and no link to /private/", () => {
    expect(NAV.map((l) => l.label)).not.toContain("Pay privately");
    expect(NAV.some((l) => l.href.includes("/private"))).toBe(false);
    expect(navOf(DEPLOYED).some((l) => l.href.includes("/private"))).toBe(false);
  });

  it("no rendered page of the live record, nor the layout around it, says private swaps are not open yet or links to /private/", async () => {
    const Layout = (await import("../app/layout")).default as FunctionComponent<{ children: React.ReactNode }>;
    for (const dir of PAGE_DIRS) {
      const Page = await appPage(dir);
      const html = renderToStaticMarkup(createElement(Layout, null, createElement(Page)));
      expect(html, dir || "home").not.toMatch(/href="[^"]*\/private\/?"/);
      expect(html, dir || "home").not.toMatch(/not open yet/i);
      expect(html, dir || "home").not.toContain("Pay privately");
    }
  });

  it("the private page's description says nothing about 'not open yet'", () => {
    expect(PAGE_META.private.description).not.toMatch(/not open yet/i);
  });
});

describe("with a privateSwap in the record the page and the link are back, exactly as before", () => {
  const withDesk = { ...DEPLOYED, privateSwap: "0x00000000000000000000000000000000000d35c0" as `0x${string}` };

  it("the menu draws Pay privately, in its old place (after Verified humans)", () => {
    const labels = navOf(withDesk).map((l) => l.label);
    expect(labels).toContain("Pay privately");
    expect(labels.indexOf("Pay privately")).toBe(labels.indexOf("Verified humans") + 1);
    expect(navOf(withDesk).find((l) => l.label === "Pay privately")?.href).toMatch(/\/private\/$/);
    expect(privateOpen(withDesk)).toBe(true);
  });

  it("the private route renders the page, and the desk check still decides 'open'", async () => {
    vi.resetModules();
    vi.doMock("../deployment", async (orig) => {
      const real = (await orig()) as typeof import("../deployment");
      return { ...real, mandate: { ...real.mandate, privateSwap: withDesk.privateSwap } };
    });
    try {
      const Private = (await import("../app/private/page")).default as FunctionComponent;
      const html = renderToStaticMarkup(createElement(Private));
      expect(html).toContain("<h1");
      expect(html).toContain("Pay privately");
      // before the desk answers it is not open: the check, not the record, says open
      expect(html).toContain("Private swaps are not open yet.");
      const site = (await import("../components/site")) as typeof import("../components/site");
      expect(site.NAV.some((l) => l.label === "Pay privately")).toBe(true);
    } finally {
      vi.doUnmock("../deployment");
      vi.resetModules();
    }
  });
});
