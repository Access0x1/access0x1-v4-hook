// THE EXPORT CHECK (twenty-second review of G-D4, 2026-11-26): extend/export-check.mjs reads what `next build extend` wrote (extend/out) and
// fails on what a part that does not run would leave on a page: any "Sample" on a deployed record's pages, "not open yet", a private/ folder
// while the record names no privateSwap, and any link to /private/. Here it runs over made-up export folders (each rule seen failing); the
// lead's gate runs it over the real export.

import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import { SAMPLE_MARKS } from "../sample-marks.mjs";

const SCRIPT = join(__dirname, "..", "export-check.mjs");
/** The head every built page carries (app/layout.tsx): the wait script, as net.ts NET_WAIT_SCRIPT writes it (fix round of the switch). */
const WAIT_HEAD = `<head><meta charset="utf-8"/><script>if((function netWaits(search){var q=new URLSearchParams(search||"").get("net");var k=q===null?"":q.toLowerCase();return k==="base"||k==="unichain"||k==="ethereum"})(location.search))document.documentElement.setAttribute("data-net-wait","")</script></head>`;
/** What every built page carries right after </main> (app/layout.tsx): the script that takes the built page out of <main> while the wait is
 *  set, as net.ts NET_MAIN_SCRIPT writes it (2026-12-01). */
const MAIN_SCRIPT = `<script>if(document.documentElement.hasAttribute("data-net-wait")){var m=document.getElementById("main");if(m)m.textContent=""}</script>`;
const PAGE = (body: string, head: string = WAIT_HEAD, afterMain: string = MAIN_SCRIPT) =>
  `<!DOCTYPE html><html>${head}<body><main>${body}</main>${afterMain}<footer>Every number is read from the chain or worked out from what was read.</footer></body></html>`;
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
      ["share/index.html", PAGE("the daily draw on Ethereum, which uses real ETH"), 'no "real ETH"'],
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
      ["share/index.html", PAGE('<a href="../draw/">y</a>'), "no link to /draw/"],
      ["share/index.html", PAGE("<a href='draw/'>y</a>"), "no link to /draw/"],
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

  // SECOND REVIEW OF THE SWITCH (2026-12-01): a main network's record (main-networks.json beside the record) counts as "a record names a pot
  // or a privateSwap": the export then holds those pages, and must
  it("a pot or privateSwap named by a main network (main-networks.json beside the record): the human/ and private/ pages must be there, and may name themselves", () => {
    const withMains = (files: Record<string, string>, mains: unknown) => {
      const e = exportOf(files);
      writeFileSync(join(dirname(e.rec), "main-networks.json"), JSON.stringify(mains));
      return e;
    };
    const mains = { base: { pot: "0xaB93895aa49C50977aAe7fddB2780fD74D62F2a9", privateSwap: null }, ethereum: { pot: "0xaB93895aa49C50977aAe7fddB2780fD74D62F2a9", privateSwap: "0xbfCfA1D41a7117088d993a145ABcD2C6d332D433" } };
    const pages = { "human/index.html": PAGE("Verified humans runs on Base and Ethereum."), "private/index.html": PAGE("Pay privately runs on Ethereum."), "index.txt": '1:[{"href":"/hook/human/","label":"Verified humans"},{"href":"/hook/private/","label":"Pay privately"}]' };
    const ok = withMains(pages, mains);
    const r = run(ok.out, ok.rec);
    expect(r.code, r.text).toBe(0);
    expect(r.text).toContain("2 main network record(s)");
    expect(r.text).toContain("ok    the human/ page is there");
    expect(r.text).toContain("ok    the private/ page is there");
    // the same export with no main network naming either: the pages and their links fail, as before
    const none = exportOf(pages);
    expect(run(none.out, none.rec).code).toBe(1);
    // a main network names them but the export lacks the page: fails
    const missing = withMains({}, mains);
    const m = run(missing.out, missing.rec);
    expect(m.code).toBe(1);
    expect(m.text).toContain("FAIL  a human/ page");
    expect(m.text).toContain("FAIL  a private/ page");
  });

  it("'not open yet' fails in any page file, whatever the records name", () => {
    const e = exportOf({ "private/index.html": PAGE("Private swaps are not open yet.") }, { deployed: true, privateSwap: "0x00000000000000000000000000000000000d35c0" });
    expect(run(e.out, e.rec).code).toBe(1);
  });
});

describe("the wait script in every page's head (fix round of the switch, 2026-12-01)", () => {
  it("passes with the script in each index.html's <head>; fails, naming the file, when one page has none, has it only in <body>, has it only as a src, or has a script that never sets data-net-wait", () => {
    const ok = run(...(Object.values(exportOf({ "pool/index.html": PAGE("Pool") })) as [string, string]));
    expect(ok.code, ok.text).toBe(0);
    expect(ok.text).toContain("ok    the wait script is in the <head> of all 2 index.html page(s)");
    const bad: [string, string][] = [
      ["no head script", PAGE("Pool", "<head></head>")],
      ["only in body", PAGE(`<script>if(location.search)document.documentElement.setAttribute("data-net-wait","")</script>`, "<head></head>")],
      ["only a src", PAGE("Pool", '<head><script src="/hook/_next/wait.js" data-net-wait=""></script></head>')],
      ["no data-net-wait", PAGE("Pool", "<head><script>if(location.search)document.title=1</script></head>")],
      ["no head at all", "<!DOCTYPE html><html><body><main>Pool</main></body></html>"],
    ];
    for (const [why, text] of bad) {
      const e = exportOf({ "pool/index.html": text });
      const r = run(e.out, e.rec);
      expect(r.code, why).toBe(1);
      expect(r.text, why).toMatch(/FAIL  the wait script .* is missing in pool\/index\.html/);
    }
  });
});

describe("the script right after </main> in every page (2026-12-01: a main network's first draw must agree with the document)", () => {
  it("the made-up script is the one the pages are built with", async () => {
    const { NET_MAIN_SCRIPT } = await import("../net");
    expect(MAIN_SCRIPT).toBe(`<script>${NET_MAIN_SCRIPT}</script>`);
  });

  it("passes with the script right after </main> in each index.html; fails, naming the file, when a page has none, has it elsewhere, has it only as a src, or has a script there that does not empty <main>", () => {
    const ok = run(...(Object.values(exportOf({ "pool/index.html": PAGE("Pool") })) as [string, string]));
    expect(ok.code, ok.text).toBe(0);
    expect(ok.text).toContain("ok    the script that empties <main> on a main network's load is right after </main> in all 2 index.html page(s)");
    const bad: [string, string][] = [
      ["none", PAGE("Pool", WAIT_HEAD, "")],
      ["in the head only", PAGE("Pool", WAIT_HEAD.replace("</head>", `${MAIN_SCRIPT}</head>`), "")],
      ["after the footer, not after </main>", PAGE("Pool", WAIT_HEAD, "").replace("</body>", `${MAIN_SCRIPT}</body>`)],
      ["only a src", PAGE("Pool", WAIT_HEAD, '<script src="/hook/_next/main.js" data-net-wait=""></script>')],
      ["never empties <main>", PAGE("Pool", WAIT_HEAD, '<script>if(document.documentElement.hasAttribute("data-net-wait")){var m=document.getElementById("main")}</script>')],
      ["empties it whatever the wait says", PAGE("Pool", WAIT_HEAD, '<script>var m=document.getElementById("main");if(m)m.textContent=""</script>')],
    ];
    for (const [why, text] of bad) {
      const e = exportOf({ "pool/index.html": text });
      const r = run(e.out, e.rec);
      expect(r.code, why).toBe(1);
      expect(r.text, why).toMatch(/FAIL  the script after <\/main> .* is missing in pool\/index\.html/);
    }
  });
});

describe("script/build-site.sh --check: the same wait-script test on a site export (fix round of the switch, 2026-12-01)", () => {
  const SITE = join(__dirname, "..", "..", "..", "script", "build-site.sh");
  const NETWORKS = join(__dirname, "..", "main-networks.json");
  /** A made-up site export that passes every other test of check(): a page loading from /hook/_next/, the sandbox, one description and
   *  its canonical per page, and main-networks.json byte for byte. */
  function siteOf(head: string, afterMain: string = MAIN_SCRIPT) {
    const root = mkdtempSync(join(tmpdir(), "site-check-"));
    made.push(root);
    const page = (slug: string) =>
      `<!DOCTYPE html><html>${head.replace("</head>", `<meta name="description" content="About ${slug || "home"}"/><link rel="canonical" href="https://access0x1.com/hook${slug ? "/" + slug : ""}"/><script src="/hook/_next/app.js"></script></head>`)}<body><main id="main">Mandate</main>${afterMain}</body></html>`;
    const files: Record<string, string> = {
      "index.html": page(""),
      "pool/index.html": page("pool"),
      "_next/app.js": "1",
      "anon-rpc-iframe.html": '<script src="anon-rpc-iframe.js"></script>',
      "anon-rpc-iframe.js": "1",
      "main-networks.json": readFileSync(NETWORKS, "utf8"),
    };
    for (const [path, text] of Object.entries(files)) {
      mkdirSync(dirname(join(root, path)), { recursive: true });
      writeFileSync(join(root, path), text);
    }
    return root;
  }
  const check = (dir: string) => {
    const r = spawnSync("bash", [SITE, "--check", dir], { encoding: "utf8" });
    return { code: r.status, text: `${r.stdout}${r.stderr}` };
  };

  it("passes with the wait script in each index.html's <head>, and says how many it found", () => {
    const r = check(siteOf(WAIT_HEAD));
    expect(r.code, r.text).toBe(0);
    expect(r.text).toContain("the wait script in the head of 2 index.html pages");
    expect(r.text).toContain("the script that empties <main> after </main> in 2,");
  });

  it("stops on a page with no script right after </main> that empties <main> while the wait is set, naming the page", () => {
    for (const afterMain of ["", '<script src="/hook/_next/app.js"></script>', '<script>var m=document.getElementById("main");if(m)m.textContent=""</script>', '<p>x</p>' + MAIN_SCRIPT]) {
      const r = check(siteOf(WAIT_HEAD, afterMain));
      expect(r.code, afterMain).not.toBe(0);
      expect(r.text, afterMain).toContain("index.html has no script after </main> that empties <main> while data-net-wait is set");
    }
  });

  it("the build copies main-networks.json into the export, byte for byte, after next build and before the check", () => {
    const sh = readFileSync(SITE, "utf8");
    const build = sh.indexOf("npx next build extend");
    const copy = sh.indexOf('cp "$NETWORKS_FILE" "$repo/app/extend/out/main-networks.json"');
    const checked = sh.indexOf('check "$repo/app/extend/out"');
    expect(build).toBeGreaterThan(0);
    expect(copy, "the copy line").toBeGreaterThan(build);
    expect(checked).toBeGreaterThan(copy);
    expect(sh).toContain('NETWORKS_FILE="$repo/app/extend/main-networks.json"');
  });

  it("stops on a page with no wait script in its <head>, naming the page", () => {
    for (const head of ["<head></head>", '<head><script>document.title="x"</script></head>', '<head><script src="/hook/_next/app.js" data-net-wait=""></script></head>']) {
      const r = check(siteOf(head));
      expect(r.code, head).not.toBe(0);
      expect(r.text, head).toContain("index.html has no wait script (an inline <script> in <head> that sets data-net-wait)");
    }
  });
});
