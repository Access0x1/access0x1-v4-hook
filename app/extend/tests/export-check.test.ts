// THE EXPORT CHECK (twenty-second review of G-D4, 2026-11-26): extend/export-check.mjs reads what `next build extend` wrote (extend/out) and
// fails on what a part that does not run would leave on a page: any "Sample" on a deployed record's pages, "not open yet", a private/ folder
// while the record names no privateSwap, and any link to /private/. Here it runs over made-up export folders (each rule seen failing); the
// lead's gate runs it over the real export.

import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";

const SCRIPT = join(__dirname, "..", "export-check.mjs");
const PAGE = (body: string) => `<!DOCTYPE html><html><body><main>${body}</main><footer>Every number is read from the chain or worked out from what was read.</footer></body></html>`;
const made: string[] = [];
afterEach(() => {
  for (const d of made.splice(0)) rmSync(d, { recursive: true, force: true });
});

/** A made-up export: `files` by path under out/, and a record (deployed, privateSwap). */
function exportOf(files: Record<string, string>, record: { deployed: boolean; privateSwap: string | null } = { deployed: true, privateSwap: null }) {
  const root = mkdtempSync(join(tmpdir(), "export-check-"));
  made.push(root);
  const out = join(root, "out");
  const all = { "index.html": PAGE("Mandate pool"), "index.txt": '1:["$","p",null,{"children":"Mandate pool"}]', "draw/index.html": PAGE("Daily draw"), ...files };
  for (const [path, text] of Object.entries(all)) {
    mkdirSync(dirname(join(out, path)), { recursive: true });
    writeFileSync(join(out, path), text);
  }
  const rec = join(root, "deployment.json");
  writeFileSync(rec, JSON.stringify({ mandate: { chainId: 1301, ...record } }));
  return { out, rec };
}
const run = (out: string, rec: string) => {
  const r = spawnSync(process.execPath, [SCRIPT, out, rec], { encoding: "utf8" });
  return { code: r.status, text: `${r.stdout}${r.stderr}` };
};

describe("extend/export-check.mjs", () => {
  it("a clean export of a deployed record passes, and says what it checked", () => {
    const e = exportOf({});
    const r = run(e.out, e.rec);
    expect(r.code, r.text).toBe(0);
    expect(r.text).toMatch(/checked 3 page files/);
    expect(r.text).toContain('no "Sample"');
    expect(r.text).toContain('no "not open yet"');
    expect(r.text).toContain("no private/ folder");
    expect(r.text).toContain("no link to /private/");
  });

  it("fails on 'Sample' on a deployed record's page (the footer's 'marked Sample' too), naming the file", () => {
    for (const text of ["Sample data", "or marked Sample."]) {
      const e = exportOf({ "pool/index.html": PAGE(text) });
      const r = run(e.out, e.rec);
      expect(r.code, text).toBe(1);
      expect(r.text).toContain("pool/index.html");
    }
    // in a page's RSC payload as well
    const e = exportOf({ "money/index.txt": '1:["$","span",null,{"children":"Sample data"}]' });
    expect(run(e.out, e.rec).code).toBe(1);
  });

  it("a record with nothing deployed may show the sample, tagged", () => {
    const e = exportOf({ "pool/index.html": PAGE("Sample data") }, { deployed: false, privateSwap: null });
    expect(run(e.out, e.rec).code).toBe(0);
  });

  it("fails on 'not open yet' while the record names no privateSwap", () => {
    const e = exportOf({ "share/index.html": PAGE("Private swaps are not open yet.") });
    const r = run(e.out, e.rec);
    expect(r.code).toBe(1);
    expect(r.text).toContain("share/index.html");
  });

  it("fails on a private/ folder while the record names no privateSwap, and passes it once the record names one", () => {
    const files = { "private/index.html": PAGE("This page could not be found.") };
    const e = exportOf(files);
    const r = run(e.out, e.rec);
    expect(r.code).toBe(1);
    expect(r.text).toContain("private/");
    const o = exportOf(files, { deployed: true, privateSwap: "0x00000000000000000000000000000000000d35c0" });
    expect(run(o.out, o.rec).code).toBe(0);
  });

  it("fails on any link to /private/: an href in the HTML, or one in a page's RSC payload (the menu's links travel there)", () => {
    for (const [path, text] of [
      ["index.html", PAGE('<a href="/hook/private/">Pay privately</a>')],
      ["index.txt", '1:["$","a",null,{"href":"/hook/private/","children":"x"}]'],
      ["sign/index.txt", '2:{"links":[{"href":"/private/","label":"x"}]}'],
    ] as const) {
      const e = exportOf({ [path]: text });
      const r = run(e.out, e.rec);
      expect(r.code, path).toBe(1);
      expect(r.text, path).toContain(path);
    }
  });

  it("an export folder that is missing, or holds no page, fails: nothing checked is no pass", () => {
    const e = exportOf({});
    expect(run(join(e.out, "nope"), e.rec).code).toBe(1);
    const empty = mkdtempSync(join(tmpdir(), "export-check-"));
    made.push(empty);
    expect(run(empty, e.rec).code).toBe(1);
  });
});
