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
//  - the record names no privateSwap: no private/ folder, no "not open yet", and no link to /private/ (an href in the HTML or in a payload)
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
//   node extend/export-check.mjs                     extend/out against ../deployment.json
//   node extend/export-check.mjs <out> <record.json>  another export or record (extend/tests/export-check.test.ts)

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
const privateSwap = record.privateSwap === null || record.privateSwap === undefined ? null : record.privateSwap;
const named = (v) => typeof v === "string" && v.length > 0;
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

console.log(`export ${out}, record ${recordPath} (deployed ${deployed}, privateSwap ${privateSwap ?? "none"}, draw can run ${drawRuns})`);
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
rules.push({ says: 'no "Opens when Mandate is live"', bad: /opens when mandate is live/i });
rules.push({ says: 'no "Nothing is live on them yet"', bad: /nothing is live on them yet/i });
if (!jarNamed(record.tipJar) && !drawRuns) rules.push({ says: 'no "tip jar" (the record names no tipJar and the draw cannot run)', bad: /\btip jar\b/i });
if (!named(record.floorToDollars)) rules.push({ says: 'no "Sell a floor token" (the record names no floorToDollars)', bad: /sell a floor token/i });
if (!stocksReadable) rules.push({ says: 'no "Join with a Stock Token" (the Stock Token door cannot be read)', bad: /join with a stock token/i });
if (privateSwap === null) {
  rules.push({ says: 'no "not open yet" (no privateSwap)', bad: /not open yet/i });
  rules.push({ says: "no link to /private/ (no privateSwap)", bad: /href=["'][^"']*\/private\/?["']|"href":"[^"]*\/private\/?"/ });
}
// 2026-11-28: the record names no pot (the fixed build's test kit): the Verified humans page is not built, and nothing links to it
if (!named(record.pot)) {
  rules.push({ says: 'no "Verified humans" (the record names no pot)', bad: /verified humans/i });
  rules.push({ says: "no link to /human/ (the record names no pot)", bad: /href=["'][^"']*\/human\/?["']|"href":"[^"]*\/human\/?"/ });
}
for (const rule of rules) {
  const hits = pages.filter((f) => rule.bad.test(texts.get(f))).map((f) => relative(out, f));
  if (hits.length) fail(`${rule.says}: found in ${hits.join(", ")}`);
  else console.log(`ok    ${rule.says}`);
}
if (privateSwap === null) {
  if (existsSync(join(out, "private"))) fail(`no private/ folder (no privateSwap): ${join(out, "private")} exists, with ${walk(join(out, "private")).map((f) => relative(out, f)).join(", ")}`);
  else console.log("ok    no private/ folder (no privateSwap)");
}
if (!named(record.pot)) {
  if (existsSync(join(out, "human"))) fail(`no human/ folder (the record names no pot): ${join(out, "human")} exists, with ${walk(join(out, "human")).map((f) => relative(out, f)).join(", ")}`);
  else console.log("ok    no human/ folder (the record names no pot)");
}
if (!drawRuns) {
  if (existsSync(join(out, "draw"))) fail(`no draw/ folder (the draw cannot run): ${join(out, "draw")} exists, with ${walk(join(out, "draw")).map((f) => relative(out, f)).join(", ")}`);
  else console.log("ok    no draw/ folder (the draw cannot run)");
}
if (process.exitCode) console.log("\nThe export is NOT clean.");
else console.log("\nThe export is clean.");
