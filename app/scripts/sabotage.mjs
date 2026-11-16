// SABOTAGE: a test that cannot fail proves nothing, so each rule the Uniswap, venue, pay, record and service code keeps is broken on purpose, one at a time, and the tests that guard it must go red.
//
// tests/sabotage.json lists the breaks: a file, the exact text to change, what to change it to, the test files that must notice, and the rule it breaks in words. For each one this script
// changes the file, runs those tests, and wants at least one TEST to FAIL, then puts the file back (always, and it checks the file is byte for byte what it was). Three answers are possible,
// and only the first is a catch:
//
//   red        at least one test ran and failed: a guard noticed. This is the only answer that counts.
//   SURVIVED   every test ran and passed: a guard is missing.
//   NOT RUN    the tests did not run at all (the file no longer loads or compiles, the run was killed, or it took longer than the limit). A break that only stops the tests from
//              starting proves nothing about the rule, so it is a problem to fix, never a catch.
//
//   npm run sabotage              every break
//   npm run sabotage -- U3 U7     only these ids
//   SABOTAGE_TIMEOUT_MS=60000 npm run sabotage    the longest one break's tests may run (default 300000)
//
// It edits the working tree for a few seconds at a time. Do not run it while `npm run prove` runs (the proof hashes the tree), and not with an editor saving the same files. Stopped with
// Ctrl-C or a kill, it stops the test run it started and puts every file back; stopped with SIGKILL nothing can run, so look at `git diff` afterwards. On a busy machine each break takes
// longer (a run that took 12 s on a quiet machine took about 28 minutes at a load average of 13), so write the output to a file rather than through `tail`, which shows nothing until the end.

import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const breaks = JSON.parse(readFileSync(join(root, "tests", "sabotage.json"), "utf8"));
const only = process.argv.slice(2);
const wanted = only.length ? breaks.filter((b) => only.includes(b.id)) : breaks;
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
const reportDir = mkdtempSync(join(tmpdir(), "immutable-sabotage-"));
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
