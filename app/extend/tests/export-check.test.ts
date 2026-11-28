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
  // twenty-fourth review: no draw/ folder unless a test puts one there (the live record's draw cannot run, so the real export has none)
  const all = { "index.html": PAGE("Mandate pool"), "index.txt": '1:["$","p",null,{"children":"Mandate pool"}]', ...files };
  for (const [path, text] of Object.entries(all)) {
    mkdirSync(dirname(join(out, path)), { recursive: true });
    writeFileSync(join(out, path), text);
  }
  const rec = join(root, "deployment.json");
  writeFileSync(rec, JSON.stringify({ mandate: { chainId: 1301, ...record }, ...(draw ? { draw } : {}) }));
  return { out, rec };
}
const run = (out: string, rec: string, env: Record<string, string> = {}) => {
  const { MANDATE_DRAW_FILE: _f, ...base } = process.env;
  const r = spawnSync(process.execPath, [SCRIPT, out, rec], { encoding: "utf8", env: { ...base, ...env } });
  return { code: r.status, text: `${r.stdout}${r.stderr}` };
};

describe("extend/export-check.mjs", () => {
  it("a clean export of a deployed record passes, and says what it checked", () => {
    const e = exportOf({});
    const r = run(e.out, e.rec);
    expect(r.code, r.text).toBe(0);
    expect(r.text).toMatch(/checked 2 page files/);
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
    // (one node process per export: past vitest's 5 s on a loaded machine, so its own limit; twenty-fifth review)
  }, 60_000);

  it("twenty-third review: 'sends real ETH' fails while the draw record's badges and human check are null (the draw cannot run), naming the file; it passes once both are named", () => {
    const foot = PAGE("x").replace("</footer>", " The daily draw runs on Ethereum and sends real ETH.</footer>");
    const jar = { address: "0x81BA421066119C88C3d7109A447e1ae35caB871C", draw: true };
    for (const draw of [undefined, { chainId: 1, tipJar: jar, badges: null, humanCheck: null }, { chainId: 1, tipJar: null, badges: null, humanCheck: null }]) {
      const e = exportOf({ "draw/index.html": foot }, { deployed: true, privateSwap: null }, draw);
      const r = run(e.out, e.rec);
      expect(r.code, JSON.stringify(draw)).toBe(1);
      expect(r.text).toContain('FAIL  no "sends real ETH"');
      expect(r.text).toContain("found in draw/index.html");
    }
    const named = { chainId: 1, tipJar: jar, badges: "0x00000000000000000000000000000000000000b1", humanCheck: "0x00000000000000000000000000000000000000b2", jarSetAt: 26_487_200 };
    const ok = exportOf({ "draw/index.html": foot }, { deployed: true, privateSwap: null }, named);
    const r = run(ok.out, ok.rec);
    expect(r.code, r.text).toBe(0);
    expect(r.text).not.toContain('no "sends real ETH"');
  });

  const JAR = { address: "0x81BA421066119C88C3d7109A447e1ae35caB871C", draw: true };
  const CAN_RUN = { chainId: 1, tipJar: JAR, badges: "0x00000000000000000000000000000000000000b1", humanCheck: "0x00000000000000000000000000000000000000b2", jarSetAt: 26_487_200 };
  const CANNOT = [
    undefined,
    { chainId: 1, tipJar: JAR, badges: null, humanCheck: null },
    { chainId: 1, tipJar: null, badges: null, humanCheck: null },
    // a jar deployed without the draw (no VRF coordinator): tips only, the draw cannot run however the rest is named
    { ...CAN_RUN, tipJar: { ...JAR, draw: false } },
    // twenty-fifth review: badges and human check named, the jar not set and read back (no jarSetAt, or not a positive block number)
    { ...CAN_RUN, jarSetAt: undefined },
    { ...CAN_RUN, jarSetAt: 0 },
  ];

  it("twenty-fourth review: while the draw cannot run (no jar, a jar without the draw, or badges and human check not named), a draw/ folder fails, naming it", () => {
    for (const draw of CANNOT) {
      const e = exportOf({ "draw/index.html": PAGE("Checking the jar on Ethereum") }, { deployed: true, privateSwap: null }, draw);
      const r = run(e.out, e.rec);
      expect(r.code, JSON.stringify(draw)).toBe(1);
      expect(r.text).toContain("FAIL  no draw/ folder (the draw cannot run)");
    }
    const ok = exportOf({ "draw/index.html": PAGE("Checking the jar on Ethereum") }, { deployed: true, privateSwap: null }, CAN_RUN);
    const r = run(ok.out, ok.rec);
    expect(r.code, r.text).toBe(0);
    expect(r.text).toContain("draw can run true");
  }, 60_000);

  it("twenty-fourth review: while the draw cannot run, any link to /draw/ (an href in the HTML or in a payload), 'Daily draw' (the menu's label), and 'real ETH' anywhere fail, each naming the file; all pass once it can run", () => {
    const cases: [string, string, string][] = [
      ["index.html", PAGE('<nav><a href="/hook/draw/">Pool</a></nav>'), "no link to /draw/"],
      ["index.txt", '1:["$","a",null,{"href":"/hook/draw/","children":"x"}]', "no link to /draw/"],
      ["sign/index.txt", '2:{"links":[{"href":"/draw/","label":"x"}]}', "no link to /draw/"],
      ["pool/index.html", PAGE("<nav>Daily draw</nav>"), 'no "Daily draw"'],
      ["human/index.html", PAGE("the daily draw on Ethereum, which uses real ETH"), 'no "real ETH"'],
      ["money/index.txt", '1:["$","p",null,{"children":"sends real ETH"}]', 'no "real ETH"'],
    ];
    for (const [path, text, rule] of cases) {
      for (const draw of CANNOT) {
        const e = exportOf({ [path]: text }, { deployed: true, privateSwap: null }, draw);
        const r = run(e.out, e.rec);
        expect(r.code, `${path} ${JSON.stringify(draw)}`).toBe(1);
        expect(r.text, path).toContain(`FAIL  ${rule}`);
        expect(r.text, path).toContain(path);
      }
      const ok = exportOf({ [path]: text, "draw/index.html": PAGE("Daily draw") }, { deployed: true, privateSwap: null }, CAN_RUN);
      const r = run(ok.out, ok.rec);
      expect(r.code, `${path}: ${r.text}`).toBe(0);
    }
  }, 60_000);

  it("twenty-fourth review: the EFFECTIVE draw record decides, as next.config.ts reads it: a fork's MANDATE_DRAW_FILE that can run lets its export keep /draw/ while the record's own draw cannot; a fork record that cannot run fails though the record's can", () => {
    const fork = join(mkdtempSync(join(tmpdir(), "export-check-fork-")), "draw.json");
    made.push(dirname(fork));
    writeFileSync(fork, JSON.stringify(CAN_RUN));
    const e = exportOf({ "draw/index.html": PAGE("Daily draw"), "pool/index.html": PAGE('<a href="/hook/draw/">Daily draw</a>') }, { deployed: true, privateSwap: null }, CANNOT[1]);
    expect(run(e.out, e.rec).code).toBe(1);
    const r = run(e.out, e.rec, { MANDATE_DRAW_FILE: fork });
    expect(r.code, r.text).toBe(0);
    expect(r.text).toContain("draw can run true");
    writeFileSync(fork, JSON.stringify(CANNOT[1]));
    const c = exportOf({ "draw/index.html": PAGE("Daily draw") }, { deployed: true, privateSwap: null }, CAN_RUN);
    expect(run(c.out, c.rec).code).toBe(0);
    expect(run(c.out, c.rec, { MANDATE_DRAW_FILE: fork }).code).toBe(1);
  });

  it("twenty-fifth review (ex2): every served text file outside _next/ is read (.json, .xml, .webmanifest, .txt, .html, any text), 'daily draw' and 'real ETH'/'real-ETH' in any case fail, and a draw link with a #fragment, a ?query, index.html, relative or absolute fails; all pass once the draw can run", () => {
    const agentLike = JSON.stringify({ about: "x", writes: [{ name: "tip", page: "draw", words: "TIP: add the amount shown to the daily draw's prize." }] });
    const cases: [string, string, string][] = [
      ["index.html", PAGE("Verify to enter the daily draw on Ethereum."), 'no "Daily draw"'],
      ["pool/index.html", PAGE("It sends REAL-eth."), 'no "real ETH"'],
      ["money/index.html", PAGE("<p>uses Real Eth</p>"), 'no "real ETH"'],
      ["index.html", PAGE('<a href="/hook/draw/#tip">x</a>'), "no link to /draw/"],
      ["index.html", PAGE('<a href="https://access0x1.com/hook/draw/index.html">y</a>'), "no link to /draw/"],
      ["share/index.html", PAGE('<a href="/hook/draw?day=3">y</a>'), "no link to /draw/"],
      ["human/index.html", PAGE('<a href="../draw/">y</a>'), "no link to /draw/"],
      ["human/index.html", PAGE("<a href='draw/'>y</a>"), "no link to /draw/"],
      ["index.txt", '1:["$","a",null,{"href":"/hook/draw/#tip","children":"x"}]', "no link to /draw/"],
      ["index.html", PAGE('<script>self.__next_f.push([1,"{\\"href\\":\\"/hook/draw/\\"}"])</script>'), "no link to /draw/"],
      ["mandate.agent.json", agentLike, 'no "Daily draw"'],
      ["links.json", JSON.stringify({ url: "https://access0x1.com/hook/draw/" }), "no link to /draw/"],
      ["sitemap.xml", "<urlset><url><loc>https://access0x1.com/hook/draw/</loc></url></urlset>", "no link to /draw/"],
      ["manifest.webmanifest", JSON.stringify({ name: "Daily Draw" }), 'no "Daily draw"'],
      ["notes.md", "the DAILY DRAW", 'no "Daily draw"'],
      // TWENTY-SIXTH REVIEW: prose, a host with no scheme, a URL ended by "." or ",", a relative href of "draw", JSON-escaped slashes
      ["mandate.agent.json", JSON.stringify({ words: "Enter at https://access0x1.com/hook/draw/." }), "no link to /draw/"],
      ["mandate.agent.json", JSON.stringify({ words: "https://access0x1.com/hook/draw/, then tip" }), "no link to /draw/"],
      ["index.html", PAGE("<p>Go to access0x1.com/hook/draw/</p>"), "no link to /draw/"],
      ["index.html", PAGE("<p>see access0x1.com/hook/draw today</p>"), "no link to /draw/"],
      ["links.json", JSON.stringify({ say: "Open /hook/draw/ to enter" }), "no link to /draw/"],
      ["index.html", PAGE('<a href="draw">x</a>'), "no link to /draw/"],
      ["index.html", PAGE('<a href="draw#tip">x</a>'), "no link to /draw/"],
      ["index.txt", '{"href":"draw"}', "no link to /draw/"],
      ["index.html", PAGE('<script>self.__next_f.push([1,"\\/hook\\/draw\\/"])</script>'), "no link to /draw/"],
    ];
    for (const [path, text, rule] of cases) {
      for (const draw of CANNOT) {
        const e = exportOf({ [path]: text }, { deployed: true, privateSwap: null }, draw);
        const r = run(e.out, e.rec);
        expect(r.code, `${path} ${text} ${JSON.stringify(draw)}: ${r.text}`).toBe(1);
        expect(r.text, `${path} ${text}`).toContain(`FAIL  ${rule}`);
        expect(r.text, path).toContain(path);
      }
      const ok = exportOf({ [path]: text, "draw/index.html": PAGE("Daily draw") }, { deployed: true, privateSwap: null }, CAN_RUN);
      const r = run(ok.out, ok.rec);
      expect(r.code, `${path}: ${r.text}`).toBe(0);
    }
  }, 120_000);

  it("twenty-fifth review: what is not the draw stays clean: an ABI's BadDraw and NoDraw, a page named page.draw.tsx in a comment, 'draw' as a word, a binary file; the .json is counted among the files checked", () => {
    const abi = JSON.stringify({ abi: [{ type: "error", name: "BadDraw" }, { type: "error", name: "NoDraw" }], note: "the draw of a card; withdraw/ and redraw/ are other words" });
    const e = exportOf({ "mandate.agent.json": abi, "icon.png": "\u0000\u0001PNG binary\u0000 daily draw", "pool/index.html": PAGE("Withdraw my money") });
    // twenty-sixth review: the broader rule still passes the agent file's page name, "drawer" and "draws"
    const named = exportOf({ "mandate.agent.json": JSON.stringify({ writes: [{ name: "swap", page: "draw" }], note: "/drawer/ and draws" }) });
    expect(run(named.out, named.rec).code).toBe(0);
    const r = run(e.out, e.rec);
    expect(r.code, r.text).toBe(0);
    expect(r.text).toMatch(/checked 4 page files/);
  });

  // twenty-sixth (2026-11-26): a page says what runs now; a part the record does not name leaves no words
  it.each([
    ["not on <network> yet", "Not on Robinhood Chain yet: nothing to press."],
    ["nothing to press here yet", "There is nothing to press here yet."],
    ["Opens when Mandate is live", "Opens when Mandate is live on Base."],
    ["Nothing is live on them yet", "Next: Base. Nothing is live on them yet."],
    ["tip jar", "Donate to this pool's tip jar."],
    ["Sell a floor token", "Sell a floor token for dollars"],
    ["Join with a Stock Token", "Join with a Stock Token"],
  ])("fails on %s while the record names no such part", (_w, words) => {
    const e = exportOf({ "money/index.html": PAGE(words) });
    const r = run(e.out, e.rec);
    expect(r.code, r.text).toBe(1);
    expect(r.text).toContain("money/index.html");
  });

  it("passes the part's words when the record names it: tipJar, floorToDollars, a readable Stock Token door", () => {
    const words = "Donate to this pool's tip jar. Sell a floor token for dollars. Join with a Stock Token.";
    const S = "0x0000000000000000000000000000000000000005";
    const e = exportOf({ "money/index.html": PAGE(words) }, { deployed: true, privateSwap: null, tipJar: { address: S, draw: false }, floorToDollars: S, stocks: { deployed: true, hook: S, gate: S } } as never);
    const r = run(e.out, e.rec);
    expect(r.code, r.text).toBe(0);
    const unread = exportOf({ "money/index.html": PAGE("Join with a Stock Token.") }, { deployed: true, privateSwap: null, stocks: { deployed: true, hook: S, gate: null } } as never);
    expect(run(unread.out, unread.rec).code).toBe(1);
  });
});
