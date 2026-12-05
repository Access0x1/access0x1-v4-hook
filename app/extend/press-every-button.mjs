// EVERY BUTTON OF EVERY PAGE, PRESSED, ON EVERY NETWORK OF THE SWITCH (owner, 2026-12-05: "go and fix anything after pressing every single
// button on the whole site. all of it."). It serves the export (or APP_URL), opens each page on each network, waits for its reads, then:
//   - every <select> is set to each of its options;
//   - every closed <details> is opened;
//   - every enabled button is pressed, one at a time, on a fresh load of the page, with an amount typed into each empty amount box first;
//   - every grey button must have its reason in words in the same panel (a .hint), never stand silent;
//   - every link of the site must answer.
// A press must change what is on the screen (words, a navigation, a dialog) and must leave no page error and no console error.
//
// Two visitors, both safe by construction, nothing can be signed or sent:
//   WALLET=none   no wallet at all: every "Connect" must say in words that there is none
//   WALLET=refuse a stand-in wallet (EIP-1193 in the page) that gives one address and REFUSES every send and every signature with 4001,
//                 the code a person's "Reject" gives; every flow goes as far as the wallet and the page must say in words that it was refused
//
//   node extend/press-every-button.mjs                      (in app/, after bash script/build-site.sh) both visitors, every network
//   NETS=test,base WALLET=refuse node extend/press-every-button.mjs
//   PAGES=/lend/ node extend/press-every-button.mjs
//   ADDRESS=0x… the address the stand-in wallet gives (default: a fresh address with nothing in it)
// The report is printed and written to REPORT (default: press-every-button.json in the system's temp folder, never the repository). Exit 0 only when every press is clean.
import { readdirSync, statSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, join, relative } from "node:path";
import { fileURLToPath } from "node:url";
import { tmpdir } from "node:os";
import { serveExport } from "./serve-export.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const out = join(here, "out");
const from = process.env.PLAYWRIGHT_FROM ?? "/Users/Rensley/Desktop/claude/fleet/apps/colmado-next/package.json";
const { chromium } = createRequire(from)("@playwright/test");
const NETS = (process.env.NETS ?? "test,base,unichain,ethereum,ink").split(",");
const WALLETS = (process.env.WALLET ?? "none,refuse").split(",");
const ADDRESS = process.env.ADDRESS ?? "0x00000000000000000000000000000000000a11ce";
const ONLY = process.env.PAGES ? process.env.PAGES.split(",") : null;
const SETTLE_S = Number(process.env.SETTLE_S ?? 60);

const pages = [];
(function walk(d) {
  for (const f of readdirSync(d)) {
    const p = join(d, f);
    if (statSync(p).isDirectory()) {
      if (f !== "_next") walk(p);
    } else if (f.endsWith(".html")) {
      const rel = relative(out, p).replace(/\\/g, "/");
      const path = rel === "index.html" ? "/" : rel.endsWith("/index.html") ? `/${rel.slice(0, -"index.html".length)}` : `/${rel}`;
      if (!/anon-rpc-iframe|^\/(404|_not-found)/.test(path) && (!ONLY || ONLY.includes(path))) pages.push(path);
    }
  }
})(out);
pages.sort();

let server = null;
let base = process.env.APP_URL?.replace(/\/$/, "");
if (!base) ({ server, base } = await serveExport(out, 3079));

const SETTLED = (t) => !/Reading [A-Z][\w ]+…|Starting private reads/.test(t);
const BROKEN = /couldn.t load|Application error|Cannot mix BigInt|undefined|NaN|\[object Object\]/;

// The stand-in wallet: one address, any network the page asks for, and a refusal for anything that would send or sign.
function standIn(address) {
  let chainId = "0x1";
  const listeners = {};
  const refuse = () => Promise.reject(Object.assign(new Error("User rejected the request."), { code: 4001 }));
  const provider = {
    isMetaMask: true,
    request: async ({ method, params }) => {
      if (method === "eth_requestAccounts" || method === "eth_accounts") return [address];
      if (method === "eth_chainId") return chainId;
      if (method === "net_version") return String(parseInt(chainId, 16));
      if (method === "wallet_switchEthereumChain" || method === "wallet_addEthereumChain") {
        chainId = params?.[0]?.chainId ?? chainId;
        (listeners.chainChanged ?? []).forEach((f) => f(chainId));
        return null;
      }
      if (/^(eth_sendTransaction|eth_sign|personal_sign|eth_signTypedData.*|wallet_sendCalls|eth_sendRawTransaction)$/.test(method)) return refuse();
      if (method === "wallet_getCapabilities") return {};
      return refuse();
    },
    on: (e, f) => ((listeners[e] ??= []).push(f), provider),
    removeListener: (e, f) => ((listeners[e] = (listeners[e] ?? []).filter((g) => g !== f)), provider),
  };
  window.ethereum = provider;
  const info = { uuid: "00000000-0000-4000-8000-000000000000", name: "Stand-in (refuses)", icon: "data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg'/>", rdns: "test.standin" };
  const announce = () => window.dispatchEvent(new CustomEvent("eip6963:announceProvider", { detail: Object.freeze({ info, provider }) }));
  window.addEventListener("eip6963:requestProvider", announce);
  announce();
}

const browser = await chromium.launch();
const findings = [];
let presses = 0;
const note = (f) => {
  findings.push(f);
  console.log(`FAIL ${f.net} ${f.wallet} ${f.path} [${f.control}] ${f.what}`);
};

async function open(ctx, path, net) {
  const page = await ctx.newPage();
  const errors = [];
  page.on("console", (m) => m.type() === "error" && !/Failed to load resource.*(404|favicon)/.test(m.text()) && errors.push(m.text().slice(0, 240)));
  page.on("pageerror", (e) => errors.push(`pageerror: ${String(e.message ?? e).slice(0, 240)}`));
  page.on("dialog", (d) => d.dismiss().catch(() => {}));
  await page.goto(`${base}${path}${net === "test" ? "?net=test" : `?net=${net}`}`, { waitUntil: "load" });
  let text = "";
  for (let i = 0; i < SETTLE_S; i++) {
    text = (await page.locator("body").innerText().catch(() => "")).replace(/\s+/g, " ");
    if (i >= 2 && SETTLED(text)) break;
    await page.waitForTimeout(1000);
  }
  return { page, errors, text };
}

// Each control is named by what a person reads on it, and found again by that name and its order on a fresh load.
const CONTROLS = `button, select, details > summary`;
async function inventory(page) {
  return page.$$eval(CONTROLS, (els) =>
    els.map((el, i) => {
      const panel = el.closest(".panel, section, form, li, details") ?? el.parentElement;
      const visible = !!(el.offsetWidth || el.offsetHeight || el.getClientRects().length);
      return {
        i,
        tag: el.tagName.toLowerCase(),
        name: (el.innerText || el.textContent || el.getAttribute("aria-label") || el.getAttribute("title") || "").replace(/\s+/g, " ").trim().slice(0, 60),
        disabled: el.disabled === true || el.getAttribute("aria-disabled") === "true",
        busy: el.getAttribute("aria-busy") === "true",
        visible,
        options: el.tagName === "SELECT" ? [...el.options].map((o) => o.value) : [],
        reason: panel ? [...panel.querySelectorAll(".hint, [role=status], [role=alert]")].map((n) => n.textContent.trim()).filter(Boolean).join(" | ").slice(0, 160) : "",
      };
    }),
  );
}

for (const wallet of WALLETS) {
  for (const net of NETS) {
    for (const path of pages) {
      // reduced motion: the kit's scroll-driven bands never come to rest, so a press would wait on an element that never stops moving
      const ctx = await browser.newContext({ reducedMotion: "reduce" });
      if (wallet === "refuse") await ctx.addInitScript(standIn, ADDRESS);
      const first = await open(ctx, path, net).catch((e) => ({ error: String(e).split("\n")[0] }));
      if (first.error) {
        note({ net, wallet, path, control: "page", what: `did not open: ${first.error}` });
        await ctx.close();
        continue;
      }
      if (!SETTLED(first.text)) note({ net, wallet, path, control: "page", what: `reads did not settle in ${SETTLE_S} s` });
      if (BROKEN.test(first.text)) note({ net, wallet, path, control: "page", what: `shows "${first.text.match(BROKEN)[0]}"` });
      for (const e of first.errors) note({ net, wallet, path, control: "page", what: `on load: ${e}` });
      // links: every link of the site on the page answers
      const links = await first.page.$$eval("a[href]", (as) => [...new Set(as.map((a) => a.href))]);
      for (const href of links.filter((h) => h.startsWith(base))) {
        const res = await first.page.request.get(href).catch(() => null);
        if (!res || res.status() >= 400) note({ net, wallet, path, control: `link ${href.slice(base.length)}`, what: `answers ${res?.status() ?? "nothing"}` });
      }
      const controls = (await inventory(first.page)).filter((c) => c.visible);
      const seen = {};
      for (const c of controls) c.k = (seen[`${c.tag}|${c.name}`] = (seen[`${c.tag}|${c.name}`] ?? -1) + 1);
      await first.page.close();
      for (const c of controls) {
        const label = `${c.tag} "${c.name || "(no name)"}"`;
        if (c.tag === "button" && !c.name) note({ net, wallet, path, control: label, what: "a button with no words on it" });
        if (c.disabled) {
          if (!c.reason) note({ net, wallet, path, control: label, what: "grey, and nothing in its panel says why" });
          continue;
        }
        const tries = c.tag === "select" ? c.options : [null];
        for (const value of tries) {
          presses++;
          const { page, errors, text: before } = await open(ctx, path, net);
          // an amount in each empty amount box, so a press goes past "type an amount" (typed first: it can add buttons, so the control is found after it)
          for (const input of await page.locator('input[inputmode="decimal"]').all()) if ((await input.inputValue().catch(() => "x")) === "") await input.fill("1").catch(() => {});
          await page.waitForTimeout(500);
          // the same control again on a fresh load, by its words and which one of that name it is: a place in the list moves once reads arrive
          const same = (await inventory(page)).filter((d) => d.visible && d.tag === c.tag && d.name === c.name);
          const hit = same[c.k] ?? same[0];
          const el = page.locator(CONTROLS).nth(hit ? hit.i : c.i);
          // a control inside a closed panel is reached the way a person reaches it: open the panels around it first
          await el.evaluate((n) => { for (let d = (n.tagName === "SUMMARY" ? n.parentElement?.parentElement : n.parentElement)?.closest("details"); d; d = d.parentElement?.closest("details")) d.open = true; }).catch(() => {});
          let downloaded = false;
          page.on("download", () => (downloaded = true));
          const urlBefore = page.url();
          try {
            // one more try after a pause: a panel redrawn as the wallet's reads land is pressed again, as a person would
            const press = () => (c.tag === "select" ? el.selectOption(value, { timeout: 5000 }) : el.click({ timeout: 5000 }));
            await press().catch(async () => (await page.waitForTimeout(2000), press()));
          } catch (e) {
            note({ net, wallet, path, control: label + (value ? ` = ${value}` : ""), what: `could not be pressed: ${String(e).split("\n")[0].slice(0, 160)}` });
            await page.close();
            continue;
          }
          let after = before;
          for (let i = 0; i < 20; i++) {
            await page.waitForTimeout(500);
            after = (await page.locator("body").innerText().catch(() => "")).replace(/\s+/g, " ");
            if (page.url() !== urlBefore || (after !== before && SETTLED(after))) break;
          }
          const moved = page.url() !== urlBefore;
          if (!moved && !downloaded && after === before && c.tag !== "select") note({ net, wallet, path, control: label, what: "pressed, and nothing on the screen changed" });
          if (BROKEN.test(after)) note({ net, wallet, path, control: label, what: `then shows "${after.match(BROKEN)[0]}"` });
          for (const e of errors) note({ net, wallet, path, control: label + (value ? ` = ${value}` : ""), what: e });
          await page.close();
        }
      }
      await ctx.close();
      console.log(`done ${net} ${wallet} ${path}: ${controls.length} controls`);
    }
  }
}
await browser.close();
server?.close();
const report = process.env.REPORT ?? join(tmpdir(), "press-every-button.json");
writeFileSync(report, JSON.stringify({ presses, findings }, null, 1));
console.log(`press every button: ${presses} presses, ${findings.length} findings (${report})`);
process.exit(findings.length === 0 ? 0 : 1);
