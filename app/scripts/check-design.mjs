// check-design.mjs: the RENDERED pages against the design laws. The stylesheet's rules are read by tests/design.test.ts; this reads what a
// browser is actually sent. Run against a running app (npm run build && npm start, then: node scripts/check-design.mjs http://127.0.0.1:3000).
//
//   one h1 per page                          the page says what it is
//   at most ONE primary action per page      Hick, staging: one thing is the thing to do
//   at most 7 pages in the navigation        Miller
//   the page you are on is marked            Jakob: aria-current="page", on the right link
//   a way past the header, a main landmark   Jakob, and Fitts for a keyboard
//   the wallet is in the header              Jakob: where every site keeps it
//   at most 5 rows in a group of checks      Miller: the verify page is read in chunks
//   the first byte inside 400 ms, warm       Doherty: the page paints before the chain has answered
//
// A checker that cannot fail proves nothing, so it first runs on a page built to be wrong and must find every fault in it.

import { readFileSync } from "node:fs";

const LIMITS = { nav: 7, primaryPerPage: 1, group: 5, firstByteMs: 400 };

/** Every feature has a page of its own, so every one is checked: the slugs are read from the list the app itself uses (lib/features.ts), never typed again here. */
const FEATURE_SLUGS = [...readFileSync(new URL("../lib/features.ts", import.meta.url), "utf8").matchAll(/\{ slug: "([a-z-]+)"/g)].map((m) => m[1]);
const FEATURE_PAGES = FEATURE_SLUGS.map((slug) => ({ path: `/features/${slug}`, current: "Features" }));

const BASE_PAGES = [
  { path: "/", current: "Customer" },
  { path: "/book", current: "Customer" },
  { path: "/track", current: "Customer" },
  { path: "/track?order=A-1040", current: "Customer" },
  { path: "/shop", current: "Customer" },
  { path: "/merchant", current: "Merchant", side: "Overview" },
  { path: "/merchant/money/sales", current: "Merchant", side: "Money", tab: "Sales" },
  { path: "/merchant/money/sales?source=chain", current: "Merchant", side: "Money", tab: "Sales" },
  { path: "/merchant/money/sales?source=graph", current: "Merchant", side: "Money", tab: "Sales" },
  { path: "/merchant/money/payouts", current: "Merchant", side: "Money", tab: "Payouts" },
  { path: "/merchant/desk/orders", current: "Merchant", side: "Desk", tab: "Orders" },
  { path: "/merchant/desk/calendar", current: "Merchant", side: "Desk", tab: "Calendar" },
  { path: "/merchant/catalog/media", current: "Merchant", side: "Catalog" },
  { path: "/merchant/settings/connections", current: "Merchant", side: "Settings" },
  { path: "/features", current: "Features" },
  ...FEATURE_PAGES,
  { path: "/receipt", current: "Customer" },
  { path: "/api", current: "API" },
  { path: "/verify", current: "Verify" },
];

/**
 * The pages to check. Set KIT_RECEIPT_TX to a real payment's transaction hash (a payment through the router, on the network the app records)
 * and the receipt of that payment is checked as well. It is read from the environment, never written in the code: a 32-byte constant in the
 * code is exactly what tests/gate.test.ts refuses, because a key looks the same.
 */
export function pagesFor(env) {
  const tx = env.KIT_RECEIPT_TX;
  if (tx === undefined || tx === "") return BASE_PAGES;
  if (!/^0x[0-9a-fA-F]{64}$/.test(tx)) throw new Error("KIT_RECEIPT_TX is not a transaction hash (0x and 64 hexadecimal characters)");
  return [...BASE_PAGES, { path: `/receipt?tx=${tx}`, current: "Customer" }];
}

/** The addresses a page's navigations point at: the sidebar of a dashboard and the row of an area's pages. */
export function navLinksIn(html) {
  const side = /<nav aria-label="[A-Za-z]+ sections">([\s\S]*?)<\/nav>/.exec(html)?.[1] ?? "";
  const row = /<div class="subnav-inner">([\s\S]*?)<\/div>/.exec(html)?.[1] ?? "";
  return [...new Set([...side.matchAll(/<a\s[^>]*href="([^"#?]+)"/g), ...row.matchAll(/<a\s[^>]*href="([^"#?]+)"/g)].map((m) => m[1]))];
}

/** Every law a page's HTML breaks, in words. `expectedSide` is the label the dashboard's sidebar must mark as the current page, when the page has one; `expectedTab` the tab its hub must mark. */
export function problemsIn(html, expectedCurrent, expectedSide, expectedTab) {
  const found = [];
  const count = (re) => (html.match(re) ?? []).length;
  if (count(/<h1[\s>]/g) !== 1) found.push(`${count(/<h1[\s>]/g)} h1 elements, not one`);
  if (count(/data-primary="true"/g) > LIMITS.primaryPerPage) found.push(`${count(/data-primary="true"/g)} primary actions, more than ${LIMITS.primaryPerPage}`);
  const nav = /<nav aria-label="Pages">([\s\S]*?)<\/nav>/.exec(html)?.[1] ?? "";
  const links = (nav.match(/<a\s/g) ?? []).length;
  if (!nav) found.push("no navigation");
  else if (links > LIMITS.nav) found.push(`${links} pages in the navigation, more than ${LIMITS.nav}`);
  const current = [...nav.matchAll(/<a\s[^>]*aria-current="page"[^>]*>([^<]*)</g)].map((m) => m[1]);
  if (current.length !== 1 || current[0] !== expectedCurrent) found.push(`the navigation marks ${JSON.stringify(current)} as the current page, not ${JSON.stringify(expectedCurrent)}`);
  if (!/<a class="skip" href="#main"/.test(html) || !/<main id="main"/.test(html)) found.push("no skip link to a main landmark");
  if (!/<html lang="[a-z-]+"/.test(html)) found.push("no page language");
  if (!/Connect wallet/.test(html) && !/Connected/.test(html)) found.push("no wallet in the header");
  for (const body of html.matchAll(/<tbody[^>]*>([\s\S]*?)<\/tbody>/g)) {
    const rows = (body[1].match(/<tr[\s>]/g) ?? []).length;
    if (rows > LIMITS.group) found.push(`a table of ${rows} rows, more than ${LIMITS.group} in one group`);
  }
  if (expectedSide !== undefined) {
    const side = /<nav aria-label="[A-Za-z]+ sections">([\s\S]*?)<\/nav>/.exec(html)?.[1];
    if (!side) found.push("no sidebar");
    else {
      const sideLinks = (side.match(/<a\s/g) ?? []).length;
      if (sideLinks > LIMITS.nav) found.push(`${sideLinks} pages in the sidebar, more than ${LIMITS.nav}`);
      for (const group of side.matchAll(/<ul>([\s\S]*?)<\/ul>/g)) {
        const items = (group[1].match(/<li>/g) ?? []).length;
        if (items > LIMITS.group) found.push(`a sidebar group of ${items} pages, more than ${LIMITS.group}`);
      }
      const here = [...side.matchAll(/<a\s[^>]*aria-current="page"[^>]*>(?:<svg[\s\S]*?<\/svg>)?<span>([^<]*)<\/span>/g)].map((m) => m[1]);
      if (here.length !== 1 || here[0] !== expectedSide) found.push(`the sidebar marks ${JSON.stringify(here)} as the current page, not ${JSON.stringify(expectedSide)}`);
    }
  }
  // the tabs of a hub: where the page is one of several, the hub's tabs are there, at most five, and the page you are on is the one marked (never none, never two)
  const tabs = /<nav class="hub-tabs" aria-label="[A-Za-z ]+ pages">([\s\S]*?)<\/nav>/.exec(html)?.[1];
  if (expectedTab !== undefined) {
    if (!tabs) found.push("no tabs under the title of a page that is one of a hub's");
    else {
      const tabLinks = (tabs.match(/<a\s/g) ?? []).length;
      if (tabLinks > LIMITS.group) found.push(`${tabLinks} tabs in a hub, more than ${LIMITS.group}`);
      const marked = [...tabs.matchAll(/<a\s[^>]*aria-current="page"[^>]*>([^<]*)</g)].map((m) => m[1]);
      if (marked.length !== 1 || marked[0] !== expectedTab) found.push(`the tabs mark ${JSON.stringify(marked)} as the current page, not ${JSON.stringify(expectedTab)}`);
    }
  } else if (tabs) found.push("tabs on a page that is not one of a hub's");
  return found;
}

// The control: a page built to break every law above must be caught on every one of them.
function control() {
  const bad =
    '<html><body><h1>a</h1><h1>b</h1><nav aria-label="Pages">' +
    Array.from({ length: 9 }, (_, i) => `<a href="/${i}">${i}</a>`).join("") +
    '</nav><main><button data-primary="true">x</button><button data-primary="true">y</button>' +
    `<table><tbody>${"<tr><td>1</td></tr>".repeat(6)}</tbody></table></main></body></html>`;
  const found = problemsIn(bad, "Pay");
  const need = ["h1 elements", "primary actions", "pages in the navigation", "current page", "skip link", "page language", "no wallet", "rows"];
  const missed = need.filter((n) => !found.some((f) => f.includes(n)));
  if (missed.length) throw new Error(`the control did not catch: ${missed.join(", ")}`);
  // a sidebar built to be wrong: eight pages in one group, two marked current, and the wrong one
  const wrongSide =
    '<nav aria-label="Pages"><a href="/" aria-current="page">Customer</a></nav><h1>a</h1><a class="skip" href="#main">s</a><main id="main"></main><html lang="en">Connect wallet' +
    '<nav aria-label="Merchant sections"><ul>' +
    Array.from({ length: 8 }, (_, i) => `<li><a class="dash-link" href="/${i}"${i < 2 ? ' aria-current="page"' : ""}><span>Item ${i}</span></a></li>`).join("") +
    "</ul></nav>";
  const sideFound = problemsIn(wrongSide, "Customer", "Sales");
  const sideNeed = ["pages in the sidebar", "sidebar group", "the sidebar marks"];
  const sideMissed = sideNeed.filter((n) => !sideFound.some((f) => f.includes(n)));
  if (sideMissed.length) throw new Error(`the control did not catch: ${sideMissed.join(", ")}`);
  if (!problemsIn("<html></html>", "Pay", "Sales").some((f) => f.includes("no sidebar"))) throw new Error("the control did not catch: no sidebar");
  // tabs built to be wrong: six of them, two marked, and the wrong one; then no tabs at all where there should be; then tabs where there should be none
  const wrongTabs =
    '<nav class="hub-tabs" aria-label="Money pages"><ul>' +
    Array.from({ length: 6 }, (_, i) => `<li><a href="/${i}"${i < 2 ? ' aria-current="page"' : ""}>Tab ${i}</a></li>`).join("") +
    "</ul></nav>";
  const tabsFound = problemsIn(wrongTabs, "Merchant", undefined, "Sales");
  const tabsNeed = ["tabs in a hub", "the tabs mark", "tabs on a page"];
  const tabsMissed = tabsNeed.filter((n) => !(n === "tabs on a page" ? problemsIn(wrongTabs, "Merchant").some((f) => f.includes(n)) : tabsFound.some((f) => f.includes(n))));
  if (tabsMissed.length) throw new Error(`the control did not catch: ${tabsMissed.join(", ")}`);
  if (!problemsIn("<html></html>", "Merchant", undefined, "Sales").some((f) => f.includes("no tabs"))) throw new Error("the control did not catch: no tabs");
  return found.length + sideFound.length + tabsFound.length;
}

async function firstByteAndBody(url) {
  const started = performance.now();
  const res = await fetch(url, { cache: "no-store" });
  const reader = res.body.getReader();
  const first = await reader.read();
  const firstByte = performance.now() - started;
  const chunks = [first.value];
  for (;;) {
    const next = await reader.read();
    if (next.done) break;
    chunks.push(next.value);
  }
  return { status: res.status, firstByte, html: Buffer.concat(chunks.filter(Boolean)).toString("utf8") };
}

async function main() {
  const base = (process.argv[2] ?? "http://127.0.0.1:3000").replace(/\/$/, "");
  const caught = control();
  const problems = [];
  const times = [];
  const links = new Set();
  const PAGES = pagesFor(process.env);
  for (const page of PAGES) {
    await firstByteAndBody(base + page.path); // a warm-up: the first request after a start compiles nothing here, but opens connections
    const runs = [];
    let html = "";
    for (let i = 0; i < 3; i++) {
      const r = await firstByteAndBody(base + page.path);
      if (r.status !== 200) problems.push(`${page.path}: status ${r.status}`);
      runs.push(r.firstByte);
      html = r.html;
    }
    runs.sort((a, b) => a - b);
    const median = runs[1];
    times.push(`${page.path} ${Math.round(median)} ms`);
    if (median > LIMITS.firstByteMs) problems.push(`${page.path}: the first byte took ${Math.round(median)} ms, over ${LIMITS.firstByteMs}`);
    for (const p of problemsIn(html, page.current, page.side, page.tab)) problems.push(`${page.path}: ${p}`);
    for (const href of navLinksIn(html)) links.add(href);
  }
  // a navigation that points at a page that is not there is a broken promise: every address in a sidebar or a row of pages must answer
  for (const href of links) {
    const res = await fetch(base + href, { cache: "no-store" });
    await res.arrayBuffer();
    if (res.status !== 200) problems.push(`${href}: a link in the navigation answers ${res.status}`);
  }
  if (problems.length) {
    console.error(problems.join("\n"));
    process.exit(1);
  }
  console.log(`${PAGES.length} pages keep the laws (one h1, at most one primary, at most ${LIMITS.nav} pages in the navigation and the sidebar, the current page marked in both, the current tab of a hub marked, no dead link in either, a skip link, the wallet in the header, groups of at most ${LIMITS.group}); warm first byte: ${times.join(", ")}; the control found ${caught} faults in a page built to be wrong`);
}

if (import.meta.url === `file://${process.argv[1]}`) main().catch((e) => {
  console.error(e instanceof Error ? e.message : e);
  process.exit(1);
});
