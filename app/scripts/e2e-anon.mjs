// The two moments that matter for private reads, in real Chromium against a running app (default http://localhost:3055, `npx next dev -p 3055`):
//  1. Reads go through Anon-RPC: the page reaches "private", shows a block read from the chain, and the PAGE never made a request to a read RPC itself.
//  2. Fail closed: with the bootstrap RPC (the one read of the anon-rpc specifier) blocked, private reads cannot start; the page says it read nothing, and STILL makes no direct request.
// Playwright is the one installed for colmado-next in the fleet checkout (set PLAYWRIGHT_FROM to another package.json to use another).
import { createRequire } from "node:module";
const from = process.env.PLAYWRIGHT_FROM ?? "/Users/Rensley/Desktop/claude/fleet/apps/colmado-next/package.json";
const { chromium } = createRequire(from)("@playwright/test");
const base = process.env.APP_URL ?? "http://localhost:3055";
const READ_HOSTS = ["unichain-sepolia.drpc.org", "unichain-sepolia-rpc.publicnode.com", "sepolia.unichain.org"];
let failed = 0;
const ok = (c, m) => { console.log(`${c ? "ok  " : "FAIL"} ${m}`); if (!c) failed++; };

async function visit({ block = false, wait }) {
  const browser = await chromium.launch();
  const page = await (await browser.newContext()).newPage();
  const asked = [];
  const csp = [];
  page.on("request", (r) => { try { asked.push(new URL(r.url()).host); } catch { /* not a URL */ } });
  page.on("console", (m) => { if (/Content Security Policy|Refused to/i.test(m.text())) csp.push(m.text().slice(0, 160)); });
  if (block) await page.route("https://ethereum-rpc.publicnode.com/**", (route) => route.abort());
  await page.goto(base);
  const status = () => page.locator('[data-testid="reads-status"]').getAttribute("data-status").catch(() => "");
  let s = "";
  for (let i = 0; i < wait; i++) { s = await status(); if (s === "private" || s === "failed") break; await page.waitForTimeout(1500); }
  let chain = "";
  for (let i = 0; i < wait; i++) { chain = (await page.locator(".chainline").innerText().catch(() => "")).replace(/\n/g, " "); if (/read at block \d|did not answer/.test(chain)) break; await page.waitForTimeout(2000); }
  const said = await page.locator('[data-testid="reads-status"]').innerText().catch(() => "");
  await browser.close();
  return { s, chain, asked, csp, said };
}

let r = await visit({ wait: 60 });
ok(r.s === "private", `reads come up private (${r.s})`);
ok(/read at block [\d,]+/.test(r.chain), `the pool's block was read through it: ${r.chain.slice(0, 90)}`);
ok(!r.asked.some((h) => READ_HOSTS.includes(h)), "the page made no request to a read RPC itself");
ok(r.csp.length === 0, `its policy blocked nothing it needs (${r.csp.length})`);

r = await visit({ block: true, wait: 70 });
ok(r.s === "failed", `with the bootstrap RPC unreachable, reads are failed (${r.s})`);
ok(/did not answer/.test(r.chain), "the page says the network did not answer");
ok(/nothing was read/i.test(r.said), "and says nothing was read");
ok(!r.asked.some((h) => READ_HOSTS.includes(h)), "and STILL made no direct request: it failed closed");
process.exit(failed ? 1 : 0);
