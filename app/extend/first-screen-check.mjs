// THE FIRST SCREEN, IN A REAL BROWSER (owner, 2026-11-29: "make sure too much text is not there ... so its easier to click buttons"): the
// built export's four customer pages (home, /pool, /money, /exit) at 1440x900 and at 390x844, with reduced motion, each after its reads
// settle. Each page holds exactly one [data-primary] element, and it must be inside the first screen (no scroll), at least 48 px tall, and
// on the phone at least 90% of the content width (main's width less its padding). A primary that can be focused must show a focus ring.
// A screenshot of each first screen is saved to /tmp/claude-502/push/ui/hook-<page>-<width>.png.
//
//   node extend/first-screen-check.mjs                  (in app/, after bash script/build-site.sh) serve extend/out on 127.0.0.1:3079/hook
//   READS=direct node extend/first-screen-check.mjs     each page switched to direct reads first (faster; not what a visitor gets)
//   APP_URL=https://access0x1.com/hook node extend/first-screen-check.mjs    against the running site
//
// Needs the network for the pages' reads (a read that never settles is waited for SETTLE_S seconds, then the page is measured as it stands).
// Playwright is the one installed for colmado-next in the fleet checkout (PLAYWRIGHT_FROM names another package.json), as in
// extend/live-pages-check.mjs. It lives in extend/, outside the template's tree hash.
import { mkdirSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { serveExport } from "./serve-export.mjs";

const out = join(dirname(fileURLToPath(import.meta.url)), "out");
const from = process.env.PLAYWRIGHT_FROM ?? "/Users/Rensley/Desktop/claude/fleet/apps/colmado-next/package.json";
const { chromium } = createRequire(from)("@playwright/test");
const direct = process.env.READS === "direct";
const SETTLE_S = Number(process.env.SETTLE_S ?? 120);
const SHOTS = process.env.SHOTS ?? "/tmp/claude-502/push/ui";
mkdirSync(SHOTS, { recursive: true });

const PAGES = [
  ["home", "/"],
  ["pool", "/pool/"],
  ["money", "/money/"],
  ["exit", "/exit/"],
];
const SIZES = [
  [1440, 900],
  [390, 844],
];
const SETTLED = (text) => !/Reading [A-Z][\w ]+…|Starting private reads/.test(text);

let server = null;
let base = process.env.APP_URL?.replace(/\/$/, "");
if (!base) ({ server, base } = await serveExport(out, 3079));

const browser = await chromium.launch();
let failed = 0;
for (const [name, path] of PAGES) {
  for (const [width, height] of SIZES) {
    const ctx = await browser.newContext({ viewport: { width, height }, reducedMotion: "reduce", isMobile: width < 768, hasTouch: width < 768 });
    const page = await ctx.newPage();
    const problems = [];
    try {
      await page.goto(`${base}${path}`, { waitUntil: "load" });
      if (direct) await page.locator('[data-testid="reads-status"]:visible button').first().click({ timeout: 5000 }).catch(() => {});
      for (let i = 0; i < SETTLE_S; i++) {
        const text = (await page.locator("body").innerText().catch(() => "")).replace(/\s+/g, " ");
        if (i >= 2 && SETTLED(text)) break;
        await page.waitForTimeout(1000);
      }
      await page.waitForTimeout(1000);
      await page.evaluate(() => window.scrollTo(0, 0));
      const m = await page.evaluate(() => {
        const all = document.querySelectorAll("[data-primary]");
        const el = all[0];
        const main = document.querySelector("main");
        const cs = main ? getComputedStyle(main) : null;
        const content = main && cs ? main.clientWidth - parseFloat(cs.paddingLeft) - parseFloat(cs.paddingRight) : 0;
        if (!el) return { count: 0, content };
        const b = el.getBoundingClientRect();
        return {
          count: all.length,
          label: (el.textContent ?? "").trim(),
          tag: el.tagName.toLowerCase(),
          disabled: el.disabled === true,
          top: b.top + window.scrollY,
          bottom: b.bottom + window.scrollY,
          height: b.height,
          width: b.width,
          content,
          screen: window.innerHeight,
          overflow: document.documentElement.scrollWidth - document.documentElement.clientWidth,
        };
      });
      if (m.count !== 1) problems.push(`${m.count} elements marked data-primary (want exactly 1)`);
      if (m.count >= 1) {
        if (m.top < 0 || m.bottom > m.screen) problems.push(`the primary ("${m.label}") is at ${Math.round(m.top)}-${Math.round(m.bottom)} px, outside the first screen (${m.screen} px)`);
        if (m.height < 48) problems.push(`the primary is ${m.height.toFixed(1)} px tall (want at least 48)`);
        if (width < 768 && m.width < 0.9 * m.content) problems.push(`the primary is ${m.width.toFixed(1)} px wide, ${((100 * m.width) / m.content).toFixed(1)}% of the content width ${m.content.toFixed(1)} px (want at least 90%)`);
        if (m.overflow > 0) problems.push(`the page runs ${m.overflow} px past the right edge`);
        if (!m.disabled) {
          await page.keyboard.press("Tab"); // keyboard use, so :focus-visible applies to what is focused next
          await page.locator("[data-primary]").first().focus();
          const ring = await page.evaluate(() => {
            const s = getComputedStyle(document.querySelector("[data-primary]"));
            return { style: s.outlineStyle, width: parseFloat(s.outlineWidth) };
          });
          if (ring.style === "none" || !(ring.width > 0)) problems.push(`the primary shows no focus ring (outline ${ring.style} ${ring.width}px)`);
          await page.evaluate(() => document.activeElement?.blur?.());
          await page.evaluate(() => window.scrollTo(0, 0));
        }
      }
      const shot = join(SHOTS, `hook-${name}-${width}.png`);
      await page.screenshot({ path: shot });
      console.log(
        `${problems.length ? "FAIL" : "ok  "} ${name} ${width}x${height}: "${m.label ?? ""}" ${m.tag ?? ""}${m.disabled ? " (disabled)" : ""} at ${Math.round(m.top ?? 0)}-${Math.round(m.bottom ?? 0)} px, ` +
          `${(m.height ?? 0).toFixed(1)} px tall, ${(m.width ?? 0).toFixed(1)} of ${(m.content ?? 0).toFixed(1)} px wide; ${shot}` +
          (problems.length ? `\n       ${problems.join("\n       ")}` : ""),
      );
    } catch (e) {
      problems.push(String(e).split("\n")[0]);
      console.log(`FAIL ${name} ${width}x${height}: ${problems.join("; ")}`);
    }
    if (problems.length) failed++;
    await ctx.close();
  }
}
await browser.close();
server?.close();
const total = PAGES.length * SIZES.length;
console.log(`first screen check: ${total - failed} of ${total} ok against ${base} (reads ${direct ? "direct" : "private"})`);
process.exit(failed ? 1 : 0);
