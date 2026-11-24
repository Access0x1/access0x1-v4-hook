// WORLD ID, THE BADGE CLAIM (WORLD-PLAN G-J3): the Verify panel on the verified humans page. The claim call the host site answers with is
// checked here before any wallet sees it (extend/calls.ts assertClaimCall): the record's badges, the wallet that asked, the verified-human
// type, no value, no bytes after the arguments, a named issuer. What the panel sends (lens.ts, the one network file), how each refusal from
// the site reads, the content policy that lets World's widget reach its bridge, and the panel as the server draws it. No network.

import { encodeFunctionData, getAddress, keccak256, toFunctionSelector, toHex, type Address, type Hex } from "viem";
import { describe, expect, it } from "vitest";
import { assertClaimCall, CREDENTIAL_ABI, HUMAN_CRED_TYPE, NotOurCall, verifyOpen } from "../calls";
import { CONTENT_POLICY, WORLD_BRIDGE, contentPolicy } from "../components/site";
import {
  ONE_WALLET_REJECTED,
  ONE_WALLET_WORDS,
  TEST_WALLET_WORDS,
  VERIFY_FALLBACK,
  VERIFY_WORDS,
  VOUCHER_MARGIN_SECONDS,
  WorldVerify,
  claimEnd,
  drawProofVoucher,
  startDrawVerify,
  verifyProblem,
  voucherFits,
  voucherProblem,
  voucherTerms,
} from "../components/world-verify";
import { HUMAN_REQUEST_PATH, HUMAN_VOUCHER_PATH, checkHumanOf, humanRequest, humanVoucher, nonceUsedOf } from "../lens";
import { sendClaim, sendDrawClaim } from "../wallet";
import { draw, readOurs, stripComments } from "./helpers";
import { a, BADGES, drawRecord, HUMAN, OTHER, partRRecord } from "./partr-fixture";

const REC = partRRecord();
const ME = a(0xe1);
const ISSUER: Address = getAddress("0x39a5774e0d3f4c9c0b941bb0c1bdb0e11adafd4a"); // access0x1.com ISSUER_ADDRESS
const SIG: Hex = `0x${"ab".repeat(65)}`;

const claimData = (o: Partial<{ issuer: Address; subject: Address; credType: Hex; level: number; expiresAt: bigint; nonce: bigint; deadline: bigint; signature: Hex }> = {}): Hex =>
  encodeFunctionData({
    abi: CREDENTIAL_ABI,
    functionName: "claim",
    args: [o.issuer ?? ISSUER, o.subject ?? ME, o.credType ?? HUMAN_CRED_TYPE, o.level ?? 1, o.expiresAt ?? 0n, o.nonce ?? 7n, o.deadline ?? 1_900_000_000n, o.signature ?? SIG],
  });
const GOOD = { to: BADGES as string, data: claimData() };

describe("the claim call is pinned to the contract it calls", () => {
  it("CredentialSbt.claim's selector is 0x851eb79d (Access0x1 repo out/CredentialSbt.sol/CredentialSbt.json methodIdentifiers)", () => {
    expect(toFunctionSelector(CREDENTIAL_ABI[0])).toBe("0x851eb79d");
  });
  it("the verified-human type is keccak256(\"access0x1.human\"), the type access0x1.com signs and HumanCheck counts", () => {
    expect(HUMAN_CRED_TYPE).toBe(keccak256(toHex("access0x1.human")));
    expect(HUMAN_CRED_TYPE).toBe("0xf14e0ad56050d29f32ab35aaef3f06744232c08a4a847df108f1df78f58fb8b6"); // cast keccak "access0x1.human"
  });
});

describe("verification is open only where the record names real badges and the check", () => {
  it("both named and not a test list: open; any one missing, or the hand-kept TEST list: closed", () => {
    expect(verifyOpen(REC)).toBe(true);
    expect(verifyOpen(partRRecord({ badgesTest: true }))).toBe(false);
    expect(verifyOpen(partRRecord({ badges: null }))).toBe(false);
    expect(verifyOpen(partRRecord({ humanCheck: null }))).toBe(false);
  });
});

describe("assertClaimCall lets through exactly one call", () => {
  it("the good claim: the issuer and nonce come back", () => {
    expect(assertClaimCall(REC, GOOD, ME)).toEqual({ issuer: ISSUER, nonce: 7n });
    expect(assertClaimCall(REC, { ...GOOD, to: BADGES.toLowerCase(), value: 0n }, ME).nonce).toBe(7n);
  });
  it("refuses every way the server's answer could be other than that", () => {
    const refused = (call: { to: string; data: Hex; value?: bigint }, from: Address = ME, rec = REC) => () => assertClaimCall(rec, call, from);
    expect(refused({ ...GOOD, to: HUMAN })).toThrow(/badges in the record/);
    expect(refused({ ...GOOD, to: OTHER })).toThrow(NotOurCall);
    expect(refused({ ...GOOD, value: 1n })).toThrow(/no value/);
    expect(refused(GOOD, OTHER)).toThrow(/another wallet/);
    expect(refused({ ...GOOD, data: claimData({ subject: OTHER }) })).toThrow(/another wallet/);
    expect(refused({ ...GOOD, data: claimData({ credType: keccak256(toHex("allfans.creator")) }) })).toThrow(/verified-human badge/);
    expect(refused({ ...GOOD, data: claimData({ issuer: "0x0000000000000000000000000000000000000000" }) })).toThrow(/names its issuer/);
    expect(refused({ ...GOOD, data: `${GOOD.data}00` as Hex })).toThrow(NotOurCall);
    expect(refused({ ...GOOD, data: `${GOOD.data}${"00".repeat(32)}` as Hex })).toThrow(/bytes the call does not allow/);
    expect(refused({ ...GOOD, data: "0xa9059cbb" })).toThrow(/not a badge claim/);
    expect(refused(GOOD, ME, partRRecord({ badgesTest: true }))).toThrow(/not open/);
    expect(refused(GOOD, ME, partRRecord({ humanCheck: null }))).toThrow(/not open/);
  });
});

describe("sendClaim checks the call and the network before the wallet is asked", () => {
  const wallet = (chainId: number) => {
    const asked: { method: string; params?: unknown }[] = [];
    return {
      asked,
      provider: {
        async request(r: { method: string; params?: unknown }) {
          asked.push(r);
          if (r.method === "eth_chainId") return toHex(chainId);
          if (r.method === "eth_sendTransaction") return `0x${"11".repeat(32)}`;
          throw new Error(`unexpected ${r.method}`);
        },
      },
    };
  };
  it("sends the checked call from this wallet with value 0 and nothing else", async () => {
    const w = wallet(1301);
    expect(await sendClaim(w.provider as never, REC, ME, GOOD)).toBe(`0x${"11".repeat(32)}`);
    const sends = w.asked.filter((r) => r.method === "eth_sendTransaction");
    expect(sends).toEqual([{ method: "eth_sendTransaction", params: [{ from: ME, to: BADGES, data: GOOD.data, value: "0x0" }] }]);
  });
  it("a bad call never reaches the wallet; the wrong network sends nothing", async () => {
    const bad = wallet(1301);
    await expect(sendClaim(bad.provider as never, REC, ME, { ...GOOD, to: OTHER })).rejects.toThrow(NotOurCall);
    expect(bad.asked).toEqual([]);
    const wrong = wallet(1);
    await expect(sendClaim(wrong.provider as never, REC, ME, GOOD)).rejects.toThrow(/Switch it to Unichain Sepolia/);
    expect(wrong.asked.some((r) => r.method === "eth_sendTransaction")).toBe(false);
  });
});

describe("the panel talks to the host site's own two routes", () => {
  const recorder = (reply: Response) => {
    const seen: { url: string; init: RequestInit }[] = [];
    return { seen, f: async (url: string, init: RequestInit) => (seen.push({ url, init }), reply) };
  };
  it("the request names the wallet; the voucher carries the wallet and World's proof; both POST JSON, same origin, no cookies, no cache", async () => {
    expect(HUMAN_REQUEST_PATH).toBe("/api/hook/human/request");
    expect(HUMAN_VOUCHER_PATH).toBe("/api/hook/human/voucher");
    const r1 = recorder(new Response(JSON.stringify({ ok: true }), { status: 200 }));
    expect(await humanRequest(ME, r1.f)).toEqual({ status: 200, body: { ok: true } });
    expect(r1.seen[0].url).toBe(HUMAN_REQUEST_PATH);
    expect(r1.seen[0].init).toMatchObject({ method: "POST", credentials: "omit", cache: "no-store" });
    expect(JSON.parse(String(r1.seen[0].init.body))).toEqual({ wallet: ME });
    const proof = { protocol_version: "4.0", responses: [{ identifier: "proof_of_human" }] };
    const r2 = recorder(new Response("<html>502</html>", { status: 502 }));
    expect(await humanVoucher(ME, proof, r2.f)).toEqual({ status: 502, body: null });
    expect(r2.seen[0].url).toBe(HUMAN_VOUCHER_PATH);
    expect(JSON.parse(String(r2.seen[0].init.body))).toEqual({ wallet: ME, proof });
  });
  it("the check is read for this wallet at the block asked", async () => {
    const calls: unknown[] = [];
    const reader = { readContract: async (q: unknown) => (calls.push(q), true) } as never;
    const r = await checkHumanOf(HUMAN, ME, 123n, reader);
    expect(r.value).toBe(true);
    expect(calls).toEqual([expect.objectContaining({ address: HUMAN, functionName: "isHuman", args: [ME], blockNumber: 123n })]);
  });
});

describe("each refusal from the site reads in words", () => {
  it("every reason the site's routes answer has its own words; a 404 from a copy elsewhere is 'not open'; anything else the fallback", () => {
    for (const reason of ["off", "bad-wallet", "signing-not-set", "taken", "wrong-credential", "wrong-signal", "wrong-action", "bad-action", "bad-proof", "bad-nullifier", "rejected", "unreachable", "slow-down", "cross-site", "too-large", "bad-chain"])
      expect(verifyProblem(400, { ok: false, reason })).toBe(VERIFY_WORDS[reason]);
    expect(verifyProblem(409, { ok: false, reason: "taken" })).toMatch(/One person, one badge/);
    // "taken" says the World ID is counted for another wallet (that badge may be the test network's), never that it holds a badge here
    expect(VERIFY_WORDS.taken).toBe("This World ID is already counted for another wallet. One person, one badge.");
    // a network the site does not sign for is said as that: trying again cannot help
    expect(verifyProblem(400, { ok: false, reason: "bad-chain" })).toBe("This site does not verify for this network, so trying again will not help.");
    expect(verifyProblem(404, null)).toBe(VERIFY_WORDS.off);
    expect(verifyProblem(500, null)).toBe(VERIFY_FALLBACK);
    expect(verifyProblem(400, { reason: "something-new" })).toBe(VERIFY_FALLBACK);
    expect(verifyProblem(400, { reason: "toString" })).toBe(VERIFY_FALLBACK);
  });
});

describe("the content policy lets World's widget reach its bridge, and nothing more of World's", () => {
  it("connect-src names https://bridge.worldcoin.org; no other world origin anywhere in the policy", () => {
    expect(WORLD_BRIDGE).toBe("https://bridge.worldcoin.org");
    for (const p of [CONTENT_POLICY, contentPolicy("production")]) {
      const connect = p.split("; ").find((d) => d.startsWith("connect-src "))!;
      expect(connect.split(" ")).toContain(WORLD_BRIDGE);
      expect(p.match(/world[a-z-]*\.(org|com)/g)).toEqual(["worldcoin.org"]);
    }
  });
});

describe("the panel as the server draws it", () => {
  it("no wallet: one button that connects; says what World answers and who pays; no proof, voucher or transaction yet", () => {
    const html = draw(WorldVerify, { rec: REC, account: null, connect: () => {} });
    expect(html).toContain('data-world-verify="true"');
    expect(html).toContain("Connect your wallet to verify");
    expect(html).toContain("World answers yes or no");
    expect(html).toContain("pays its network fee");
    expect(html.match(/<button\b/g)?.length).toBe(1);
    expect(html).not.toContain("Claim my badge");
    expect(html).not.toContain('role="alert"');
  });
  it("a wallet: the one button verifies with World ID", () => {
    const html = draw(WorldVerify, { rec: REC, account: ME, connect: () => {} });
    expect(html).toContain("Verify with World ID");
    expect(html.match(/<button\b/g)?.length).toBe(1);
  });
  it("the test network's panel says plainly, before its button, that the wallet verified here is this World ID's one wallet for Ethereum's real-ETH draw", () => {
    expect(TEST_WALLET_WORDS).toBe(
      "The wallet you verify here is the one wallet this World ID can use for the daily draw on Ethereum, which uses real ETH: verify with the wallet you mean to keep.",
    );
    for (const account of [null, ME]) {
      const html = draw(WorldVerify, { rec: REC, account, connect: () => {} });
      expect(html).toContain("the one wallet this World ID can use for the daily draw on Ethereum, which uses real ETH");
      expect(html.indexOf("the one wallet this World ID")).toBeLessThan(html.indexOf("<button"));
    }
    expect(draw(WorldVerify, { rec: drawRecord(), account: ME, connect: () => {} })).not.toContain("the one wallet this World ID can use");
  });
});

// ---- the human step for the daily draw on Ethereum (plan 08 R4 G-D4): the same two routes, chainId 1, the voucher asked FIRST with no proof ----

describe("the draw's human step on Ethereum", () => {
  const ETH = drawRecord();
  type Seen = { url: string; body: unknown };
  /** The site, answering each route in turn from the list given, keeping what was asked. */
  const site = (answers: { status: number; body: unknown }[]) => {
    const seen: Seen[] = [];
    const f = async (url: string, init: RequestInit) => {
      seen.push({ url, body: JSON.parse(String(init.body)) });
      const next = answers.shift();
      if (!next) throw new Error("asked more than the test answers");
      return new Response(JSON.stringify(next.body), { status: next.status });
    };
    return { seen, f };
  };
  const voucherBody = (o: Record<string, unknown> = {}) => ({ ok: true, again: true, chainId: 1, badges: BADGES, humanCheck: HUMAN, step: { to: BADGES, data: claimData() }, ...o });
  const requestBody = (o: Record<string, unknown> = {}) => ({ ok: true, app_id: "app_x", action: "human", signal: ME.toLowerCase(), rp_context: {}, chainId: 1, ...o });

  it("the two routes carry chainId 1 for Ethereum, and the voucher with no proof carries no proof at all; the 1301 path still sends none", async () => {
    const r = site([{ status: 200, body: {} }, { status: 200, body: {} }, { status: 200, body: {} }, { status: 200, body: {} }]);
    await humanRequest(ME, r.f, 1);
    await humanVoucher(ME, undefined, r.f, 1);
    await humanVoucher(ME, { p: 1 }, r.f, 1);
    await humanRequest(ME, r.f);
    expect(r.seen).toEqual([
      { url: HUMAN_REQUEST_PATH, body: { wallet: ME, chainId: 1 } },
      { url: HUMAN_VOUCHER_PATH, body: { wallet: ME, chainId: 1 } },
      { url: HUMAN_VOUCHER_PATH, body: { wallet: ME, proof: { p: 1 }, chainId: 1 } },
      { url: HUMAN_REQUEST_PATH, body: { wallet: ME } },
    ]);
  });

  it("a wallet World already counted: ONE ask, the voucher with no proof, and straight to the claim (no request, no World widget)", async () => {
    const r = site([{ status: 200, body: voucherBody() }]);
    const got = await startDrawVerify(ME, ETH, r.f);
    expect(got.kind).toBe("voucher");
    expect(r.seen).toEqual([{ url: HUMAN_VOUCHER_PATH, body: { wallet: ME, chainId: 1 } }]);
  });

  it("a wallet not counted yet: the voucher answers bad-proof, then the request for chainId 1 opens World", async () => {
    const r = site([
      { status: 400, body: { ok: false, reason: "bad-proof" } },
      { status: 200, body: requestBody() },
    ]);
    const got = await startDrawVerify(ME, ETH, r.f);
    expect(got.kind).toBe("world");
    expect(r.seen).toEqual([
      { url: HUMAN_VOUCHER_PATH, body: { wallet: ME, chainId: 1 } },
      { url: HUMAN_REQUEST_PATH, body: { wallet: ME, chainId: 1 } },
    ]);
  });

  it("any other refusal of the first ask is said in words and opens nothing", async () => {
    for (const reason of ["off", "taken", "slow-down"]) {
      const r = site([{ status: reason === "taken" ? 409 : 400, body: { ok: false, reason } }]);
      expect(await startDrawVerify(ME, ETH, r.f)).toEqual({ kind: "problem", words: VERIFY_WORDS[reason] });
      expect(r.seen.length).toBe(1);
    }
  });

  it("an answer for another network or other badges is never used: no claim, no World", async () => {
    for (const body of [voucherBody({ chainId: 1301 }), voucherBody({ badges: OTHER }), voucherBody({ badges: undefined }), voucherBody({ chainId: undefined })]) {
      const r = site([{ status: 200, body }]);
      const got = await startDrawVerify(ME, ETH, r.f);
      expect(got.kind, JSON.stringify(body)).toBe("problem");
    }
    const r = site([
      { status: 400, body: { ok: false, reason: "bad-proof" } },
      { status: 200, body: requestBody({ chainId: 1301 }) },
    ]);
    expect((await startDrawVerify(ME, ETH, r.f)).kind).toBe("problem");
  });

  it("World's proof goes back with chainId 1, and its voucher is held to chain 1 and the record's badges too", async () => {
    const ok = site([{ status: 200, body: voucherBody({ again: false }) }]);
    expect((await drawProofVoucher(ME, { p: 1 }, ETH, ok.f)).again).toBe(false);
    expect(ok.seen).toEqual([{ url: HUMAN_VOUCHER_PATH, body: { wallet: ME, proof: { p: 1 }, chainId: 1 } }]);
    await expect(drawProofVoucher(ME, { p: 1 }, ETH, site([{ status: 200, body: voucherBody({ badges: OTHER }) }]).f)).rejects.toThrow(/Ethereum/);
    await expect(drawProofVoucher(ME, { p: 1 }, ETH, site([{ status: 409, body: { ok: false, reason: "taken" } }]).f)).rejects.toThrow(/One person, one badge/);
  });

  it("voucherFits: chain 1 and exactly the record's badges, in any letter case; nothing else", () => {
    expect(voucherFits(voucherBody(), ETH)).toBe(true);
    expect(voucherFits(voucherBody({ badges: BADGES.toLowerCase() }), ETH)).toBe(true);
    expect(voucherFits(voucherBody({ chainId: 1301 }), ETH)).toBe(false);
    expect(voucherFits(voucherBody({ badges: OTHER }), ETH)).toBe(false);
    expect(voucherFits(voucherBody({ badges: "nope" }), ETH)).toBe(false);
    expect(voucherFits(voucherBody({ ok: false }), ETH)).toBe(false);
    expect(voucherFits(null, ETH)).toBe(false);
    expect(voucherFits(voucherBody(), drawRecord({ badges: null, humanCheck: null }))).toBe(false);
  });

  it("the claim goes to Ethereum's badges, with the wallet asked to switch to Ethereum first", async () => {
    const asked: { method: string; params?: unknown }[] = [];
    let chain = 1301;
    const provider = {
      async request(r: { method: string; params?: unknown[] }) {
        asked.push(r);
        if (r.method === "eth_chainId") return toHex(chain);
        if (r.method === "wallet_switchEthereumChain") return void (chain = 1);
        if (r.method === "eth_sendTransaction") return `0x${"22".repeat(32)}`;
        throw new Error(`unexpected ${r.method}`);
      },
    };
    expect(await sendDrawClaim(provider as never, ETH, ME, GOOD)).toBe(`0x${"22".repeat(32)}`);
    expect(asked.map((r) => r.method)).toEqual(["eth_chainId", "wallet_switchEthereumChain", "eth_chainId", "eth_sendTransaction"]);
    expect(asked.at(-1)).toEqual({ method: "eth_sendTransaction", params: [{ from: ME, to: BADGES, data: GOOD.data, value: "0x0", chainId: "0x1" }] });
    asked.length = 0;
    await expect(sendDrawClaim(provider as never, ETH, ME, { ...GOOD, to: OTHER })).rejects.toThrow(/badges in the record/);
    await expect(sendDrawClaim(provider as never, drawRecord({ badges: null, humanCheck: null }), ME, GOOD)).rejects.toThrow(/not open on Ethereum/);
    expect(asked).toEqual([]);
  });

  it("the panel for the draw says one World ID counts for one wallet before its one button; the gas is said once, by the page above it", () => {
    expect(ONE_WALLET_WORDS).toMatch(/One World ID counts for one wallet/);
    const html = draw(WorldVerify, { rec: ETH, account: ME, connect: () => {} });
    expect(html).toContain("One World ID counts for one wallet");
    expect(html.indexOf("One World ID counts for one wallet")).toBeLessThan(html.indexOf("<button"));
    expect(html).not.toContain("212000");
    expect(html).toContain("Verify with World ID");
    expect(html.match(/<button\b/g)?.length).toBe(1);
    // the 1301 panel keeps its words: the draw's are not shown there
    expect(draw(WorldVerify, { rec: REC, account: ME, connect: () => {} })).not.toContain("One World ID counts for one wallet");
  });

  it("a draw record with no badges yet opens nothing", () => {
    const html = draw(WorldVerify, { rec: drawRecord({ badges: null, humanCheck: null }), account: ME, connect: () => {} });
    expect(html).toContain("not open on Ethereum yet");
    expect(html).not.toContain("<button");
  });
});

// ---- the review of G-D4 (2026-11-24): the draw path pinned to Ethereum, a dead voucher never sent, the one-wallet rule said ----

describe("the panel's reads, receipts and links follow the record's network", () => {
  const src = stripComments(readOurs("components/world-verify.tsx"));
  const count = (re: RegExp) => (src.match(re) ?? []).length;

  it("the draw's reader is Ethereum's own client and its link Etherscan; the pot's are Unichain Sepolia's", () => {
    expect(src).toMatch(/const reader = onDraw \? drawClient\(\) : lensClient\(\);/);
    expect(src).toMatch(/const explorer = onDraw \? DRAW_NETWORK\.explorer : NETWORK\.explorer;/);
    expect(src).toMatch(/const explorerName = onDraw \? "Etherscan" : "the explorer";/);
    expect(src).toMatch(/href=\{`\$\{explorer\}\/tx\/\$\{tx\}`\}/);
    expect(src).not.toMatch(/NETWORK\.explorer\}\/tx/);
  });

  it("every head, check, receipt and voucher read goes through that reader, never through a default client", () => {
    for (const [all, through] of [
      // the panel's own reads take `reader`; voucherProblem's take `c`, which the panel passes as `reader` (pinned below)
      [/\bhead\(/g, /\bhead\((reader|c)\)/g],
      [/\bnonceUsedOf\(/g, /\bnonceUsedOf\([^;]*, c\)/g],
      [/\bcheckHumanOf\(/g, /\bcheckHumanOf\(check, account as Address, [^;]*, reader\)/g],
      [/\breceiptOf\(/g, /\breceiptOf\(hash, reader\)/g],
      [/\bvoucherProblem\(voucher,/g, /\bvoucherProblem\(voucher, rec, reader\)/g],
    ] as const) {
      expect(count(all), all.source).toBeGreaterThan(0);
      expect(count(through), through.source).toBe(count(all));
    }
  });
});

describe("a voucher is sent only while it can still be claimed", () => {
  const ETH = drawRecord();
  const NOW = 1_800_000_000n;
  const voucher = (o: Parameters<typeof claimData>[0] = {}) => ({ ok: true as const, again: true, chainId: 1, badges: BADGES, step: { to: BADGES, data: claimData(o) } });
  const chain = (used: boolean | "fails" = false) => {
    const seen: unknown[] = [];
    const c = {
      getBlock: async () => ({ number: 50n, timestamp: NOW }),
      readContract: async (q: unknown) => {
        seen.push(q);
        if (used === "fails") throw new Error("fetch failed");
        return used;
      },
    };
    return { seen, c: c as never };
  };

  it("the voucher's issuer, nonce and deadline are read from the claim itself", () => {
    expect(voucherTerms({ to: BADGES, data: claimData({ nonce: 9n, deadline: 123n }) })).toEqual({ issuer: ISSUER, nonce: 9n, deadline: 123n });
    expect(() => voucherTerms({ to: BADGES, data: "0xa9059cbb" })).toThrow(/not a badge claim/);
  });

  it("a deadline at or within 120 seconds of the chain's time is too late: a new voucher is asked for, nothing is sent; one later is sent", async () => {
    expect(VOUCHER_MARGIN_SECONDS).toBe(120n);
    for (const deadline of [NOW - 1n, NOW, NOW + 119n, NOW + 120n]) {
      expect(await voucherProblem(voucher({ deadline }), ETH, chain().c), String(deadline)).toMatch(/runs out[\s\S]*ask for a new one/);
    }
    expect(await voucherProblem(voucher({ deadline: NOW + 121n }), ETH, chain().c)).toBeNull();
  });

  it("on Ethereum the badges' isNonceUsed(issuer, nonce) is read first: a used voucher is said plainly and never sent; an unread one is not sent either", async () => {
    const used = chain(true);
    expect(await voucherProblem(voucher({ deadline: NOW + 3600n, nonce: 7n }), ETH, used.c)).toMatch(/^This person's badge voucher was already used on Ethereum/);
    expect(used.seen).toEqual([expect.objectContaining({ address: BADGES, functionName: "isNonceUsed", args: [ISSUER, 7n], blockNumber: 50n })]);
    expect(await voucherProblem(voucher({ deadline: NOW + 3600n }), ETH, chain(false).c)).toBeNull();
    expect(await voucherProblem(voucher({ deadline: NOW + 3600n }), ETH, chain("fails").c)).toMatch(/could not be read/);
  });

  it("the test network's path reads only the deadline: its badges are not asked for a nonce", async () => {
    const t = chain(true);
    expect(await voucherProblem(voucher({ deadline: NOW + 3600n }), REC, t.c)).toBeNull();
    expect(t.seen).toEqual([]);
  });

  it("nonceUsedOf asks CredentialSbt.isNonceUsed(issuer, nonce) at the block given", async () => {
    const t = chain(true);
    expect((await nonceUsedOf(BADGES, ISSUER, 7n, 99n, t.c)).value).toBe(true);
    expect(t.seen).toEqual([expect.objectContaining({ address: BADGES, functionName: "isNonceUsed", args: [ISSUER, 7n], blockNumber: 99n })]);
  });

  it("after a refused claim the voucher is dropped and the panel goes back to Verify: the same voucher is never offered again", () => {
    expect(claimEnd({ status: "reverted", block: 12n })).toEqual({
      step: "idle",
      clearVoucher: true,
      msg: "The chain refused the claim in block 12: nothing moved except the network fee. That voucher is not offered again: press Verify with World ID to ask for a new one.",
    });
    expect(claimEnd({ status: "success", block: 12n })).toEqual({ step: "done", clearVoucher: false, msg: null });
    const src = stripComments(readOurs("components/world-verify.tsx"));
    expect(src).toMatch(/const end = claimEnd\(got\);\s*if \(end\.clearVoucher\) setVoucher\(null\);/);
  });
});

describe("the one-wallet rule, said where it bites", () => {
  const ETH = drawRecord();
  const site = (answers: { status: number; body: unknown }[]) => async () => {
    const next = answers.shift();
    if (!next) throw new Error("asked more than the test answers");
    return new Response(JSON.stringify(next.body), { status: next.status });
  };

  it("World's 'rejected' on the draw path adds: only the wallet this World ID verified can enter; the test network's words stay as they were", async () => {
    expect(ONE_WALLET_REJECTED).toBe("If this World ID already verified another wallet, only that wallet can enter.");
    const both = `${VERIFY_WORDS.rejected} ${ONE_WALLET_REJECTED}`;
    await expect(drawProofVoucher(ME, { p: 1 }, ETH, site([{ status: 400, body: { ok: false, reason: "rejected" } }]))).rejects.toThrow(both);
    expect(await startDrawVerify(ME, ETH, site([{ status: 400, body: { ok: false, reason: "rejected" } }]))).toEqual({ kind: "problem", words: both });
    expect(verifyProblem(400, { ok: false, reason: "rejected" })).toBe(VERIFY_WORDS.rejected);
  });

  it("a 200 that is not ok is the site's refusal in its own words, never 'another network'", async () => {
    expect(await startDrawVerify(ME, ETH, site([{ status: 200, body: { ok: false, reason: "slow-down" } }]))).toEqual({ kind: "problem", words: VERIFY_WORDS["slow-down"] });
    await expect(drawProofVoucher(ME, { p: 1 }, ETH, site([{ status: 200, body: { ok: false, reason: "slow-down" } }]))).rejects.toThrow(VERIFY_WORDS["slow-down"]!);
  });
});
