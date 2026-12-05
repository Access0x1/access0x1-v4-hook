// EVERY PAGE OF THE EXPORT, IN A REAL BROWSER, AGAINST THE LIVE CHAIN, WITH NO WALLET: each page the export holds loads, its reads settle,
// and it shows no console error and no "couldn't load". Needs the network (Unichain Sepolia, and Tor with READS=private), so it is a command
// of its own, run after the site check (bash script/build-site.sh), not part of it. It lives in extend/, outside the template's
// tree hash (lib/tree-hash.mjs), as e2e-anon.mjs does.
//
//   node extend/live-pages-check.mjs                          (in app/) serve extend/out on 127.0.0.1:3078/hook and check it, reading directly,
//                                                             as a visitor does
//   READS=private node extend/live-pages-check.mjs            the same, as the visitor who chose private reads (Tor; slower)
//   APP_URL=https://access0x1.com/hook node extend/live-pages-check.mjs    against the running site
//   NET=base APP_URL=https://access0x1.com/hook node extend/live-pages-check.mjs    every page opened on a real-money network of the
//                                                                           switch (?net=base, unichain, ethereum or ink): no wallet, reads only
//
// Why: 2026-11-28 access0x1.com/hook and /hook/pool showed "This page couldn't load" ("Cannot mix BigInt and other types") once the fixed
// build's pool was read: viem returns a uint40 as a JS number and the pages did block arithmetic on it as a bigint. 2384 unit tests passed,
// because none rendered a page from what the chain really returns. This one does.
//
// Beyond loading clean: /pool/ shows the range, Chainlink's price and the fee as numbers; /money/ gives a quote for 0.001 ETH; /exit/ shows its
// no-wallet state. Playwright is the one installed for colmado-next in the fleet checkout (PLAYWRIGHT_FROM names another package.json).
import { readdirSync, statSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, join, relative } from "node:path";
import { fileURLToPath } from "node:url";
import { serveExport } from "./serve-export.mjs";

const out = join(dirname(fileURLToPath(import.meta.url)), "out");
const from = process.env.PLAYWRIGHT_FROM ?? "/Users/Rensley/Desktop/claude/fleet/apps/colmado-next/package.json";
const { chromium } = createRequire(from)("@playwright/test");
const priv = process.env.READS === "private";
const SETTLE_S = Number(process.env.SETTLE_S ?? 150);
// A real-money network of the pages' switch, by its name in the address (?net=). Unset: the pages' default, test coins.
const NET = process.env.NET ?? "";
if (NET && !/^(base|unichain|ethereum|ink)$/.test(NET)) throw new Error(`NET is ${NET}: use base, unichain, ethereum or ink`);
const query = NET ? `?net=${NET}` : "";

// The export's pages, read from the folder (never a typed list): every .html outside _next, as its address under /hook.
const pages = [];
(function walk(d) {
  for (const f of readdirSync(d)) {
    const p = join(d, f);
    if (statSync(p).isDirectory()) {
      if (f !== "_next") walk(p);
    } else if (f.endsWith(".html")) {
      const rel = relative(out, p).replace(/\\/g, "/");
      pages.push(rel === "index.html" ? "/" : rel.endsWith("/index.html") ? `/${rel.slice(0, -"index.html".length)}` : `/${rel}`);
    }
  }
})(out);
pages.sort();

let server = null;
let base = process.env.APP_URL?.replace(/\/$/, "");
if (!base) ({ server, base } = await serveExport(out, 3078));

// What each page must show once settled, beyond loading clean (the sandbox page and the 404s only load clean).
const EXPECT = {
  "/pool/": [
    ["the range as numbers", /Range now \(lower to upper\)\s*-?\d+ to -?\d+/],
    ["Chainlink's price as a number", /Chainlink's price \(the pool's source\)\s*\d+(\.\d+)? \w+ per \w+ \(tick -?\d+\)/],
    ["the fee as a number", /This swap pays[^\d]*\d+\s+\d+(\.\d+)?%/],
  ],
  "/exit/": [["its no-wallet state", /No wallet connected\./]],
};
const SETTLED = (text) => !/Reading [A-Z][\w ]+…|Starting private reads/.test(text);
const BROKEN = /couldn.t load|Application error|Cannot mix BigInt/i;

const browser = await chromium.launch();
const results = [];
for (const path of pages) {
  const ctx = await browser.newContext();
  if (priv) await ctx.addInitScript(() => sessionStorage.setItem("mandate.reads.direct", "0"));
  const page = await ctx.newPage();
  const errors = [];
  page.on("console", (m) => {
    if (m.type() === "error") errors.push(m.text().slice(0, 300));
  });
  page.on("pageerror", (e) => errors.push(`pageerror: ${String(e.stack ?? e).slice(0, 600)}`));
  const problems = [];
  let text = "";
  try {
    const res = await page.goto(`${base}${path}${query}`, { waitUntil: "load" });
    // a real host answers its not-found pages with 404 (the local export server answers 200): that status, and the browser's own
    // "Failed to load resource … 404" line for the document, are right for those two paths and wrong for every other
    const notFound = /^\/(404|_not-found)\/$/.test(path);
    if (!res || (res.status() >= 400 && !(notFound && res.status() === 404))) problems.push(`status ${res?.status()}`);
    if (notFound && res?.status() === 404) for (let i = errors.length - 1; i >= 0; i--) if (/Failed to load resource.*404/.test(errors[i])) errors.splice(i, 1);
    const sandbox = path.endsWith("anon-rpc-iframe.html");
    for (let i = 0; i < SETTLE_S && !sandbox; i++) {
      text = (await page.locator("body").innerText().catch(() => "")).replace(/\s+/g, " ");
      if (BROKEN.test(text)) break;
      if (i >= 3 && SETTLED(text)) break;
      await page.waitForTimeout(1000);
    }
    if (path === "/money/") {
      const input = page.locator('input[inputmode="decimal"]').first();
      await input.fill("0.001", { timeout: 10000 }).catch((e) => problems.push(`could not type 0.001 ETH: ${String(e).split("\n")[0]}`));
      for (let i = 0; i < 30; i++) {
        text = (await page.locator("body").innerText().catch(() => "")).replace(/\s+/g, " ");
        if (/You pay about/.test(text) || BROKEN.test(text)) break;
        await page.waitForTimeout(1000);
      }
      const m = text.match(/You pay about .*? You get [^,]*/);
      if (m) console.log(`     /money/ quote for 0.001 ETH: ${m[0]}`);
      else problems.push(`no quote for 0.001 ETH (${(text.match(/Joining paused[^.]*|Price too old[^.]*|Could not read[^.]*/) ?? ["no reason shown"])[0]})`);
    }
    await page.waitForTimeout(2000);
    // the detail is one press away behind closed disclosures (2026-11-29, the word budget): opened here, so what is checked is on the page
    await page.evaluate(() => document.querySelectorAll("details").forEach((d) => (d.open = true))).catch(() => {});
    text = (await page.locator("body").innerText().catch(() => "")).replace(/\s+/g, " ");
    if (!sandbox && !SETTLED(text)) problems.push(`reads did not settle in ${SETTLE_S} s`);
    if (BROKEN.test(text)) problems.push(`the page says: ${(text.match(BROKEN) ?? [""])[0]}`);
    const failed = text.match(/Could not read: [^.]*/);
    if (failed) problems.push(failed[0]);
    for (const [what, re] of EXPECT[path] ?? []) if (!re.test(text)) problems.push(`does not show ${what}`);
    if (path === "/pool/") {
      const show = (re) => (text.match(re) ?? ["(none)"])[0];
      console.log(`     /pool/: ${show(/Range now \(lower to upper\)\s*-?\d+ to -?\d+/)}; ${show(/Chainlink's price \(the pool's source\)\s*[^)]*\)/)}; ${show(/A swap[^.]*pays [\d.]+%/)}`);
    }
  } catch (e) {
    problems.push(String(e).split("\n")[0]);
  }
  for (const e of errors) problems.push(`console: ${e}`);
  const status = await page.locator('[data-testid="reads-status"]:visible').getAttribute("data-status").catch(() => null);
  results.push({ path, ok: problems.length === 0, problems, status });
  console.log(`${problems.length ? "FAIL" : "ok  "} ${path}${status ? ` (reads ${status})` : ""}${problems.length ? "\n       " + problems.join("\n       ") : ""}`);
  await ctx.close();
}
await browser.close();
server?.close();
const good = results.filter((r) => r.ok).length;
console.log(`live pages check: ${good} of ${results.length} pages ok against ${base}${NET ? ` on ${NET} (real money, no wallet)` : ""} (reads ${priv ? "private" : "direct"})`);
process.exit(good === results.length ? 0 : 1);
