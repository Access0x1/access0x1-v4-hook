// SEND IT, as markup (hard-user review 2026-11-20, a shop owner who cannot code): one link per action, a QR code with print and save,
// a picture for Instagram, plain words, and no money moved from this page.

import { describe, expect, it } from "vitest";
import { SHARE_LINKS, CONTENT_POLICY, contentPolicy } from "../components/site";
import { NETWORK } from "../deployment";
import { SharePage, postOf } from "../screens/share";
import { NOT_DEPLOYED, draw, readOurs, stripComments } from "./helpers";

describe("the share page", () => {
  const html = draw(SharePage, { rec: NOT_DEPLOYED });

  it("offers three links, each opening one page of the live site", () => {
    expect(SHARE_LINKS.map((l) => l.link)).toEqual(["https://access0x1.com/hook/money/", "https://access0x1.com/hook/exit/", "https://access0x1.com/hook/"]);
    for (const l of SHARE_LINKS) expect(html).toContain(l.label);
  });

  it("starts on Put money in, with its link to copy, a QR code, print and save, and the picture for Instagram", () => {
    expect(html).toContain("https://access0x1.com/hook/money/");
    expect(html).toMatch(/<svg[^>]*role="img"/);
    expect(html).toMatch(/Print the card/);
    expect(html).toMatch(/Instagram/);
    expect(html).toContain("WhatsApp");
  });

  it("the picture says test coins and carries the chain, never a promise", () => {
    const post = postOf(SHARE_LINKS[0], "Unichain Sepolia");
    expect(post.sub).toContain("Test coins only, on Unichain Sepolia.");
    expect(post.link).toBe("https://access0x1.com/hook/money/");
  });

  it("asks no wallet for anything and sends nothing", () => {
    const src = stripComments(readOurs("screens/share.tsx"));
    expect(src).not.toMatch(/sendOurCall|walletOrError|eth_|signTypedData|lens"/);
  });
});

describe("the content policy lets every network address through", () => {
  it("names both addresses the reads may use", () => {
    for (const u of NETWORK.rpcUrls) expect(CONTENT_POLICY).toContain(new URL(u).origin);
  });
});

// React's development build uses eval() (call stacks, Fast Refresh); its production build never does. Without 'unsafe-eval' the development
// server shows a red "eval() is not supported" issue on every page. The built pages (next build sets NODE_ENV=production) must stay without it.
describe("the content policy allows eval on the development server only", () => {
  it("never in the built pages, nor when the environment is unknown", () => {
    for (const env of ["production", "test", undefined]) expect(contentPolicy(env)).not.toContain("unsafe-eval");
    expect(CONTENT_POLICY).not.toContain("unsafe-eval");
  });
  it("on next dev, script-src adds 'unsafe-eval' and nothing else changes", () => {
    const dev = contentPolicy("development");
    expect(dev).toContain("script-src 'self' 'unsafe-inline' 'unsafe-eval'");
    expect(dev.replace(" 'unsafe-eval'", "")).toBe(contentPolicy("production"));
  });
});
