// SABOTAGE FOR MANDATE'S OWN CODE (extend/): the same breaks-must-go-red check as the template's scripts/sabotage.mjs, over the list in
// extend/sabotage.json. It is a copy rather than a call because the template's script reads tests/sabotage.json only, and every file of app/
// outside extend/ is pinned to the template's tree hash (extend/tests/template.test.ts), so neither the script nor its list may change.
// Answers, as there: red (a test failed: the only catch), SURVIVED (a guard is missing), NOT RUN (the break stopped the tests from starting,
// which proves nothing). It puts every file back, byte for byte, also on Ctrl-C; after a SIGKILL look at `git diff`.
//
//   node extend/sabotage.mjs            every break
//   node extend/sabotage.mjs R1 C3      only these ids
//   breaks marked "fork" run only with MANDATE_FORK_RPC set (script/restore-proof.sh runs them on its fork)
//
// One heavy job at a time on this Mac: write the output to a file.

import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const breaks = JSON.parse(readFileSync(join(root, "extend", "sabotage.json"), "utf8"));
const only = process.argv.slice(2);
// a break marked "fork" is caught on a copy of the chain only: it runs when MANDATE_FORK_RPC points at one (script/restore-proof.sh)
const forkUp = Boolean(process.env.MANDATE_FORK_RPC);
const wanted = (only.length ? breaks.filter((b) => only.includes(b.id)) : breaks).filter((b) => forkUp || !b.fork);
const leftOut = breaks.filter((b) => b.fork && !forkUp && (!only.length || only.includes(b.id)));
if (leftOut.length) console.log(`  (${leftOut.map((b) => b.id).join(", ")} need a fork: run script/restore-proof.sh)`);
const limit = Number(process.env.SABOTAGE_TIMEOUT_MS) > 0 ? Number(process.env.SABOTAGE_TIMEOUT_MS) : 300_000;
const sha = (text) => createHash("sha256").update(text).digest("hex");

if (wanted.length === 0) {
  console.error(`No break matches ${only.join(", ")}.`);
  process.exit(2);
}

/** The files as they were, so a stop in the middle can put every one back. */
const original = new Map();
const restoreAll = () => {
  for (const [file, text] of original) writeFileSync(join(root, file), text);
};
/** The test run that is going now, so a stop can end it. */
let running = null;
const stopNow = (code) => {
  if (running) running.kill("SIGKILL");
  restoreAll();
  process.exit(code);
};
for (const signal of ["SIGINT", "SIGTERM"]) process.on(signal, () => stopNow(130));
process.on("exit", restoreAll);

/** Where vitest's JSON report goes: a folder of its own outside the project, so no report file ever lands in the tree the hash covers. */
const reportDir = mkdtempSync(join(tmpdir(), "mandate-sabotage-"));
process.on("exit", () => rmSync(reportDir, { recursive: true, force: true }));

/** Runs vitest on the named files and says what happened: how many tests failed and passed, whether the suites loaded, and whether it was killed or ran out of time. */
function runTests(tests) {
  return new Promise((resolve) => {
    const file = join(reportDir, "report.json");
    const child = spawn(join(root, "node_modules", ".bin", "vitest"), ["run", "--reporter=json", `--outputFile=${file}`, ...tests], { cwd: root, env: { ...process.env, FORCE_COLOR: "0" }, stdio: "ignore" });
    running = child;
    let timedOut = false;
    const timer = setTimeout(() => {
      timedOut = true;
      child.kill("SIGKILL");
    }, limit);
    child.on("close", (code, signal) => {
      clearTimeout(timer);
      running = null;
      let report = null;
      try {
        report = JSON.parse(readFileSync(file, "utf8"));
      } catch {
        report = null;
      }
      rmSync(file, { force: true });
      resolve({ code, signal, timedOut, report });
    });
  });
}

/** red, survived or not-run, with the words for it. */
function judge(result) {
  if (result.timedOut) return { answer: "not-run", words: `the tests ran for more than ${limit / 1000} s and were stopped` };
  if (result.signal) return { answer: "not-run", words: `the test run was killed (${result.signal})` };
  const r = result.report;
  if (!r || typeof r.numFailedTests !== "number") return { answer: "not-run", words: "vitest printed no report" };
  if (r.numFailedTests > 0) return { answer: "red", words: `${r.numFailedTests} of ${r.numTotalTests} tests failed` };
  if (r.numFailedTestSuites > 0 || r.numTotalTests === 0) return { answer: "not-run", words: "a test file did not load, so no test decided anything" };
  if (result.code === 0) return { answer: "survived", words: `all ${r.numTotalTests} tests passed` };
  return { answer: "not-run", words: `vitest stopped with code ${result.code} and no test failed` };
}

const survivors = [];
const problems = [];
let red = 0;
const started = Date.now();

try {
  for (const b of wanted) {
    const path = join(root, b.file);
    const text = readFileSync(path, "utf8");
    if (!original.has(b.file)) original.set(b.file, text);
    const found = text.split(b.from).length - 1;
    if (found !== 1) {
      problems.push(`${b.id}: the text to change is in ${b.file} ${found} times, not once (${JSON.stringify(b.from.slice(0, 60))}): the break is out of date.`);
      continue;
    }
    writeFileSync(path, text.replace(b.from, () => b.to));
    let result;
    try {
      result = await runTests(b.tests);
    } finally {
      writeFileSync(path, text);
    }
    if (sha(readFileSync(path, "utf8")) !== sha(text)) problems.push(`${b.id}: ${b.file} was not put back exactly.`);
    const { answer, words } = judge(result);
    if (answer === "red") {
      red++;
      console.log(`  red        ${b.id}  ${b.note} (${words})`);
    } else if (answer === "survived") {
      survivors.push(b);
      console.log(`  SURVIVED   ${b.id}  ${b.note} (${words})`);
    } else {
      problems.push(`${b.id}: not run, ${words}: ${b.note}`);
      console.log(`  NOT RUN    ${b.id}  ${b.note} (${words})`);
    }
  }
} finally {
  restoreAll();
}

console.log(`\n${red} of ${wanted.length} breaks were caught by a failing test, ${survivors.length} survived, ${problems.length} could not be judged (${Math.round((Date.now() - started) / 1000)} s).`);
for (const p of problems) console.log(`  PROBLEM    ${p}`);
process.exit(survivors.length || problems.length ? 1 : 0);
