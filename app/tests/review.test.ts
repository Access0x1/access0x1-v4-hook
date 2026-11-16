import { generatePrivateKey, privateKeyToAccount } from "viem/accounts";
import { describe, expect, it } from "vitest";

import { verifyWithViem } from "../lib/review";
import { canonicalJson, loadReviewStatus, parseReviewList, reviewMessage, statusFor, type ReviewConfig, type ReviewEntry } from "../lib/review-core.mjs";

const hash = (c: string) => c.repeat(64);
const entry = (over: Partial<ReviewEntry> = {}): ReviewEntry => ({ treeHash: hash("a"), kind: "template", version: "1.0.0", status: "reviewed", date: "2026-11-20", noteHash: hash("b"), ...over });
const config: ReviewConfig = { listUrl: "https://example.test/review-list.json", signer: "0x1111111111111111111111111111111111111111", signerChainId: 8453, signerRpc: "http://127.0.0.1:1" };
const asFetch = (body: unknown, status = 200) => (async () => new Response(JSON.stringify(body), { status })) as unknown as typeof fetch;
const yes = async () => true;
const no = async () => false;

describe("the review list", () => {
  it("writes the same text for the same entries, whatever order the keys came in", () => {
    expect(canonicalJson({ b: 1, a: [{ d: 1, c: 2 }] })).toBe('{"a":[{"c":2,"d":1}],"b":1}');
    expect(reviewMessage([entry()])).toBe(reviewMessage([{ ...entry() }].map((e) => Object.fromEntries(Object.entries(e).reverse())) as ReviewEntry[]));
    expect(reviewMessage([entry()]).startsWith("GitHat review list v1\n")).toBe(true);
  });

  it("says unreviewed for a release it has never heard of, reviewed for a listed one, and lets a later revocation win", () => {
    expect(statusFor([], hash("a")).status).toBe("unreviewed");
    expect(statusFor([entry()], hash("a")).status).toBe("reviewed");
    expect(statusFor([entry()], hash("c")).status).toBe("unreviewed");
    const revoked = statusFor([entry(), entry({ status: "revoked", reason: "impersonation", date: "2026-12-01" })], hash("a"));
    expect(revoked.status).toBe("revoked");
    expect(revoked.detail).toContain("impersonation");
  });

  it("refuses a list with the wrong shape", () => {
    const ok = { version: 1, entries: [entry()], signature: "0xabcd" };
    expect(parseReviewList(ok).ok).toBe(true);
    for (const bad of [null, 5, { ...ok, version: 2 }, { ...ok, signature: "nope" }, { ...ok, entries: "x" }, { ...ok, entries: [entry({ treeHash: "short" })] }, { ...ok, entries: [entry({ status: "maybe" as never })] }, { ...ok, entries: [entry({ kind: "x" as never })] }]) {
      expect(parseReviewList(bad).ok, JSON.stringify(bad)).toBe(false);
    }
  });
});

describe("reading the review list", () => {
  const list = (entries: ReviewEntry[]) => ({ version: 1, entries, signature: "0xabcd" });
  const status = (input: { body?: unknown; httpStatus?: number; verify?: (i: never) => Promise<boolean>; cfg?: ReviewConfig; fetchImpl?: typeof fetch }) =>
    loadReviewStatus({ treeHash: hash("a"), config: input.cfg ?? config, fetchImpl: input.fetchImpl ?? asFetch(input.body, input.httpStatus), verify: (input.verify ?? yes) as never });

  it("is unknown, never reviewed, when no list is set, the list cannot be reached or read, or its signature does not check out", async () => {
    expect((await status({ cfg: { ...config, listUrl: null } })).status).toBe("unknown");
    expect((await status({ cfg: { ...config, signer: null } })).status).toBe("unknown");
    expect((await status({ fetchImpl: (async () => Promise.reject(new Error("offline"))) as unknown as typeof fetch })).status).toBe("unknown");
    expect((await status({ body: {}, httpStatus: 500 })).status).toBe("unknown");
    expect((await status({ body: { nonsense: true } })).status).toBe("unknown");
    expect((await status({ body: list([entry()]), verify: no })).status).toBe("unknown");
    expect((await status({ body: list([entry()]), verify: async () => Promise.reject(new Error("rpc down")) })).status).toBe("unknown");
  });

  it("says what the signed list says", async () => {
    expect((await status({ body: list([entry()]) })).status).toBe("reviewed");
    expect((await status({ body: list([]) })).status).toBe("unreviewed");
    expect((await status({ body: list([entry(), entry({ status: "revoked", reason: "a drain" })]) })).status).toBe("revoked");
  });

  it("checks a real signature over exactly these entries: a wallet's signature is checked without the network, and a changed entry breaks it", async () => {
    const signer = privateKeyToAccount(generatePrivateKey());
    const entries = [entry()];
    const signature = await signer.signMessage({ message: reviewMessage(entries) });
    const cfg = { ...config, signer: signer.address };
    const verified = (body: unknown) => loadReviewStatus({ treeHash: hash("a"), config: cfg, fetchImpl: asFetch(body), verify: verifyWithViem });
    expect((await verified({ version: 1, entries, signature })).status).toBe("reviewed");
    // the same signature over a list with a revocation removed, or a review added, or another signer's: unknown
    expect((await verified({ version: 1, entries: [entry({ status: "revoked" })], signature })).status).toBe("unknown");
    expect((await verified({ version: 1, entries: [entry(), entry({ treeHash: hash("c") })], signature })).status).toBe("unknown");
    const stranger = privateKeyToAccount(generatePrivateKey());
    expect((await verified({ version: 1, entries, signature: await stranger.signMessage({ message: reviewMessage(entries) }) })).status).toBe("unknown");
  });
});
