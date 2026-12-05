// PRIVATE READS IN A REAL BROWSER (extend/anon.ts), against the built export (bash script/build-site.sh) served under /hook with the headers
// access0x1.com sends (extend/serve-export.mjs). Or, with APP_URL set, against a running site (https://access0x1.com/hook after a deploy).
//
//   node extend/e2e-anon.mjs                 serve extend/out on 127.0.0.1:3077/hook and check it
//   APP_URL=https://access0x1.com/hook node extend/e2e-anon.mjs
//
// The moments that matter:
//  1. The pool page's reads come up private and the pool's block is read through Tor, while the PAGE makes no request to a read RPC itself.
//  2. The money page (Robinhood Chain's stock reads) and the human page (Ethereum) make no direct request to a read RPC either.
//  3. Fail closed: with the bootstrap RPC blocked, private reads cannot start; the page says nothing was read and STILL asks no read RPC.
//  4. The visitor's own choice: "Read directly instead" reads directly, and the page says it is not private.
// Playwright is the one installed for colmado-next in the fleet checkout (PLAYWRIGHT_FROM names another package.json).
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { serveExport } from "./serve-export.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const from = process.env.PLAYWRIGHT_FROM ?? "/Users/Rensley/Desktop/claude/fleet/apps/colmado-next/package.json";
const { chromium } = createRequire(from)("@playwright/test");
// The read RPCs of the three networks (deployment.ts), and the bootstrap (anon.ts): none may be asked by the page itself while reads are private.
const src = readFileSync(join(here, "deployment.ts"), "utf8");
const READ_HOSTS = [...new Set([...src.matchAll(/rpcUrls: \[([^\]]*)\]/g)].flatMap((m) => [...m[1].matchAll(/"https:\/\/([^"/]+)/g)].map((x) => x[1])))];
const BOOTSTRAP = "https://ethereum-rpc.publicnode.com";

let server = null;
let base = process.env.APP_URL?.replace(/\/$/, "");
if (!base) ({ server, base } = await serveExport(join(here, "out"), 3077));

let failed = 0;
const ok = (c, m) => {
  console.log(`${c ? "ok  " : "FAIL"} ${m}`);
  if (!c) failed++;
};

async function visit(path, { block = false, wait = 60, direct = false, until = null } = {}) {
  const browser = await chromium.launch();
  const context = await browser.newContext();
  // the pages read directly until asked (anon.ts startsDirect): every visit here begins as the visitor who chose private reads
  await context.addInitScript(() => sessionStorage.getItem("mandate.reads.direct") ?? sessionStorage.setItem("mandate.reads.direct", "0"));
  const page = await context.newPage();
  const asked = [];
  const csp = [];
  page.on("request", (r) => {
    try {
      asked.push({ host: new URL(r.url()).host, body: r.postData() ?? "" });
    } catch {
      /* not a URL */
    }
  });
  page.on("console", (m) => {
    if (/Content Security Policy|Refused to/i.test(m.text())) csp.push(m.text().slice(0, 200));
  });
  if (block) await page.route(`${BOOTSTRAP}/**`, (route) => route.abort());
  await page.goto(`${base}${path}`);
  const badge = page.locator('[data-testid="reads-status"]:visible');
  if (direct) await badge.locator("button").click();
  let s = "";
  for (let i = 0; i < wait; i++) {
    s = (await badge.getAttribute("data-status").catch(() => "")) ?? "";
    if (s === "private" || s === "failed" || (direct && s === "direct")) break;
    await page.waitForTimeout(1500);
  }
  let seen = "";
  if (until) {
    for (let i = 0; i < wait; i++) {
      seen = (await page.locator("main").innerText().catch(() => "")).replace(/\s+/g, " ");
      if (until.test(seen)) break;
      await page.waitForTimeout(2000);
    }
  }
  const said = await badge.innerText().catch(() => "");
  await browser.close();
  return { s, seen, asked, csp, said };
}
// The one request the page itself may make to a read RPC while private: the bootstrap's read of the specifier contract (anon.ts TOR), and
// only to the bootstrap's own address. Every other request to a read RPC is a direct read.
const SPECIFIER = "0x700da3193d35fa54cd3fbf29b66f2a2a0385659e";
const bootHost = new URL(BOOTSTRAP).host;
const isBootstrap = (a) => a.host === bootHost && (a.body === "" || a.body.toLowerCase().includes(SPECIFIER) || /"eth_chainId"|"eth_blockNumber"/.test(a.body));
const direct = (r) => r.asked.filter((a) => READ_HOSTS.includes(a.host) && !isBootstrap(a)).map((a) => `${a.host} ${a.body.slice(0, 80)}`);
const boots = (r) => r.asked.filter((a) => a.host === bootHost).map((a) => a.body.slice(0, 120));

console.log(`against ${base}; read hosts the page itself must not ask: ${READ_HOSTS.join(", ")}`);

let r = await visit("/pool/", { until: /Live: read at block \d+/ });
ok(r.s === "private", `pool page: reads come up private (${r.s})`);
ok(/Live: read at block \d+/.test(r.seen), `pool page: the pool's block was read through Tor: ${(r.seen.match(/Live: read at block \d+[^.]*/) ?? ["(none)"])[0]}`);
ok(direct(r).length === 0, `pool page: the page asked no read RPC itself (${direct(r).join(", ") || "none"})`);
console.log(`     bootstrap requests the page made: ${JSON.stringify(boots(r))}`);
ok(r.csp.length === 0, `pool page: its policy blocked nothing it needs (${r.csp.length}${r.csp.length ? ": " + r.csp[0] : ""})`);

for (const p of ["/money/", "/human/"]) {
  r = await visit(p, { wait: 40 });
  ok(r.s === "private" || r.s === "idle", `${p}: reads private or not yet needed (${r.s})`);
  ok(direct(r).length === 0, `${p}: the page asked no read RPC itself (${direct(r).join(", ") || "none"})`);
  ok(r.csp.length === 0, `${p}: its policy blocked nothing it needs (${r.csp.length}${r.csp.length ? ": " + r.csp[0] : ""})`);
}

r = await visit("/pool/", { block: true, wait: 70, until: /did not answer|failed|Nothing was read/i });
ok(r.s === "failed", `bootstrap blocked: reads are failed (${r.s})`);
ok(/nothing was read/i.test(r.said), "bootstrap blocked: the page says nothing was read");
ok(direct(r).length === 0, `bootstrap blocked: and STILL asked no read RPC: it failed closed (${direct(r).join(", ") || "none"})`);

r = await visit("/pool/", { direct: true, wait: 20, until: /Live: read at block \d+/ });
ok(r.s === "direct", `the visitor's choice: reads are direct (${r.s})`);
ok(/Direct: not private/.test(r.said), `the visitor's choice: the chip says the reads are not private (${r.said.replace(/\s+/g, " ")})`);
ok(direct(r).length > 0, `the visitor's choice: the page then asks a read RPC itself (${direct(r).join(", ") || "none"})`);

server?.close();
console.log(failed ? `${failed} FAILED` : "all passed");
process.exit(failed ? 1 : 0);
