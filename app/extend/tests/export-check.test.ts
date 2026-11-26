// THE EXPORT CHECK (twenty-second review of G-D4, 2026-11-26): extend/export-check.mjs reads what `next build extend` wrote (extend/out) and
// fails on what a part that does not run would leave on a page: any "Sample" on a deployed record's pages, "not open yet", a private/ folder
// while the record names no privateSwap, and any link to /private/. Here it runs over made-up export folders (each rule seen failing); the
// lead's gate runs it over the real export.

import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import { SAMPLE_MARKS } from "../sample-marks.mjs";

const SCRIPT = join(__dirname, "..", "export-check.mjs");
const PAGE = (body: string) => `<!DOCTYPE html><html><body><main>${body}</main><footer>Every number is read from the chain or worked out from what was read.</footer></body></html>`;
const made: string[] = [];
afterEach(() => {
  for (const d of made.splice(0)) rmSync(d, { recursive: true, force: true });
});

/** A made-up export: `files` by path under out/, and a record (deployed, privateSwap). */
function exportOf(files: Record<string, string>, record: { deployed: boolean; privateSwap: string | null } = { deployed: true, privateSwap: null }, draw?: Record<string, unknown>) {
  const root = mkdtempSync(join(tmpdir(), "export-check-"));
  made.push(root);
  const out = join(root, "out");
  const all = { "index.html": PAGE("Mandate pool"), "index.txt": '1:["$","p",null,{"children":"Mandate pool"}]', "draw/index.html": PAGE("Daily draw"), ...files };
  for (const [path, text] of Object.entries(all)) {
    mkdirSync(dirname(join(out, path)), { recursive: true });
    writeFileSync(join(out, path), text);
  }
  const rec = join(root, "deployment.json");
  writeFileSync(rec, JSON.stringify({ mandate: { chainId: 1301, ...record }, ...(draw ? { draw } : {}) }));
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

  it("twenty-third review: each of the sample's marks (the one list, sample-marks.mjs) alone fails a deployed record's export, naming the file, in the HTML and in a payload; a record with nothing deployed may show them", () => {
    expect(SAMPLE_MARKS.length).toBeGreaterThanOrEqual(6);
    for (const mark of SAMPLE_MARKS) {
      // the mark alone, failed by its own rule (the banner's "a sample" and the Source line carry no "Sample" for the old rule to find)
      const e = exportOf({ "pool/index.html": PAGE(`<p>${mark}</p>`) });
      const r = run(e.out, e.rec);
      expect(r.code, mark).toBe(1);
      expect(r.text, mark).toContain(`FAIL  no sample mark "${mark}" (a deployed record never shows the sample): found in pool/index.html`);
      const t = exportOf({ "money/index.txt": `1:["$","span",null,{"children":${JSON.stringify(mark)}}]` });
      expect(run(t.out, t.rec).code, mark).toBe(1);
      const n = exportOf({ "pool/index.html": PAGE(`<p>${mark}</p>`) }, { deployed: false, privateSwap: null });
      expect(run(n.out, n.rec).code, mark).toBe(0);
    }
  });

  it("twenty-third review: 'sends real ETH' fails while the draw record's badges and human check are null (the draw cannot run), naming the file; it passes once both are named", () => {
    const foot = PAGE("x").replace("</footer>", " The daily draw runs on Ethereum and sends real ETH.</footer>");
    const jar = { address: "0xb2467E28CA57987Cc4d58FD46902661D98bb951d", draw: true };
    for (const draw of [undefined, { chainId: 1, tipJar: jar, badges: null, humanCheck: null }, { chainId: 1, tipJar: null, badges: null, humanCheck: null }]) {
      const e = exportOf({ "draw/index.html": foot }, { deployed: true, privateSwap: null }, draw);
      const r = run(e.out, e.rec);
      expect(r.code, JSON.stringify(draw)).toBe(1);
      expect(r.text).toContain('FAIL  no "sends real ETH"');
      expect(r.text).toContain("found in draw/index.html");
    }
    const named = { chainId: 1, tipJar: jar, badges: "0x00000000000000000000000000000000000000b1", humanCheck: "0x00000000000000000000000000000000000000b2" };
    const ok = exportOf({ "draw/index.html": foot }, { deployed: true, privateSwap: null }, named);
    const r = run(ok.out, ok.rec);
    expect(r.code, r.text).toBe(0);
    expect(r.text).not.toContain('no "sends real ETH"');
  });
});
