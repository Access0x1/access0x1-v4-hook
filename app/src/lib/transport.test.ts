import { readdirSync, readFileSync, statSync } from "node:fs";
import { join, relative } from "node:path";
import { describe, expect, it } from "vitest";

// Every chain READ the page makes goes through the one Anon-RPC client in chain.ts (lib/anon.ts has the rules and its own tests). This reads
// the app's source and fails if any file other than those two builds another client, opens another transport, or calls fetch. Screens and
// hooks (the Earnings screen included) therefore cannot read by any other road, and a new file that tries is caught here.

const SRC = join(__dirname, "..");
const files: string[] = [];
(function walk(dir: string) {
  for (const n of readdirSync(dir)) {
    const p = join(dir, n);
    if (statSync(p).isDirectory()) walk(p);
    else if (/\.(ts|tsx)$/.test(n) && !/\.test\.tsx?$/.test(n) && !/\.fork\.test\.ts$/.test(n)) files.push(p);
  }
})(SRC);
const rel = (p: string) => relative(SRC, p);
const code = (p: string) =>
  readFileSync(p, "utf8")
    .replace(/\/\*[\s\S]*?\*\//g, "")
    .replace(/(^|[^:])\/\/.*$/gm, "$1");
const hits = (re: RegExp) => files.filter((f) => re.test(code(f))).map(rel).sort();

describe("the app reads the chain by one road only", () => {
  it("sees the source files (so the checks below look at something)", () => {
    expect(files.length).toBeGreaterThan(15);
    expect(files.map(rel)).toContain("lib/chain.ts");
    expect(files.map(rel)).toContain("lib/earnings-read.ts");
    expect(files.map(rel)).toContain("components/screens/EarningsScreen.tsx");
  });
  it("builds a public client in chain.ts and in the anon bootstrap, nowhere else", () => {
    expect(hits(/\bcreatePublicClient\s*\(/)).toEqual(["lib/anon.ts", "lib/chain.ts"]);
  });
  it("opens an http transport only in chain.ts (through reads.fetch) and for the one named bootstrap read", () => {
    expect(hits(/\bhttp\s*\(/)).toEqual(["lib/anon.ts", "lib/chain.ts"]);
    const chain = code(join(SRC, "lib/chain.ts"));
    for (const m of chain.matchAll(/\bhttp\s*\(([^)]*\{[^}]*\})?/g)) expect(m[0]).toMatch(/fetchFn:\s*reads\.fetch/);
  });
  it("opens no socket, webSocket, IPC or XMLHttpRequest transport anywhere", () => {
    expect(hits(/\b(webSocket|ipc)\s*\(/)).toEqual([]);
    expect(hits(/\bnew\s+WebSocket\b|\bXMLHttpRequest\b|\bEventSource\b|\bsendBeacon\b/)).toEqual([]);
  });
  it("calls fetch nowhere but anon.ts (where the visitor's own direct choice lives)", () => {
    expect(hits(/(^|[^.\w])fetch\s*\(/)).toEqual(["lib/anon.ts"]);
  });
  it("the earnings code never imports a transport: it takes the client it is given", () => {
    for (const f of ["lib/earnings.ts", "lib/earnings-read.ts", "components/useEarnings.ts", "components/screens/EarningsScreen.tsx"]) {
      const c = code(join(SRC, f));
      expect(c, f).not.toMatch(/\b(createPublicClient|createWalletClient|http|fallback|custom|webSocket)\b\s*[(,}]/);
      expect(c, f).not.toMatch(/\b(writeContract|sendTransaction|sendRawTransaction|signMessage|signTypedData|walletClient|walletOn1301|connectWallet)\b/);
    }
  });
  it("the one client in chain.ts is built from reads.fetch", () => {
    expect(code(join(SRC, "lib/chain.ts"))).toMatch(/http\(url,\s*\{\s*fetchFn:\s*reads\.fetch/);
  });
});
