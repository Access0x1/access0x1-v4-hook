// THE EXPORT CHECK (twenty-second review of G-D4, 2026-11-26; owner: "a part that does not run is not on the page"). Run after
// `NEXT_BASE_PATH=/hook npx next build extend` (in app/): reads what the static export wrote and fails on what a part that does not run would
// leave there, in every page file (each .html, and each .txt: a page's RSC payload, which carries the props the pages' scripts are given,
// the menu's links among them). The scripts under _next/ hold the code of every branch, the sample's too, and are not pages: not read.
//  - the record deployed: no "Sample" anywhere (the sample's tag, the footer's "marked Sample"), and none of the sample's own marks
//    (twenty-third review: SAMPLE_MARKS, the one list in sample-marks.mjs the deployed-words test reads too: its tag, its banner, its
//    made-up coins, its Source line, its share part), each said by itself
//  - the record names no privateSwap: no private/ folder, no "not open yet", and no link to /private/ (an href in the HTML or in a payload)
//  - the draw record cannot run (twenty-fourth review: THE ONE RULE, draw-runs.mjs: the jar named and deployed with the draw, its badges and
//    human check named; the EFFECTIVE record, MANDATE_DRAW_FILE's when set, as next.config.ts reads it): no draw/ folder, no link to /draw/
//    (an href in the HTML or in a payload), no "Daily draw" (the menu's label), no "real ETH" anywhere ("sends real ETH" among it)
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
const pages = walk(out).filter((f) => f.endsWith(".html") || f.endsWith(".txt"));
if (!pages.some((f) => relative(out, f) === "index.html")) {
  fail(`${out} holds no index.html: not an export of these pages`);
  process.exit(1);
}

console.log(`export ${out}, record ${recordPath} (deployed ${deployed}, privateSwap ${privateSwap ?? "none"}, draw can run ${drawRuns})`);
console.log(`checked ${pages.length} page files (.html and .txt; _next/ left out)`);

const rules = [];
const plain = (text) => new RegExp(text.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"));
if (deployed) {
  rules.push({ says: 'no "Sample" (a deployed record never shows the sample)', bad: /Sample/ });
  for (const mark of SAMPLE_MARKS) rules.push({ says: `no sample mark "${mark}" (a deployed record never shows the sample)`, bad: plain(mark) });
}
if (!drawRuns) {
  rules.push({ says: 'no "sends real ETH" (the draw cannot run)', bad: /sends real ETH/ });
  rules.push({ says: 'no "real ETH" (the draw cannot run)', bad: /real ETH/ });
  rules.push({ says: 'no "Daily draw" (the draw cannot run)', bad: /Daily draw/ });
  rules.push({ says: "no link to /draw/ (the draw cannot run)", bad: /href=["'][^"']*\/draw\/?["']|"href":"[^"]*\/draw\/?"/ });
}
if (privateSwap === null) {
  rules.push({ says: 'no "not open yet" (no privateSwap)', bad: /not open yet/i });
  rules.push({ says: "no link to /private/ (no privateSwap)", bad: /href=["'][^"']*\/private\/?["']|"href":"[^"]*\/private\/?"/ });
}
for (const rule of rules) {
  const hits = pages.filter((f) => rule.bad.test(readFileSync(f, "utf8"))).map((f) => relative(out, f));
  if (hits.length) fail(`${rule.says}: found in ${hits.join(", ")}`);
  else console.log(`ok    ${rule.says}`);
}
if (privateSwap === null) {
  if (existsSync(join(out, "private"))) fail(`no private/ folder (no privateSwap): ${join(out, "private")} exists, with ${walk(join(out, "private")).map((f) => relative(out, f)).join(", ")}`);
  else console.log("ok    no private/ folder (no privateSwap)");
}
if (!drawRuns) {
  if (existsSync(join(out, "draw"))) fail(`no draw/ folder (the draw cannot run): ${join(out, "draw")} exists, with ${walk(join(out, "draw")).map((f) => relative(out, f)).join(", ")}`);
  else console.log("ok    no draw/ folder (the draw cannot run)");
}
if (process.exitCode) console.log("\nThe export is NOT clean.");
else console.log("\nThe export is clean.");
