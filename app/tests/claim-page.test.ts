import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

import { buildClaim } from "../lib/calls";
import { record } from "../lib/chain";
import { claimPage } from "../lib/claim-page.mjs";

const html = readFileSync("public/claim.html", "utf8");
const inline = (tag: "script" | "style") => (new RegExp(`<${tag}>([\\s\\S]*?)</${tag}>`).exec(html) as RegExpExecArray)[1] as string;
const b64 = (text: string) => createHash("sha256").update(text).digest("base64");

describe("the static claim page", () => {
  it("is what kit.record.json produces (run `npm run claim:build` after changing the record)", () => {
    expect(html).toBe(claimPage(record));
  });

  it("shows the exact call the calls table builds: the lanes contract, the data, no value", () => {
    const call = buildClaim(record);
    expect(html).toContain(call.data);
    expect(html).toContain(call.to);
    expect(html.replaceAll("&quot;", '"')).toContain(`cast send ${call.to} "claim(address)" ${record.usdc.address}`);
    expect(inline("script")).toContain(`DATA=${JSON.stringify(call.data)}`);
    expect(inline("script")).toContain("value:'0x0'");
  });

  it("makes no request of its own: no fetch, no socket, no beacon, no remote resource", () => {
    expect(inline("script")).not.toMatch(/\b(fetch|XMLHttpRequest|WebSocket|sendBeacon|EventSource|importScripts|import\()/);
    expect(html).not.toMatch(/<(script|link|img|iframe|object|embed|video|audio|source)\b[^>]*\b(src|href|data)=["']https?:/i);
    expect(html).not.toMatch(/@import|url\(/);
  });

  it("carries a content policy that allows its own inline script and style by hash, and no connection at all", () => {
    const csp = (/Content-Security-Policy" content="([^"]*)"/.exec(html) as RegExpExecArray)[1]?.replaceAll("&#39;", "'") as string;
    expect(csp).toContain("default-src 'none'");
    expect(csp).toContain(`script-src 'sha256-${b64(inline("script"))}'`);
    expect(csp).toContain(`style-src 'sha256-${b64(inline("style"))}'`);
    expect(csp).not.toMatch(/connect-src|unsafe-inline|unsafe-eval|https?:/);
  });

  it("asks the wallet for the recorded network, and sends only after the person has seen the call and clicked again", () => {
    const js = inline("script");
    expect(js).toContain(`CHAIN=${record.chainId}`);
    expect(js).toContain("wallet_switchEthereumChain");
    expect((js.match(/eth_sendTransaction/g) ?? []).length).toBe(1);
    expect(js.indexOf("eth_requestAccounts")).toBeLessThan(js.indexOf("eth_sendTransaction")); // connect first, send on the next click
  });
});
