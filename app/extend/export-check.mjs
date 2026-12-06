// THE EXPORT CHECK (twenty-second review of G-D4, 2026-11-26; owner: "a part that does not run is not on the page"). Run after
// `NEXT_BASE_PATH=/hook npx next build extend` (in app/): reads what the static export wrote and fails on what a part that does not run would
// leave there, in every page file (each .html, and each .txt: a page's RSC payload, which carries the props the pages' scripts are given,
// the menu's links among them). The scripts under _next/ hold the code of every branch, the sample's too, and are not pages: not read.
// TWENTY-FIFTH REVIEW: EVERY SERVED TEXT FILE outside _next/ is read, not only .html and .txt: .json (the agent file mandate.agent.json is
// served at /hook/ and an agent reads it as the site's word), .xml, .webmanifest, any file that is text (no NUL byte); a binary file (an
// image, a font) is not text and is left out.
//  - the record deployed: no "Sample" anywhere (the sample's tag, the footer's "marked Sample"), and none of the sample's own marks
//    (twenty-third review: SAMPLE_MARKS, the one list in sample-marks.mjs the deployed-words test reads too: its tag, its banner, its
//    made-up coins, its Source line, its share part), each said by itself
//  - no "not open yet" in any page file; the record names no privateSwap: no private/ folder and no link to /private/ (an href in the HTML
//    or in a payload); a record names one (or a pot): the private/ (human/) page is there
//  - the draw record cannot run (twenty-fourth review: THE ONE RULE, draw-runs.mjs: the jar named and deployed with the draw, its badges and
//    human check named; the EFFECTIVE record, MANDATE_DRAW_FILE's when set, as next.config.ts reads it): no draw/ folder, no link to /draw/
//    (an href in the HTML or in a payload), no "Daily draw" (the menu's label), no "real ETH" anywhere ("sends real ETH" among it).
//    TWENTY-FIFTH REVIEW: the words in any case ("daily draw", "real ETH" and "real-ETH"), and a draw link is any href, quoted path or URL
//    whose path ends in draw/ (or draw, or draw/index.html), with or without a #fragment or ?query, relative or absolute
//  - TWENTY-SIXTH (2026-11-26): a page says what runs now, never what may run later: no "not on <network> yet", no "nothing to press here
//    yet", no "Opens when Mandate is live", no "Nothing is live on them yet"; and a part the record does not name leaves no words: no
//    "tip jar" while the record names no tipJar and the draw cannot run, no "Sell a floor token" without floorToDollars, no "Join with a
//    Stock Token" while the Stock Token door's record (mandate.stocks, MANDATE_STOCKS when set) cannot be read
// A missing export, or one with no page, fails: nothing checked is no pass.
//
//  - SECOND REVIEW OF THE SWITCH (2026-12-01): the export serves every network the switch offers, so "the record names a pot" and "the
//    record names a privateSwap" are said of ANY of them: the test record, or a main network's in main-networks.json (beside the record:
//    extend/main-networks.json for the real export; a made-up record's folder for the tests, none there meaning none)
//
//  - FIX ROUND OF THE SWITCH (2026-12-01): every page (each index.html) carries, in its <head>, the inline script that hides a main
//    network's page until it has drawn with that network (net.ts NET_WAIT_SCRIPT: it reads location.search and sets data-net-wait). It is
//    built from netWaits' compiled text, so only the built page proves it is there; without it ?net=ethereum shows the test-built page.
//
//   node extend/export-check.mjs                     extend/out against ../deployment.json and extend/main-networks.json
//   node extend/export-check.mjs <out> <record.json>  another export or record (extend/tests/export-check.test.ts), with the
//                                                    main-networks.json beside that record if there is one

import { existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { dirname, join, relative } from "node:path";
import { fileURLToPath } from "node:url";
import { SAMPLE_MARKS } from "./sample-marks.mjs";
import { drawCanRun } from "./draw-runs.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const out = process.argv[2] ?? join(here, "out");
const recordPath = process.argv[3] ?? join(here, "..", "deployment.json");

const fail = (why) => {
  console.log(`FAIL  ${why}`);
  process.exitCode = 1;
};

const whole = JSON.parse(readFileSync(recordPath, "utf8"));
const record = whole.mandate ?? {};
// the effective draw record, as next.config.ts reads it: the fork's file when one is named, else the record's own
const drawRec = process.env.MANDATE_DRAW_FILE ? JSON.parse(readFileSync(process.env.MANDATE_DRAW_FILE, "utf8")) : (whole.draw ?? null);
const drawRuns = drawCanRun(drawRec);
const deployed = record.deployed === true;
const named = (v) => typeof v === "string" && v.length > 0;
// every main network's record the switch offers (as next.config.ts reads them): the real export's file, or the one beside a given record
const mainsPath = process.argv[3] ? join(dirname(recordPath), "main-networks.json") : join(here, "main-networks.json");
const mains = existsSync(mainsPath) ? Object.values(JSON.parse(readFileSync(mainsPath, "utf8"))) : [];
/** The first value of `part` any network's record names: the test record first, then each main network's. */
const anyNetwork = (part) => [record[part], ...mains.map((m) => m?.[part])].find(named) ?? null;
const privateSwap = anyNetwork("privateSwap");
const pot = anyNetwork("pot");
// the record's tipJar is an object { address, draw } (MandateRecord.tipJar), not an address string
const jarNamed = (v) => v !== null && typeof v === "object" && named(v.address);
// the Stock Token door's record as deployment.ts reads it: the fork build's MANDATE_STOCKS when set, else mandate.stocks
const stockRec = process.env.MANDATE_STOCKS && process.env.MANDATE_STOCKS.trim() ? JSON.parse(process.env.MANDATE_STOCKS) : (record.stocks ?? null);
const stocksReadable = stockRec !== null && stockRec.deployed === true && named(stockRec.hook) && named(stockRec.gate);

/** Every file under `dir`, but not the scripts and styles under _next/. */
function walk(dir) {
  const found = [];
  for (const name of readdirSync(dir)) {
    const full = join(dir, name);
    if (statSync(full).isDirectory()) {
      if (name !== "_next") found.push(...walk(full));
    } else found.push(full);
  }
  return found;
}

if (!existsSync(out) || !statSync(out).isDirectory()) {
  fail(`no export at ${out}: run the build first`);
  process.exit(1);
}
/** A served file as text, or null when it is not text (a NUL byte: an image, a font). */
const textOf = (f) => {
  const b = readFileSync(f);
  return b.includes(0) ? null : b.toString("utf8");
};
const texts = new Map();
for (const f of walk(out)) {
  const t = textOf(f);
  if (t !== null) texts.set(f, t);
}
const pages = [...texts.keys()];
if (!pages.some((f) => relative(out, f) === "index.html")) {
  fail(`${out} holds no index.html: not an export of these pages`);
  process.exit(1);
}

console.log(`export ${out}, record ${recordPath} and ${mains.length} main network record(s) (deployed ${deployed}, privateSwap ${privateSwap ?? "none"}, pot ${pot ?? "none"}, draw can run ${drawRuns})`);
console.log(`checked ${pages.length} page files (every served text file: .html, .txt, .json, .xml, .webmanifest and any other; _next/ left out)`);

const rules = [];
const plain = (text) => new RegExp(text.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"));
if (deployed) {
  rules.push({ says: 'no "Sample" (a deployed record never shows the sample)', bad: /Sample/ });
  for (const mark of SAMPLE_MARKS) rules.push({ says: `no sample mark "${mark}" (a deployed record never shows the sample)`, bad: plain(mark) });
}
// A draw link (twenty-fifth review): a run of URL characters whose path ends in a draw segment (…/draw, …/draw/, …/draw/index.html, or a
// bare draw/), with or without a #fragment or ?query, starting at a quote, an = or a ( (an href, a JSON value, an escaped payload string, a
// url()) or at a scheme, relative (draw/, ../draw/) or absolute (/hook/draw/, https://…/hook/draw/). "draw" as a word or a JSON value
// with no slash, BadDraw and withdraw/ are not links.
// TWENTY-SIXTH REVIEW: a draw link is any path segment "draw" after a slash (plain or JSON-escaped "\/"), whatever comes first (a scheme,
// a host with no scheme, a quote or nothing: prose) and whatever ends it (a slash, "#", "?", ".", ",", a quote, a space, the end); a
// relative "draw/"; an href (attribute or JSON key) of "draw" itself. Not a link: "withdraw/", "BadDraw", the agent file's "page": "draw".
const DRAW_LINK = /\\?\/draw(?![A-Za-z0-9_-])|["'=(]\s*draw\\?\/|\bhref\s*=\s*\\?["']?\s*draw(?![A-Za-z0-9_-])|"href\\?"\s*:\s*\\?"draw(?![A-Za-z0-9_-])/i;
if (!drawRuns) {
  rules.push({ says: 'no "sends real ETH" (the draw cannot run)', bad: /sends real[ -]ETH/i });
  rules.push({ says: 'no "real ETH" nor "real-ETH", in any case (the draw cannot run)', bad: /real[ -]ETH/i });
  rules.push({ says: 'no "Daily draw", in any case (the draw cannot run)', bad: /daily draw/i });
  rules.push({ says: "no link to /draw/ (an href, a quoted path or a URL; with a #fragment, ?query or index.html; the draw cannot run)", bad: DRAW_LINK });
}
rules.push({ says: 'no "not on <network> yet" (a page says what runs now)', bad: /\bnot on [^.:<"]{1,40} yet\b/i });
rules.push({ says: 'no "nothing to press here yet"', bad: /nothing to press here yet/i });
rules.push({ says: 'no "Opens when the hook is live"', bad: /opens when (mandate|the hook|access0x1 hook) is live/i });
rules.push({ says: 'no "Nothing is live on them yet"', bad: /nothing is live on them yet/i });
if (!jarNamed(record.tipJar) && !drawRuns) rules.push({ says: 'no "tip jar" (the record names no tipJar and the draw cannot run)', bad: /\btip jar\b/i });
if (!named(record.floorToDollars)) rules.push({ says: 'no "Sell a floor token" (the record names no floorToDollars)', bad: /sell a floor token/i });
if (!stocksReadable) rules.push({ says: 'no "Join with a Stock Token" (the Stock Token door cannot be read)', bad: /join with a stock token/i });
// "not open yet" is never in a page file: the private page says it only after its own read of the chain (screens/private.tsx), and the
// export is drawn as the test network, which names no privateSwap
{
  rules.push({ says: 'no "not open yet" (no page says it before a read)', bad: /not open yet/i });
}
if (privateSwap === null) {
  rules.push({ says: "no link to /private/ (no privateSwap)", bad: /href=["'][^"']*\/private\/?["']|"href":"[^"]*\/private\/?"/ });
}
// 2026-11-28: no network's record names a pot: the Verified humans page is not built, and nothing links to it
if (pot === null) {
  rules.push({ says: 'no "Verified humans" (no record names a pot)', bad: /verified humans/i });
  rules.push({ says: "no link to /human/ (no record names a pot)", bad: /href=["'][^"']*\/human\/?["']|"href":"[^"]*\/human\/?"/ });
}
// THE WAIT SCRIPT (fix round of the switch): in every index.html, inside <head>, an inline <script> (no src) whose text sets data-net-wait
// from location.search. The same test as script/build-site.sh check().
const HEAD = /<head\b[^>]*>([\s\S]*?)<\/head>/i;
const INLINE = /<script\b(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/gi;
// The talk's slides (slides-uhi11/, a static deck copied from the course repo) are not a network page: no <main>, no wallet, no
// network switch. Every other rule still reads them (draw links, addresses, text).
const isDeck = (f) => relative(out, f).startsWith("slides-uhi11/");
const hasWaitScript = (html) => {
  const head = HEAD.exec(html)?.[1] ?? "";
  return [...head.matchAll(INLINE)].some((m) => m[1].includes("data-net-wait") && m[1].includes("location.search"));
};
{
  const indexes = pages.filter((f) => f.endsWith("index.html") && !isDeck(f));
  const missing = indexes.filter((f) => !hasWaitScript(texts.get(f))).map((f) => relative(out, f));
  if (missing.length) fail(`the wait script (an inline <script> in <head> that sets data-net-wait from location.search) is missing in ${missing.join(", ")}`);
  else console.log(`ok    the wait script is in the <head> of all ${indexes.length} index.html page(s)`);
}
// THE SCRIPT AFTER </main> (2026-12-01; net.ts NET_MAIN_SCRIPT): in every index.html, right after </main>, an inline <script> (no src)
// that takes the built page out of <main> while data-net-wait is set. Without it the browser's first draw of a main network's page (an
// empty <main>, components/net-link.tsx NetMain) differs from the document and React reports error 418. The same test as
// script/build-site.sh check().
const AFTER_MAIN = /<\/main>\s*<script\b(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/i;
const hasMainScript = (html) => {
  const text = AFTER_MAIN.exec(html)?.[1] ?? "";
  return text.includes("data-net-wait") && text.includes('getElementById("main")') && text.includes('textContent=""');
};
{
  const indexes = pages.filter((f) => f.endsWith("index.html") && !isDeck(f));
  const missing = indexes.filter((f) => !hasMainScript(texts.get(f))).map((f) => relative(out, f));
  if (missing.length) fail(`the script after </main> (an inline <script> that empties <main> while data-net-wait is set) is missing in ${missing.join(", ")}`);
  else console.log(`ok    the script that empties <main> on a main network's load is right after </main> in all ${indexes.length} index.html page(s)`);
}
for (const rule of rules) {
  const hits = pages.filter((f) => rule.bad.test(texts.get(f))).map((f) => relative(out, f));
  if (hits.length) fail(`${rule.says}: found in ${hits.join(", ")}`);
  else console.log(`ok    ${rule.says}`);
}
if (privateSwap !== null) {
  if (!existsSync(join(out, "private", "index.html"))) fail(`a private/ page (a record names a privateSwap: ${privateSwap}): ${join(out, "private", "index.html")} is missing`);
  else console.log(`ok    the private/ page is there (a record names a privateSwap: ${privateSwap})`);
}
if (privateSwap === null) {
  if (existsSync(join(out, "private"))) fail(`no private/ folder (no privateSwap): ${join(out, "private")} exists, with ${walk(join(out, "private")).map((f) => relative(out, f)).join(", ")}`);
  else console.log("ok    no private/ folder (no privateSwap)");
}
if (pot === null) {
  if (existsSync(join(out, "human"))) fail(`no human/ folder (no record names a pot): ${join(out, "human")} exists, with ${walk(join(out, "human")).map((f) => relative(out, f)).join(", ")}`);
  else console.log("ok    no human/ folder (no record names a pot)");
} else if (!existsSync(join(out, "human", "index.html"))) fail(`a human/ page (a record names a pot: ${pot}): ${join(out, "human", "index.html")} is missing`);
else console.log(`ok    the human/ page is there (a record names a pot: ${pot})`);
if (!drawRuns) {
  if (existsSync(join(out, "draw"))) fail(`no draw/ folder (the draw cannot run): ${join(out, "draw")} exists, with ${walk(join(out, "draw")).map((f) => relative(out, f)).join(", ")}`);
  else console.log("ok    no draw/ folder (the draw cannot run)");
}
if (process.exitCode) console.log("\nThe export is NOT clean.");
else console.log("\nThe export is clean.");
