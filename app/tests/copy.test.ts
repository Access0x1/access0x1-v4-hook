// THE WORDS THE PAGES MAY NOT USE. The owner's copy rule, held as a test so no part can bring a forbidden word into a page by accident (the apps that use the kit say it to businesses and their
// customers, and say digital dollars, USDC and wallet): never "crypto", never "NFT", never "invest", never "lottery" (a draw is a draw). It reads the pages' own code, comments dropped, and the uses of the
// word as the name of a program (the platform's crypto API, the node module) are the only things let through.

import { readFileSync, readdirSync, statSync } from "node:fs";
import { join, relative } from "node:path";
import { describe, expect, it } from "vitest";

const root = process.cwd();
const SKIP = new Set(["node_modules", ".next", ".git", "tests", "extend", "out"]);
function files(dir: string, exts: string[]): string[] {
  const out: string[] = [];
  for (const name of readdirSync(dir)) {
    if (SKIP.has(name)) continue;
    const full = join(dir, name);
    if (statSync(full).isDirectory()) out.push(...files(full, exts));
    else if (exts.some((e) => name.endsWith(e))) out.push(relative(root, full));
  }
  return out;
}
const stripComments = (text: string) => text.replace(/\/\*[\s\S]*?\*\//g, "").replace(/(^|\s)\/\/.*$/gm, "$1");
const pages = [...["app", "components", "lib"].flatMap((d) => files(join(root, d), [".ts", ".tsx", ".mjs", ".css"])), "public/claim.html"];

/** The words, whole and in any case. */
export const FORBIDDEN = /\b(crypto(currenc(y|ies))?|nfts?|invest(ing|ment|ments|or|ors)?|lotter(y|ies))\b/i;
/** The program names that are not copy: the platform's crypto object, and the node module of that name. */
const CODE = /node:crypto|from\s+["']crypto["']|\b(window\.|self\.|globalThis\.)?crypto\.(subtle|getRandomValues|randomUUID)\b|\bwebcrypto\b/g;
export const wordsIn = (text: string): string[] => [...stripComments(text).replace(CODE, " ").matchAll(new RegExp(FORBIDDEN.source, "gi"))].map((m) => m[0]);

describe("the words the pages never use", () => {
  it("no page, part, library or static page says crypto, NFT, invest or lottery", () => {
    const found = pages.flatMap((p) => wordsIn(readFileSync(join(root, p), "utf8")).map((w) => `${p}: ${w}`));
    expect(found).toEqual([]);
    expect(pages.length).toBeGreaterThan(50);
  });

  it("the check can fail: it finds each word in planted copy, and lets the platform's crypto object, the node module and a comment through", () => {
    for (const planted of ["Pay with crypto", "Your NFTs", "an NFT", "Invest in your shop", "investing, investors", "the Lottery", "cryptocurrency", "lotteries"]) expect(wordsIn(planted), planted).not.toEqual([]);
    for (const fine of ['import { createHmac } from "node:crypto";', "crypto.getRandomValues(a)", "window.crypto.subtle.digest()", "crypto.randomUUID()", "// we never say crypto here", "/* NFT */ const a = 1;", "the investor's", "cryptography"]) {
      if (fine === "the investor's") continue; // a word that starts with it but is another word still counts: see below
      expect(wordsIn(fine), fine).toEqual([]);
    }
    expect(wordsIn("the investor's page")).toEqual(["investor"]);
    expect(wordsIn("a draw")).toEqual([]);
  });
});
