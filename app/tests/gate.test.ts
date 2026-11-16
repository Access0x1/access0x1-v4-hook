// THE SOURCE GATES: tests that READ the code of this template and fail the build when it can do something the design says
// it never does. A rule that only lives in a README is a wish; these are the rules that run.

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
const read = (p: string) => readFileSync(join(root, p), "utf8");
const CODE = [".ts", ".tsx", ".mjs", ".mts"];
/** The pages' own code: everything a visitor's browser or the app's server runs. */
const pages = ["app", "components", "lib"].flatMap((d) => files(join(root, d), CODE));
/** Developer scripts: they run on a local fork with anvil's public dev accounts, never in a page. */
const scripts = files(join(root, "scripts"), CODE);

const offenders = (list: string[], pattern: RegExp, allowed: string[] = []) => list.filter((p) => !allowed.includes(p) && pattern.test(read(p)));
/** A web address in a comment is documentation, not something the code contacts: comments are dropped from code before scanning. */
const stripComments = (text: string) => text.replace(/\/\*[\s\S]*?\*\//g, "").replace(/(^|\s)\/\/.*$/gm, "$1");

describe("who can send a transaction or ask for a signature", () => {
  const WRITE = /\b(writeContract|sendTransaction|eth_sendTransaction|eth_sendRawTransaction|setApprovalForAll|wallet_addEthereumChain|wallet_watchAsset)\b/;
  it("only the calls table and the two kit doors that use it", () => {
    expect(offenders(pages, WRITE, ["lib/calls.ts", "lib/kit/wallet.ts", "lib/kit/code.ts", "lib/claim-page.mjs"])).toEqual([]);
  });

  it("typed-data signatures and raw signing nowhere; the sign-in message only in the sign-in button", () => {
    expect(offenders(pages, /\b(signTypedData|eth_signTypedData\w*|personal_sign|eth_sign|signTransaction|signAuthorization)\b/)).toEqual([]);
    expect(offenders(pages, /\bsignMessage\b/, ["components/wallet-sign-in.tsx"])).toEqual([]);
  });

  it("no approval for all tokens, and no unlimited approval constant, anywhere in the pages' code", () => {
    expect(offenders(pages, /setApprovalForAll|maxUint256|MaxUint256|2n \*\* 256n|type\(uint256\)\.max/)).toEqual([]);
  });

  it("the sources the table's own tests rely on exist (the gate is not scanning an empty list)", () => {
    for (const p of ["lib/calls.ts", "lib/kit/wallet.ts", "lib/kit/code.ts", "components/access0x1-pay.tsx", "components/merchant-tools.tsx"]) expect(pages).toContain(p);
    expect(pages.length).toBeGreaterThan(20);
  });
});

describe("what the pages never do", () => {
  it("evaluate text as code, or load code from a web address", () => {
    expect(offenders(pages, /\beval\s*\(|new Function\s*\(|import\s*\(\s*[`"']https?:|dangerouslySetInnerHTML|document\.write\b/)).toEqual([]);
  });

  it("load a script from anywhere: the immutable release carries every line it runs", () => {
    expect(offenders(pages, /<Script\b|next\/script|createElement\(\s*["']script["']|\.src\s*=\s*["'`]https?:/)).toEqual([]);
  });

  it("carry a tracker or analytics", () => {
    expect(offenders([...pages, ...scripts], /google-analytics|googletagmanager|gtag\(|segment\.com|mixpanel|amplitude|posthog|plausible|fullstory|hotjar|sentry|datadog|@vercel\/analytics|speed-insights/i)).toEqual([]);
  });
});

describe("what the pages talk to: only hosts declared here and in the README", () => {
  const DECLARED = new Set([
    "sepolia.base.org", // the network's public RPC (the app's NEXT_PUBLIC_RPC_URL overrides it)
    "sepolia.basescan.org", // the block explorer links
    "x402.org", // the x402 test facilitator (test networks only)
    "sebastn.com", // the card route (checkout link through SebasTN)
    "localhost",
    "127.0.0.1",
    "[::1]",
  ]);
  const hostsIn = (text: string) => [...text.matchAll(/https?:\/\/([A-Za-z0-9.[\]:-]+?)(?=[/:"'`\s)<>,;]|$)/g)].map((m) => (m[1] as string).replace(/:\d+$/, ""));

  // The four sites a share link opens (lib/share.ts SHARE_HOSTS). They are links the visitor presses, never addresses the page calls, so they are not hosts the page talks to: they are allowed in the one
  // file that builds the links and in no other.
  const LINK_OUT = new Set(["wa.me", "www.facebook.com", "x.com", "t.me"]);
  const LINK_OUT_FILE = "lib/share.ts";
  // The made-up addresses of the sample data end in .example, a name that can never be a real one (RFC 2606): nothing sent to one of them goes anywhere.
  const MADE_UP = /(^|\.)example$/;

  it("every web address in the code, the record and the scripts is a declared host, a link-out in its one file, or a made-up .example name", () => {
    const texts = [...pages, ...scripts].map((p) => [p, stripComments(read(p))] as const);
    texts.push(["kit.record.json", read("kit.record.json")], ["public/claim.html", read("public/claim.html")]);
    const unknown = texts.flatMap(([p, t]) => hostsIn(t).filter((h) => !DECLARED.has(h) && !(LINK_OUT.has(h) && p === LINK_OUT_FILE) && !MADE_UP.test(h)).map((h) => `${p}: ${h}`));
    expect(unknown).toEqual([]);
  });

  it("the link-out sites appear in lib/share.ts and nowhere else, and are exactly the hosts that file says it uses", async () => {
    const { SHARE_HOSTS } = await import("../lib/share");
    expect([...SHARE_HOSTS].sort()).toEqual([...LINK_OUT].sort());
    const elsewhere = pages.filter((p) => p !== LINK_OUT_FILE).flatMap((p) => hostsIn(stripComments(read(p))).filter((h) => LINK_OUT.has(h)).map((h) => `${p}: ${h}`));
    expect(elsewhere).toEqual([]);
    expect(hostsIn(stripComments(read(LINK_OUT_FILE))).filter((h) => LINK_OUT.has(h)).length).toBeGreaterThanOrEqual(LINK_OUT.size);
  });

});

describe("what a link or a file the pages make may be", () => {
  // Besides https, a page may open a text message, a call and an email, and those are made in lib/share.ts and nowhere else (a link scheme a person's phone acts on is a door: whatsapp://, intent:, tg:
  // and the rest are never written, and a javascript: address never). The pattern is a scheme at the start of a string, which is where a link begins.
  const OWN_SCHEMES = /["'`]\s*(sms|tel|mailto):/i;
  const NEVER_SCHEMES = /["'`]\s*(whatsapp|intent|tg|skype|facetime|geo|maps|market|javascript|vbscript):/i;
  it("a text, a call and an email are made in lib/share.ts only, and no other kind of link scheme is written anywhere in the pages' code", () => {
    expect(pages.filter((p) => p !== "lib/share.ts" && OWN_SCHEMES.test(stripComments(read(p))))).toEqual([]);
    expect(pages.filter((p) => NEVER_SCHEMES.test(stripComments(read(p))))).toEqual([]);
    expect(OWN_SCHEMES.test(stripComments(read("lib/share.ts")))).toBe(true);
  });

  it("the scheme check can fail: it finds each kind in planted code, and leaves a comment, a word and a property alone", () => {
    for (const planted of ['href="sms:+1"', "const a = `tel:${n}`;", "x = 'mailto:a@b.example'", 'href={"whatsapp://send"}', 'url: "intent://x"', 'href="javascript:void(0)"']) {
      expect(OWN_SCHEMES.test(planted) || NEVER_SCHEMES.test(planted), planted).toBe(true);
    }
    for (const fine of ["// opens tel: links", "const tel = 1; data: x", "mailtoLink(x)", "the word sms: in prose is not a string start"]) {
      expect(OWN_SCHEMES.test(stripComments(fine)) || NEVER_SCHEMES.test(stripComments(fine)), fine).toBe(false);
    }
  });

  // A file that builds a link for the person to press, or makes a file for them to keep, never calls the network and never loads an image, a frame or a script: pressing is the person's act, and what
  // is saved is made in their browser. The files are found by what they do, not by a list: a new part that builds a link joins the rule by building it.
  const BUILDS = /wa\.me|["'`]\s*(sms|mailto|tel):|whatsappChatLink|smsLink|emailLink|telLink|shareLinks|\.download\s*=|\.toBlob\(|new\s+Blob\(/;
  const NETWORK = /\bfetch\s*\(|XMLHttpRequest|sendBeacon|new\s+Image\s*\(|new\s+WebSocket|new\s+EventSource|<iframe|<img\b|<link\b|<embed|<object|<script/;
  const builders = () => pages.filter((p) => BUILDS.test(stripComments(read(p))));

  it("every file that builds a link or makes a file for the person is found, and none of them calls the network, loads an image or a frame, or opens a socket", () => {
    for (const p of ["lib/share.ts", "components/kit/share.tsx", "components/kit/promote.tsx", "components/kit/delivery.tsx", "components/kit/demos/share.tsx"]) expect(builders(), p).toContain(p);
    expect(builders().filter((p) => NETWORK.test(stripComments(read(p))))).toEqual([]);
  });

  it("that rule can fail: it finds planted builders, and planted calls inside them", () => {
    expect(BUILDS.test("const l = whatsappChatLink(n, t);")).toBe(true);
    expect(BUILDS.test("a.download = name;")).toBe(true);
    expect(BUILDS.test("canvas.toBlob((b) => b);")).toBe(true);
    expect(BUILDS.test("const nothing = 1;")).toBe(false);
    for (const planted of ["await fetch(url)", "new Image()", "<img src={x} />", "navigator.sendBeacon(u)", "new WebSocket(u)", "<iframe src={u}/>"]) expect(NETWORK.test(planted), planted).toBe(true);
    expect(NETWORK.test("const fetched = 1; // a note about fetch(")).toBe(true); // the raw text; it is the comment stripper that makes the real scan ignore a comment
    expect(NETWORK.test(stripComments("// a note about fetch(\nconst fine = 1;"))).toBe(false);
  });
});

describe("keys and secrets", () => {
  // Anvil's three well-known dev keys (printed by every anvil; they hold only local test money), and two public constants
  // that are 32 bytes long but are not keys: an event topic and the EIP-1967 implementation slot.
  const ALLOWED = new Set([
    "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80", // anvil account 0
    "0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d", // anvil account 1
    "0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a", // anvil account 2
    "0xb2f2bd3ca7855d65dec4248643b722cee4f4bb412df450060f8b1d0504ce9ddf", // MerchantRegistered topic
    "0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc", // EIP-1967 implementation slot
  ]);
  it("no 32-byte hex constant in the code or scripts except those five", () => {
    const found = [...pages, ...scripts].flatMap((p) => [...read(p).matchAll(/0x[0-9a-fA-F]{64}\b/g)].map((m) => `${p}: ${m[0].toLowerCase()}`));
    expect(found.filter((f) => !ALLOWED.has(f.split(": ")[1] as string))).toEqual([]);
  });

  it("no .env file with a value is part of the template (only the example, which sets nothing)", () => {
    const example = read(".env.example");
    for (const line of example.split("\n")) if (/^[A-Z0-9_]+=\S/.test(line)) throw new Error(`.env.example sets a value: ${line}`);
  });
});

describe("what is installed and how", () => {
  const pkg = JSON.parse(read("package.json")) as { dependencies: Record<string, string>; devDependencies: Record<string, string>; scripts: Record<string, string>; overrides?: Record<string, unknown> };

  it("every dependency is one exact version: two people get the same bytes", () => {
    for (const [name, version] of Object.entries({ ...pkg.dependencies, ...pkg.devDependencies })) {
      expect(version, name).toMatch(/^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$/);
    }
  });

  it("no install-time script, and no script or workflow that fetches and runs code", () => {
    for (const hook of ["preinstall", "install", "postinstall", "prepare", "prepublishOnly"]) expect(pkg.scripts[hook], hook).toBeUndefined();
    const texts = [JSON.stringify(pkg.scripts), ...files(join(root, ".github"), [".yml", ".yaml"]).map(read)];
    for (const t of texts) expect(t).not.toMatch(/curl |wget |\|\s*(ba)?sh\b|@latest|npx --yes|npx -y/);
  });

  it("the lockfile is in the template, so `npm ci` installs the reviewed versions", () => {
    expect(read("package-lock.json")).toContain('"lockfileVersion"');
  });

  it("this template is marked private, so a stray `npm publish` is refused", () => {
    expect((JSON.parse(read("package.json")) as { private?: boolean }).private).toBe(true);
  });
});
