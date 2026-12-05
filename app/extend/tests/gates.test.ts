// OUR SOURCE GATES: the template's gates skip extend/ (tests/gate.test.ts), so these read OUR files and fail the build when one of them can
// do what the design says it never does. Each rule is first run on a planted bad sample, because a check that cannot fail proves nothing.

import { describe, expect, it } from "vitest";
import { ourFiles, readOurs, stripComments } from "./helpers";

const code = ourFiles(undefined, [".ts", ".tsx"]);
const text = (p: string) => stripComments(readOurs(p));
const holding = (pattern: RegExp) => code.filter((p) => pattern.test(text(p)));

describe("one read client", () => {
  const MAKES_CLIENT = /\bcreate(Public|Wallet|Test)Client\s*\(/;
  const NETWORK = /\bfetch\s*\(|XMLHttpRequest|new\s+WebSocket|new\s+EventSource|sendBeacon|\bhttp\s*\(|\bwebSocket\s*\(/;

  it("the rules find planted code", () => {
    expect(MAKES_CLIENT.test("const c = createPublicClient({})")).toBe(true);
    expect(NETWORK.test("await fetch(url)")).toBe(true);
    expect(NETWORK.test("transport: http(url)")).toBe(true);
    expect(MAKES_CLIENT.test("const lensClient = 1")).toBe(false);
  });

  it("only extend/lens.ts makes a client, exactly once, and only it names a transport", () => {
    expect(holding(MAKES_CLIENT)).toEqual(["lens.ts"]);
    expect(text("lens.ts").match(new RegExp(MAKES_CLIENT.source, "g"))?.length).toBe(1);
    // anon.ts is the other door: the Tor worker's fetch, and the plain fetch only while reads are direct (the default; never after a private read fails).
    expect(holding(NETWORK)).toEqual(["anon.ts", "lens.ts"]);
  });

  it("in anon.ts the only network calls are the worker's fetch and the direct fetch", () => {
    const anon = text("anon.ts");
    // each call named by what it is called on: `w.fetch(` is the worker's, `window.fetch(` the plain one
    const calls = [...anon.matchAll(new RegExp(NETWORK.source, "g"))].map((m) => `${anon.slice(0, m.index).match(/(\w+)\.$/)?.[1] ?? "?"}.${m[0]}`);
    expect(calls).toEqual(["w.fetch(", "window.fetch("]);
    // and the direct fetch is reached only while reads are direct
    expect(anon).toMatch(/if \(direct\) return deps\.direct\(input, init\);/);
  });

  it("in a visitor's browser every read client carries anon.ts's fetch; a plain one only at build time, on a fork, or for the bootstrap", () => {
    const lens = text("lens.ts");
    expect(lens).toMatch(/mode === "private" \? \{ timeout: t, retryCount: 1, fetchFn: reads\.fetch \}/);
    expect(lens).toMatch(/const modeFor = \(fork: string \| undefined\): Mode => \(!fork && typeof window !== "undefined" \? "private" : "plain"\);/);
    for (const f of ["lensClient", "stockClient", "drawClient"]) expect(lens, f).toMatch(new RegExp(`export function ${f}\\(\\)[^]*?modeFor\\(fork\\)\\);`));
    expect([...lens.matchAll(/"bootstrap"\)/g)].length).toBe(1);
  });

  it("every page reads through the lens, never through viem's client directly", () => {
    for (const p of code.filter((f) => f.startsWith("screens/"))) expect(text(p), p).not.toMatch(/\breadContract\b|\bsimulateContract\b|\bgetBlock\b/);
  });
});

describe("who may send or sign", () => {
  it("only extend/wallet.ts asks a wallet to send, and only extend/sign.ts asks for a signature", () => {
    expect(holding(/eth_sendTransaction|eth_sendRawTransaction|\bsendTransaction\b|\bwriteContract\b/)).toEqual(["wallet.ts"]);
    // Easy sign (EIP-5792): asking for a batch is sending too, so it lives in the same one file and passes the same check per call.
    expect(holding(/wallet_sendCalls|\bsendCalls\b/)).toEqual(["wallet.ts"]);
    expect(holding(/eth_signTypedData|\bsignTypedData\b/)).toEqual(["sign.ts"]);
    expect(holding(/personal_sign|\beth_sign\b|\bsignMessage\b|signTransaction|signAuthorization/)).toEqual([]);
  });

  it("no unlimited approval and no approval for all, anywhere of ours", () => {
    expect(holding(/setApprovalForAll|maxUint256|MaxUint256|2n \*\* 256n|type\(uint256\)\.max/)).toEqual([]);
  });

  it("no eval, no remote script, no raw HTML", () => {
    expect(holding(/\beval\s*\(|new Function\s*\(|import\s*\(\s*[`"']https?:|dangerouslySetInnerHTML|document\.write\b|next\/script|<Script\b/)).toEqual([]);
  });
});

describe("the exit has no gate and reads no price", () => {
  // The reads the exit page may use: none of them asks a price source or the pool's settings (where the price source is named).
  // tokenOf reads a coin's symbol and decimals; receiptOf reads how a sent exit ended; holdingOf is sharesOf and supplyOf at one block.
  const PRICE_FREE = new Set(["head", "sharesOf", "supplyOf", "holdingOf", "tokenOf", "receiptOf", "previewExit", "Reading"]);
  const PRICE_OR_GATE = /referencePrice|settingsOf|SOURCE_ABI|[.\s]price\s*\(|isApproved|\bgate\w*\s*\(|\bverify\w*\s*\(|allowlist|isHuman|worldId/i;
  const lensImports = (src: string): string[] =>
    [...src.matchAll(/import\s*{([^}]*)}\s*from\s*"\.\.\/lens"/g)].flatMap((m) => (m[1] as string).split(",").map((s) => s.replace(/\btype\b/, "").trim()).filter(Boolean));

  it("the rules find a planted price read and a planted gate", () => {
    expect(PRICE_OR_GATE.test("const p = await referencePrice(src, key, b);")).toBe(true);
    expect(PRICE_OR_GATE.test("if (!gate(account)) return;")).toBe(true);
    expect(lensImports('import { head, referencePrice } from "../lens";')).toEqual(["head", "referencePrice"]);
  });

  it("the exit page imports only price-free reads and names no price and no gate", () => {
    const src = text("screens/exit.tsx");
    const used = lensImports(src);
    expect(used.length).toBeGreaterThan(0);
    for (const name of used) expect(PRICE_FREE.has(name), name).toBe(true);
    expect(PRICE_OR_GATE.test(src)).toBe(false);
  });

  it("and the reads it uses, in lens.ts, touch no price either", () => {
    const lens = text("lens.ts");
    for (const name of ["head", "sharesOf", "supplyOf", "holdingOf", "tokenOf", "receiptOf", "previewExit"]) {
      const start = lens.indexOf(`export async function ${name}(`);
      expect(start, name).toBeGreaterThan(-1);
      const end = lens.indexOf("\nexport ", start + 1);
      expect(PRICE_OR_GATE.test(lens.slice(start, end === -1 ? undefined : end)), name).toBe(false);
    }
  });
});

describe("the words", () => {
  const BANNED = /\b(crypto\w*|nfts?|invest\w*|lottery|lotteries)\b/i;
  it("the rule finds each word", () => {
    for (const w of ["crypto", "NFT", "investors", "lottery"]) expect(BANNED.test(`a ${w} page`), w).toBe(true);
    expect(BANNED.test("cryptographic? no: digital dollars")).toBe(true);
    expect(BANNED.test("a digital dollar, a wallet, a draw")).toBe(false);
  });

  it("none of ours says crypto, NFT, invest or lottery", () => {
    const all = ourFiles(undefined, [".ts", ".tsx", ".css", ".json", ".md"]);
    expect(all.filter((p) => BANNED.test(readOurs(p)))).toEqual([]);
  });

  it("every file that uses the sample shows the Sample tag", () => {
    const users = code.filter((p) => p !== "sample.ts" && /from "\.\.?\/sample"/.test(readOurs(p)) && p.endsWith(".tsx"));
    expect(users.length).toBeGreaterThan(0);
    for (const p of users) expect(readOurs(p), p).toMatch(/<SampleTag\b|<NotDeployed\b/);
  });
});

describe("pages: one h1, at most one primary action, the exit link", () => {
  const pages = code.filter((p) => p.startsWith("screens/"));
  it("each page has one title (its PageFrame) and no other h1, at most one primary button, and the frame that carries the exit link", () => {
    expect(pages.length).toBeGreaterThan(0);
    for (const p of pages) {
      const src = readOurs(p);
      expect(src.match(/<PageFrame\b/g)?.length, p).toBe(1);
      expect(src.match(/<h1\b/g), p).toBeNull();
      // a conditional primary (data-primary={...}) counts too, so a page cannot hide a second one behind an expression
      expect((src.match(/data-primary="true"|data-primary=\{|"data-primary":/g) ?? []).length, p).toBeLessThanOrEqual(1);
    }
    // the rule is not vacuous on the draw page: its one primary (Enter, or Verify in its panel) is counted
    expect((readOurs("screens/draw.tsx").match(/data-primary="true"|data-primary=\{|"data-primary":/g) ?? []).length).toBe(1);
    expect(readOurs("components/frame.tsx")).toMatch(/export function PageFrame[\s\S]*<ExitLink \/>/);
  });

  it("every route renders one of our pages or the frame", () => {
    for (const r of code.filter((p) => p.startsWith("app/") && /(^|\/)page(\.open)?\.tsx$/.test(p))) expect(readOurs(r), r).toMatch(r === "app/page.tsx" ? /from "\.\.\/screens\/\w+"/ : /from "\.\.\/(\.\.\/screens\/\w+|components\/frame)"/);
  });
});
