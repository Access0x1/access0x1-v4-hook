// A PART THAT DOES NOT RUN IS NOT ON THE PAGE (owner, 2026-11-25). Two laws of the deployed record, read from the pages' own server render
// (renderToStaticMarkup is what the static export writes before any script runs):
//  1. When the record names a deployed pool, no page shows the sample's numbers or the Sample tag, not before the read returns and not when
//     it fails: it says it is reading the record's network, then shows the reading, or says the read failed with a way to read again.
//     Only a record with nothing deployed shows the sample, always tagged.
//  2. While the record has no privateSwap, the private page does not exist: its route is a 404, the menu has no "Pay privately", no page
//     links to it and its description says nothing about "not open yet". With a privateSwap, the page and the link are back as before.

import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createElement, type FunctionComponent } from "react";
import { describe, expect, it, vi } from "vitest";
import { OfferCard } from "../components/offer-card";
import { PAGE_META } from "../components/page-meta";
import { NAV, navOf, privateOpen } from "../components/site";
import { mandate, parseBorrow } from "../deployment";

/** A record with no Borrow block: the footer tests of the draw and the stocks read it, so the live Borrow clause does not move them. */
const NO_BORROW = parseBorrow(undefined);
import { CuratorsPage } from "../screens/curators";
import { ExitPage } from "../screens/exit";
import { HomeBody, HomePage, offerOf } from "../screens/home";
import { ReadState } from "../components/frame";
import { readFailedWords } from "../live";
import { MoneyPage } from "../screens/money";
import { PoolPage } from "../screens/pool";
import { SignPage } from "../screens/sign";
import { sampleView } from "../pool-view";
import { DEPLOYED, MADE_UP_HOOK as MADE, NOT_DEPLOYED, draw, renderToStaticMarkup } from "./helpers";

// what only the sample shows: its tag, its banner, its made-up coins, its Source line, and the share part it holds (25 of 1,000 shares);
// twenty-third review: the one list (sample-marks.mjs), which extend/export-check.mjs reads too
import { SAMPLE_MARKS } from "../sample-marks.mjs";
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
      // said in the page's one status chip (components/reads-badge.tsx), since 2026-11-29 no longer a line of its own
      expect(html).toMatch(new RegExp(`<p class="reads-status" data-testid="reads-status"[^>]*role="status"[^>]*><span data-reading="true">Reading ${mandate.chainName}…</span>`));
    });
  }

  it("the home card people send is not tagged Sample while the deployed pool is being read, and invents no pair or fee", () => {
    const offer = offerOf(null, mandate.chainName);
    expect(offer.sample).toBe(false);
    expect(offer.fee).toBeNull();
    const html = draw(OfferCard, { offer });
    expect(html).not.toContain("Sample data");
    expect(html).toContain(`Test pool · ${mandate.chainName}`);
    expect(html).toMatch(/<h2 id="offer-title">Access0x1 Hook pool<\/h2>/);
  });

  it("the card is tagged Sample when (and only when) its view is the sample", () => {
    expect(offerOf(sampleView(), "Unichain Sepolia").sample).toBe(true);
    expect(draw(OfferCard, { offer: offerOf(sampleView(), "Unichain Sepolia") })).toContain("Sample data");
    expect(offerOf({ ...sampleView(), sample: false }, "Unichain Sepolia").sample).toBe(false);
  });

  it("twenty-third review: every mark of the one list is one the sample really shows (a record with nothing deployed, its pages drawn)", () => {
    const shown = new Set<string>();
    for (const [, Page] of POOL_PAGES) for (const m of sampleIn(draw(Page, { rec: NOT_DEPLOYED }))) shown.add(m);
    expect([...SAMPLE_MARKS].filter((m) => !shown.has(m))).toEqual([]);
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

const appPage = async (dir: string) => (await import(join(__dirname, "..", "app", dir, dir === "human" ? "page.pot.tsx" : "page.tsx"))).default as FunctionComponent;
// twenty-fourth review: the draw page is a page only while the draw can run (app/draw/page.draw.tsx, below): not among the live pages
// 2026-11-28: the Verified humans page is a page only while a record names a pot (app/human/page.pot.tsx): since the switch (2026-12-01)
// any network's record the switch offers, and Base, Unichain and Ethereum each name one, so it is among the live pages
const PAGE_DIRS = ["", "pool", "money", "curators", "sign", "human", "share", "exit"];

describe("no private page while the record has no privateSwap", () => {
  it("the live record has no privateSwap (the law applies to it)", () => {
    expect(mandate.privateSwap).toBeNull();
    expect(privateOpen(mandate)).toBe(false);
  });

  it("twenty-second review: the private page's file is a page only while a record names a privateSwap (next.config's page extensions list 'open.tsx' only then; since the switch, 2026-12-01, any network's record: Ethereum's names one), so without one `next build extend` builds no /private/ (proved on the real export by extend/export-check.mjs)", async () => {
    const cfg = (await import("../next.config")) as unknown as { default: { pageExtensions?: string[] }; pageExtensionsFor: (privateSwap: string | null, drawRuns?: boolean, pot?: string | null) => string[] };
    const { recordFor } = await import("../deployment");
    expect(cfg.default.pageExtensions).toEqual(cfg.pageExtensionsFor(recordFor("ethereum").privateSwap, false, recordFor("base").pot));
    expect(cfg.default.pageExtensions).toEqual(["tsx", "ts", "jsx", "js", "open.tsx", "pot.tsx"]);
    expect(cfg.pageExtensionsFor(null, false, null)).toEqual(["tsx", "ts", "jsx", "js"]);
    expect(cfg.pageExtensionsFor("0x00000000000000000000000000000000000d35c0")).toEqual(["tsx", "ts", "jsx", "js", "open.tsx"]);
    // the file is named so that only "open.tsx" makes it a page: page.tsx would be one under any list
    expect(existsSync(join(__dirname, "..", "app", "private", "page.tsx"))).toBe(false);
    expect(existsSync(join(__dirname, "..", "app", "private", "page.open.tsx"))).toBe(true);
    expect(/^page\.(?:tsx|ts|jsx|js)$/.test("page.open.tsx")).toBe(false);
  });

  it("the private page's file, if it is ever built while no network names a privateSwap, is still a 404 (notFound): a second fence, not the export's", async () => {
    vi.resetModules();
    vi.doMock("../components/site", async (orig) => ({ ...((await orig()) as object), privateNets: () => [] }));
    try {
      const Private = (await import("../app/private/page.open")).default as FunctionComponent;
      expect(() => renderToStaticMarkup(createElement(Private))).toThrow(/NEXT_HTTP_ERROR_FALLBACK;404/);
    } finally {
      vi.doUnmock("../components/site");
      vi.resetModules();
    }
    // with Ethereum's privateSwap (the live records) the route renders; built as the test network it says where it runs
    const Live = (await import("../app/private/page.open")).default as FunctionComponent;
    expect(renderToStaticMarkup(createElement(Live))).toContain("Pay privately runs on Ethereum");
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
  // a record that names a pot too, so Verified humans is in the menu (it is only while the record names one)
  const withDesk = { ...DEPLOYED, pot: "0x00000000000000000000000000000000000000a7" as `0x${string}`, privateSwap: "0x00000000000000000000000000000000000d35c0" as `0x${string}` };

  it("with no pot the menu has no Verified humans and no link to /human/ (a part that is off is not rendered)", () => {
    expect(navOf(DEPLOYED).map((l) => l.label)).not.toContain("Verified humans");
    expect(navOf(DEPLOYED).some((l) => l.href.includes("/human"))).toBe(false);
  });

  it("the menu draws Pay privately, in its old place (after Verified humans)", () => {
    const labels = navOf(withDesk).map((l) => l.label);
    expect(labels).toContain("Pay privately");
    expect(labels.indexOf("Pay privately")).toBe(labels.indexOf("Verified humans") + 1);
    expect(navOf(withDesk).find((l) => l.label === "Pay privately")?.href).toMatch(/\/private\/$/);
    expect(privateOpen(withDesk)).toBe(true);
  });

  it("the private route renders the page, and the desk check still decides 'open'", async () => {
    const Private = (await import("../app/private/page.open")).default as FunctionComponent;
    const html = renderToStaticMarkup(createElement(Private));
    expect(html).toContain("<h1");
    expect(html).toContain("Pay privately");
    // a record with a desk: before the desk answers it is reading, never open: the check, not the record, says open
    const { PrivatePage } = await import("../screens/private");
    const desk = renderToStaticMarkup(createElement(PrivatePage, { rec: withDesk }));
    expect(desk).toContain("Reading the private-swap contract on");
    expect(desk).not.toContain(">Open<");
    // the menu of Ethereum's load draws it; the test network's does not
    const site = (await import("../components/site")) as typeof import("../components/site");
    expect(site.NAV_BY_NET.ethereum.some((l) => l.label === "Pay privately")).toBe(true);
    expect(site.NAV.some((l) => l.label === "Pay privately")).toBe(false);
  });
});

describe("twenty-second review: the footer says what is true, and the home line names no Sample on a deployed pool", () => {
  const footerOf = async () => {
    const Layout = (await import("../app/layout")).default as FunctionComponent<{ children: React.ReactNode }>;
    const html = renderToStaticMarkup(createElement(Layout, null, createElement("p", null, "x")));
    return html.slice(html.indexOf("<footer"));
  };

  it("twenty-third review, on the live record: no 'marked Sample', no 'Testnet only'; the draw sentence exactly while the draw record can run (its jar, badges and human check on Ethereum), and the borrow sentence exactly while Borrow is open", async () => {
    const dep = await import("../deployment");
    const { drawCanRun, borrowOpen } = (await import("../components/site")) as unknown as {
      drawCanRun: (d: typeof dep.draw) => boolean;
      borrowOpen: (b: typeof dep.borrow) => boolean;
    };
    expect(mandate.deployed).toBe(true);
    expect(dep.draw.tipJar).not.toBeNull();
    const footer = await footerOf();
    expect(footer).not.toContain("Sample");
    expect(footer).not.toContain("Testnet only");
    expect(footer).toContain("Every number is read from the chain or worked out from what was read.");
    if (drawCanRun(dep.draw)) expect(footer).toContain("The daily draw runs on Ethereum and sends real ETH");
    else expect(footer).not.toMatch(/draw|real ETH/);
    if (borrowOpen(dep.borrow)) expect(footer).toContain("Borrow against a stock runs on Robinhood Chain, where Morpho lends real USDG against real Stock Tokens");
    else expect(footer).not.toContain("Morpho");
    // every page as the export renders it, inside the site's layout: the same footer on each
    const Layout = (await import("../app/layout")).default as FunctionComponent<{ children: React.ReactNode }>;
    for (const dir of PAGE_DIRS) {
      const Page = await appPage(dir);
      const html = renderToStaticMarkup(createElement(Layout, null, createElement(Page)));
      expect(html.slice(html.indexOf("<footer")), dir || "home").toBe(footer);
    }
  });

  it("twenty-third review: a draw record whose badges and human check are named (the draw can run) has the draw sentence; the jar alone, or no jar, has none", async () => {
    const { footerWords, drawCanRun } = (await import("../components/site")) as unknown as {
      footerWords: (rec: typeof mandate, d: typeof import("../deployment").draw, st: typeof import("../deployment").stocks, b?: typeof import("../deployment").borrow) => string;
      drawCanRun: (d: typeof import("../deployment").draw) => boolean;
    };
    const dep = await import("../deployment");
    const runs = { ...dep.draw, badges: MADE as `0x${string}`, humanCheck: MADE as `0x${string}`, jarSetAt: 26_487_200 };
    expect(drawCanRun(runs)).toBe(true);
    expect(footerWords(DEPLOYED, runs, dep.stocks, NO_BORROW)).toContain("The daily draw runs on Ethereum and sends real ETH; every other button uses a test pool on Unichain Sepolia.");
    expect(drawCanRun(dep.draw)).toBe(false);
    expect(footerWords(DEPLOYED, dep.draw, dep.stocks, NO_BORROW)).not.toMatch(/draw|real ETH|Ethereum/);
    expect(footerWords(DEPLOYED, { ...runs, tipJar: null }, dep.stocks, NO_BORROW)).not.toMatch(/draw|real ETH|Ethereum/);
  });

  it("footerWords both ways: a record with nothing deployed keeps 'or marked Sample'; no jar on Ethereum names no Ethereum; a readable Robinhood Chain block names it", async () => {
    const { footerWords } = (await import("../components/site")) as unknown as {
      footerWords: (rec: typeof mandate, d: typeof import("../deployment").draw, st: typeof import("../deployment").stocks, b?: typeof import("../deployment").borrow) => string;
    };
    const dep = await import("../deployment");
    const noJar = { ...dep.draw, tipJar: null, badges: null, humanCheck: null };
    expect(footerWords(NOT_DEPLOYED, dep.draw, dep.stocks, NO_BORROW)).toContain("Every number is read from the chain, worked out from what was read, or marked Sample.");
    expect(footerWords(DEPLOYED, dep.draw, dep.stocks, NO_BORROW)).not.toContain("Sample");
    expect(footerWords(DEPLOYED, noJar, dep.stocks, NO_BORROW)).not.toContain("Ethereum");
    expect(footerWords(DEPLOYED, noJar, dep.stocks, NO_BORROW)).toContain("The buttons on these pages use a test pool on Unichain Sepolia.");
    const readable = { ...dep.stocks, deployed: true, hook: MADE as `0x${string}`, gate: MADE as `0x${string}` };
    expect(dep.stocksReadable(readable)).toBe(true);
    // twenty-third review: Robinhood Chain is a mainnet, so the footer says the join uses real Stock Tokens
    expect(footerWords(DEPLOYED, dep.draw, readable, NO_BORROW)).toContain("Join with a Stock Token runs on Robinhood Chain with real Stock Tokens; every other button uses a test pool on Unichain Sepolia.");
    expect(footerWords(DEPLOYED, dep.draw, dep.stocks, NO_BORROW)).not.toContain("Robinhood");
    // Borrow: its sentence only for a record that lends (borrowOpen), never for an empty one
    expect(footerWords(DEPLOYED, noJar, dep.stocks, dep.borrow)).toContain(dep.borrow.markets.length ? "Borrow against a stock runs on Robinhood Chain" : "The buttons on these pages use a test pool on Unichain Sepolia.");
    expect(footerWords(DEPLOYED, noJar, dep.stocks, { ...dep.borrow, markets: [] })).toContain("The buttons on these pages use a test pool on Unichain Sepolia.");
  });

  it("the home line under the pool: 'marked Sample' only for the sample's view", () => {
    expect(draw(HomeBody, { view: { ...sampleView(), sample: false } })).not.toContain("marked Sample");
    expect(draw(HomeBody, { view: { ...sampleView(), sample: false } })).toContain("Every number here is read from the chain or worked out from what was read.");
    expect(draw(HomeBody, { view: sampleView() })).toContain("marked Sample");
  });
});

describe("twenty-second review: a failed re-read says one true thing", () => {
  it("words-tests (a re-read fails over a shown reading): the newest reading failed and which block is shown, with Read again; never 'It reads again on its own' beside the button, and no 'Could not read:' in front", () => {
    const words = readFailedWords("node down", 68_429_417n);
    const html = draw(ReadState, { status: "read", chainName: "Unichain Sepolia", problem: words, retry: () => {} });
    expect(html).toContain("The newest reading failed (node down); what you see is from block 68429417.");
    expect(html).not.toMatch(/reads again on its own/i);
    expect(html).not.toContain("Could not read:");
    expect(html).toMatch(/<button type="button"[^>]*>Read again<\/button>/);
  });

  it("the pool page draws its own Read again: the re-read words claim nothing it does not do there either", () => {
    expect(readFailedWords("node down", 5n)).not.toMatch(/on its own/);
  });

  it("a first read that fails: 'Could not read: …' with Read again", () => {
    const html = draw(ReadState, { status: "failed", chainName: "Unichain Sepolia", problem: readFailedWords("node down", null), retry: () => {} });
    expect(html).toContain("Could not read: node down");
    expect(html).toMatch(/<button type="button"[^>]*>Read again<\/button>/);
  });
});

describe("twenty-fourth review: the draw page is not in the export while the draw cannot run (as /private), and nothing names it", () => {
  type Cfg = { default: { pageExtensions?: string[] }; pageExtensionsFor: (privateSwap: string | null, drawRuns: boolean) => string[]; drawRecordFor: (env: Record<string, string | undefined>) => unknown };
  const runs = async () => {
    const dep = await import("../deployment");
    return { ...dep.draw, tipJar: { address: dep.draw.tipJar!.address, draw: true }, badges: MADE as `0x${string}`, humanCheck: MADE as `0x${string}`, jarSetAt: 26_487_200 };
  };

  it("one rule decides 'can run' (draw-runs.mjs, read by the menu, the footer, the panel's words, next.config and export-check): the jar named AND deployed with the draw AND badges AND human check named; the live record cannot run", async () => {
    const { drawCanRun } = await import("../draw-runs.mjs");
    const site = (await import("../components/site")) as unknown as { drawCanRun: (d: unknown) => boolean };
    const dep = await import("../deployment");
    const r = await runs();
    for (const [d, can] of [
      [dep.draw, false],
      [r, true],
      [{ ...r, tipJar: { ...r.tipJar, draw: false } }, false],
      [{ ...r, tipJar: null }, false],
      [{ ...r, badges: null }, false],
      [{ ...r, humanCheck: null }, false],
      // twenty-fifth review: the jar set and read back (jarSetAt, a positive block number) or it cannot run
      [{ ...r, jarSetAt: undefined }, false],
      [{ ...r, jarSetAt: null }, false],
      [{ ...r, jarSetAt: 0 }, false],
      [{ ...r, jarSetAt: -1 }, false],
      [{ ...r, jarSetAt: "26487200" }, false],
      [{ ...r, jarSetAt: 1.5 }, false],
      [{ ...r, jarSetAt: true }, false],
      [{ ...r, jarSetAt: 1 }, true],
    ] as const) {
      expect(drawCanRun(d), JSON.stringify(d)).toBe(can);
      expect(site.drawCanRun(d), JSON.stringify(d)).toBe(can);
    }
    expect(readFileSync(join(__dirname, "..", "components", "site.ts"), "utf8")).toMatch(/reads (the jar's )?human\(\) and subId\(\)/);
  });

  it("next.config's ONE function decides both extensions, both ways: 'draw.tsx' is a page extension only while the effective draw record can run; the live record builds no /draw/; the file is app/draw/page.draw.tsx", async () => {
    const cfg = (await import("../next.config")) as unknown as Cfg;
    expect(cfg.pageExtensionsFor(null, false)).toEqual(["tsx", "ts", "jsx", "js"]);
    expect(cfg.pageExtensionsFor(null, true)).toEqual(["tsx", "ts", "jsx", "js", "draw.tsx"]);
    expect(cfg.pageExtensionsFor("0x00000000000000000000000000000000000d35c0", true)).toEqual(["tsx", "ts", "jsx", "js", "open.tsx", "draw.tsx"]);
    expect(cfg.pageExtensionsFor("0x00000000000000000000000000000000000d35c0", false)).toEqual(["tsx", "ts", "jsx", "js", "open.tsx"]);
    expect(cfg.default.pageExtensions).not.toContain("draw.tsx");
    expect(existsSync(join(__dirname, "..", "app", "draw", "page.tsx"))).toBe(false);
    expect(existsSync(join(__dirname, "..", "app", "draw", "page.draw.tsx"))).toBe(true);
    expect(/^page\.(?:tsx|ts|jsx|js|open\.tsx)$/.test("page.draw.tsx")).toBe(false);
  });

  it("a fork record (MANDATE_DRAW_FILE, with badges and human check) still builds /draw: the effective record is the fork's when set, else deployment.json's", async () => {
    const { drawCanRun } = await import("../draw-runs.mjs");
    const cfg = (await import("../next.config")) as unknown as Cfg;
    const dir = mkdtempSync(join(tmpdir(), "draw-fork-"));
    try {
      const file = join(dir, "draw.json");
      writeFileSync(file, JSON.stringify(await runs()));
      expect(drawCanRun(cfg.drawRecordFor({ MANDATE_DRAW_FILE: file }))).toBe(true);
      expect(cfg.pageExtensionsFor(null, drawCanRun(cfg.drawRecordFor({ MANDATE_DRAW_FILE: file })))).toContain("draw.tsx");
      expect(drawCanRun(cfg.drawRecordFor({}))).toBe(false);
      writeFileSync(file, JSON.stringify({ ...(await runs()), badges: null, humanCheck: null }));
      expect(drawCanRun(cfg.drawRecordFor({ MANDATE_DRAW_FILE: file }))).toBe(false);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it("the menu: no 'Daily draw' and no link to /draw/ while the draw cannot run; with a record that can run it is back, in its old place (after Verified humans, before Send it)", async () => {
    expect(NAV.map((l) => l.label)).not.toContain("Daily draw");
    expect(NAV.some((l) => l.href.includes("/draw"))).toBe(false);
    const nav = navOf as unknown as (rec: typeof mandate, d: unknown, b?: unknown) => { href: string; label: string }[];
    const labels = nav(DEPLOYED, await runs()).map((l) => l.label);
    expect(labels).toContain("Daily draw");
    expect(labels.indexOf("Daily draw")).toBe(labels.indexOf("Send it") - 1);
    expect(nav(DEPLOYED, await runs()).find((l) => l.label === "Daily draw")?.href).toMatch(/\/draw\/$/);
    const withDesk = { ...DEPLOYED, pot: "0x00000000000000000000000000000000000000a7" as `0x${string}`, privateSwap: "0x00000000000000000000000000000000000d35c0" as `0x${string}` };
    expect(nav(withDesk, await runs()).map((l) => l.label)).toEqual(["The pool", "Put money in", "Borrow against a stock", "Lend and bring (testnets)", "Curators", "Curator tools", "Verified humans", "Pay privately", "Daily draw", "Send it"]);
    expect(nav(DEPLOYED, await runs()).map((l) => l.label)).toEqual(["The pool", "Put money in", "Borrow against a stock", "Lend and bring (testnets)", "Curators", "Curator tools", "Daily draw", "Send it"]);
    // the Borrow page is in the menu only while the borrow record lists a Morpho market (script/borrow.py)
    const { parseBorrow } = await import("../deployment");
    expect(nav(DEPLOYED, await runs(), parseBorrow(undefined)).map((l) => l.label)).not.toContain("Borrow against a stock");
  });

  it("no rendered page of the live record, nor the layout around it, links to /draw/, names 'Daily draw', or says 'real ETH'; and the human panel itself (its Verify words, drawn on /human only after its chain reads, so mounted here on its own for the live record) says neither", async () => {
    const Layout = (await import("../app/layout")).default as FunctionComponent<{ children: React.ReactNode }>;
    for (const dir of PAGE_DIRS) {
      const Page = await appPage(dir);
      const html = renderToStaticMarkup(createElement(Layout, null, createElement(Page)));
      expect(html, dir || "home").not.toMatch(/href="[^"]*\/draw\/?"/);
      expect(html, dir || "home").not.toContain("Daily draw");
      expect(html, dir || "home").not.toContain("real ETH");
      expect(html, dir || "home").not.toMatch(/daily draw/i);
      // 2026-11-28: a record with no badges and no human check (the fixed build's test kit) renders no Verify panel on any page
      if (mandate.badges === null) expect(html, dir || "home").not.toContain("data-world-verify");
    }
    // twenty-fifth review (5c): the static /human page shows only "Checking these contracts…"; the panel's Verify words are checked here
    const { WorldVerify, testWalletWords } = await import("../components/world-verify");
    const dep = await import("../deployment");
    for (const account of mandate.badges === null ? [] : [null, "0x00000000000000000000000000000000000000e1"]) {
      const panel = renderToStaticMarkup(createElement(WorldVerify as unknown as FunctionComponent<{ rec: unknown; account: string | null; connect: () => void }>, { rec: mandate, account, connect: () => {} }));
      expect(panel).toContain(testWalletWords(dep.draw).replace(/'/g, "&#x27;"));
      expect(panel).not.toMatch(/real[ -]ETH|daily draw/i);
    }
  });

  it("the draw page's file, if it is ever built while the draw cannot run, is still a 404 (notFound): a second fence; with a record that can run it renders the page", async () => {
    const Draw = (await import("../app/draw/page.draw")).default as FunctionComponent;
    expect(() => renderToStaticMarkup(createElement(Draw))).toThrow(/NEXT_HTTP_ERROR_FALLBACK;404/);
    const r = await runs();
    vi.resetModules();
    vi.doMock("../deployment", async (orig) => ({ ...((await orig()) as object), draw: r }));
    try {
      const Again = (await import("../app/draw/page.draw")).default as FunctionComponent;
      const html = renderToStaticMarkup(createElement(Again));
      expect(html).toContain("<h1");
      expect(html).toContain("Daily draw");
      const site = (await import("../components/site")) as typeof import("../components/site");
      expect(site.NAV.some((l) => l.label === "Daily draw")).toBe(true);
    } finally {
      vi.doUnmock("../deployment");
      vi.resetModules();
    }
  });
});

describe("the twenty-fifth review of G-D4 (2026-11-26): the draw runs only once its jar is set, read back (jarSetAt), and next.config follows the one rule", () => {
  const runs = async () => {
    const dep = await import("../deployment");
    return { ...dep.draw, tipJar: { address: dep.draw.tipJar!.address, draw: true }, badges: MADE as `0x${string}`, humanCheck: MADE as `0x${string}`, jarSetAt: 26_487_200 };
  };

  it("badges and human check named but no jarSetAt (the Safe batch not read back): cannot run: no draw words in the footer, no /draw in the menu; with jarSetAt it can; the rule's comment says what jarSetAt is", async () => {
    const { drawCanRun } = await import("../draw-runs.mjs");
    const { footerWords } = (await import("../components/site")) as unknown as { footerWords: (rec: typeof mandate, d: unknown, st: unknown, b?: unknown) => string };
    const dep = await import("../deployment");
    const nav = navOf as unknown as (rec: typeof mandate, d: unknown, b?: unknown) => { href: string; label: string }[];
    const { jarSetAt: _j, ...named } = await runs();
    for (const d of [named, { ...named, jarSetAt: 0 }, { ...named, jarSetAt: -5 }, { ...named, jarSetAt: "26487200" }]) {
      expect(drawCanRun(d), JSON.stringify(d)).toBe(false);
      expect(footerWords(DEPLOYED, d, dep.stocks, NO_BORROW)).not.toMatch(/draw|real ETH|Ethereum/);
      expect(nav(DEPLOYED, d).some((l) => l.href.includes("/draw"))).toBe(false);
    }
    const set = await runs();
    expect(drawCanRun(set)).toBe(true);
    expect(footerWords(DEPLOYED, set, dep.stocks, NO_BORROW)).toContain("The daily draw runs on Ethereum and sends real ETH");
    expect(nav(DEPLOYED, set).some((l) => l.href.endsWith("/draw/"))).toBe(true);
    const rule = readFileSync(join(__dirname, "..", "draw-runs.mjs"), "utf8");
    expect(rule).toMatch(/jarSetAt/);
    expect(rule).toMatch(/human\(\)/);
    expect(rule).toMatch(/subId\(\)/);
    // the live record names no jarSetAt: nothing changes in the export
    expect((dep.draw as unknown as { jarSetAt?: unknown }).jarSetAt).toBeUndefined();
    expect(drawCanRun(dep.draw)).toBe(false);
  });

  it("the parsed record (deployment.ts parseDraw) carries jarSetAt as written, so the menu, the footer and the panel decide on the same value next.config reads raw", async () => {
    const dep = await import("../deployment");
    const r = await runs();
    expect((dep.parseDraw(r) as unknown as { jarSetAt?: unknown }).jarSetAt).toBe(26_487_200);
    expect((dep.parseDraw({ ...r, jarSetAt: "x" }) as unknown as { jarSetAt?: unknown }).jarSetAt).toBe("x");
    const { drawCanRun } = await import("../draw-runs.mjs");
    expect(drawCanRun(dep.parseDraw(r))).toBe(true);
    const { jarSetAt: _j, ...noSet } = r;
    expect(drawCanRun(dep.parseDraw(noSet))).toBe(false);
  });

  it("5d: next.config's pageExtensions is decided by drawCanRun(drawRecordFor(env)): a fork record that can run (MANDATE_DRAW_FILE) gives 'draw.tsx'; the live record does not", async () => {
    const dir = mkdtempSync(join(tmpdir(), "draw-cfg-"));
    const was = process.env.MANDATE_DRAW_FILE;
    try {
      const file = join(dir, "draw.json");
      writeFileSync(file, JSON.stringify(await runs()));
      process.env.MANDATE_DRAW_FILE = file;
      vi.resetModules();
      const can = (await import("../next.config")) as unknown as { default: { pageExtensions?: string[] } };
      expect(can.default.pageExtensions).toContain("draw.tsx");
      const { jarSetAt: _j, ...unset } = await runs();
      writeFileSync(file, JSON.stringify(unset));
      vi.resetModules();
      const cannot = (await import("../next.config")) as unknown as { default: { pageExtensions?: string[] } };
      expect(cannot.default.pageExtensions).not.toContain("draw.tsx");
      delete process.env.MANDATE_DRAW_FILE;
      vi.resetModules();
      const live = (await import("../next.config")) as unknown as { default: { pageExtensions?: string[] } };
      // no draw; the private and Verified humans pages for the main networks that name them (second review of the switch)
      expect(live.default.pageExtensions).toEqual(["tsx", "ts", "jsx", "js", "open.tsx", "pot.tsx"]);
    } finally {
      if (was === undefined) delete process.env.MANDATE_DRAW_FILE;
      else process.env.MANDATE_DRAW_FILE = was;
      vi.resetModules();
      rmSync(dir, { recursive: true, force: true });
    }
  });
});
