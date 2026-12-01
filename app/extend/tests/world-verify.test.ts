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
  PANEL_START,
  PanelView,
  TEST_WALLET_WORDS,
  panelActions,
  worldErrorWords,
  type PanelState,
  VERIFY_FALLBACK,
  VERIFY_WORDS,
  VOUCHER_MARGIN_SECONDS,
  WorldVerify,
  CHECKING_WORDS,
  ERRED_WORDS,
  LOST_WORDS,
  ORPHAN_WORDS,
  OTHER_TAB_WORDS,
  UNLOCKED_BEFORE_SEND,
  IN_WALLET_WORDS,
  notSavedWords,
  STOPPED_BEFORE_SEND,
  SWITCH_WORDS,
  WAITED_WORDS,
  potProofVoucher,
  unlockWords,
  walletSaid,
  NO_ANSWER_WORDS,
  UNLOCK_WORDS,
  UNLOCKED_WORDS,
  unlockRefusedWords,
  claimEnd,
  drawProofVoucher,
  startPotVerify,
  startDrawVerify,
  verifyProblem,
  voucherFits,
  voucherProblem,
  voucherTerms,
} from "../components/world-verify";
import { HUMAN_REQUEST_PATH, HUMAN_VOUCHER_PATH, checkHumanOf, humanRequest, humanVoucher, nonceUsedOf } from "../lens";
import { sendClaim, sendDrawClaim } from "../wallet";
import { ASK_UNLOCK_MS, LIVE_MS, entryOf, keyOf, sendLedger, textOf, type Ledger } from "../sends";
import { draw, readOurs, stripComments } from "./helpers";
import { a, BADGES, drawRecord, HUMAN, OTHER, partRRecord } from "./partr-fixture";

// a browser's localStorage, which holds what it is given (twelfth review of G-D4: on Ethereum the panel offers no Verify, and the pages
// send nothing, over a storage that cannot hold the ledger of sends); the ledger reads it lazily, at its first use
const KEPT = new Map<string, string>();
(globalThis as { localStorage?: unknown }).localStorage ??= {
  get length() {
    return KEPT.size;
  },
  key: (i: number) => [...KEPT.keys()][i] ?? null,
  getItem: (k: string) => KEPT.get(k) ?? null,
  setItem: (k: string, x: string) => void KEPT.set(k, x),
  removeItem: (k: string) => void KEPT.delete(k),
};

const REC = partRRecord();
/** A ledger over a storage of its own that holds what it is given (eleventh review of G-D4: on Ethereum the panel claims only over a
 *  storage that holds the ledger; one with no storage refuses, as the page does). */
const memLedger = (now?: () => number) => {
  const box = new Map<string, string>();
  const storage = {
    get length() {
      return box.size;
    },
    key: (i: number) => [...box.keys()][i] ?? null,
    getItem: (k: string) => box.get(k) ?? null,
    setItem: (k: string, x: string) => void box.set(k, x),
    removeItem: (k: string) => void box.delete(k),
  };
  return sendLedger(() => storage, undefined, now);
};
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
    expect(refused(GOOD, ME, partRRecord({ badgesTest: true }))).toThrow(/does not run on/);
    expect(refused(GOOD, ME, partRRecord({ humanCheck: null }))).toThrow(/does not run on/);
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
    // with its record's chainId (the chain pin, tenth review), the network read right before it
    expect(sends).toEqual([{ method: "eth_sendTransaction", params: [{ from: ME, to: BADGES, data: GOOD.data, value: "0x0", chainId: "0x515" }] }]);
    expect(w.asked.map((r) => r.method).slice(-2)).toEqual(["eth_chainId", "eth_sendTransaction"]);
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
    // and says plainly that trying again cannot work, and which wallet can (re-review of G-D4, 2026-11-24)
    expect(VERIFY_WORDS.taken).toBe(
      "This World ID is already counted for another wallet. One person, one badge: trying again with this wallet will not work. Only the wallet this World ID verified first can claim its badge, so connect that wallet.",
    );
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
  it("good outcomes are a status, never an error alert: the badge in, the claim landed, held again, back, unlocked; a refusal is an alert", async () => {
    const { NUMBER_USED_WORDS, REOPENED_WORDS, BACK_WORDS, UNLOCKED_WORDS, PANEL_START: start } = await import("../components/world-verify");
    const act = {} as never;
    const good = [`Your badge is in: the check on Ethereum counts this wallet as a verified human. Nothing more to send.`, NUMBER_USED_WORDS, REOPENED_WORDS, BACK_WORDS, UNLOCKED_WORDS];
    for (const msg of good) {
      const html = draw(PanelView, { rec: REC, account: ME, s: { ...start, msg }, act });
      expect(html, msg).toMatch(/<p role="status"[^>]*>[^<]*/);
      expect(html, msg).not.toContain('role="alert"');
    }
    const bad = draw(PanelView, { rec: REC, account: ME, s: { ...start, msg: "World did not accept that proof." }, act });
    expect(bad).toMatch(/<p role="alert" class="hint" data-kind="error">World did not accept that proof\.<\/p>/);
  });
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
  it("the test network's panel says plainly, before its button, that the wallet verified here is this World ID's one wallet (twenty-fourth review: for Ethereum's real-ETH draw only once the draw can run)", async () => {
    expect(TEST_WALLET_WORDS).toBe(
      "The wallet you verify here is the one wallet this World ID can use for the daily draw on Ethereum, which uses real ETH: verify with the wallet you mean to keep.",
    );
    const { testWalletWords } = (await import("../components/world-verify")) as unknown as { testWalletWords: (d: unknown) => string };
    expect(testWalletWords(drawRecord())).toBe(TEST_WALLET_WORDS);
    for (const account of [null, ME]) {
      const html = draw(WorldVerify, { rec: REC, account, connect: () => {} });
      expect(html).toContain("the one wallet this World ID can use");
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

  it("a request answer that names no network (an older site) is refused in words that never say 'chain undefined', on both paths", async () => {
    const drawn = await startDrawVerify(ME, ETH, site([{ status: 400, body: { ok: false, reason: "bad-proof" } }, { status: 200, body: requestBody({ chainId: undefined }) }]).f);
    const pot = await startPotVerify(ME, partRRecord(), site([{ status: 400, body: { ok: false, reason: "bad-proof" } }, { status: 200, body: requestBody({ chainId: undefined }) }]).f);
    for (const got of [drawn, pot]) {
      expect(got.kind).toBe("problem");
      const words = got.kind === "problem" ? got.words : "";
      expect(words).not.toMatch(/undefined/);
      expect(words).toMatch(/did not say which network it verifies for[^:]*: nothing was asked\./);
    }
    // one that names another network still says which
    const other = await startDrawVerify(ME, ETH, site([{ status: 400, body: { ok: false, reason: "bad-proof" } }, { status: 200, body: requestBody({ chainId: 1301 }) }]).f);
    expect(other).toMatchObject({ kind: "problem", words: expect.stringMatching(/verifies for chain 1301/) });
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

  it("tenth review: an answer whose badges match but whose claim goes to another contract is refused at the answer, like other badges (it could never be sent)", async () => {
    expect(voucherFits(voucherBody({ step: { to: OTHER, data: claimData() } }), ETH)).toBe(false);
    expect(voucherFits(voucherBody({ step: { to: "nope", data: claimData() } }), ETH)).toBe(false);
    expect(voucherFits(voucherBody({ step: { to: BADGES.toLowerCase(), data: claimData() } }), ETH)).toBe(true);
    const r = site([{ status: 200, body: voucherBody({ step: { to: OTHER, data: claimData() } }) }]);
    expect(await startDrawVerify(ME, ETH, r.f)).toEqual({ kind: "problem", words: "The site answered for another network or other badges than Ethereum's record: nothing is claimed." });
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
    // the hash as the wallet returns it, with no lookup after it
    expect(await sendDrawClaim(provider as never, ETH, ME, GOOD)).toBe(`0x${"22".repeat(32)}`);
    expect(asked.map((r) => r.method)).toEqual(["eth_chainId", "wallet_switchEthereumChain", "eth_chainId", "eth_chainId", "eth_sendTransaction"]);
    expect(asked.find((r) => r.method === "eth_sendTransaction")).toEqual({ method: "eth_sendTransaction", params: [{ from: ME, to: BADGES, data: GOOD.data, value: "0x0", chainId: "0x1" }] });
    asked.length = 0;
    await expect(sendDrawClaim(provider as never, ETH, ME, { ...GOOD, to: OTHER })).rejects.toThrow(/badges in the record/);
    await expect(sendDrawClaim(provider as never, drawRecord({ badges: null, humanCheck: null }), ME, GOOD)).rejects.toThrow(/does not run on Ethereum/);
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
    expect(html).toContain("Verification does not run on Ethereum");
    expect(html).not.toMatch(/not open/i);
    expect(html).not.toContain("<button");
  });
});

// ---- the review of G-D4 (2026-11-24): the draw path pinned to Ethereum, a dead voucher never sent, the one-wallet rule said ----

describe("the panel's reads, receipts and links follow the record's network", () => {
  const src = stripComments(readOurs("components/world-verify.tsx"));
  const count = (re: RegExp) => (src.match(re) ?? []).length;

  it("the draw's reader is Ethereum's own client and its link Etherscan; the pot's are its record's network's (second review of the switch: Base's on Base)", () => {
    expect(src).toMatch(/const reader = onDraw \? drawClient\(\) : lensClient\(\);/);
    expect(src).toMatch(/const explorer = onDraw \? DRAW_NETWORK\.explorer : \(networkOfChain\(rec\.chainId\) \?\? NETWORK\)\.explorer;/);
    expect(src).toMatch(/const explorerName = onDraw \? "Etherscan" : "the explorer";/);
    expect(src).toMatch(/href=\{`\$\{explorer\}\/tx\/\$\{s\.tx\}`\}/);
    expect(src).not.toMatch(/NETWORK\.explorer\}\/tx/);
  });

  it("every head, check, receipt and voucher read goes through that reader, never through a default client", () => {
    for (const [all, through] of [
      // the panel's own reads take `reader`; voucherProblem's take `c`, which the panel passes as `reader` (pinned below)
      [/\bhead\(/g, /\bhead\((reader|c)\)/g],
      [/\bnonceUsedOf\(/g, /\bnonceUsedOf\([^;]*, (reader|c)\)/g],
      [/\bcheckHumanOf\(/g, /\bcheckHumanOf\(check, account as Address, [^;]*, (reader|c)\)/g],
      [/\breceiptOf\(/g, /\breceiptOf\(hash, reader\)/g],
      [/\bvoucherProblem\(voucher,/g, /\bvoucherProblem\(voucher, rec, reader, account\)/g],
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
        // the badges answer isNonceUsed; the check (read only for a used number) does not count the wallet
        return (q as { functionName: string }).functionName === "isNonceUsed" ? used : false;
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
      expect((await voucherProblem(voucher({ deadline }), ETH, chain().c, ME))?.words, String(deadline)).toMatch(/runs out[\s\S]*ask for a new one/);
    }
    expect(await voucherProblem(voucher({ deadline: NOW + 121n }), ETH, chain().c, ME)).toBeNull();
  });

  it("on Ethereum the badges' isNonceUsed(issuer, nonce) is read first: a used voucher is said plainly and never sent; an unread one is not sent either", async () => {
    const used = chain(true);
    expect((await voucherProblem(voucher({ deadline: NOW + 3600n, nonce: 7n }), ETH, used.c, ME))?.words).toMatch(/^This person's badge voucher was already used on Ethereum/);
    expect(used.seen[0]).toEqual(expect.objectContaining({ address: BADGES, functionName: "isNonceUsed", args: [ISSUER, 7n], blockNumber: 50n }));
    expect(await voucherProblem(voucher({ deadline: NOW + 3600n }), ETH, chain(false).c, ME)).toBeNull();
    expect((await voucherProblem(voucher({ deadline: NOW + 3600n }), ETH, chain("fails").c, ME))?.words).toMatch(/could not be read/);
  });

  it("the test network's path reads only the deadline: its badges are not asked for a nonce", async () => {
    const t = chain(true);
    expect(await voucherProblem(voucher({ deadline: NOW + 3600n }), REC, t.c, ME)).toBeNull();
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
    expect(ONE_WALLET_REJECTED).toBe(
      "If this World ID already verified another wallet, only that wallet can enter: trying again with this wallet will not work, so connect that wallet.",
    );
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

// ---- the re-review of G-D4 (2026-11-24): the panel's own flows, driven as the page drives them, with a made-up site, chain and wallet ----

/** A panel store as the component keeps it, and the panel's actions on it. */
function panel(rec: Parameters<typeof panelActions>[1]["rec"], o: { account?: string | null; f?: Parameters<typeof panelActions>[1]["f"]; reader?: unknown; wallet?: unknown; start?: Partial<PanelState> } = {}) {
  let state: PanelState = { ...PANEL_START, ...o.start };
  const store = { get: () => state, set: (p: Partial<PanelState>) => void (state = { ...state, ...p }) };
  let done = 0;
  const act = panelActions(store, {
    rec,
    account: o.account === undefined ? ME : o.account,
    reader: (o.reader ?? {}) as never,
    connect: () => {},
    onDone: () => void done++,
    f: o.f,
    wallet: () => (o.wallet ?? { request: async () => Promise.reject(new Error("no wallet in this test")) }) as never,
    wait: async () => {},
    claims: memLedger(),
  });
  return { act, get: () => state, done: () => done, html: () => draw(PanelView, { rec, account: o.account === undefined ? ME : o.account, s: state, act }) };
}

/** IDKit 4.6.0 (dist/index.js startHostVerify): handleVerify's error is caught and dropped, then onError gets "failed_by_host_app". */
async function idkitRuns(act: ReturnType<typeof panelActions>, proof: unknown) {
  let failed = false;
  await Promise.resolve(act.handleVerify(proof as never)).catch(() => void (failed = true));
  if (failed) act.onWorldError("failed_by_host_app");
  else act.onWorldSuccess();
}

const siteSays = (answers: { status: number; body: unknown }[]) => {
  const seen: { url: string; body: unknown }[] = [];
  const f = async (url: string, init: RequestInit) => {
    seen.push({ url, body: JSON.parse(String(init.body)) });
    const next = answers.shift();
    if (!next) throw new Error("asked more than the test answers");
    return new Response(JSON.stringify(next.body), { status: next.status });
  };
  return { seen, f };
};

/** A wallet that records what it was asked and sends anything. */
const walletOf = () => {
  const asked: string[] = [];
  return {
    asked,
    provider: {
      async request(r: { method: string }) {
        asked.push(r.method);
        if (r.method === "eth_chainId") return "0x1";
        if (r.method === "eth_accounts") return [ME];
        if (r.method === "eth_sendTransaction") return `0x${"55".repeat(32)}`;
        throw new Error(`unexpected ${r.method}`);
      },
    },
  };
};

/** Ethereum as the panel reads it: the head, the badges' isNonceUsed, the check's isHuman, and a receipt (or none). */
const chainOf = (o: { now?: bigint; used?: boolean; human?: boolean | (() => boolean); receipt?: () => "none" | "success" | "reverted"; head?: "fails" }) => {
  const reads: string[] = [];
  return {
    reads,
    c: {
      async getBlock() {
        reads.push("head");
        if (o.head === "fails") throw new Error("HTTP request failed. URL: https://ethereum-rpc.publicnode.com Request body: {...}");
        return { number: 50n, timestamp: o.now ?? 1_800_000_000n };
      },
      async readContract(q: { functionName: string }) {
        reads.push(q.functionName);
        if (q.functionName === "isNonceUsed") return o.used ?? false;
        if (q.functionName === "isHuman") return typeof o.human === "function" ? o.human() : (o.human ?? false);
        throw new Error(`not read here: ${q.functionName}`);
      },
      async getTransactionReceipt() {
        reads.push("receipt");
        const r = o.receipt?.() ?? "none";
        if (r === "none") throw Object.assign(new Error("not found"), { name: "TransactionReceiptNotFoundError" });
        return { status: r, blockNumber: 60n };
      },
      // the wallet's nonce is never a reason: recorded so a test can say it is never read
      async getTransactionCount() {
        reads.push("nonce");
        return 100;
      },
    },
  };
};

describe("the panel shows the site's refusal of World's proof, which IDKit drops", () => {
  const ETH = drawRecord();
  const WORLD_REQ = { ok: true, app_id: "app_x", action: "human", signal: ME.toLowerCase(), rp_context: {}, chainId: 1 };

  for (const [name, refusal, want] of [
    ["taken (409): one person, one badge; trying again will not work; only the first wallet can", { status: 409, body: { ok: false, reason: "taken" } }, VERIFY_WORDS.taken!],
    ["rejected: the one-wallet rule, and that trying again will not work", { status: 400, body: { ok: false, reason: "rejected" } }, `${VERIFY_WORDS.rejected} ${ONE_WALLET_REJECTED}`],
    ["unreachable (503): World could not be reached", { status: 503, body: { ok: false, reason: "unreachable" } }, VERIFY_WORDS.unreachable!],
  ] as const) {
    it(`draw path, ${name}: the panel says the site's words, and onError does not overwrite them`, async () => {
      const site = siteSays([{ status: 400, body: { ok: false, reason: "bad-proof" } }, { status: 200, body: WORLD_REQ }, refusal]);
      const p = panel(ETH, { f: site.f });
      await p.act.begin();
      expect(p.get()).toMatchObject({ step: "world", open: true });
      await idkitRuns(p.act, { p: 1 });
      expect(p.get().msg).toBe(want);
      expect(p.get()).toMatchObject({ step: "idle", open: false, voucher: null });
      const html = p.html();
      expect(html).toContain(want.replace(/'/g, "&#x27;"));
      expect(html).not.toContain("You can try again");
    });
  }

  it("taken and the one-wallet case say plainly that trying again will not work, and which wallet can", () => {
    for (const w of [VERIFY_WORDS.taken!, ONE_WALLET_REJECTED]) {
      expect(w).toContain("trying again with this wallet will not work");
      expect(w).toMatch(/only (the|that) wallet/i);
    }
  });

  it("a World error the site did not cause keeps World's own reading: closed, replayed, or not finished", () => {
    expect(worldErrorWords("user_rejected", null)).toMatch(/^You closed World's check before it finished/);
    expect(worldErrorWords("nullifier_replayed", null)).toMatch(/trying again with this wallet will not work/);
    expect(worldErrorWords("connection_failed", null)).toBe("The check did not finish. You can try again.");
    expect(worldErrorWords("failed_by_host_app", "the site's words")).toBe("the site's words");
  });

  it("the component hands IDKit exactly these actions", () => {
    const src = stripComments(readOurs("components/world-verify.tsx"));
    expect(src).toMatch(/handleVerify=\{act\.handleVerify\}/);
    expect(src).toMatch(/onError=\{act\.onWorldError\}/);
    expect(src).toMatch(/onSuccess=\{act\.onWorldSuccess\}/);
    expect(src).toMatch(/<PanelView rec=\{rec\} account=\{account\} s=\{store\.get\(\)\} act=\{act\} inPage=\{inPage\} heldByPage=\{heldByPage\} \/>/);
  });
});

describe("the panel consults voucherProblem before any claim is sent", () => {
  const ETH = drawRecord();
  const NOW = 1_800_000_000n;
  const voucher = (o: Parameters<typeof claimData>[0] = {}) => ({ ok: true as const, again: true, chainId: 1, badges: BADGES, step: { to: BADGES, data: claimData(o) } });

  it("a voucher past its deadline, or used with the wallet still not counted: the wallet is never asked, the voucher is dropped", async () => {
    for (const [why, v, chain] of [
      ["deadline", voucher({ deadline: NOW + 10n }), chainOf({ now: NOW })],
      ["used", voucher({ deadline: NOW + 3600n }), chainOf({ now: NOW, used: true, human: false })],
    ] as const) {
      const w = walletOf();
      const p = panel(ETH, { reader: chain.c, wallet: w.provider, start: { voucher: v, step: "claim" } });
      await p.act.claim();
      expect(w.asked, why).toEqual([]);
      expect(p.get(), why).toMatchObject({ voucher: null, step: "idle", tx: null });
      expect(p.get().msg, why).toMatch(why === "deadline" ? /runs out/ : /already used on Ethereum/);
    }
  });

  it("a live voucher is checked first and then sent: the reads come before the wallet", async () => {
    const w = walletOf();
    const chain = chainOf({ now: NOW, used: false, receipt: () => "success", human: true });
    const p = panel(ETH, { reader: chain.c, wallet: w.provider, start: { voucher: voucher({ deadline: NOW + 3600n }), step: "claim" } });
    await p.act.claim();
    expect(chain.reads.slice(0, 2)).toEqual(["head", "isNonceUsed"]);
    expect(w.asked).toContain("eth_sendTransaction");
    expect(p.get().step).toBe("done");
    expect(p.done()).toBe(1);
  });
});

describe("a claim that lands after the two-minute watch, or under a new hash", () => {
  const ETH = drawRecord();
  const NOW = 1_800_000_000n;
  const v = { ok: true as const, again: true, chainId: 1, badges: BADGES, step: { to: BADGES, data: claimData({ deadline: NOW + 3600n }) } };

  it("the voucher reads used: the check is read FIRST, and a counted wallet hears 'your badge is in', with onDone, never 'cannot be renewed'", async () => {
    const w = walletOf();
    const chain = chainOf({ now: NOW, used: true, human: true });
    const p = panel(ETH, { reader: chain.c, wallet: w.provider, start: { voucher: v, step: "claim" } });
    await p.act.claim();
    expect(chain.reads).toEqual(["head", "isNonceUsed", "isHuman"]);
    expect(w.asked).toEqual([]);
    expect(p.get()).toMatchObject({ step: "done", voucher: null });
    expect(p.get().human?.value).toBe(true);
    expect(p.get().msg).toMatch(/^Your badge is in/);
    expect(p.get().msg).not.toMatch(/cannot be renewed|already used/);
    expect(p.done()).toBe(1);
    expect(p.html()).toContain("yes: this wallet counts as a verified human");
  });

  it("not seen after the watch: the hash is kept, Claim is gone, 'Check again' and the neutral 'Unlock: I checked my wallet' are offered", async () => {
    const w = walletOf();
    const chain = chainOf({ now: NOW, used: false });
    const p = panel(ETH, { reader: chain.c, wallet: w.provider, start: { voucher: v, step: "claim" } });
    await p.act.claim();
    expect(p.get()).toMatchObject({ step: "unseen", tx: `0x${"55".repeat(32)}`, voucher: v });
    expect(p.get().msg).toMatch(/not seen yet after two minutes/);
    expect(p.get().msg).not.toMatch(/fail/);
    const html = p.html();
    expect(html).not.toContain("Claim my badge");
    expect(html).toContain("Check again");
    expect(html).toContain("Unlock: I checked my wallet");
    expect(html).not.toMatch(/It failed in my wallet|You said the claim failed/);
    expect(w.asked.filter((m) => m === "eth_sendTransaction")).toHaveLength(1);
  });

  it("Check again re-reads the check and the receipt: counted (a sped-up claim under a new hash) is done; a receipt is settled; nothing yet stays", async () => {
    const hash: Hex = `0x${"55".repeat(32)}`;
    const start = { voucher: v, step: "unseen" as const, tx: hash };
    const counted = panel(ETH, { reader: chainOf({ now: NOW, human: true }).c, start });
    await counted.act.checkAgain();
    expect(counted.get()).toMatchObject({ step: "done", voucher: null });
    expect(counted.done()).toBe(1);
    let human = false;
    const landed = panel(ETH, { reader: chainOf({ now: NOW, human: () => human, receipt: () => ((human = true), "success") }).c, start });
    await landed.act.checkAgain();
    expect(landed.get().step).toBe("done");
    expect(landed.done()).toBe(1);
    const refused = panel(ETH, { reader: chainOf({ now: NOW, human: false, receipt: () => "reverted" }).c, start });
    await refused.act.checkAgain();
    expect(refused.get()).toMatchObject({ step: "idle", voucher: null });
    expect(refused.get().msg).toMatch(/refused the claim in block 60/);
    const still = panel(ETH, { reader: chainOf({ now: NOW, human: false }).c, start });
    await still.act.checkAgain();
    expect(still.get()).toMatchObject({ step: "unseen", tx: hash, voucher: v });
    expect(still.get().msg).toMatch(/still not seen/i);
    expect(still.html()).not.toContain("Claim my badge");
  });

  it("'Unlock: I checked my wallet' reads first (the check, the receipt), then Claim comes back on the person's word, never saying the claim failed", async () => {
    const hash: Hex = `0x${"55".repeat(32)}`;
    const start = { voucher: v, step: "unseen" as const, tx: hash };
    const nothing = panel(ETH, { reader: chainOf({ now: NOW, human: false }).c, start });
    await nothing.act.unlock();
    expect(nothing.get()).toMatchObject({ step: "claim", tx: null, voucher: v });
    expect(nothing.get().msg).toMatch(/^Unlocked on your word that you checked your wallet/);
    expect(nothing.get().msg).not.toMatch(/fail/);
    expect(nothing.html()).toContain("Claim my badge");
    const counted = panel(ETH, { reader: chainOf({ now: NOW, human: true }).c, start });
    await counted.act.unlock();
    expect(counted.get()).toMatchObject({ step: "done", voucher: null });
    expect(counted.done()).toBe(1);
    const landed = panel(ETH, { reader: chainOf({ now: NOW, human: false, receipt: () => "reverted" }).c, start });
    await landed.act.unlock();
    expect(landed.get().msg).toMatch(/refused the claim in block 60/);
    const down = panel(ETH, { reader: chainOf({ now: NOW, head: "fails" }).c, start });
    await down.act.unlock();
    expect(down.get()).toMatchObject({ step: "claim", tx: null });
    expect(down.get().msg).not.toMatch(/fail/);
  });

  it("no receipt, whatever else the wallet sent: the claim stays 'unseen' through any number of Check again presses; the wallet's nonce is never read; a receipt hidden by one lagging read is found by the second", async () => {
    const hash: Hex = `0x${"55".repeat(32)}`;
    const start = { voucher: v, step: "unseen" as const, tx: hash };
    const chain = chainOf({ now: NOW, human: false });
    const p = panel(ETH, { reader: chain.c, start });
    for (let press = 0; press < 10; press++) {
      await p.act.checkAgain();
      expect(p.get(), `press ${press}`).toMatchObject({ step: "unseen", tx: hash, voucher: v });
      expect(p.html()).toContain("Check again");
      expect(p.html()).not.toContain("Claim my badge");
    }
    expect(chain.reads).not.toContain("nonce");
    // each press reads the check, then the receipt twice
    expect(chain.reads.slice(0, 4)).toEqual(["head", "isHuman", "receipt", "receipt"]);
    expect(p.get().msg).not.toMatch(/replaced|sped up or cancelled\)/);
    // one lagging read: the second finds the receipt, a few seconds later
    let reads = 0;
    const ms: number[] = [];
    let q: PanelState = { ...PANEL_START, ...start };
    const lag = panelActions(
      { get: () => q, set: (x) => void (q = { ...q, ...x }) },
      { rec: ETH, account: ME, reader: chainOf({ now: NOW, human: () => reads > 1, receipt: () => (++reads >= 2 ? "success" : "none") }).c as never, connect: () => {}, wait: async (n) => void ms.push(n) },
    );
    await lag.checkAgain();
    expect(q.step).toBe("done");
    expect(ms).toEqual([expect.any(Number)]);
    expect(ms[0]).toBeGreaterThanOrEqual(2000);
  });
});

describe("a failed read or decode before a claim is said in plain words and resets cleanly", () => {
  const ETH = drawRecord();
  it("the head cannot be read: plain words, no library text, the voucher kept and Claim offered again; nothing sent", async () => {
    const w = walletOf();
    const v = { ok: true as const, again: true, chainId: 1, badges: BADGES, step: { to: BADGES, data: claimData() } };
    const p = panel(ETH, { reader: chainOf({ head: "fails" }).c, wallet: w.provider, start: { voucher: v, step: "claim" } });
    await p.act.claim();
    expect(p.get().msg).toBe("Ethereum could not be read just now: nothing was sent. Press Claim again in a moment.");
    expect(p.get()).toMatchObject({ step: "claim", voucher: v });
    expect(w.asked).toEqual([]);
  });
  it("a voucher that is not a badge claim: plain words, the voucher dropped, back to Verify; nothing sent", async () => {
    const w = walletOf();
    const v = { ok: true as const, again: true, chainId: 1, badges: BADGES, step: { to: BADGES, data: "0xa9059cbb" as Hex } };
    const p = panel(ETH, { reader: chainOf({}).c, wallet: w.provider, start: { voucher: v, step: "claim" } });
    await p.act.claim();
    expect(p.get().msg).toBe("The site's answer is not a badge claim: nothing was sent. Press Verify with World ID to ask again.");
    expect(p.get()).toMatchObject({ step: "idle", voucher: null });
    expect(w.asked).toEqual([]);
    expect(p.html()).toContain("Verify with World ID");
  });
});

describe("the test network's panel (the judges' path) asks the voucher first too", () => {
  const voucher1301 = { ok: true, again: true, step: { to: BADGES, data: claimData() } };
  const req1301 = { ok: true, app_id: "app_x", action: "human", signal: ME.toLowerCase(), rp_context: {}, chainId: 1301 };

  it("a counted wallet: ONE ask, the voucher with no proof and no chainId, and straight to Claim (no World)", async () => {
    const site = siteSays([{ status: 200, body: voucher1301 }]);
    const p = panel(REC, { f: site.f });
    await p.act.begin();
    expect(site.seen).toEqual([{ url: HUMAN_VOUCHER_PATH, body: { wallet: ME } }]);
    expect(p.get()).toMatchObject({ step: "claim", open: false, req: null });
    expect(p.html()).toContain("Claim my badge");
  });

  it("not counted yet: only the site's 400 bad-proof opens World, with the request asked exactly as before ({wallet})", async () => {
    const site = siteSays([{ status: 400, body: { ok: false, reason: "bad-proof" } }, { status: 200, body: req1301 }, { status: 200, body: voucher1301 }]);
    const p = panel(REC, { f: site.f });
    await p.act.begin();
    expect(p.get()).toMatchObject({ step: "world", open: true });
    await idkitRuns(p.act, { p: 1 });
    expect(site.seen).toEqual([
      { url: HUMAN_VOUCHER_PATH, body: { wallet: ME } },
      { url: HUMAN_REQUEST_PATH, body: { wallet: ME } },
      { url: HUMAN_VOUCHER_PATH, body: { wallet: ME, proof: { p: 1 } } },
    ]);
    expect(p.get().step).toBe("claim");
  });

  it("any other refusal is said and opens nothing; an answer for another network is never used", async () => {
    const taken = siteSays([{ status: 409, body: { ok: false, reason: "taken" } }]);
    const p = panel(REC, { f: taken.f });
    await p.act.begin();
    expect(p.get()).toMatchObject({ step: "idle", open: false, msg: VERIFY_WORDS.taken });
    expect(taken.seen.length).toBe(1);
    const other = siteSays([{ status: 200, body: { ...voucher1301, chainId: 1 } }]);
    const q = panel(REC, { f: other.f });
    await q.act.begin();
    expect(q.get()).toMatchObject({ step: "idle", voucher: null });
    expect(q.get().msg).toMatch(/another network/);
  });

  it("after a refused claim on 1301, Verify gets a counted wallet a fresh voucher without World (what the refusal's words promise)", async () => {
    const chain = { ...chainOf({ now: 1_800_000_000n, receipt: () => "reverted" }).c };
    const w = walletOf();
    const v = { ok: true as const, again: true, chainId: 1301, badges: BADGES, step: { to: BADGES, data: claimData({ deadline: 1_800_003_600n }) } };
    const wallet1301 = { request: async (r: { method: string }) => (r.method === "eth_chainId" ? "0x515" : w.provider.request(r)) };
    const site = siteSays([{ status: 200, body: voucher1301 }]);
    const p = panel(REC, { reader: chain, wallet: wallet1301, f: site.f, start: { voucher: v, step: "claim" } });
    await p.act.claim();
    expect(p.get()).toMatchObject({ step: "idle", voucher: null });
    expect(p.get().msg).toMatch(/press Verify with World ID to ask for a new one/);
    await p.act.begin();
    expect(site.seen).toEqual([{ url: HUMAN_VOUCHER_PATH, body: { wallet: ME } }]);
    expect(p.get()).toMatchObject({ step: "claim", open: false });
  });
});

// ---- the third review of G-D4 (2026-11-24): a wallet switch mid-flow, and World's window closed by hand ----

describe("a wallet switch during Verify or the claim watch never puts the first wallet's result in the second's panel", () => {
  const ETH = drawRecord();
  const NOW = 1_800_000_000n;
  const B = a(0xe3);
  const v = { ok: true as const, again: true, chainId: 1, badges: BADGES, step: { to: BADGES, data: claimData({ deadline: NOW + 3600n }) } };
  const verifyOn = (html: string) => /<button[^>]*data-primary="true"(?![^>]*disabled)[^>]*>Verify with World ID</.test(html);

  /** One store, as WorldVerify keeps it, and the panel's actions for each account it is given, with `who` as the panel's account now. */
  const twoWallets = (o: { reader: unknown; f?: Parameters<typeof panelActions>[1]["f"]; start?: Partial<PanelState>; noClaims?: boolean }) => {
    let state: PanelState = { ...PANEL_START, ...o.start };
    const store = { get: () => state, set: (p: Partial<PanelState>) => void (state = { ...state, ...p }) };
    const ctl = { who: ME as string, done: 0, waits: 0, onWait: (_n: number) => {} };
    const w = walletOf();
    const claims = memLedger();
    const actsFor = (account: string) =>
      panelActions(store, {
        rec: ETH,
        account,
        current: () => ctl.who,
        reader: o.reader as never,
        connect: () => {},
        onDone: () => void ctl.done++,
        f: o.f,
        wallet: () => w.provider as never,
        // the claim watch's waits (the 60-second timer of the "no request" unlock is not one of them)
        wait: async (ms) => {
          if (ms > 10_000) return;
          ctl.onWait(++ctl.waits);
        },
        // none shared: each panel a ledger of its own (over a storage of its own: on Ethereum one with none asks nothing)
        claims: o.noClaims ? memLedger() : claims,
      });
    // the component's effect on a new account: act.start (the store starts again, a claim this account sent comes back, its check is read)
    const switchTo = async (account: string) => {
      ctl.who = account;
      await actsFor(account).start();
    };
    return { ctl, w, store, get: () => state, actsFor, switchTo, html: (account: string) => draw(PanelView, { rec: ETH, account, s: state, act: actsFor(account) }) };
  };

  it("A claims, the wallet switches to B during the watch: the watch stops, B's panel keeps B's own reading; back on A, A's claim shows with its hash, never a second claim", async () => {
    let polls = 0;
    let landed = false;
    const reader = {
      async getBlock() {
        return { number: 50n, timestamp: NOW };
      },
      async readContract(q: { functionName: string; args: readonly unknown[] }) {
        if (q.functionName === "isNonceUsed") return false;
        if (q.functionName === "isHuman") return landed && getAddress(q.args[0] as string) === getAddress(ME);
        throw new Error(`not read here: ${q.functionName}`);
      },
      async getTransactionReceipt() {
        polls++;
        if (!landed) throw Object.assign(new Error("not found"), { name: "TransactionReceiptNotFoundError" });
        return { status: "success", blockNumber: 60n };
      },
    };
    const t = twoWallets({ reader, start: { voucher: v, step: "claim" } });
    let switched: Promise<void> | null = null;
    t.ctl.onWait = (n) => {
      if (n === 2) switched = t.switchTo(B);
    };
    await t.actsFor(ME).claim();
    await switched;
    // the watch stopped at the switch: one receipt read, never another
    expect(polls).toBe(1);
    expect(t.get().human?.value).toBe(false);
    expect(t.get()).toMatchObject({ step: "idle", voucher: null, tx: null });
    expect(t.ctl.done).toBe(0);
    const html = t.html(B);
    expect(html).not.toContain("yes: this wallet counts as a verified human");
    expect(verifyOn(html)).toBe(true);
    // back to A: A's claim is shown with its hash, Check again offered, no Claim and no Verify
    await t.switchTo(ME);
    expect(t.get()).toMatchObject({ step: "unseen", tx: `0x${"55".repeat(32)}`, voucher: v });
    const back = t.html(ME);
    expect(back).toContain("Check again");
    expect(back).not.toContain("Claim my badge");
    expect(verifyOn(back)).toBe(false);
    // A's claim lands: Check again finds it, and onDone runs, for A
    landed = true;
    await t.actsFor(ME).checkAgain();
    expect(t.get().step).toBe("done");
    expect(t.ctl.done).toBe(1);
    expect(t.w.asked.filter((m) => m === "eth_sendTransaction")).toHaveLength(1);
  });

  it("A's claim lands and the wallet switches to B while the check is read at its block: onDone and the reading are dropped for A", async () => {
    let t: ReturnType<typeof twoWallets>;
    let switched: Promise<void> | null = null;
    let receipts = 0;
    const reader = {
      async getBlock() {
        return { number: 70n, timestamp: NOW };
      },
      async readContract(q: { functionName: string; args: readonly unknown[] }) {
        if (q.functionName === "isNonceUsed") return false;
        if (q.functionName === "isHuman") {
          const who = getAddress(q.args[0] as string);
          // settle's read of A's check, after A's receipt: the wallet switches now
          if (who === getAddress(ME) && receipts > 0 && !switched) switched = t.switchTo(B);
          return who === getAddress(ME);
        }
        throw new Error(`not read here: ${q.functionName}`);
      },
      async getTransactionReceipt() {
        receipts++;
        return { status: "success", blockNumber: 60n };
      },
    };
    t = twoWallets({ reader, start: { voucher: v, step: "claim" } });
    await t.actsFor(ME).claim();
    await switched;
    expect(receipts).toBe(1);
    expect(t.ctl.done).toBe(0);
    expect(t.get().human?.value).toBe(false);
    expect(t.get().step).toBe("idle");
    expect(t.html(B)).not.toContain("yes: this wallet counts as a verified human");
  });

  it("the wallet switches while the voucher is read before the send: nothing is sent for A", async () => {
    let t: ReturnType<typeof twoWallets>;
    const reader = {
      async getBlock() {
        if (t.ctl.who === ME) void t.switchTo(B);
        return { number: 50n, timestamp: NOW };
      },
      async readContract() {
        return false;
      },
    };
    t = twoWallets({ reader, start: { voucher: v, step: "claim" } });
    await t.actsFor(ME).claim();
    expect(t.w.asked).not.toContain("eth_sendTransaction");
    expect(t.get()).toMatchObject({ tx: null, voucher: null });
  });

  it("A to B and back to A within one wait: the watch ends at 'unseen' WITH A's hash, Check again works, one claim sent", async () => {
    const reader = {
      async getBlock() {
        return { number: 50n, timestamp: NOW };
      },
      async readContract(q: { functionName: string }) {
        return q.functionName === "isNonceUsed" ? false : false;
      },
      async getTransactionReceipt() {
        throw Object.assign(new Error("not found"), { name: "TransactionReceiptNotFoundError" });
      },
      async getTransactionCount() {
        return 7;
      },
    };
    // with the component's per-account claims, and with none (the watch's own last write carries the hash too)
    for (const noClaims of [false, true]) {
      const t = twoWallets({ reader, start: { voucher: v, step: "claim" }, noClaims });
      t.ctl.onWait = (n) => {
        if (n === 2) {
          void t.switchTo(B);
          void t.switchTo(ME);
        }
      };
      await t.actsFor(ME).claim();
      expect(t.get(), String(noClaims)).toMatchObject({ step: "unseen", tx: `0x${"55".repeat(32)}` });
      expect(t.html(ME)).toContain("Check again");
      expect(t.html(ME)).not.toContain("Claim my badge");
      await t.actsFor(ME).checkAgain();
      expect(t.get()).toMatchObject({ step: "unseen", tx: `0x${"55".repeat(32)}` });
      expect(t.w.asked.filter((m) => m === "eth_sendTransaction")).toHaveLength(1);
    }
  });

  it("A's first read of the check fails after the switch to B: B's panel never shows A's 'Reload' words", async () => {
    let t: ReturnType<typeof twoWallets>;
    const reader = {
      async getBlock() {
        if (t.ctl.who === ME) {
          t.ctl.who = B;
          throw new Error("HTTP request failed");
        }
        return { number: 50n, timestamp: NOW };
      },
      async readContract() {
        return false;
      },
    };
    t = twoWallets({ reader });
    await t.actsFor(ME).start();
    expect(t.get().msg).toBeNull();
    // the same failure for the panel's own account is said
    await t.actsFor(B).start();
    expect(t.get().msg).toBeNull();
    const fails = twoWallets({ reader: { async getBlock() { throw new Error("HTTP request failed"); } } });
    await fails.actsFor(ME).start();
    expect(fails.get().msg).toBe("Could not read the human check. Reload to try again.");
  });

  it("A presses Verify, the wallet switches to B before the site answers: A's voucher never shows in B's panel, and Verify stays B's", async () => {
    let t: ReturnType<typeof twoWallets>;
    let switched: Promise<void> | null = null;
    const reader = {
      async getBlock() {
        return { number: 50n, timestamp: NOW };
      },
      async readContract() {
        return false;
      },
    };
    const f = async () => {
      switched = t.switchTo(B);
      await switched;
      return new Response(JSON.stringify(v), { status: 200 });
    };
    t = twoWallets({ reader, f: f as never });
    await t.actsFor(ME).begin();
    expect(t.get()).toMatchObject({ step: "idle", voucher: null, req: null });
    expect(t.html(B)).not.toContain("Claim my badge");
    expect(verifyOn(t.html(B))).toBe(true);
  });

  it("the component tells the actions which account the panel has now, read at once from a ref", () => {
    const src = stripComments(readOurs("components/world-verify.tsx"));
    expect(src).toMatch(/now\.current = account;/);
    expect(src).toMatch(/panelActions\(store, \{ rec, account, current: \(\) => now\.current, reader, connect, onDone, claims: SENDS \}\)/);
    // the effect on a new account is act.start, with no store write of its own
    expect(src).toMatch(/useEffect\(\(\) => \{\s*void act\.start\(\);\s*\}, \[account\]\);/);
    expect(src).not.toMatch(/\.catch\(\(\) => store\.set/);
  });
});

describe("closing World's window (its X, the backdrop or Escape) brings Verify back", () => {
  const ETH = drawRecord();
  const WORLD_REQ = { ok: true, app_id: "app_x", action: "human", signal: ME.toLowerCase(), rp_context: {}, chainId: 1 };
  const verifyOn = (html: string) => /<button[^>]*data-primary="true"(?![^>]*disabled)[^>]*>Verify with World ID</.test(html);
  const toWorld = async () => {
    const site = siteSays([{ status: 400, body: { ok: false, reason: "bad-proof" } }, { status: 200, body: WORLD_REQ }]);
    const p = panel(ETH, { f: site.f });
    await p.act.begin();
    expect(p.get()).toMatchObject({ step: "world", open: true });
    expect(verifyOn(p.html())).toBe(false);
    return p;
  };

  it("IDKit 4.6.0 calls only onOpenChange(false) on a close: the panel goes back to Verify, World's widget is gone, and says so", async () => {
    const p = await toWorld();
    p.act.setOpen(false);
    expect(p.get()).toMatchObject({ step: "idle", open: false, req: null, voucher: null });
    expect(p.get().msg).toBe(worldErrorWords("cancelled", null));
    expect(verifyOn(p.html())).toBe(true);
  });

  it("a close after the site's voucher came back goes to Claim, not back to Verify; a close after World's success changes nothing else", async () => {
    const p = await toWorld();
    const v = { ok: true as const, again: false, chainId: 1, badges: BADGES, step: { to: BADGES, data: claimData() } };
    const site = siteSays([{ status: 200, body: v }]);
    const q = panel(ETH, { f: site.f, start: { ...p.get() } });
    await q.act.handleVerify({ p: 1 } as never);
    q.act.setOpen(false);
    expect(q.get()).toMatchObject({ step: "claim", open: false, req: null, voucher: v });
    expect(q.html()).toContain("Claim my badge");
    q.act.onWorldSuccess();
    q.act.setOpen(false);
    expect(q.get()).toMatchObject({ step: "claim", voucher: v, msg: null });
  });

  it("the site's voucher that arrives after the window was closed still goes to Claim", async () => {
    const v = { ok: true as const, again: false, chainId: 1, badges: BADGES, step: { to: BADGES, data: claimData() } };
    const p = await toWorld();
    const site = siteSays([{ status: 200, body: v }]);
    const q = panel(ETH, { f: site.f, start: { ...p.get() } });
    const pending = q.act.handleVerify({ p: 1 } as never);
    q.act.setOpen(false);
    await pending;
    expect(q.get()).toMatchObject({ step: "claim", voucher: v, msg: null });
    expect(q.html()).toContain("Claim my badge");
  });

  /** A site whose answer to the proof is held until the test lets it go. */
  const heldSite = (answer: { status: number; body: unknown }) => {
    let release: () => void = () => {};
    const gate = new Promise<void>((r) => (release = r));
    const f = async () => {
      await gate;
      return new Response(JSON.stringify(answer.body), { status: answer.status });
    };
    return { f: f as never, release: () => release() };
  };
  const V = { ok: true as const, again: false, chainId: 1, badges: BADGES, step: { to: BADGES, data: claimData() } };

  it("handleVerify began (IDKit's 'Transmitting verification to host app'): the step is 'verifying' and Verify stays disabled", async () => {
    const p = await toWorld();
    const site = heldSite({ status: 200, body: V });
    const q = panel(ETH, { f: site.f, start: { ...p.get() } });
    const pending = q.act.handleVerify({ p: 1 } as never);
    expect(q.get().step).toBe("verifying");
    expect(verifyOn(q.html())).toBe(false);
    // the one primary button is there, says what is happening, and cannot be pressed
    expect(q.html()).toMatch(/<button(?=[^>]*data-primary="true")(?=[^>]*\bdisabled\b)[^>]*>The site is checking your proof…</);
    site.release();
    await pending;
  });

  it("closing World's window while the site checks the proof says the site is checking it, never 'nothing was asked'; the answer still goes to Claim", async () => {
    const p = await toWorld();
    const site = heldSite({ status: 200, body: V });
    const q = panel(ETH, { f: site.f, start: { ...p.get() } });
    const pending = q.act.handleVerify({ p: 1 } as never);
    q.act.setOpen(false);
    expect(q.get()).toMatchObject({ step: "verifying", open: false, req: null, voucher: null });
    expect(q.get().msg).toMatch(/the site is checking your proof/);
    expect(q.get().msg).not.toMatch(/nothing was asked/);
    expect(q.html()).toMatch(/<button(?=[^>]*data-primary="true")(?=[^>]*\bdisabled\b)[^>]*>The site is checking your proof…</);
    site.release();
    await pending;
    expect(q.get()).toMatchObject({ step: "claim", voucher: V, msg: null });
    expect(q.html()).toContain("Claim my badge");
  });

  it("closed while the site checks, and the site refuses: the site's own words, never 'nothing was asked'", async () => {
    const p = await toWorld();
    const site = heldSite({ status: 409, body: { ok: false, reason: "taken" } });
    const q = panel(ETH, { f: site.f, start: { ...p.get() } });
    const pending = q.act.handleVerify({ p: 1 } as never).catch(() => undefined);
    q.act.setOpen(false);
    // World's own error for this run, if it came, does not say nothing was asked either
    q.act.onWorldError("cancelled");
    expect(q.get().msg).not.toMatch(/nothing was asked/);
    expect(q.get().step).toBe("verifying");
    site.release();
    await pending;
    expect(q.get()).toMatchObject({ step: "idle", voucher: null });
    expect(q.get().msg).toBe(VERIFY_WORDS.taken);
    expect(q.get().msg).not.toMatch(/nothing was asked/);
  });

  it("the widget's onOpenChange is the panel's setOpen", () => {
    expect(stripComments(readOurs("components/world-verify.tsx"))).toMatch(/onOpenChange=\{act\.setOpen\}/);
  });
});

// ---- the fifth review of G-D4 (2026-11-24, the owner's lead): a badge claim is kept outside the panel, keyed by chain and account, so a
// panel that unmounts (a disconnect, or a switch to a counted wallet on the draw page) never lets a second claim go while a hash is
// unresolved; the proof's POST has a time limit ----

describe("badge claims live outside the panel, keyed by chain and account", () => {
  const ETH = drawRecord();
  const NOW = 1_800_000_000n;
  const B = a(0xe3);
  const HASH: Hex = `0x${"55".repeat(32)}`;
  const v = { ok: true as const, again: true, chainId: 1, badges: BADGES, step: { to: BADGES, data: claimData({ deadline: NOW + 3600n }) } };
  const verifyOn = (html: string) => /<button[^>]*data-primary="true"(?![^>]*disabled)[^>]*>Verify with World ID</.test(html);
  const claimOn = (html: string) => /<button[^>]*data-primary="true"(?![^>]*disabled)[^>]*>Claim my badge</.test(html);
  const notFound = () => Object.assign(new Error("not found"), { name: "TransactionReceiptNotFoundError" });

  /** A claim of A sent before this panel mounted (another panel's, which is gone): its entry, with its hash, no wallet request open. */
  const heldBefore = (l: Ledger, hash: Hex) => {
    const e = l.open({ chainId: 1, account: ME, kind: "claim", voucher: v, asked: true });
    l.answered(e.id);
    return l.hashed(e, hash);
  };

  /** Ethereum for two wallets: whom the check counts, and A's claim's receipt (none, done, or refused). */
  const chainFor = (o: { counted: () => string[]; receipt: () => "none" | "success" | "reverted" }) => ({
    async getBlock() {
      return { number: 50n, timestamp: NOW };
    },
    async readContract(q: { functionName: string; args: readonly unknown[] }) {
      if (q.functionName === "isNonceUsed") return false;
      if (q.functionName === "isHuman") return o.counted().some((w) => getAddress(w) === getAddress(q.args[0] as string));
      throw new Error(`not read here: ${q.functionName}`);
    },
    async getTransactionReceipt() {
      const r = o.receipt();
      if (r === "none") throw notFound();
      return { status: r, blockNumber: 60n };
    },
  });

  /** The draw page's panel, mounted afresh for an account (a store of its own, as a new WorldVerify keeps), all sharing one claim store. Each
   *  mount has its own account now, as WorldVerify's ref is: the page's account while it is mounted, and nobody's once it unmounted (sixth
   *  review of G-D4: a harness whose current() stayed live after unmount hid a panel that kept sending and writing for its old account). */
  const page = (o: { reader: unknown; claims: Ledger; wallet: unknown; f?: Parameters<typeof panelActions>[1]["f"] }) => {
    const ctl = { who: ME as string | null, done: 0 };
    const mount = (account: string | null, start: Partial<PanelState> = {}) => {
      let state: PanelState = { ...PANEL_START, ...start };
      let mounted = true;
      const store = { get: () => state, set: (p: Partial<PanelState>) => void (state = { ...state, ...p }) };
      const act = panelActions(store, {
        rec: ETH,
        account,
        current: () => (mounted ? ctl.who : null),
        reader: o.reader as never,
        connect: () => {},
        onDone: () => void ctl.done++,
        f: o.f,
        wallet: () => o.wallet as never,
        wait: async () => {},
        claims: o.claims,
      });
      const unsubscribe = o.claims.subscribe?.(() => act.heldChanged());
      return {
        act,
        get: () => state,
        html: () => draw(PanelView, { rec: ETH, account, s: state, act }),
        unmount: () => {
          mounted = false;
          unsubscribe?.();
        },
      };
    };
    return { ctl, mount };
  };

  for (const away of ["the wallet disconnects", "the wallet switches to B, which the jar counts (the draw page unmounts the panel)"] as const) {
    it(`A's claim is not seen; ${away}, then A comes back: a NEW panel shows A's claim with Check again, never Verify or Claim, and no second claim goes`, async () => {
      const w = walletOf();
      const claims = memLedger();
      const site = siteSays([{ status: 200, body: v }, { status: 200, body: v }]);
      const t = page({ reader: chainFor({ counted: () => [B], receipt: () => "none" }), claims, wallet: w.provider, f: site.f });
      const first = t.mount(ME, { voucher: v, step: "claim" });
      await first.act.claim();
      expect(first.get()).toMatchObject({ step: "unseen", tx: HASH });
      first.unmount();
      // away: no panel at all for a disconnect; B's own panel for a switch (counted, then unmounted by the page)
      t.ctl.who = away.startsWith("the wallet disconnects") ? null : B;
      if (t.ctl.who === B) {
        const b = t.mount(B);
        await b.act.start();
        expect(b.get().human?.value).toBe(true);
        b.unmount();
      }
      t.ctl.who = ME;
      const back = t.mount(ME);
      await back.act.start();
      expect(back.get()).toMatchObject({ step: "unseen", tx: HASH, voucher: v });
      const html = back.html();
      expect(html).toContain("Check again");
      expect(verifyOn(html)).toBe(false);
      expect(claimOn(html)).toBe(false);
      // Verify or Claim pressed anyway (an old render): the held claim comes back, the wallet is not asked again (not even read: the
      // press-time check, before the last gate)
      const askedBefore = w.asked.length;
      await back.act.begin();
      await back.act.claim();
      expect(w.asked.slice(askedBefore)).toEqual([]);
      expect(back.get()).toMatchObject({ step: "unseen", tx: HASH });
      expect(w.asked.filter((m) => m === "eth_sendTransaction")).toHaveLength(1);
      expect(site.seen).toEqual([]);
    });
  }

  it("A's claim landed while A was away: back on A the panel reads it and shows the real state (counted, done), never 'press Check again' with no button", async () => {
    const claims = memLedger();
    heldBefore(claims, HASH);
    const t = page({ reader: chainFor({ counted: () => [ME], receipt: () => "success" }), claims, wallet: walletOf().provider });
    const back = t.mount(ME);
    await back.act.start();
    expect(back.get()).toMatchObject({ step: "done", tx: null, voucher: null, msg: null });
    expect(back.get().human?.value).toBe(true);
    expect(back.html()).toContain("yes: this wallet counts as a verified human");
    expect(back.html()).not.toMatch(/Check again/);
    expect(claims.locked(1, ME)).toBe(false);
    expect(t.ctl.done).toBe(1);
  });

  it("A's claim was refused while A was away: its voucher is dropped and Verify comes back, in the chain's words", async () => {
    const claims = memLedger();
    heldBefore(claims, HASH);
    const t = page({ reader: chainFor({ counted: () => [], receipt: () => "reverted" }), claims, wallet: walletOf().provider });
    const back = t.mount(ME);
    await back.act.start();
    expect(back.get()).toMatchObject({ step: "idle", tx: null, voucher: null });
    expect(back.get().msg).toMatch(/refused the claim in block 60/);
    expect(verifyOn(back.html())).toBe(true);
  });

  it("whenever the panel's words say 'Check again', the Check again button is there", async () => {
    for (const [counted, receipt] of [[[], "none"], [[ME], "none"], [[ME], "success"], [[], "success"]] as const) {
      const claims = memLedger();
      heldBefore(claims, HASH);
      const t = page({ reader: chainFor({ counted: () => [...counted], receipt: () => receipt }), claims, wallet: walletOf().provider });
      const back = t.mount(ME);
      await back.act.start();
      const html = back.html();
      if (/Check again/i.test(back.get().msg ?? "")) expect(html, `${counted} ${receipt}`).toMatch(/<button[^>]*>Check again</);
    }
  });

  it("the ledger is kept per chain and account: A's claim on Ethereum is not A's on Unichain Sepolia, nor B's", () => {
    const claims = memLedger();
    heldBefore(claims, HASH);
    expect(claims.pending(1, ME.toUpperCase().replace("0X", "0x"))).toMatchObject([{ hash: HASH, voucher: v }]);
    expect(claims.locked(1301, ME)).toBe(false);
    expect(claims.locked(1, B)).toBe(false);
  });

  it("the component keeps its claims in the one ledger, which outlives the component (not a ref), and hears every change of it", () => {
    const src = stripComments(readOurs("components/world-verify.tsx"));
    expect(src).toMatch(/import \{[^}]*\bSENDS\b[^}]*\} from "\.\.\/sends"/);
    expect(src).not.toMatch(/useRef\(new Map/);
    expect(src).toMatch(/useEffect\(\(\) => SENDS\.subscribe\(\(\) => act\.heldChanged\(\)\), \[account\]\);/);
  });

  // ---- the seventh review of G-D4 (2026-11-24) ----

  it("the judges' path (1301) after a reload, with a claim the wallet was asked for that has landed: the check is read first, and the panel says this wallet counts", async () => {
    const box = new Map<string, string>();
    const storage = {
      get length() {
        return box.size;
      },
      key: (i: number) => [...box.keys()][i] ?? null,
      getItem: (k: string) => box.get(k) ?? null,
      setItem: (k: string, x: string) => void box.set(k, x),
    };
    const pot = { ok: true as const, again: true, step: { to: BADGES, data: claimData() } };
    sendLedger(() => storage).open({ chainId: REC.chainId, account: ME, kind: "claim", voucher: pot, asked: true });
    // the reload: a new ledger over the same storage, no wallet request this page can follow
    const claims = sendLedger(() => storage);
    expect(claims.locked(REC.chainId, ME)).toBe(true);
    const chain = chainOf({ human: true });
    const w = walletOf();
    const site = siteSays([]);
    let state: PanelState = { ...PANEL_START };
    const store = { get: () => state, set: (p: Partial<PanelState>) => void (state = { ...state, ...p }) };
    let done = 0;
    // no wait ever ends here: what is shown comes from start()'s own first read, never from the watch after it
    const act = panelActions(store, { rec: REC, account: ME, reader: chain.c as never, connect: () => {}, onDone: () => void done++, f: site.f, wallet: () => w.provider as never, wait: () => new Promise(() => {}), claims });
    await act.start();
    const html = draw(PanelView, { rec: REC, account: ME, s: state, act });
    expect(state.human?.value).toBe(true);
    expect(state.step).toBe("done");
    expect(html).toContain("yes: this wallet counts as a verified human");
    expect(html).not.toMatch(/Waiting for your wallet|cannot follow that request/);
    expect(claims.locked(REC.chainId, ME)).toBe(false);
    expect(done).toBe(1);
    expect(chain.reads).not.toContain("isNonceUsed");
    expect(w.asked).toEqual([]);
    expect(site.seen).toEqual([]);
  });

  // ---- the eighth review of G-D4 (2026-11-24) ----

  it("'Unlock: my wallet shows no request' pressed while another tab's hash is on its way (this panel never heard of it, no subscription): the entry is read again at the press, and the claim is held with its hash, never unlocked", async () => {
    const box = new Map<string, string>();
    const storage = {
      get length() {
        return box.size;
      },
      key: (i: number) => [...box.keys()][i] ?? null,
      getItem: (k: string) => box.get(k) ?? null,
      setItem: (k: string, x: string) => void box.set(k, x),
    };
    let t = 1_700_000_000_000;
    const there = sendLedger(() => storage, undefined, () => t);
    const e = there.open({ chainId: 1, account: ME, kind: "claim", voucher: v, asked: true });
    there.leave();
    const claims = sendLedger(() => storage, undefined, () => t);
    // the reload's unlock of another page life's ask: a minute after it first saw it (ninth review)
    claims.fresh();
    t += ASK_UNLOCK_MS + 1;
    let state: PanelState = { ...PANEL_START };
    const store = { get: () => state, set: (p: Partial<PanelState>) => void (state = { ...state, ...p }) };
    const wallet = () => {
      throw new Error("never asked");
    };
    const act = panelActions(store, { rec: ETH, account: ME, reader: chainFor({ counted: () => [], receipt: () => "none" }) as never, connect: () => {}, wallet: wallet as never, wait: () => new Promise(() => {}), claims });
    await act.start();
    expect(state).toMatchObject({ id: e.id, wait: "lost", noRequest: true });
    // the other tab's wallet answers: its write is in storage, and this panel has heard nothing
    there.hashed(e.id, HASH);
    await act.unlock();
    expect(state).toMatchObject({ id: e.id, tx: HASH, step: "unseen" });
    expect(claimOn(draw(PanelView, { rec: ETH, account: ME, s: state, act }))).toBe(false);
    expect(claims.get(e.id)).toMatchObject({ status: "pending", hash: HASH });
    expect(claims.get(e.id)?.unlock).toBeUndefined();
  });

  it("'Unlock: my wallet shows no request' pressed after the claim landed in another tab (this panel never heard of it, no subscription): the panel shows it landed, never 'unlocked on your word'", async () => {
    const box = new Map<string, string>();
    const storage = {
      get length() {
        return box.size;
      },
      key: (i: number) => [...box.keys()][i] ?? null,
      getItem: (k: string) => box.get(k) ?? null,
      setItem: (k: string, x: string) => void box.set(k, x),
    };
    let t = 1_700_000_000_000;
    const there = sendLedger(() => storage, undefined, () => t);
    const e = there.open({ chainId: 1, account: ME, kind: "claim", voucher: v, asked: true });
    there.leave();
    const claims = sendLedger(() => storage, undefined, () => t);
    // the reload's unlock of another page life's ask: a minute after it first saw it (ninth review)
    claims.fresh();
    t += ASK_UNLOCK_MS + 1;
    let state: PanelState = { ...PANEL_START };
    const store = { get: () => state, set: (p: Partial<PanelState>) => void (state = { ...state, ...p }) };
    const wallet = () => {
      throw new Error("never asked");
    };
    const act = panelActions(store, { rec: ETH, account: ME, reader: chainFor({ counted: () => [], receipt: () => "none" }) as never, connect: () => {}, wallet: wallet as never, wait: () => new Promise(() => {}), claims });
    await act.start();
    expect(state).toMatchObject({ id: e.id, wait: "lost", noRequest: true });
    there.hashed(e.id, HASH);
    there.resolve(e.id, "landed", { status: "success", block: 61n });
    await act.unlock();
    expect(state.msg ?? "").not.toMatch(/Unlocked on your word/);
    expect(state.step).toBe("done");
    expect(claims.get(e.id)).toMatchObject({ status: "landed" });
    expect(claims.get(e.id)?.unlock).toBeUndefined();
  });

  it("claim #1's late refusal in the wallet while claim #2 still waits there with no hash (no subscription): #2 stays held, never ended by #1's refusal", async () => {
    let t = 1_700_000_000_000;
    const claims = memLedger(() => t);
    const answers: { ok: (h: Hex) => void; no: (e: unknown) => void }[] = [];
    const wallet = {
      async request(r: { method: string }) {
        if (r.method === "eth_chainId") return "0x1";
        if (r.method === "eth_accounts") return [ME];
        if (r.method === "eth_sendTransaction") return new Promise<Hex>((ok, no) => answers.push({ ok, no }));
        throw new Error(`unexpected ${r.method}`);
      },
    };
    let state: PanelState = { ...PANEL_START, voucher: v, step: "claim" };
    const store = { get: () => state, set: (p: Partial<PanelState>) => void (state = { ...state, ...p }) };
    const act = panelActions(store, { rec: ETH, account: ME, reader: chainFor({ counted: () => [], receipt: () => "none" }) as never, connect: () => {}, wallet: () => wallet as never, wait: async () => {}, claims, now: () => t });
    const flush = async () => {
      for (let i = 0; i < 5; i++) await new Promise((r) => setTimeout(r, 0));
    };
    void act.claim();
    await flush();
    // its own unlock: a minute after the ask (tenth review)
    t += ASK_UNLOCK_MS;
    await act.unlock();
    void act.claim();
    await flush();
    expect(answers).toHaveLength(2);
    const second = claims.pending(1, ME).at(-1)!;
    answers[0]!.no(Object.assign(new Error("User rejected the request."), { code: 4001 }));
    await flush();
    expect(claims.get(second.id)).toMatchObject({ status: "pending", hash: null });
    expect(claims.get(second.id)?.refused).toBeUndefined();
    expect(claimOn(draw(PanelView, { rec: ETH, account: ME, s: state, act }))).toBe(false);
  });

  it("two claim flows on one panel (no subscription to repair it): claim #1's late refusal touches only claim #1, and never says nothing was sent while claim #2 is out", async () => {
    let t = 1_700_000_000_000;
    const claims = memLedger(() => t);
    const answers: { ok: (h: Hex) => void; no: (e: unknown) => void }[] = [];
    const wallet = {
      async request(r: { method: string }) {
        if (r.method === "eth_chainId") return "0x1";
        if (r.method === "eth_accounts") return [ME];
        if (r.method === "eth_sendTransaction") return new Promise<Hex>((ok, no) => answers.push({ ok, no }));
        throw new Error(`unexpected ${r.method}`);
      },
    };
    let state: PanelState = { ...PANEL_START, voucher: v, step: "claim" };
    const store = { get: () => state, set: (p: Partial<PanelState>) => void (state = { ...state, ...p }) };
    const act = panelActions(store, { rec: ETH, account: ME, reader: chainFor({ counted: () => [], receipt: () => "none" }) as never, connect: () => {}, wallet: () => wallet as never, wait: async () => {}, claims, now: () => t });
    const flush = async () => {
      for (let i = 0; i < 5; i++) await new Promise((r) => setTimeout(r, 0));
    };
    void act.claim();
    await flush();
    // its own unlock: a minute after the ask (tenth review)
    t += ASK_UNLOCK_MS;
    await act.unlock();
    expect(state.step).toBe("claim");
    void act.claim();
    await flush();
    answers[1]!.ok(HASH);
    await flush();
    answers[0]!.no(Object.assign(new Error("User rejected the request."), { code: 4001 }));
    await flush();
    expect(state.tx).toBe(HASH);
    expect(state.msg ?? "").not.toMatch(/Nothing was sent|declined/);
    expect(claimOn(draw(PanelView, { rec: ETH, account: ME, s: state, act }))).toBe(false);
    expect(claims.pending(1, ME)).toMatchObject([{ hash: HASH }]);
  });

  it("'Unlock: my wallet shows no request' while the wallet answers during its reads: the hash is kept and shown, never unlocked", async () => {
    for (const at of ["isHuman", "isNonceUsed"] as const) {
      const claims = memLedger();
      let answer: (h: Hex) => void = () => {};
      const wallet = {
        async request(r: { method: string }) {
          if (r.method === "eth_chainId") return "0x1";
          if (r.method === "eth_accounts") return [ME];
          if (r.method === "eth_sendTransaction") return new Promise<Hex>((res) => (answer = res));
          throw new Error(`unexpected ${r.method}`);
        },
      };
      let holding = false;
      let free: () => void = () => {};
      const reader = {
        async getBlock() {
          return { number: 50n, timestamp: NOW };
        },
        async readContract(q: { functionName: string }) {
          if (holding && q.functionName === at) {
            holding = false;
            await new Promise<void>((r) => (free = r));
          }
          return false;
        },
        async getTransactionReceipt() {
          throw notFound();
        },
      };
      let state: PanelState = { ...PANEL_START, voucher: v, step: "claim" };
      const store = { get: () => state, set: (p: Partial<PanelState>) => void (state = { ...state, ...p }) };
      const act = panelActions(store, { rec: ETH, account: ME, reader: reader as never, connect: () => {}, wallet: () => wallet as never, wait: async () => {}, claims });
      const flush = async () => {
        for (let i = 0; i < 5; i++) await new Promise((r) => setTimeout(r, 0));
      };
      void act.claim();
      await flush();
      expect(state, at).toMatchObject({ step: "sending", tx: null, noRequest: true });
      holding = true;
      const unlocking = act.unlock();
      await flush();
      answer(HASH);
      await flush();
      free();
      await unlocking;
      await flush();
      expect(state.tx, at).toBe(HASH);
      expect(claimOn(draw(PanelView, { rec: ETH, account: ME, s: state, act })), at).toBe(false);
      expect(claims.pending(1, ME), at).toMatchObject([{ hash: HASH }]);
    }
  });

  /** A wallet whose confirm window is open until `during` has run (the switches happen inside it), then returns the hash. */
  const popupWallet = (during: () => Promise<void>) => {
    const asked: string[] = [];
    return {
      asked,
      provider: {
        async request(r: { method: string }) {
          asked.push(r.method);
          if (r.method === "eth_chainId") return "0x1";
          if (r.method === "eth_accounts") return [ME];
          if (r.method === "eth_sendTransaction") {
            // a second claim is refused here, so a break that sends one ends in a failed count, never a loop
            if (asked.filter((m) => m === "eth_sendTransaction").length > 1) throw new Error("a second claim was sent");
            await during();
            return HASH;
          }
          throw new Error(`unexpected ${r.method}`);
        },
      },
    };
  };

  it("A to B to A while the wallet's confirm is open (one panel, as the 1301 page or a B the jar does not count keeps it): Verify stays disabled for A through its claim watch, and no second claim goes", async () => {
    const claims = memLedger();
    const reader = chainFor({ counted: () => [], receipt: () => "none" });
    let state: PanelState = { ...PANEL_START, voucher: v, step: "claim" };
    const store = { get: () => state, set: (p: Partial<PanelState>) => void (state = { ...state, ...p }) };
    const ctl = { who: ME as string, inPopup: "", watch: [] as string[], pressing: false };
    const html = (account: string) => draw(PanelView, { rec: ETH, account, s: state, act: actsFor(account) });
    const site = siteSays([{ status: 200, body: v }, { status: 200, body: v }]);
    let w: ReturnType<typeof popupWallet>;
    const actsFor = (account: string): ReturnType<typeof panelActions> =>
      panelActions(store, {
        rec: ETH,
        account,
        current: () => ctl.who,
        reader: reader as never,
        connect: () => {},
        f: site.f,
        wallet: () => w.provider as never,
        claims,
        wait: async () => {
          // at every wait of A's claim watch: A's panel offers neither Verify nor Claim, and pressing them anyway sends nothing
          if (ctl.pressing) return;
          ctl.pressing = true;
          const h = html(ME);
          ctl.watch.push(`${state.step} verify:${verifyOn(h)} claim:${claimOn(h)}`);
          await actsFor(ME).begin();
          await actsFor(ME).claim();
          ctl.pressing = false;
        },
      });
    w = popupWallet(async () => {
      ctl.who = B;
      await actsFor(B).start();
      ctl.who = ME;
      await actsFor(ME).start();
      // back on A, the wallet's confirm still open: nothing pressable, and Verify pressed anyway asks nothing
      const h = html(ME);
      ctl.inPopup = `${state.step} verify:${verifyOn(h)} claim:${claimOn(h)}`;
      await actsFor(ME).begin();
      await actsFor(ME).claim();
    });
    await actsFor(ME).claim();
    expect(ctl.inPopup).toBe("sending verify:false claim:false");
    expect(ctl.watch.length).toBeGreaterThan(0);
    for (const line of ctl.watch) expect(line).toMatch(/verify:false claim:false/);
    expect(state).toMatchObject({ step: "unseen", tx: HASH, voucher: v });
    expect(w.asked.filter((m) => m === "eth_sendTransaction")).toHaveLength(1);
    expect(site.seen).toEqual([]);
  });

  it("the hash is written with its step and voucher: a store reset by a switch during the wallet's confirm (no held store at all) never shows Verify during the watch", async () => {
    const reader = chainFor({ counted: () => [], receipt: () => "none" });
    let state: PanelState = { ...PANEL_START, voucher: v, step: "claim" };
    const store = { get: () => state, set: (p: Partial<PanelState>) => void (state = { ...state, ...p }) };
    const ctl = { who: ME as string, watch: [] as string[] };
    const actsFor = (account: string): ReturnType<typeof panelActions> =>
      panelActions(store, {
        rec: ETH,
        account,
        current: () => ctl.who,
        reader: reader as never,
        connect: () => {},
        wallet: () => w.provider as never,
        wait: async () => void ctl.watch.push(`${state.step} verify:${verifyOn(draw(PanelView, { rec: ETH, account: ME, s: state, act: actsFor(ME) }))}`),
        claims: memLedger(),
      });
    const w = popupWallet(async () => {
      ctl.who = B;
      await actsFor(B).start();
      ctl.who = ME;
      await actsFor(ME).start();
    });
    await actsFor(ME).claim();
    expect(ctl.watch.length).toBeGreaterThan(0);
    for (const line of ctl.watch) expect(line).toBe("sending verify:false");
    expect(state).toMatchObject({ step: "unseen", tx: HASH, voucher: v });
  });

  it("A to B (counted: the panel unmounts) to A while the wallet's confirm is open: A's new panel waits on the wallet, then shows the hash with Check again once the wallet returns it", async () => {
    const claims = memLedger();
    let w: ReturnType<typeof popupWallet> | null = null;
    const t = page({ reader: chainFor({ counted: () => [B], receipt: () => "none" }), claims, wallet: { request: (r: { method: string }) => w!.provider.request(r) } });
    const first = t.mount(ME, { voucher: v, step: "claim" });
    let back: ReturnType<typeof t.mount> | null = null;
    let seenInPopup = "";
    w = popupWallet(async () => {
      t.ctl.who = B;
      const b = t.mount(B);
      await b.act.start();
      // the jar counts B: the page unmounts the panel
      first.unmount();
      b.unmount();
      t.ctl.who = ME;
      back = t.mount(ME);
      await back.act.start();
      seenInPopup = `${back.get().step} verify:${verifyOn(back.html())} claim:${claimOn(back.html())}`;
      await back.act.begin();
      await back.act.claim();
    });
    await first.act.claim();
    expect(seenInPopup).toBe("sending verify:false claim:false");
    expect(back!.get()).toMatchObject({ step: "unseen", tx: HASH, voucher: v });
    expect(back!.html()).toContain("Check again");
    expect(w.asked.filter((m) => m === "eth_sendTransaction")).toHaveLength(1);
  });

  it("the wallet refuses the claim while A's new panel waits on it: Claim comes back on the new panel, with nothing held", async () => {
    const claims = memLedger();
    let back: { act: ReturnType<typeof panelActions>; get: () => PanelState; html: () => string } | null = null;
    let mount: ((account: string | null, start?: Partial<PanelState>) => typeof back) | null = null;
    let first: { unmount: () => void } = { unmount: () => {} };
    const refusing = {
      async request(r: { method: string }) {
        if (r.method === "eth_chainId") return "0x1";
        if (r.method === "eth_accounts") return [ME];
        if (r.method === "eth_sendTransaction") {
          // the page drops the first panel (a disconnect) and draws a new one for A while the wallet's confirm is open
          first.unmount();
          back = mount!(ME);
          await back!.act.start();
          expect(back!.get().step).toBe("sending");
          throw Object.assign(new Error("User rejected the request."), { code: 4001 });
        }
        throw new Error(`unexpected ${r.method}`);
      },
    };
    const t = page({ reader: chainFor({ counted: () => [], receipt: () => "none" }), claims, wallet: refusing });
    mount = t.mount;
    const one = t.mount(ME, { voucher: v, step: "claim" });
    first = one;
    await one.act.claim();
    expect(back!.get()).toMatchObject({ step: "claim", tx: null, voucher: v });
    expect(claimOn(back!.html())).toBe(true);
    expect(claims.locked(1, ME)).toBe(false);
  });

  // ---- the ninth review of G-D4 (2026-11-24) ----

  /** Two tabs over one storage and one clock; their timers never run (a throttled or frozen tab), and each hears the other's writes when
   *  `deliver` runs. */
  const twoTabs = () => {
    const box = new Map<string, string>();
    let t = 1_700_000_000_000;
    const ons: ((k: string | null) => void)[] = [];
    const storage = {
      get length() {
        return box.size;
      },
      key: (i: number) => [...box.keys()][i] ?? null,
      getItem: (k: string) => box.get(k) ?? null,
      setItem: (k: string, x: string) => void box.set(k, x),
      removeItem: (k: string) => void box.delete(k),
    };
    const mk = (tab: string) => sendLedger(() => storage, (f) => void ons.push(f), () => t, { tab, timer: () => () => {} });
    return { box, mk, go: (ms: number) => void (t += ms), now: () => t, deliver: () => ons.forEach((f) => f(null)) };
  };
  const flush = async () => {
    for (let i = 0; i < 6; i++) await new Promise((r) => setTimeout(r, 0));
  };

  it("human-step F3: the asking tab never shows Claim beside its own open request: another tab's unlock (offered only once that tab's heartbeat went stale) leaves it saying its wallet was asked", async () => {
    const T = twoTabs();
    const la = T.mk("A");
    const lb = T.mk("B");
    const wallet = {
      async request(r: { method: string }) {
        if (r.method === "eth_chainId") return "0x1";
        if (r.method === "eth_accounts") return [ME];
        if (r.method === "eth_sendTransaction") return new Promise<Hex>(() => {});
        throw new Error(`unexpected ${r.method}`);
      },
    };
    let state: PanelState = { ...PANEL_START, voucher: v, step: "claim" };
    const store = { get: () => state, set: (p: Partial<PanelState>) => void (state = { ...state, ...p }) };
    const act = panelActions(store, { rec: ETH, account: ME, reader: chainFor({ counted: () => [], receipt: () => "none" }) as never, connect: () => {}, wallet: () => wallet as never, wait: () => new Promise(() => {}), claims: la, now: T.now });
    la.subscribe(() => act.heldChanged());
    void act.claim();
    await flush();
    expect(state).toMatchObject({ step: "sending", wait: "wallet", tx: null });
    const id = state.id!;
    lb.fresh();
    expect(lb.unlockable(id)).toBe(false);
    T.go(LIVE_MS + 1);
    expect(lb.unlockable(id)).toBe(true);
    expect(lb.unlock(id, null)?.status).toBe("unlocked");
    T.deliver();
    expect(state).toMatchObject({ id, step: "sending", wait: "wallet", tx: null });
    const html = draw(PanelView, { rec: ETH, account: ME, s: state, act });
    expect(claimOn(html)).toBe(false);
    expect(html).not.toMatch(/Unlocked on your word/);
    expect(la.locked(1, ME, "claim")).toBe(true);
  });

  it("a -32603 from the wallet after it was asked for the claim: pending, in words that say it cannot be told whether it sent, with no Claim; the unlock 60 s later; a 4001 is refused at once", async () => {
    for (const code of [-32603, 4001]) {
      const T = twoTabs();
      const claims = T.mk("A");
      const wallet = {
        async request(r: { method: string }) {
          if (r.method === "eth_chainId") return "0x1";
          if (r.method === "eth_accounts") return [ME];
          if (r.method === "eth_sendTransaction") throw Object.assign(new Error("Internal JSON-RPC error."), { code });
          throw new Error(`unexpected ${r.method}`);
        },
      };
      let state: PanelState = { ...PANEL_START, voucher: v, step: "claim" };
      const store = { get: () => state, set: (p: Partial<PanelState>) => void (state = { ...state, ...p }) };
      const act = panelActions(store, { rec: ETH, account: ME, reader: chainFor({ counted: () => [], receipt: () => "none" }) as never, connect: () => {}, wallet: () => wallet as never, wait: () => new Promise(() => {}), claims, now: T.now });
      claims.subscribe(() => act.heldChanged());
      await act.claim();
      let html = draw(PanelView, { rec: ETH, account: ME, s: state, act });
      if (code === 4001) {
        expect(state).toMatchObject({ step: "claim", id: null });
        expect(claimOn(html)).toBe(true);
        expect(claims.locked(1, ME, "claim")).toBe(false);
        continue;
      }
      expect(state).toMatchObject({ step: "sending", wait: "erred", noRequest: false, tx: null });
      expect(html).toContain(ERRED_WORDS);
      expect(claimOn(html)).toBe(false);
      expect(html).not.toContain("Unlock: my wallet shows no request");
      expect(claims.locked(1, ME, "claim")).toBe(true);
      T.go(ASK_UNLOCK_MS + 1);
      act.heldChanged();
      expect(state.noRequest).toBe(true);
      html = draw(PanelView, { rec: ETH, account: ME, s: state, act });
      expect(html).toContain("Unlock: my wallet shows no request");
    }
  });

  it("human-step F1, an orphaned read already on screen: a claim shown as being read in another tab, whose tab then goes away, says a claim was being prepared elsewhere and offers the unlock 60 s later: the panel never freezes", async () => {
    const T = twoTabs();
    const la = T.mk("A");
    const lb = T.mk("B");
    const e = la.open({ chainId: 1, account: ME, kind: "claim", voucher: v, asked: false });
    let state: PanelState = { ...PANEL_START };
    const store = { get: () => state, set: (p: Partial<PanelState>) => void (state = { ...state, ...p }) };
    const wallet = () => {
      throw new Error("never asked");
    };
    const act = panelActions(store, { rec: ETH, account: ME, reader: chainFor({ counted: () => [], receipt: () => "none" }) as never, connect: () => {}, wallet: wallet as never, wait: () => new Promise(() => {}), claims: lb, now: T.now });
    lb.subscribe(() => act.heldChanged());
    await act.start();
    expect(state).toMatchObject({ id: e.id, step: "sending", wait: "reading" });
    la.leave();
    T.deliver();
    expect(state).toMatchObject({ id: e.id, step: "sending", wait: "orphan", noRequest: false });
    let html = draw(PanelView, { rec: ETH, account: ME, s: state, act });
    expect(html).toContain(ORPHAN_WORDS);
    expect(html).not.toMatch(/being read on the chain/);
    expect(claimOn(html)).toBe(false);
    T.go(ASK_UNLOCK_MS + 1);
    act.heldChanged();
    expect(state.noRequest).toBe(true);
    html = draw(PanelView, { rec: ETH, account: ME, s: state, act });
    expect(html).toContain("Unlock: my wallet shows no request");
    await act.unlock();
    expect(state).toMatchObject({ id: null, step: "claim" });
    expect(claimOn(draw(PanelView, { rec: ETH, account: ME, s: state, act }))).toBe(true);
  });

  // ---- the tenth review of G-D4 (2026-11-25) ----

  const panelOn = (rec: typeof ETH | typeof REC, wallet: unknown, claims: Ledger, now: () => number, voucher = v) => {
    let state: PanelState = { ...PANEL_START, voucher, step: "claim" };
    const store = { get: () => state, set: (p: Partial<PanelState>) => void (state = { ...state, ...p }) };
    const act = panelActions(store, { rec, account: ME, reader: chainFor({ counted: () => [], receipt: () => "none" }) as never, connect: () => {}, wallet: () => wallet as never, wait: () => new Promise(() => {}), claims, now });
    claims.subscribe(() => act.heldChanged());
    return { act, get: () => state, html: () => draw(PanelView, { rec, account: ME, s: state, act }) };
  };
  const potVoucher = { ok: true as const, again: true, step: { to: BADGES, data: claimData({ deadline: NOW + 3600n }) } };

  it("money-network: a wallet error after the wallet was asked (not a code-4001 refusal), on both networks: ERRED_WORDS and the wallet's own words, quoted short, never 'Nothing was sent' or 'You declined it'; a rejection message with no rejection code is said as that", async () => {
    const errors: [unknown, string][] = [
      [{ code: -32000, message: "insufficient funds for gas * price + value" }, "Your wallet said: insufficient funds for gas * price + value"],
      [{ code: -32603, message: "gas required exceeds allowance (0)" }, "Your wallet said: gas required exceeds allowance (0)"],
      [{ code: -32603, message: "User rejected the request." }, "Your wallet said it was rejected, but gave no rejection code, so we cannot be sure"],
      [{ code: -32000, message: "MetaMask Tx Signature: User denied transaction signature." }, "gave no rejection code"],
      [{ code: -32002, message: "Request of type 'eth_sendTransaction' already pending" }, "Your wallet said: Request of type"],
    ];
    for (const [rec, chain, voucher] of [
      [ETH, "0x1", v],
      [REC, "0x515", potVoucher],
    ] as const) {
      for (const [error, words] of errors) {
        const T = twoTabs();
        const claims = T.mk("A");
        const wallet = {
          async request(r: { method: string }) {
            if (r.method === "eth_chainId") return chain;
            if (r.method === "eth_accounts") return [ME];
            if (r.method === "eth_sendTransaction") throw error;
            throw new Error(`unexpected ${r.method}`);
          },
        };
        const p = panelOn(rec, wallet, claims, T.now, voucher as never);
        await p.act.claim();
        const name = `${rec.chainName}: ${JSON.stringify(error)}`;
        expect(p.get(), name).toMatchObject({ step: "sending", wait: "erred", tx: null, noRequest: false });
        let html = p.html();
        expect(html, name).toContain(ERRED_WORDS);
        expect(html, name).toContain(words);
        expect(html, name).not.toMatch(/[Nn]othing was sent|You declined it/);
        // the unlock's words never promise a button that is not drawn: when it appears, counted down
        expect(html, name).toContain(`${ERRED_WORDS} If your wallet shows nothing, an unlock appears here in 60 s.`);
        expect(html, name).not.toContain("you can unlock it");
        expect(html, name).not.toContain("Unlock: my wallet shows no request");
        T.go(30_000);
        html = p.html();
        expect(html, name).toContain("an unlock appears here in 30 s.");
        T.go(30_001);
        p.act.heldChanged();
        html = p.html();
        expect(html, name).toContain(`${ERRED_WORDS} If your wallet shows nothing, you can unlock it.`);
        expect(html, name).toContain("Unlock: my wallet shows no request");
        expect(html, name).toContain(words);
      }
    }
  });

  it("walletSaid quotes the wallet short, and a code-less rejection message is never taken as a refusal", () => {
    expect(walletSaid({ code: -32000, message: "insufficient funds for gas * price + value" })).toBe("Your wallet said: insufficient funds for gas * price + value");
    expect(walletSaid({ code: -32603, message: "x".repeat(300) })).toBe(`Your wallet said: ${"x".repeat(140)}…`);
    expect(walletSaid({ shortMessage: "An internal error was received.", message: "long\nlong" })).toBe("Your wallet said: An internal error was received.");
    expect(walletSaid({ code: -32603, message: "User rejected the request." })).toBe(
      "Your wallet said it was rejected, but gave no rejection code, so we cannot be sure; check your wallet's activity before you unlock it.",
    );
    expect(walletSaid({})).toBe("Your wallet gave no reason.");
    expect(unlockWords(true, 5000)).toBe("If your wallet shows nothing, you can unlock it.");
    expect(unlockWords(false, 59_001)).toBe("If your wallet shows nothing, an unlock appears here in 60 s.");
    expect(LOST_WORDS).not.toMatch(/unlock/);
    expect(ORPHAN_WORDS).not.toMatch(/unlock/);
    expect(ERRED_WORDS).not.toMatch(/unlock/);
    expect(OTHER_TAB_WORDS).toBe("Another tab or an earlier visit of this page is waiting for your wallet to confirm this. Finish it there.");
  });

  it("an error before the wallet was asked to send (the switch to Ethereum rejected; a 1301 wallet left on Ethereum): nothing is held, Claim is back with the page's own words that nothing was sent, on both networks", async () => {
    for (const [rec, chain, voucher, words] of [
      [ETH, "0x515", v, "Switch your wallet to Ethereum (chain 1) and try again: nothing was sent."],
      [REC, "0x1", potVoucher, "Your wallet is on chain 1. Switch it to Unichain Sepolia (chain 1301) first: nothing was sent."],
    ] as const) {
      const T = twoTabs();
      const claims = T.mk("A");
      const asked: string[] = [];
      const wallet = {
        async request(r: { method: string }) {
          asked.push(r.method);
          if (r.method === "eth_chainId") return chain;
          if (r.method === "eth_accounts") return [ME];
          if (r.method === "wallet_switchEthereumChain") throw { code: 4001, message: "User rejected the request." };
          throw new Error(`unexpected ${r.method}`);
        },
      };
      const p = panelOn(rec, wallet, claims, T.now, voucher as never);
      await p.act.claim();
      expect(asked, rec.chainName).not.toContain("eth_sendTransaction");
      expect(p.get(), rec.chainName).toMatchObject({ step: "claim", id: null, wait: null, msg: words });
      expect(claimOn(p.html()), rec.chainName).toBe(true);
      expect(claims.locked(rec.chainId, ME, "claim"), rec.chainName).toBe(false);
      expect(claims.pending(rec.chainId, ME, "claim"), rec.chainName).toEqual([]);
    }
  });

  it("words-tests nit (eleventh review): while the wallet is asked to SWITCH to Ethereum the panel says so, not 'confirm', offers no 'no request' unlock however long, and its Cancel drops the claim: a late switch then sends nothing", async () => {
    const T = twoTabs();
    const claims = T.mk("A");
    const asked: string[] = [];
    let chain = "0x515";
    let approve: () => void = () => {};
    const wallet = {
      async request(r: { method: string }) {
        asked.push(r.method);
        if (r.method === "eth_chainId") return chain;
        if (r.method === "eth_accounts") return [ME];
        if (r.method === "wallet_switchEthereumChain") return new Promise<null>((ok) => (approve = () => ((chain = "0x1"), ok(null))));
        if (r.method === "eth_sendTransaction") return HASH;
        throw new Error(`unexpected ${r.method}`);
      },
    };
    const p = panelOn(ETH, wallet, claims, T.now);
    const flow = p.act.claim();
    await flush();
    expect(p.get()).toMatchObject({ step: "sending", wait: "switch", tx: null, noRequest: false });
    expect(claims.get(p.get().id)?.askedAt).toBeNull();
    T.go(90_000);
    p.act.heldChanged();
    let html = p.html();
    expect(html).toContain(SWITCH_WORDS);
    expect(html).not.toContain(IN_WALLET_WORDS);
    expect(html).not.toContain("Unlock: my wallet shows no request");
    expect(html).toMatch(/<button[^>]*>Cancel<\/button>/);
    p.act.cancelSwitch();
    expect(p.get()).toMatchObject({ step: "claim", id: null, wait: null });
    expect(claimOn(p.html())).toBe(true);
    approve();
    await flow;
    expect(asked).not.toContain("eth_sendTransaction");
    expect(claims.locked(1, ME, "claim")).toBe(false);
    html = p.html();
    expect(html).not.toContain(UNLOCKED_BEFORE_SEND);
  });

  it("the switch done, the wallet is asked to send: only then is the claim's askedAt set, and its 'no request' unlock counted 60 s from that ask", async () => {
    const T = twoTabs();
    const claims = T.mk("A");
    let chain = "0x515";
    let approve: () => void = () => {};
    const wallet = {
      async request(r: { method: string }) {
        if (r.method === "eth_chainId") return chain;
        if (r.method === "eth_accounts") return [ME];
        if (r.method === "wallet_switchEthereumChain") return new Promise<null>((ok) => (approve = () => ((chain = "0x1"), ok(null))));
        if (r.method === "eth_sendTransaction") return new Promise<Hex>(() => {});
        throw new Error(`unexpected ${r.method}`);
      },
    };
    const p = panelOn(ETH, wallet, claims, T.now);
    void p.act.claim();
    await flush();
    T.go(90_000);
    const at = T.now();
    approve();
    await flush();
    expect(p.get()).toMatchObject({ step: "sending", wait: "wallet", tx: null });
    expect(claims.get(p.get().id)?.askedAt).toBe(at);
    expect(p.html()).toContain(IN_WALLET_WORDS.replace("'", "&#x27;"));
    expect(claims.unlockAt(p.get().id)).toBe(at + ASK_UNLOCK_MS);
  });

  it("the legacy blob '{}' locks nothing on the judges' path (1301): Verify is offered and the site is asked", async () => {
    const box = new Map<string, string>([["hook.sends", "{}"]]);
    const storage = {
      get length() {
        return box.size;
      },
      key: (i: number) => [...box.keys()][i] ?? null,
      getItem: (k: string) => box.get(k) ?? null,
      setItem: (k: string, x: string) => void box.set(k, x),
      removeItem: (k: string) => void box.delete(k),
    };
    const claims = sendLedger(() => storage);
    let state: PanelState = { ...PANEL_START };
    const store = { get: () => state, set: (p: Partial<PanelState>) => void (state = { ...state, ...p }) };
    const site = siteSays([{ status: 400, body: { ok: false, reason: "bad-proof" } }, { status: 200, body: { ok: true, app_id: "app_x", action: "a", signal: ME, rp_context: {}, chainId: REC.chainId } }]);
    const act = panelActions(store, { rec: REC, account: ME, reader: chainOf({ human: false }).c as never, connect: () => {}, f: site.f, claims });
    await act.start();
    expect(state.unread).toBeNull();
    expect(verifyOn(draw(PanelView, { rec: REC, account: ME, s: state, act }))).toBe(true);
    await act.begin();
    expect(site.seen.length).toBeGreaterThan(0);
    expect(box.has("hook.sends")).toBe(false);
  });
});

describe("the proof's POST has a time limit", () => {
  const ETH = drawRecord();
  const WORLD_REQ = { ok: true, app_id: "app_x", action: "human", signal: ME.toLowerCase(), rp_context: {}, chainId: 1 };
  const verifyOn = (html: string) => /<button[^>]*data-primary="true"(?![^>]*disabled)[^>]*>Verify with World ID</.test(html);

  it("the site never answers the proof: after the limit the panel says the site did not answer and Verify comes back; a late answer changes nothing", async () => {
    let answer: (r: Response) => void = () => {};
    const asked: string[] = [];
    const f = async (url: string) => {
      asked.push(url);
      if (asked.length === 1) return new Response(JSON.stringify({ ok: false, reason: "bad-proof" }), { status: 400 });
      if (asked.length === 2) return new Response(JSON.stringify(WORLD_REQ), { status: 200 });
      return new Promise<Response>((r) => (answer = r));
    };
    let state: PanelState = { ...PANEL_START };
    const store = { get: () => state, set: (p: Partial<PanelState>) => void (state = { ...state, ...p }) };
    // a ledger over a storage that holds it (twelfth review: on Ethereum no Verify is offered beside the NOT_SAVED words)
    const act = panelActions(store, { rec: ETH, account: ME, reader: {} as never, connect: () => {}, f: f as never, proofWaitMs: 20, claims: memLedger() });
    await act.begin();
    expect(state.step).toBe("world");
    const verifying = act.handleVerify({ p: 1 } as never);
    // World's window closed while the site checks: the panel says so, and no more than the limit
    act.setOpen(false);
    expect(state.msg).toBe(CHECKING_WORDS);
    await expect(verifying).rejects.toThrow(NO_ANSWER_WORDS);
    expect(state).toMatchObject({ step: "idle", msg: NO_ANSWER_WORDS, voucher: null });
    expect(verifyOn(draw(PanelView, { rec: ETH, account: ME, s: state, act }))).toBe(true);
    // the site answers late: the panel stays where it is
    answer(new Response(JSON.stringify({ ok: true, again: false, chainId: 1, badges: BADGES, step: { to: BADGES, data: claimData() } }), { status: 200 }));
    await new Promise((r) => setTimeout(r, 5));
    expect(state).toMatchObject({ step: "idle", voucher: null, msg: NO_ANSWER_WORDS });
  });

  it("the limit is 30 seconds, and CHECKING_WORDS promises no more than that", () => {
    expect(NO_ANSWER_WORDS).toMatch(/^The site did not answer within 30 seconds/);
    expect(NO_ANSWER_WORDS).toMatch(/Verify with World ID/);
    expect(CHECKING_WORDS).not.toMatch(/by itself/);
    expect(CHECKING_WORDS).toMatch(/30 seconds/);
    expect(stripComments(readOurs("components/world-verify.tsx"))).toMatch(/PROOF_WAIT_MS = 30_000/);
  });

  it("beside the panel's unlock, plain words: a wallet that sped up or cancelled the claim is checked first, and unlocking lets you send again", () => {
    const s: PanelState = { ...PANEL_START, step: "unseen", tx: `0x${"55".repeat(32)}`, voucher: null };
    const act = panelActions({ get: () => s, set: () => {} }, { rec: ETH, account: ME, reader: {} as never, connect: () => {}, claims: memLedger() });
    const html = draw(PanelView, { rec: ETH, account: ME, s, act });
    expect(html).toContain(UNLOCK_WORDS);
    expect(html.indexOf(UNLOCK_WORDS)).toBeGreaterThan(html.indexOf("Unlock: I checked my wallet"));
    // and no Verify beside a claim that is not seen, even with no voucher held
    expect(verifyOn(html)).toBe(false);
  });
});

// ---- the eleventh review of G-D4 (2026-11-25) ----

describe("the eleventh review of G-D4 (2026-11-25): the panel on a storage that cannot hold the ledger, the 1301 voucher's claim target, a read pruned by another tab", () => {
  const ETH = drawRecord();
  const NOW = 1_800_000_000n;
  const v = { ok: true as const, again: true, chainId: 1, badges: BADGES, step: { to: BADGES, data: claimData({ deadline: NOW + 3600n }) } };
  const potVoucher = { ok: true as const, again: true, step: { to: BADGES, data: claimData({ deadline: NOW + 3600n }) } };
  const claimOn = (html: string) => /<button[^>]*data-primary="true"(?![^>]*disabled)[^>]*>Claim my badge</.test(html);
  const reader = {
    async getBlock() {
      return { number: 50n, timestamp: NOW };
    },
    async readContract(q: { functionName: string }) {
      if (q.functionName === "isNonceUsed" || q.functionName === "isHuman") return false;
      throw new Error(`not read here: ${q.functionName}`);
    },
    async getTransactionReceipt() {
      throw Object.assign(new Error("not found"), { name: "TransactionReceiptNotFoundError" });
    },
  };
  const sender = (chain: string) => {
    const asked: string[] = [];
    return {
      asked,
      async request(r: { method: string }) {
        asked.push(r.method);
        if (r.method === "eth_chainId") return chain;
        if (r.method === "eth_accounts") return [ME];
        if (r.method === "eth_sendTransaction") return `0x${"55".repeat(32)}`;
        throw new Error(`unexpected ${r.method}`);
      },
    };
  };
  const on = (rec: typeof ETH | typeof REC, claims: Ledger, wallet: unknown, voucher: unknown = v, r: unknown = reader) => {
    let state: PanelState = { ...PANEL_START, voucher: voucher as never, step: "claim" };
    const store = { get: () => state, set: (p: Partial<PanelState>) => void (state = { ...state, ...p }) };
    const act = panelActions(store, { rec, account: ME, reader: r as never, connect: () => {}, wallet: () => wallet as never, wait: () => new Promise(() => {}), claims });
    claims.subscribe(() => act.heldChanged());
    return { act, get: () => state, html: () => draw(PanelView, { rec, account: ME, s: state, act }) };
  };

  it("ledger D3, the badge claim on Ethereum: a storage that cannot hold the ledger (setItem throws, the getter throws, none) asks the wallet nothing, sends nothing and says why; on 1301 (the judges' path) the claim goes on in memory", async () => {
    // eighteenth review: said by what failed (a quota is site data full; a getter that throws, or none, is site data blocked)
    const bad = [
      [() => ({ length: 0, key: () => null, getItem: () => null, setItem: () => void (() => { throw new Error("QuotaExceededError"); })(), removeItem: () => {} }), "full"],
      [
        () => {
          throw new Error("SecurityError");
        },
        "blocked",
      ],
      [() => null, "blocked"],
    ] as const;
    for (const [storage, cause] of bad) {
      const NOT_SAVED_CLAIM_WORDS = notSavedWords(cause, true);
      const w = sender("0x1");
      const p = on(ETH, sendLedger(storage as never), w);
      // the claim carries no value: its own words, never "real ETH" (twelfth review)
      expect(p.html()).toContain(NOT_SAVED_CLAIM_WORDS);
      expect(p.html()).not.toContain("real ETH. Allow");
      expect(claimOn(p.html())).toBe(false);
      await p.act.claim();
      expect(w.asked).not.toContain("eth_sendTransaction");
      expect(w.asked).toEqual([]);
      expect(p.get()).toMatchObject({ step: "claim", id: null, msg: NOT_SAVED_CLAIM_WORDS });
      // said once, not twice (the message and the standing line are the same words)
      expect(p.html().split(NOT_SAVED_CLAIM_WORDS).length - 1).toBe(1);
    }
    const w = sender("0x515");
    const p = on(REC, sendLedger(bad[0][0] as never), w, potVoucher);
    expect(p.html()).not.toContain("This page cannot save what it sends here");
    void p.act.claim();
    for (let i = 0; i < 6; i++) await new Promise((r) => setTimeout(r, 0));
    expect(w.asked).toContain("eth_sendTransaction");
    expect(p.get().tx).toBe(`0x${"55".repeat(32)}`);
    expect(notSavedWords("full")).toBe(
      "This page cannot save what it sends here (site data for access0x1.com is full), so it will not ask your wallet to send real ETH. Free some site data and reload.",
    );
    expect(notSavedWords("blocked", true)).toBe(
      "This page cannot save what it sends here (site data for access0x1.com is blocked), so it will not ask your wallet to send the claim. Allow site data and reload.",
    );
    expect(notSavedWords("unwritten")).toBe(
      "This page cannot save what it sends here (a record written to site data for access0x1.com did not read back as written), so it will not ask your wallet to send real ETH. Reload and try again.",
    );
  });

  it("ledger D3, the claim opened on a storage that then fills (its hash cannot be saved): its own words (the wallet sent it, keep the tab open, never 'reload') stand beside the pending claim, which stays locked", async () => {
    const box = new Map<string, string>();
    let full = false;
    const storage = {
      get length() {
        return box.size;
      },
      key: (i: number) => [...box.keys()][i] ?? null,
      getItem: (k: string) => box.get(k) ?? null,
      setItem: (k: string, x: string) => {
        if (full) throw new Error("QuotaExceededError");
        box.set(k, x);
      },
      removeItem: (k: string) => void box.delete(k),
    };
    const claims = sendLedger(() => storage);
    const w = {
      asked: [] as string[],
      async request(r: { method: string }) {
        this.asked.push(r.method);
        if (r.method === "eth_chainId") return "0x1";
        if (r.method === "eth_accounts") return [ME];
        if (r.method === "eth_sendTransaction") {
          full = true;
          return `0x${"55".repeat(32)}`;
        }
        throw new Error(`unexpected ${r.method}`);
      },
    };
    const p = on(ETH, claims, w);
    void p.act.claim();
    for (let i = 0; i < 6; i++) await new Promise((r) => setTimeout(r, 0));
    expect(w.asked).toContain("eth_sendTransaction");
    expect(claims.durable()).toBe(false);
    expect(claims.locked(1, ME, "claim")).toBe(true);
    const html = p.html();
    expect(html).toContain(`sent this badge claim (hash <code>0x${"55".repeat(32)}</code>`);
    expect(html).toContain("but this page could not save it. Keep this tab open until it is seen on the chain; do not reload or clear site data.");
    expect(html).not.toMatch(/Allow site data|will not ask your wallet|real ETH/);
    expect(claimOn(html)).toBe(false);
  });

  it("money-network/words-tests nit: the 1301 voucher (potFits) is refused when its claim goes to anything but the record's badges, as the draw's is", async () => {
    const elsewhere = { ...potVoucher, step: { ...potVoucher.step, to: OTHER } };
    const first = siteSays([{ status: 200, body: elsewhere }]);
    expect(await startPotVerify(ME, REC, first.f)).toEqual({ kind: "problem", words: expect.stringMatching(/another network or other badges/) });
    const good = siteSays([{ status: 200, body: potVoucher }]);
    expect(await startPotVerify(ME, REC, good.f)).toMatchObject({ kind: "voucher" });
    const proof = siteSays([{ status: 200, body: elsewhere }]);
    await expect(potProofVoucher(ME, { p: 1 }, REC, proof.f)).rejects.toThrow(/another network or other badges/);
    const none = siteSays([{ status: 200, body: potVoucher }]);
    expect(await startPotVerify(ME, partRRecord({ badges: null }), none.f)).toMatchObject({ kind: "problem" });
  });

  it("ledger/words-tests F2b: a held voucher read pruned by another tab after a frozen day: the later ask sends nothing and says the claim waited more than a day, never 'This send was unlocked'", async () => {
    const box = new Map<string, string>();
    let t = 1_700_000_000_000;
    const storage = {
      get length() {
        return box.size;
      },
      key: (i: number) => [...box.keys()][i] ?? null,
      getItem: (k: string) => box.get(k) ?? null,
      setItem: (k: string, x: string) => void box.set(k, x),
      removeItem: (k: string) => void box.delete(k),
    };
    const la = sendLedger(() => storage, undefined, () => t, { tab: "A", timer: () => () => {} });
    const lb = sendLedger(() => storage, undefined, () => t, { tab: "B", timer: () => () => {} });
    let wake: () => void = () => {};
    const frozen = {
      ...reader,
      async getBlock() {
        await new Promise<void>((r) => (wake = r));
        return { number: 50n, timestamp: NOW };
      },
    };
    const w = sender("0x1");
    const p = on(ETH, la, w, v, frozen);
    const flow = p.act.claim();
    await new Promise((r) => setTimeout(r, 0));
    const id = p.get().id!;
    expect(la.get(id)).toMatchObject({ status: "pending", askedAt: null });
    // A's page sleeps a day with the read open; tab B prunes the read
    t += 86_400_000 + 60_000;
    lb.fresh();
    wake();
    await flow;
    expect(w.asked).not.toContain("eth_sendTransaction");
    expect(p.get()).toMatchObject({ step: "claim", id: null, msg: WAITED_WORDS });
    expect(p.html()).not.toContain(UNLOCKED_BEFORE_SEND);
    expect(WAITED_WORDS).toBe("This claim waited more than a day. Press Claim my badge to start it again.");
    expect(claimOn(p.html())).toBe(true);
  });
  // ---- the twelfth review of G-D4 (2026-11-25) ----

  /** A wallet on Unichain Sepolia whose switch to Ethereum is held open until approved. */
  const switcher = () => {
    const ctl = { asked: [] as string[], chain: "0x515", approve: () => {} };
    return {
      ctl,
      async request(r: { method: string }) {
        ctl.asked.push(r.method);
        if (r.method === "eth_chainId") return ctl.chain;
        if (r.method === "eth_accounts") return [ME];
        if (r.method === "wallet_switchEthereumChain") return new Promise<null>((ok) => (ctl.approve = () => ((ctl.chain = "0x1"), ok(null))));
        if (r.method === "eth_sendTransaction") return `0x${"55".repeat(32)}`;
        throw new Error(`unexpected ${r.method}`);
      },
    };
  };
  const settle = async () => {
    for (let i = 0; i < 8; i++) await new Promise((r) => setTimeout(r, 0));
  };
  const fillable = () => {
    const box = new Map<string, string>();
    const ctl = { full: false, box };
    const storage = {
      get length() {
        return box.size;
      },
      key: (i: number) => [...box.keys()][i] ?? null,
      getItem: (k: string) => box.get(k) ?? null,
      setItem: (k: string, x: string) => {
        if (ctl.full) throw new Error("QuotaExceededError");
        box.set(k, x);
      },
      removeItem: (k: string) => void box.delete(k),
    };
    return { ctl, storage };
  };

  it("money-network: the storage fills during the claim's switch prompt: approved, the claim is not sent, it is dropped, and the panel says it cannot save the claim", async () => {
    const st = fillable();
    const claims = sendLedger(() => st.storage);
    const w = switcher();
    const p = on(ETH, claims, w);
    void p.act.claim();
    await settle();
    expect(p.get()).toMatchObject({ wait: "switch" });
    st.ctl.full = true;
    w.ctl.approve();
    await settle();
    expect(w.ctl.asked).not.toContain("eth_sendTransaction");
    expect(p.get()).toMatchObject({ step: "claim", id: null, msg: notSavedWords("full", true) });
    expect(claims.pending(1, ME, "claim")).toEqual([]);
    expect(claimOn(p.html())).toBe(false);
  });

  it("words-tests nit: a claim stopped right before the send whose key turned unreadable meanwhile says it was stopped, never that it waited a day (that is said only for a claim gone or pruned)", async () => {
    const st = fillable();
    const claims = sendLedger(() => st.storage);
    const w = switcher();
    const p = on(ETH, claims, w);
    void p.act.claim();
    await settle();
    const id = p.get().id!;
    st.ctl.box.set(`hook.sends.${id}`, "{garbled");
    w.ctl.approve();
    await settle();
    expect(w.ctl.asked).not.toContain("eth_sendTransaction");
    expect(p.get().msg).toBe(STOPPED_BEFORE_SEND);
    expect(p.html()).not.toContain(WAITED_WORDS);
  });

  it("twentieth review (the badge claim over a storage that does not keep what it is given, the probe key still holding): durable() is true now, but the claim's own record did not read back, so the wallet is asked nothing and the panel on its own page says why, by that cause", async () => {
    const st = fillable();
    const forgetful = { ...st.storage, setItem: (k: string, x: string) => void (k.startsWith("hook.sends.") ? undefined : st.ctl.box.set(k, x)) };
    const claims = sendLedger(() => forgetful as never);
    const w = switcher();
    const p = on(ETH, claims, w);
    expect(claims.durable()).toBe(true);
    await p.act.claim();
    await settle();
    expect(w.ctl.asked).toEqual([]);
    expect(p.get()).toMatchObject({ step: "claim", id: null, msg: notSavedWords("unwritten", true) });
    expect(claims.pending(1, ME, "claim")).toEqual([]);
    expect(p.html()).toContain(notSavedWords("unwritten", true));
  });

  it("words-tests nit: on Ethereum, Verify is not offered beside the claim's NOT_SAVED words; on 1301 it is", () => {
    const quota = { length: 0, key: () => null, getItem: () => null, setItem: () => void (() => { throw new Error("QuotaExceededError"); })(), removeItem: () => {} };
    const verifyOn = (html: string) => /<button[^>]*data-primary="true"(?![^>]*disabled)[^>]*>Verify with World ID</.test(html);
    for (const [rec, says] of [
      [ETH, true],
      [REC, false],
    ] as const) {
      const claims = sendLedger(() => quota as never);
      const s: PanelState = { ...PANEL_START };
      const act = panelActions({ get: () => s, set: () => {} }, { rec, account: ME, reader: reader as never, connect: () => {}, claims });
      const html = draw(PanelView, { rec, account: ME, s, act });
      expect(html.includes(notSavedWords("full", true)), rec.chainName).toBe(says);
      expect(verifyOn(html), rec.chainName).toBe(!says);
    }
  });

  it("human-step nit (1301, eighteenth review): a wallet World counted before, on any network, is told this is its badge for this network with no new check, never 'the same badge, signed again' for its first badge here", () => {
    for (const rec of [REC, drawRecord()]) {
      const claims = memLedger();
      const s: PanelState = { ...PANEL_START, step: "claim", voucher: { ok: true, again: true, chainId: rec.chainId, step: { to: ME as `0x${string}`, data: "0xabcd" } } };
      const act = panelActions({ get: () => s, set: () => {} }, { rec, account: ME, reader: reader as never, connect: () => {}, claims });
      const html = draw(PanelView, { rec, account: ME, s, act });
      expect(html, rec.chainName).toContain(`World counted this wallet before: this is its badge for ${rec.chainName}, with no new check.`);
      expect(html, rec.chainName).not.toContain("the same badge");
    }
  });

  // ---- the thirteenth review of G-D4 (2026-11-25) ----

  it("human-step nit (Cancel scoped to its own claim): a claim cancelled while its voucher read hung, whose read then fails, never writes its words onto the panel, not even for a moment, while a newer claim is in the wallet", async () => {
    let t = 1_000_000;
    const claims = memLedger(() => t);
    let fail: (e: Error) => void = () => {};
    let first = true;
    const r = {
      ...reader,
      async getBlock() {
        if (first) {
          first = false;
          await new Promise<void>((_, no) => (fail = no));
        }
        return { number: 50n, timestamp: NOW };
      },
    };
    const asked: string[] = [];
    const wallet = {
      async request(q: { method: string }) {
        asked.push(q.method);
        if (q.method === "eth_chainId") return "0x1";
        if (q.method === "eth_accounts") return [ME];
        if (q.method === "eth_sendTransaction") return new Promise(() => {});
        throw new Error(`unexpected ${q.method}`);
      },
    };
    let state: PanelState = { ...PANEL_START, voucher: v as never, step: "claim" };
    const said: unknown[] = [];
    const store = {
      get: () => state,
      set: (p: Partial<PanelState>) => {
        said.push(p.msg);
        state = { ...state, ...p };
      },
    };
    const act = panelActions(store, { rec: ETH, account: ME, reader: r as never, connect: () => {}, wallet: () => wallet as never, wait: () => new Promise(() => {}), claims, now: () => t });
    claims.subscribe(() => act.heldChanged());
    void act.claim();
    await settle();
    expect(state.wait).toBe("ready");
    t += 10_000;
    act.cancelSwitch();
    expect(state.id).toBeNull();
    void act.claim();
    await settle();
    expect(asked).toContain("eth_sendTransaction");
    expect(state.wait).toBe("wallet");
    fail(new Error("node down"));
    await settle();
    expect(said.filter((m) => typeof m === "string" && /could not be read/.test(m))).toEqual([]);
    expect(state.wait).toBe("wallet");
  });

  // THE TWENTY-FIRST REVIEW (2026-11-26): A REFUSED PRESS IS NEVER SILENT, whatever the cause and whatever other sends are unsaved
  /** A storage whose writes are capped (key and value lengths, as a browser's quota): over the cap a write throws a quota error; and one that
   *  drops the ledger's writes without a word (`forgetful`, the probe key still holding). */
  const cappedStorage = () => {
    const box = new Map<string, string>();
    const ctl = { cap: Infinity, forgetful: false };
    const used = () => [...box].reduce((n, [k, x]) => n + k.length + x.length, 0);
    const storage = {
      get length() {
        return box.size;
      },
      key: (i: number) => [...box.keys()][i] ?? null,
      getItem: (k: string) => box.get(k) ?? null,
      setItem: (k: string, x: string) => {
        const before = box.get(k);
        const after = used() - (before === undefined ? 0 : k.length + before.length) + k.length + x.length;
        if (after > ctl.cap) throw Object.assign(new Error("The quota has been exceeded."), { name: "QuotaExceededError", code: 22 });
        if (ctl.forgetful && k.startsWith("hook.sends.")) return;
        box.set(k, x);
      },
      removeItem: (k: string) => void box.delete(k),
    };
    return { box, ctl, used, storage };
  };

  it("twenty-first review (quota.ts, site data nearly full, on the panel's own Ethereum page): the probe fits but the claim's own record does not (a quota error: fault 'full', durable() true): the wallet is asked nothing, and the panel says so beside the button, naming the cause", async () => {
    const st = cappedStorage();
    const claims = sendLedger(() => st.storage as never);
    st.box.set("other.site.data", "x".repeat(4000));
    st.ctl.cap = st.used() + 200;
    const w = sender("0x1");
    const p = on(ETH, claims, w);
    expect(claims.durable()).toBe(true);
    await p.act.claim();
    expect(w.asked).toEqual([]);
    expect(claims.pending(1, ME, "claim")).toEqual([]);
    expect([claims.durable(), claims.fault()]).toEqual([true, "full"]);
    const html = p.html();
    expect(html).toContain(notSavedWords("full", true));
    expect(html.split(notSavedWords("full", true)).length - 1).toBe(1);
    expect(html).toContain("(site data for access0x1.com is full)");
  });

  it("twenty-first review (forgetful-other.ts on the panel's own Ethereum page): another wallet's tip hash is not held (the ledger's writes dropped, the probe key holding); this wallet's claim is refused for its own record: asked nothing, and the panel says so by its cause, with no reload advice while that tip is unsaved", async () => {
    const st = cappedStorage();
    const claims = sendLedger(() => st.storage as never);
    const tip = { name: "tip", to: ME, data: "0x1234", value: 10n ** 16n, suffix: null, words: "w" } as never;
    const x = claims.open({ chainId: 1, account: OTHER, kind: "jar", call: tip, asked: false }).id;
    expect(claims.lastGate(x, { durable: true })).toBe("ok");
    st.ctl.forgetful = true;
    claims.hashed(x, `0x${"44".repeat(32)}`);
    claims.answered(x);
    expect(claims.unsavedSends(1).map((e) => e.id)).toEqual([x]);
    const w = sender("0x1");
    const p = on(ETH, claims, w);
    await p.act.claim();
    expect(w.asked).toEqual([]);
    expect(claims.pending(1, ME, "claim")).toEqual([]);
    const html = p.html();
    const words = notSavedWords("unwritten", true, true);
    expect(html).toContain(words);
    expect(html.split(words).length - 1).toBe(1);
    expect(html).toContain("did not read back as written");
    expect(html).toContain("sent this tip (hash");
    expect(html).not.toMatch(/and reload|Reload and try again/);
  });
});

describe("the fifteenth review of G-D4 (2026-11-25): an unsaved send's words by its state, the page-wide line's unlock and failed read, the account pin's empty answers, a page that waited too long", () => {
  const X = "0x00000000000000000000000000000000000000e1";
  const base = { id: "x", chainId: 1, account: X, hash: null, at: 1, status: "pending" as const };
  const tip = { ...base, kind: "jar" as const, call: { name: "tip" } };
  const of = (name: string) => ({ ...base, kind: "jar" as const, call: { name } });
  const claimE = { ...base, kind: "claim" as const };

  it("money-network/words-tests nit (a never-asked unsaved send: the gate can never send it, sixteenth review): said as stopped, nothing sent, cancel a network prompt; never 'finish', 'being prepared' or 'waiting'", async () => {
    const { unsavedAskWords } = await import("../components/world-verify");
    const w = unsavedAskWords({ ...tip, askedAt: null }, { here: false, held: true });
    expect(w).toBe(
      `A tip from wallet ${X} was stopped before your wallet was asked to send it, because this page could not save it. Nothing was sent; if your wallet shows a network prompt, cancel it.`,
    );
    expect(w).not.toMatch(/waiting|Answer it|[Ff]inish|being prepared/);
  });

  it("words-tests/human-step (hashless unsaved line worded by state): asked, the wallet's promise held here → waiting in your wallet, answer it; 'switch back' only for another wallet", async () => {
    const { unsavedAskWords } = await import("../components/world-verify");
    expect(unsavedAskWords({ ...tip, askedAt: 5 }, { here: false, held: true })).toBe(
      `A tip from wallet ${X} is waiting in your wallet, and this page could not save it. Answer it in your wallet (switch back to ${X} to see it here); do not reload until it is answered.`,
    );
    expect(unsavedAskWords({ ...tip, askedAt: 5 }, { here: true, held: true })).toBe(
      `A tip from wallet ${X} is waiting in your wallet, and this page could not save it. Answer it in your wallet; do not reload until it is answered.`,
    );
  });

  it("ledger/money-network (hashless unsaved line worded by state): erred → the ERRED words, the wallet's own reason quoted, the unlock as the way out; never 'waiting' or 'answer it'", async () => {
    const { unsavedAskWords } = await import("../components/world-verify");
    const said = walletSaid(new Error("insufficient funds for gas"));
    const early = unsavedAskWords({ ...tip, askedAt: 5, erred: true }, { here: false, held: false, said, offered: false, left: 30_000 });
    // sixteenth review: the wallet's quoted reason ends its sentence before the next one
    expect(early).toBe(`A tip from wallet ${X} was asked, and this page could not save it. ${ERRED_WORDS} Your wallet said: insufficient funds for gas. If your wallet shows nothing, an unlock appears here in 30 s.`);
    expect(unsavedAskWords({ ...tip, askedAt: 5, erred: true }, { here: false, held: false, said: "Your wallet said: no.", offered: true })).toContain("Your wallet said: no. If your wallet");
    const late = unsavedAskWords({ ...tip, askedAt: 5, erred: true }, { here: true, held: false, said, offered: true, left: 0 });
    expect(late).toContain("If your wallet shows nothing, you can unlock it.");
    for (const x of [early, late]) expect(x).not.toMatch(/waiting|Answer it|answer it/);
  });

  it("words-tests (hashless unsaved line worded by state): asked by another tab or an earlier visit (a copy only read here) → the LOST words and the unlock", async () => {
    const { unsavedAskWords } = await import("../components/world-verify");
    const x = unsavedAskWords({ ...tip, askedAt: 5 }, { here: false, held: false, offered: false, left: null });
    expect(x).toBe(`A tip from wallet ${X} was asked by another tab or an earlier visit, and this page could not save it. ${LOST_WORDS} If your wallet shows nothing, an unlock appears here in a moment.`);
    expect(x).not.toMatch(/is waiting|Answer it/);
  });

  it("human-step nit (the hashless unsaved line names the kind): tip, entry, close, badge claim; 'send' only for a call the page has no name for", async () => {
    const { unsavedAskWords } = await import("../components/world-verify");
    const say = (e: Parameters<typeof unsavedAskWords>[0]) => unsavedAskWords(e, { here: true, held: true });
    expect(say({ ...of("tip"), askedAt: 5 })).toMatch(/^A tip from wallet/);
    expect(say({ ...of("enter"), askedAt: 5 })).toMatch(/^An entry from wallet/);
    expect(say({ ...of("close"), askedAt: 5 })).toMatch(/^A close from wallet/);
    expect(say({ ...claimE, askedAt: 5 })).toMatch(/^A badge claim from wallet/);
    expect(say({ ...claimE, askedAt: null })).toMatch(/^A badge claim from wallet .* was stopped before your wallet was asked/);
  });

  it("words-tests (page-wide lines): the hashless line's unlock is drawn only where the ledger offers it (60 s rule) and the page does not already offer it beside the same send; a hashed line whose receipt read failed says so", async () => {
    const { UnsavedLines, NO_REQUEST_UNLOCK, CHECK_FAILED_WORDS, CHECKED_UNLOCK } = await import("../components/world-verify");
    const e = { ...tip, askedAt: 5, erred: true as const };
    const ledger = (offer: boolean) => ({ isLive: () => false, unlockable: () => offer, unlockAt: () => (offer ? 0 : 60_000) });
    const props = { sends: [e] as never[], connected: null, checkAgain: () => {}, checking: null, none: new Set<string>(), unlock: () => {}, now: () => 0 };
    expect(draw(UnsavedLines, { ...props, ledger: ledger(false) })).not.toContain(NO_REQUEST_UNLOCK);
    expect(draw(UnsavedLines, { ...props, ledger: ledger(true) })).toContain(`>${NO_REQUEST_UNLOCK}</button>`);
    expect(draw(UnsavedLines, { ...props, ledger: ledger(true), ownUnlock: () => true })).not.toContain(NO_REQUEST_UNLOCK);
    const H = `0x${"44".repeat(32)}` as Hex;
    const hashed = { ...tip, askedAt: 5, hash: H };
    const failed = draw(UnsavedLines, { ...props, sends: [hashed] as never[], failed: new Set(["x"]), none: new Set(["x"]), ledger: ledger(false) });
    expect(failed).toContain(CHECK_FAILED_WORDS);
    expect(failed).not.toContain("Not seen on the chain yet.");
    expect(failed).not.toContain(CHECKED_UNLOCK);
    expect(draw(UnsavedLines, { ...props, sends: [hashed] as never[], none: new Set(["x"]), ledger: ledger(false) })).toContain("Not seen on the chain yet.");
  });

  it("words-tests (sixteenth review, every page-wide unlock carries UNLOCK_WORDS and is drawn only where the ledger offers it): with no hash on the 60 s rule; with a hash only once its own Check again found no receipt (read twice), never while a watch runs or the read failed; a kept copy never, only its Repair", async () => {
    const { UnsavedLines, NO_REQUEST_UNLOCK, CHECKED_UNLOCK, UNLOCK_WORDS, REPAIR_UNLOCK, REPAIR_WORDS, watchingSend } = await import("../components/world-verify");
    const ledger = (o: { offer?: boolean; kept?: boolean } = {}) => ({
      isLive: () => false,
      unlockable: () => !!o.offer,
      unlockAt: () => (o.offer ? 0 : 60_000),
      kept: () => !!o.kept,
      unreadText: () => (o.kept ? "{spoiled" : null),
    });
    const repaired: [string, string][] = [];
    const props = { connected: null, checkAgain: () => {}, checking: null, none: new Set<string>(), unlock: () => {}, repair: (id: string, t: string) => void repaired.push([id, t]), now: () => 0 };
    const words = (html: string) => html.split(UNLOCK_WORDS.replace(/'/g, "&#x27;")).length - 1;
    const hashless = { ...tip, askedAt: 5, erred: true as const };
    let html = draw(UnsavedLines, { ...props, sends: [hashless] as never[], ledger: ledger({ offer: true }) });
    expect(html).toContain(`>${NO_REQUEST_UNLOCK}</button>`);
    expect(words(html)).toBe(1);
    html = draw(UnsavedLines, { ...props, sends: [hashless] as never[], ledger: ledger({ offer: false }) });
    expect(html).not.toContain(NO_REQUEST_UNLOCK);
    expect(words(html)).toBe(0);
    const H = `0x${"44".repeat(32)}` as Hex;
    const hashed = { ...tip, askedAt: 5, hash: H };
    // before its own Check again found nothing: no unlock, whatever the ledger says
    expect(draw(UnsavedLines, { ...props, sends: [hashed] as never[], ledger: ledger({ offer: true }) })).not.toContain(CHECKED_UNLOCK);
    html = draw(UnsavedLines, { ...props, sends: [hashed] as never[], none: new Set(["x"]), ledger: ledger() });
    expect(html).toContain(`>${CHECKED_UNLOCK}</button>`);
    expect(words(html)).toBe(1);
    expect(draw(UnsavedLines, { ...props, sends: [hashed] as never[], none: new Set(["x"]), ledger: ledger(), ownUnlock: () => true })).not.toContain(CHECKED_UNLOCK);
    watchingSend("x", true);
    expect(draw(UnsavedLines, { ...props, sends: [hashed] as never[], none: new Set(["x"]), ledger: ledger() })).not.toContain(CHECKED_UNLOCK);
    watchingSend("x", false);
    // a kept copy: never an unlock, its Repair with its words (drawn even where the page offers the unlock beside the same send)
    for (const [e, own] of [[hashed, false], [hashless, false], [hashed, true], [hashless, true]] as const) {
      html = draw(UnsavedLines, { ...props, sends: [e] as never[], none: new Set(["x"]), ledger: ledger({ offer: true, kept: true }), ownUnlock: () => own });
      expect(html).not.toContain(CHECKED_UNLOCK);
      expect(html).not.toContain(NO_REQUEST_UNLOCK);
      expect(html).not.toContain("you can unlock it");
      expect(html).toContain(`>${REPAIR_UNLOCK}</button>`);
      expect(html).toContain(REPAIR_WORDS);
    }
  });

  it("ledger (repair-full.ts, the page-wide lines, seventeenth review): a kept copy whose last Repair could not write says so beside its Repair button, with a hash or none; never otherwise", async () => {
    const { UnsavedLines, REPAIR_UNLOCK, repairFailedWords } = await import("../components/world-verify");
    const REPAIR_FULL_WORDS = repairFailedWords("full");
    const ledger = (failed: boolean) => ({ isLive: () => false, unlockable: () => false, unlockAt: () => null, kept: () => true, unreadText: () => "{spoiled", repairFailed: () => (failed ? ("full" as const) : null) });
    const props = { connected: null, checkAgain: () => {}, checking: null, none: new Set<string>(), unlock: () => {}, repair: () => {}, now: () => 0 };
    const H = `0x${"44".repeat(32)}` as Hex;
    for (const e of [{ ...tip, askedAt: 5, hash: H }, { ...tip, askedAt: 5 }]) {
      const said = draw(UnsavedLines, { ...props, sends: [e] as never[], ledger: ledger(true) });
      expect(said).toContain(`>${REPAIR_UNLOCK}</button>`);
      expect(said.split(REPAIR_FULL_WORDS).length - 1).toBe(1);
      expect(draw(UnsavedLines, { ...props, sends: [e] as never[], ledger: ledger(false) })).not.toContain(REPAIR_FULL_WORDS);
      // eighteenth review: by its cause, never "full" for a storage that is blocked or a write that did not read back
      for (const [cause, words] of [
        ["blocked", "site data for access0x1.com is blocked"],
        ["unwritten", "the record could not be written back"],
      ] as const) {
        const html = draw(UnsavedLines, { ...props, sends: [e] as never[], ledger: { ...ledger(true), repairFailed: () => cause } });
        expect(html.split(repairFailedWords(cause)).length - 1, cause).toBe(1);
        expect(html, cause).toContain(words);
        expect(html, cause).not.toContain("is full");
      }
    }
  });

  it("human-step nit (the panel's own unlock of a kept claim, sixteenth review): a claim whose key is spoiled and only read here is never offered 'Unlock: I checked my wallet' or the no-request unlock by the panel; it says to repair the record first", async () => {
    const { PanelView, PANEL_START: start, REPAIR_FIRST_WORDS, NO_REQUEST_UNLOCK, CHECKED_UNLOCK } = await import("../components/world-verify");
    const H = `0x${"44".repeat(32)}` as Hex;
    const act = (kept: boolean) => ({ ledger: { kept: () => kept } }) as never;
    const watching = { ...start, id: "x", tx: H, step: "unseen" as const, msg: null };
    expect(draw(PanelView, { rec: REC, account: ME, s: watching, act: act(false) })).toContain(`>${CHECKED_UNLOCK}</button>`);
    let html = draw(PanelView, { rec: REC, account: ME, s: watching, act: act(true) });
    expect(html).not.toContain(CHECKED_UNLOCK);
    expect(html).toContain(REPAIR_FIRST_WORDS);
    const lost = { ...start, id: "x", tx: null, step: "sending" as const, wait: "lost" as const, noRequest: true, unlockAt: 0 };
    expect(draw(PanelView, { rec: REC, account: ME, s: lost, act: act(false) })).toContain(`>${NO_REQUEST_UNLOCK}</button>`);
    html = draw(PanelView, { rec: REC, account: ME, s: lost, act: act(true) });
    expect(html).not.toContain(NO_REQUEST_UNLOCK);
    expect(html).not.toMatch(/you can unlock it|an unlock appears/);
    expect(html).toContain(REPAIR_FIRST_WORDS);
  });

  it("ledger nit (a page frozen for days asks nothing): the last gate's 'waited' is said 'This page waited too long; press <button> again.'", async () => {
    const { passLastGate } = await import("../components/world-verify");
    let t = 1_000;
    const l = sendLedger(() => null, undefined, () => t, { timer: () => () => {} });
    const x = l.open({ chainId: 1, account: X, kind: "jar", call: { name: "tip", to: X, data: "0x", value: 1n, suffix: null, words: "" } as never, asked: false }).id;
    t += 86_400_001;
    expect(() => passLastGate(l, x, { durable: false, claim: false, button: "Tip" })).toThrow("This page waited too long; press Tip again.");
    const y = l.open({ chainId: 1, account: X, kind: "claim", voucher: { ok: true, again: false, step: { to: X, data: "0x" } }, asked: false }).id;
    t += 86_400_001;
    expect(() => passLastGate(l, y, { durable: false, claim: true })).toThrow("This page waited too long; press Claim my badge again.");
  });

  it("words-tests (account pin, failed or empty eth_accounts → nothing sent): an error, [] and a locked wallet (4100) each drop the send and say the account was not shown; only this account passes", async () => {
    const { pinAccount, movedWords } = await import("../components/world-verify");
    const answers: [string, () => Promise<unknown>][] = [
      ["throws", async () => Promise.reject(new Error("boom"))],
      ["[]", async () => []],
      ["locked (4100)", async () => Promise.reject(Object.assign(new Error("not authorized"), { code: 4100 }))],
      ["not an array", async () => ({ 0: X })],
    ];
    for (const [name, answer] of answers) {
      const l = sendLedger();
      const id = l.open({ chainId: 1, account: X, kind: "jar", call: { name: "tip" } as never, asked: false }).id;
      const provider = { request: async () => answer() } as never;
      await expect(pinAccount(provider, X, l, id, "Tip"), name).rejects.toThrow(movedWords(null, X, "Tip"));
      expect(l.get(id)?.status, name).toBe("refused");
    }
    const l = sendLedger();
    const id = l.open({ chainId: 1, account: X, kind: "jar", call: { name: "tip" } as never, asked: false }).id;
    await expect(pinAccount({ request: async () => [X.toUpperCase().replace("0X", "0x")] } as never, X, l, id, "Tip")).resolves.toBeUndefined();
    expect(l.get(id)?.status).toBe("pending");
  });
});

describe("the nineteenth review of G-D4 (2026-11-25): a wallet's answer that is not a hash is a stored fact, said the same everywhere", () => {
  const X = "0x00000000000000000000000000000000000000e1";
  const esc = (t: string) => t.replace(/&/g, "&amp;").replace(/"/g, "&quot;").replace(/'/g, "&#x27;");
  const SAID = 'Your wallet answered with something that is not a transaction hash ("0x1234").';
  const e = { id: "x", chainId: 1, account: X, hash: null, at: 1, status: "pending" as const, kind: "jar" as const, call: { name: "tip" }, askedAt: 5, erred: true as const, badAnswer: '"0x1234"' };

  it("words-tests (the words reconciled with the only way out; twenty-first review: the label agrees with them): the answer quoted, then 'If it shows this send still pending, wait for it there first. If it shows the send done, or shows nothing, you can unlock it.'; before its unlock is drawn, when it appears; its unlock 'Unlock: I checked my wallet's activity'", async () => {
    const P = await import("../components/world-verify");
    expect(P.walletSaid(P.notAHash("0x1234"))).toBe(SAID);
    expect(P.saidOf(e, true)).toBe(SAID);
    expect(P.saidOf(e, false)).toBeNull();
    expect(P.saidOf({ ...e, badAnswer: undefined }, true)).toBeNull();
    expect(P.badAnswerWords(SAID, true, null)).toBe(
      `${SAID} Check your wallet's activity. If it shows this send still pending, wait for it there first. If it shows the send done, or shows nothing, you can unlock it.`,
    );
    expect(P.badAnswerWords(SAID, false, 30_000)).toBe(
      `${SAID} Check your wallet's activity. If it shows this send still pending, wait for it there first. If it shows the send done, or shows nothing, an unlock appears here in 30 s.`,
    );
    expect(P.badAnswerWords(SAID, false, null)).toContain("If it shows the send done, or shows nothing, an unlock appears here in a moment.");
    // twenty-first review: the label is what the person did (checked the wallet's activity), true for both cases the words allow
    expect(P.BAD_ANSWER_UNLOCK).toBe("Unlock: I checked my wallet's activity");
    // the three unlock labels are told apart: the hashed send's receipt-first unlock, the bad answer's, and "no request"
    expect(new Set([P.BAD_ANSWER_UNLOCK, P.CHECKED_UNLOCK, P.NO_REQUEST_UNLOCK]).size).toBe(3);
    expect(P.CHECKED_UNLOCK).toBe("Unlock: I checked my wallet");
    expect(P.NO_REQUEST_UNLOCK).toBe("Unlock: my wallet shows no request");
    // the answer as the ledger stores it: the same text the error carries, bounded
    expect((P.notAHash({ big: "z".repeat(400) }) as Error & { notAHash: string }).notAHash.length).toBe(200);
    expect(P.badAnswerOf(P.notAHash("0x1234"))).toBe('"0x1234"');
    expect(P.badAnswerOf(new Error("insufficient funds"))).toBeUndefined();
  });

  it("words-tests (the UnsavedAskLine branch, from the stored answer alone): the page-wide line says the wallet's answer, the way out, and draws 'Unlock: I checked my wallet' only where the ledger offers it; never 'gave an error' or 'my wallet shows no request'", async () => {
    const P = await import("../components/world-verify");
    const ledger = (offer: boolean) => ({ isLive: () => false, unlockable: () => offer, unlockAt: () => (offer ? 0 : 30_000) });
    const props = { sends: [e] as never[], connected: null, checkAgain: () => {}, checking: null, none: new Set<string>(), unlock: () => {}, now: () => 0 };
    let html = draw(P.UnsavedLines, { ...props, ledger: ledger(true) });
    expect(html).toContain(esc(`A tip from wallet ${X} was asked, and this page could not save it. ${P.badAnswerWords(SAID, true, null)}`));
    expect(html.split(`>${esc(P.BAD_ANSWER_UNLOCK)}</button>`).length - 1).toBe(1);
    // twentieth review: the two unlocks are told apart by label: this line never draws the hashed send's receipt-first unlock
    expect(html).not.toContain(`>${P.CHECKED_UNLOCK}</button>`);
    expect(html).not.toContain(P.NO_REQUEST_UNLOCK);
    expect(html).not.toContain("Your wallet gave an error");
    html = draw(P.UnsavedLines, { ...props, ledger: ledger(false) });
    expect(html).toContain(esc(`A tip from wallet ${X} was asked, and this page could not save it. ${P.badAnswerWords(SAID, false, 30_000)}`));
    expect(html).not.toContain(`>${esc(P.BAD_ANSWER_UNLOCK)}</button>`);
    // an ordinary wallet error (no stored answer): its words and unlock as before
    html = draw(P.UnsavedLines, { ...props, sends: [{ ...e, badAnswer: undefined }] as never[], ledger: ledger(true) });
    expect(html).toContain(esc(P.ERRED_WORDS));
    expect(html).toContain(`>${P.NO_REQUEST_UNLOCK}</button>`);
  });
});

describe("the twenty-first review of G-D4 (2026-11-26): an ended send's words by how it ended; the ended own send's Forget line", () => {
  const X = "0x00000000000000000000000000000000000000e1";
  const H: Hex = `0x${"44".repeat(32)}`;
  const esc = (t: string) => t.replace(/&/g, "&amp;").replace(/"/g, "&quot;").replace(/'/g, "&#x27;");
  const ended = (status: "success" | "reverted") =>
    ({ id: "x", chainId: 1, account: X, hash: H, at: 1, askedAt: 1, status: status === "success" ? "landed" : "refused", kind: "jar", call: { name: "tip" }, end: { status, block: 3n } }) as const;

  it("words-tests: endedNotSavedWords says 'is done' only for a success; a reverted send 'ended (it reverted, only the network fee was spent)'", async () => {
    const P = await import("../components/world-verify");
    expect(P.endedNotSavedWords(ended("success"), H, true)).toBe(
      `The wallet ${X}'s tip (hash ${H}) is done: its final receipt was read here, but this page could not save that, because its record cannot be read. Repair that record to write it back, or forget that record to send again.`,
    );
    const reverted = P.endedNotSavedWords(ended("reverted"), H, true);
    expect(reverted).toBe(
      `The wallet ${X}'s tip (hash ${H}) ended (it reverted, only the network fee was spent): its final receipt was read here, but this page could not save that, because its record cannot be read. Repair that record to write it back, or forget that record to send again.`,
    );
    expect(reverted).not.toContain("is done");
  });

  it("words-tests (ownended.ts, kept=false): the page-wide line of this tab's own ended send says ended and 'Forget that record below to send again.', with no Repair (its Forget is the record's own line)", async () => {
    const P = await import("../components/world-verify");
    const words = P.endedNotSavedWords(ended("success"), H, false);
    expect(words).toBe(
      `The wallet ${X}'s tip (hash ${H}) is done: its final receipt was read here, but this page could not save that, because its record cannot be read. Forget that record below to send again.`,
    );
    const ledger = { isLive: () => false, unlockable: () => false, unlockAt: () => null, kept: () => false, repairable: () => false, unreadText: () => "{spoiled", repairFailed: () => null };
    const html = draw(P.UnsavedLines, { sends: [ended("success")] as never[], connected: X, checkAgain: () => {}, checking: null, none: new Set<string>(), ledger, unlock: () => {}, repair: () => {}, now: () => 0 });
    expect(html).toContain(esc(words));
    expect(html).not.toContain(`>${P.REPAIR_UNLOCK}</button>`);
    expect(html).not.toContain("Keep this tab open");
  });
});

describe("the twenty-second review of G-D4 (2026-11-26): one storage instruction at a time; the Repair line's lock words; a refusal said in the past once nothing holds", () => {
  const P = () => import("../components/world-verify");

  for (const f of ["full", "blocked", "unwritten"] as const)
    for (const claim of [false, true])
      it(`words-tests (hold.py, hold+${f}${claim ? ", the claim" : ""}): while this page holds a send it could not save, the refusal never tells the person to free or clear site data, nor to reload: keep this page open, finish or check that send first`, async () => {
        const p = await P();
        const words = p.notSavedWords(f, claim, true);
        const fix = words.slice(words.indexOf(").") + 2);
        // twenty-third review: keep this tab open, the send is kept here; no storage step at all, not even "free space only after…"
        expect(fix).toContain(p.HOLD_KEEP_WORDS);
        expect(fix).toContain("Finish or check that send first");
        expect(fix).not.toMatch(/\b(free|clear|allow)\b[^.;]*(site data|space)/i);
        expect(fix).not.toMatch(/Free some site data|Allow site data, then try again|and reload|Reload and|change the site data setting/);
        // hold.py: the hold words and the unsaved send's own line never contradict each other
        const contradiction = /free some site data/i.test(words) && (p.NOT_SAVED_AFTER_TAIL.includes("clear site data") || p.NOT_SAVED_CHECK_TAIL.includes("clear site data"));
        expect(contradiction).toBe(false);
      });

  it("words-tests (with nothing held, the words still give the remedy): free or allow site data, or reload, as before", async () => {
    const p = await P();
    expect(p.notSavedWords("full")).toContain("Free some site data and reload.");
    expect(p.notSavedWords("blocked", true)).toContain("Allow site data and reload.");
  });

  it("words-tests (locks.ts): the Repair line's lock words for a draw send name every draw send of that wallet the gate holds (tip, entry, close, expire, prize claim, approval), never 'no other tip'", async () => {
    const p = await P();
    const words = p.keptLocksWords({ kind: "jar", account: "0xab", call: { name: "tip" } });
    for (const name of ["tip", "enter", "close", "expire", "claimPrize", "approve"]) expect(words, name).toContain(p.sendName({ kind: "jar", call: { name } }));
    expect(words).not.toMatch(/no other tip/);
    expect(words).toContain("0xab");
    expect(p.keptLocksWords({ kind: "claim", account: "0xab" })).toContain("badge claim");
  });

  for (const f of ["full", "blocked", "unwritten"] as const)
    for (const claim of [false, true])
      it(`human-step (a refusal once a fresh probe passes and nothing is unsaved, ${f}${claim ? ", the claim" : ""}): said in the past, by the cause it named, with its remedy; never 'cannot save' in the present`, async () => {
        const p = await P();
        const words = p.notSentWords(f, claim);
        expect(words).toMatch(claim ? /^Your claim was not sent: / : /^Nothing was sent: /);
        // twenty-third review: the wallet may have been asked to switch networks and for its accounts, never to send
        expect(words).toContain("so your wallet was not asked to send");
        expect(words).not.toContain("asked nothing");
        expect(words).not.toContain("This page cannot save");
        expect(words).not.toMatch(/\bis (full|blocked)\b/);
        expect(words).toContain(f === "full" ? "was full" : f === "blocked" ? "was blocked" : "did not read back as written");
        // twenty-third review: once the storage holds now (fault() null) the cause is gone: no free or allow advice, only "Press again.";
        // while a write that did not land is still the last word, its remedy
        expect(words).toMatch(/ Press again\.$/);
        expect(words).not.toMatch(/Free|Allow|free|allow/);
        expect(p.notSentWords(f, claim, false)).toMatch(f === "full" ? /If site data is still full, free some, then press again\.$/ : f === "blocked" ? /Allow site data, then press again\.$/ : /Press again\.$/);
        expect(p.isNotSavedWords(words)).toBe(false);
      });
});

describe("the twenty-third review of G-D4 (2026-11-26): no 'free site data' while a send is held, anywhere", () => {
  const P = () => import("../components/world-verify");
  /** a line that tells the person to free, clear, allow or change site data (or space): an instruction, read with every "do not …" left out */
  const advises = (text: string) => /\b(free|clear|allow|change)\b[^.;:]*\b(site data|space|setting)\b/i.test(text.replace(/\bdo not\b[^.;]*/gi, ""));
  /** a line that tells the person not to clear site data, or to keep this tab or page open (what freeing site data would undo) */
  const forbids = (text: string) => /do not[^.;]*clear site data|keep this (tab|page) open/i.test(text);

  it("words-tests (every word table entry against every hold or not-saved line it can be drawn beside, pairwise): no drawn block both tells the person to free, clear or allow site data and not to clear it; no line drawn while this page holds a send it could not save advises it at all", async () => {
    const p = await P();
    const H: Hex = `0x${"44".repeat(32)}`;
    const causes = ["full", "blocked", "unwritten"] as const;
    const e = { kind: "jar" as const, account: "0xab", call: { name: "tip" } };
    // every line the page or the panel can draw while it holds a send it could not save
    const held: [string, string][] = [
      ["NOT_SAVED_AFTER_TAIL", p.NOT_SAVED_AFTER_TAIL],
      ["NOT_SAVED_CHECK_TAIL", p.NOT_SAVED_CHECK_TAIL],
      ["notSavedAfterWords watched", p.notSavedAfterWords(H, "tip", "0xab", true)],
      ["notSavedAfterWords check", p.notSavedAfterWords(H, "tip", "0xab", false)],
      ["OWN_REPAIR_WORDS", p.OWN_REPAIR_WORDS],
      ["REPAIR_WORDS", p.REPAIR_WORDS],
      ["keptLocksWords", p.keptLocksWords(e)],
      ["endedNotSavedWords kept", p.endedNotSavedWords({ ...e, end: { status: "success", block: 1n } }, H, true)],
      ["endedNotSavedWords forget", p.endedNotSavedWords({ ...e, end: { status: "success", block: 1n } }, H, false)],
      ...causes.flatMap((f) => [
        [`repairFailedWords ${f}`, p.repairFailedWords(f)] as [string, string],
        [`notSavedWords hold ${f}`, p.notSavedWords(f, false, true)] as [string, string],
        [`notSavedWords hold claim ${f}`, p.notSavedWords(f, true, true)] as [string, string],
        [`refusedWords hold ${f}`, p.refusedWords(f, false, false, true)] as [string, string],
        [`refusedWords hold now ${f}`, p.refusedWords(f, true, true, true)] as [string, string],
        // the past-tense refusal (drawn once the probe passes and nothing is held, but kept on the page until the next press)
        [`notSentWords ${f}`, p.notSentWords(f)] as [string, string],
        [`notSentWords claim ${f}`, p.notSentWords(f, true)] as [string, string],
      ]),
    ];
    for (const [name, text] of held) expect(advises(text), name).toBe(false);
    for (const [a, ta] of held) for (const [b, tb] of held) expect(advises(ta) && forbids(tb), `${a} beside ${b}`).toBe(false);
    // the remedy is said once nothing is held (the present tense, nothing held): free, allow or reload, as before
    expect(advises(p.notSavedWords("full"))).toBe(true);
    expect(advises(p.notSavedWords("blocked", true))).toBe(true);
  });

  it("words-tests (the reviewer's hold2.py state): a failed Repair ('full') beside its own send's 'do not reload or clear site data' and the hold refusal: the block says keep this tab open, the send is kept here and its record is no longer needed once it ends; nothing says to free site data", async () => {
    const p = await P();
    const block = [p.notSavedAfterWords(`0x${"44".repeat(32)}`, "tip", "0xab", false), p.repairFailedWords("full"), p.notSavedWords("full", false, true)].join(" ");
    expect(block).not.toMatch(/Free some site data|free space|Allow site data/i);
    expect(p.repairFailedWords("full")).toContain("Keep this tab open: the send it could not save is kept here, and its record is no longer needed once it ends.");
    expect(p.repairFailedWords("full")).toContain("site data for access0x1.com is full");
  });

  it("human-step (the past tense with a passing probe): the cause is gone (\"Press again.\" alone) unless a quota error is still the ledger's last write; a block that the probe now passes is gone", async () => {
    const p = await P();
    expect(p.causeGone({ fault: () => null })).toBe(true);
    expect(p.causeGone({ fault: () => "blocked" })).toBe(true);
    expect(p.causeGone({ fault: () => "unwritten" })).toBe(true);
    expect(p.causeGone({ fault: () => "full" })).toBe(false);
    expect(p.refusedWords("blocked", false, false, false, p.causeGone({ fault: () => "blocked" }))).toMatch(/was blocked\), so your wallet was not asked to send\. Press again\.$/);
    expect(p.refusedWords("full", false, false, false, p.causeGone({ fault: () => "full" }))).toMatch(/If site data is still full, free some, then press again\.$/);
  });

  it("human-step (asked nothing): no word table says the wallet 'was asked nothing' where it may have been asked to switch networks or for its accounts", async () => {
    const p = await P();
    for (const f of ["full", "blocked", "unwritten"] as const) for (const claim of [false, true]) expect(p.notSentWords(f, claim)).not.toContain("asked nothing");
  });
});

describe("the twenty-third review of G-D4 (2026-11-26): the badge panel's unlock presses settle before they release", () => {
  const ETH = drawRecord();
  const NOW = 1_800_000_000n;
  const HASH: Hex = `0x${"55".repeat(32)}`;
  const v = { ok: true as const, again: true, chainId: 1, badges: BADGES, step: { to: BADGES, data: claimData({ deadline: NOW + 3600n }) } };
  const notFound = () => Object.assign(new Error("not found"), { name: "TransactionReceiptNotFoundError" });
  const chainFor = (o: { receipt: () => "none" | "success" }) => ({
    async getBlock() {
      return { number: 50n, timestamp: NOW };
    },
    async readContract(q: { functionName: string; args: readonly unknown[] }) {
      if (q.functionName === "isNonceUsed") return false;
      if (q.functionName === "isHuman") return false;
      throw new Error(`not read here: ${q.functionName}`);
    },
    async getTransactionReceipt() {
      if (o.receipt() === "none") throw notFound();
      return { status: "success", blockNumber: 60n };
    },
  });
  /** One storage every tab reads at once, and the page's channel between the tabs (each message reaches every other tab at once). */
  const tabs = () => {
    const box = new Map<string, string>();
    const storage = {
      get length() {
        return box.size;
      },
      key: (i: number) => [...box.keys()][i] ?? null,
      getItem: (k: string) => box.get(k) ?? null,
      setItem: (k: string, x: string) => void box.set(k, x),
      removeItem: (k: string) => void box.delete(k),
    };
    const ears: { name: string; fn: ((e: { data?: unknown }) => void) | null }[] = [];
    const channel = (name: string) => {
      const me = { name, fn: null as ((e: { data?: unknown }) => void) | null };
      ears.push(me);
      return {
        postMessage: (m: unknown) => {
          for (const x of ears) if (x !== me && x.fn) x.fn({ data: JSON.parse(JSON.stringify(m)) });
        },
        addEventListener: (_: "message", fn: (e: { data?: unknown }) => void) => void (me.fn = fn),
      };
    };
    return { box, storage, channel };
  };
  const panel = (claims: Ledger, reader: unknown, now: () => number) => {
    let state: PanelState = { ...PANEL_START };
    const store = { get: () => state, set: (p: Partial<PanelState>) => void (state = { ...state, ...p }) };
    const wallet = () => {
      throw new Error("never asked");
    };
    const act = panelActions(store, { rec: ETH, account: ME, reader: reader as never, connect: () => {}, wallet: wallet as never, wait: async () => {}, claims, now });
    return { act, state: () => state };
  };

  it("ledger (a live holder answers over the channel, the panel's 'no request' unlock): another tab still holds the claim's wallet request (its heartbeat lapsed); the press says 'Checking…' while it settles, writes nothing, then says another open tab holds it; the claim stays held", async () => {
    const d = tabs();
    let t = 1_700_000_000_000;
    const there = sendLedger(() => d.storage, undefined, () => t, { tab: "there", channel: d.channel("there"), timer: () => () => {} });
    const e = there.open({ chainId: 1, account: ME, kind: "claim", voucher: v, asked: true });
    let during: { unlocking?: boolean; unlock?: unknown; view?: string } = {};
    const p = { current: null as ReturnType<typeof panel> | null };
    const claims = sendLedger(() => d.storage, undefined, () => t, {
      tab: "here",
      channel: d.channel("here"),
      timer: () => () => {},
      settle: async () => {
        during = { unlocking: p.current!.state().unlocking, unlock: claims.get(e.id)?.unlock, view: draw(PanelView, { rec: ETH, account: ME, s: p.current!.state(), act: p.current!.act }) };
      },
    });
    claims.fresh();
    t += LIVE_MS + ASK_UNLOCK_MS + 1;
    p.current = panel(claims, chainFor({ receipt: () => "none" }), () => t);
    const { act, state } = p.current;
    await act.start();
    expect(state()).toMatchObject({ id: e.id, wait: "lost", noRequest: true });
    await act.unlock();
    expect(during.unlocking).toBe(true);
    expect(during.unlock).toBeUndefined();
    expect(during.view).toContain("Checking… this page asks its other open tabs about this send before it unlocks it.");
    expect(state().unlocking).toBe(false);
    expect(state().unlockSaid).toBe(unlockRefusedWords("held"));
    expect(state().id).toBe(e.id);
    expect(claims.get(e.id)).toMatchObject({ status: "pending" });
    expect(claims.get(e.id)?.unlock).toBeUndefined();
    expect(draw(PanelView, { rec: ETH, account: ME, s: state(), act })).toContain("Not unlocked: another open tab of this page holds this send");
    expect(claims.locked(1, ME, "claim")).toBe(true);
  });

  it("ledger (the panel's 'Unlock: I checked my wallet' of a hashed claim settles too): the receipt read finds nothing; while the press settles another tab writes the claim's final receipt: the panel shows it landed, never 'unlocked on your word', and no unlock is written", async () => {
    const d = tabs();
    let t = 1_700_000_000_000;
    const there = sendLedger(() => d.storage, undefined, () => t, { tab: "there", channel: d.channel("there"), timer: () => () => {} });
    const e = there.open({ chainId: 1, account: ME, kind: "claim", voucher: v, asked: true });
    there.hashed(e.id, HASH);
    there.answered(e.id);
    there.leave(false);
    const claims = sendLedger(() => d.storage, undefined, () => t, {
      tab: "here",
      channel: d.channel("here"),
      timer: () => () => {},
      settle: async () => {
        // another tab (gone from the channel) read the final receipt: its write is in storage now
        const f = entryOf(d.box.get(keyOf(e.id))!)!;
        d.box.set(keyOf(e.id), textOf({ ...f, end: { status: "success", block: 61n } }));
      },
    });
    claims.fresh();
    const { act, state } = panel(claims, chainFor({ receipt: () => "none" }), () => t);
    await act.start();
    expect(state()).toMatchObject({ id: e.id, tx: HASH });
    await act.unlock();
    expect(claims.get(e.id)?.status).toBe("landed");
    expect(claims.get(e.id)?.unlock).toBeUndefined();
    expect(state().msg).not.toBe(UNLOCKED_WORDS);
    expect(state().unlockSaid).toBe(unlockRefusedWords("changed"));
  });

  it("words-tests (4a, the panel; twenty-fourth review): while the press settles ANOTHER TAB unlocks the same claim (on the same hash): the panel says it is unlocked, never 'Not unlocked'", async () => {
    const d = tabs();
    let t = 1_700_000_000_000;
    const there = sendLedger(() => d.storage, undefined, () => t, { tab: "there", channel: d.channel("there"), timer: () => () => {} });
    const e = there.open({ chainId: 1, account: ME, kind: "claim", voucher: v, asked: true });
    there.hashed(e.id, HASH);
    there.answered(e.id);
    there.leave(false);
    const claims = sendLedger(() => d.storage, undefined, () => t, {
      tab: "here",
      channel: d.channel("here"),
      timer: () => () => {},
      settle: async () => {
        // another tab's unlock of the same claim, on the same hash: its write is in storage now
        const f = entryOf(d.box.get(keyOf(e.id))!)!;
        d.box.set(keyOf(e.id), textOf({ ...f, unlock: { at: t, sawHash: HASH } }));
      },
    });
    claims.fresh();
    const { act, state } = panel(claims, chainFor({ receipt: () => "none" }), () => t);
    await act.start();
    expect(state()).toMatchObject({ id: e.id, tx: HASH });
    await act.unlock();
    expect(claims.get(e.id)?.status).toBe("unlocked");
    expect(state().unlockSaid).toBe((unlockRefusedWords as (...a: unknown[]) => string)("changed", "unlocked"));
    expect(state().unlockSaid).not.toMatch(/Not unlocked/);
  });
});

describe("the twenty-fourth review of G-D4 (2026-11-26): held means every pending send; the words name no cause they cannot know", () => {
  const P = () => import("../components/world-verify");
  const H: Hex = `0x${"44".repeat(32)}`;
  const X = "0x00000000000000000000000000000000000000e1";
  const esc = (t: string) => t.replace(/&/g, "&amp;").replace(/"/g, "&quot;").replace(/'/g, "&#x27;");
  /** the same reading of "advises" as the twenty-third review's pairwise test: an instruction, every "do not …" left out */
  const advises = (text: string) => /\b(free|clear|allow|change)\b[^.;:]*\b(site data|space|setting)\b/i.test(text.replace(/\bdo not\b[^.;]*/gi, ""));
  const forbids = (text: string) => /do not[^.;]*clear site data|keep this (tab|page) open/i.test(text);

  it("money-network (full2.ts and full.ts, the words): while ANY send is pending (saved or not), no refusal, present or past, any cause, the claim's or the Tip's, advises freeing, clearing or allowing site data; every pair with the hold and not-saved lines is free of advise+forbid; once nothing is pending the remedy is back", async () => {
    const p = await P();
    const lines: [string, string][] = [];
    for (const f of ["full", "blocked", "unwritten"] as const)
      for (const claim of [false, true])
        for (const gone of [false, true]) {
          lines.push([`notSavedWords pending ${f} ${claim}`, (p.notSavedWords as (...a: unknown[]) => string)(f, claim, false, true)]);
          lines.push([`notSentWords pending ${f} ${claim} ${gone}`, (p.notSentWords as (...a: unknown[]) => string)(f, claim, gone, true)]);
          for (const now of [false, true]) lines.push([`refusedWords pending ${f} ${claim} ${now} ${gone}`, (p.refusedWords as (...a: unknown[]) => string)(f, claim, now, false, gone, true)]);
        }
    const beside: [string, string][] = [
      ["NOT_SAVED_AFTER_TAIL", p.NOT_SAVED_AFTER_TAIL],
      ["NOT_SAVED_CHECK_TAIL", p.NOT_SAVED_CHECK_TAIL],
      ["notSavedAfterWords", p.notSavedAfterWords(H, "tip", X, false)],
      ["repairFailedWords full", p.repairFailedWords("full")],
      ["OWN_REPAIR_WORDS", p.OWN_REPAIR_WORDS],
      ["HELD_WORDS", p.HELD_WORDS],
    ];
    for (const [name, text] of lines) {
      expect(advises(text), name).toBe(false);
      expect(text, name).not.toMatch(/Free|free some|Allow site data|and reload|Reload and/);
      // what the hold words say: keep this tab open, finish or check the held send first
      expect(text, name).toContain((p as unknown as { PENDING_HOLD_WORDS: string }).PENDING_HOLD_WORDS);
    }
    for (const [a, ta] of [...lines, ...beside]) for (const [b, tb] of [...lines, ...beside]) expect(advises(ta) && forbids(tb), `${a} beside ${b}`).toBe(false);
    const hold = (p as unknown as { PENDING_HOLD_WORDS: string }).PENDING_HOLD_WORDS;
    // twenty-fifth review: "keep this tab open" is said only beside a send THIS tab holds live (HeldSends), never in the hold words
    expect(hold).not.toMatch(/keep this tab open/i);
    expect(hold).toMatch(/finish or unlock (it|each)( one)? first/i);
    // nothing pending: the remedy, as before
    expect(advises(p.notSavedWords("full"))).toBe(true);
    expect(p.notSentWords("full", false, false)).toMatch(/free some, then press again\.$/);
  });

  it("words-tests (4b): the past-tense refusal while nothing is held and a quota error is still the last word says 'If site data is still full, free some, then press again.', never an instruction to free unconditionally", async () => {
    const p = await P();
    for (const claim of [false, true]) {
      const words = p.notSentWords("full", claim, false);
      expect(words).toMatch(/ If site data is still full, free some, then press again\.$/);
      expect(words).not.toContain("Free some site data, then press again.");
    }
    expect(p.refusedWords("full", false, false, false, false)).toMatch(/ If site data is still full, free some, then press again\.$/);
  });

  it("words-tests (4a): 'changed' names no tab as its cause: 'its record changed while this page checked it (its wallet answered, or another tab wrote to it)'; when the change is another tab's unlock of the same send, the line says it is unlocked", async () => {
    const p = await P();
    const changed = p.unlockRefusedWords("changed");
    expect(changed).toContain("this send's record changed while this page checked it (its wallet answered, or another tab wrote to it)");
    expect(changed).not.toMatch(/\(another tab wrote to it\)/);
    const unlocked = (p.unlockRefusedWords as (...a: unknown[]) => string)("changed", "unlocked");
    expect(unlocked).not.toMatch(/Not unlocked/);
    expect(unlocked).toMatch(/unlocked/i);
    expect(unlocked).toMatch(/another tab/);
    expect((p.unlockRefusedWords as (...a: unknown[]) => string)("changed", "pending")).toBe(changed);
    expect((p.unlockRefusedWords as (...a: unknown[]) => string)("held", "unlocked")).toBe(p.unlockRefusedWords("held"));
  });

  it("words-tests (4c): a failed Repair says 'do not reload until it is repaired or it has ended'; an ENDED kept copy offers its Forget beside its Repair, and its words say so", async () => {
    const p = await P();
    for (const f of ["full", "blocked", "unwritten"] as const) expect(p.repairFailedWords(f)).toMatch(/do not reload until it is repaired or it has ended\.$/);
    const endedKept = { id: "x", chainId: 1, account: X, hash: H, at: 1, askedAt: 1, status: "landed", kind: "jar", call: { name: "tip" }, end: { status: "success", block: 3n } } as const;
    const words = p.endedNotSavedWords(endedKept, H, true);
    expect(words).toMatch(/Repair that record to write it back, or forget that record to send again\.$/);
    const ledger = { isLive: () => false, unlockable: () => false, unlockAt: () => null, kept: () => true, repairable: () => true, unreadText: () => "{spoiled", repairFailed: () => null };
    const html = draw(p.UnsavedLines, { sends: [endedKept] as never[], connected: X, checkAgain: () => {}, checking: null, none: new Set<string>(), ledger, unlock: () => {}, repair: () => {}, forget: () => {}, now: () => 0 } as never);
    expect(html).toContain(esc(words));
    expect(html).toContain(`>${p.REPAIR_UNLOCK}</button>`);
    expect(html).toContain(`>${p.FORGET_UNLOCK}</button>`);
    // a PENDING kept copy is never forgotten from here: Repair only
    const pendingKept = { ...endedKept, status: "pending", end: undefined };
    const pend = draw(p.UnsavedLines, { sends: [pendingKept] as never[], connected: X, checkAgain: () => {}, checking: null, none: new Set<string>(), ledger, unlock: () => {}, repair: () => {}, forget: () => {}, now: () => 0 } as never);
    expect(pend).not.toContain(`>${p.FORGET_UNLOCK}</button>`);
  });

  it("human-step (the test network's Verify words): while the draw cannot run (the live record: no badges and human check) they say nothing about the daily draw or real ETH; once it can, exactly as before", async () => {
    const p = (await P()) as unknown as { testWalletWords: (d: unknown) => string; TEST_WALLET_WORDS: string };
    const dep = await import("../deployment");
    expect(p.testWalletWords(dep.draw)).not.toMatch(/daily draw|real ETH|Ethereum/);
    expect(p.testWalletWords(drawRecord())).toBe(p.TEST_WALLET_WORDS);
    expect(p.testWalletWords({ ...drawRecord(), tipJar: { address: drawRecord().tipJar!.address, draw: false } })).not.toMatch(/daily draw|real ETH/);
    for (const account of [null, "0x00000000000000000000000000000000000000e1"]) {
      const html = draw(WorldVerify, { rec: partRRecord(), account, connect: () => {} });
      expect(html).not.toMatch(/daily draw|real ETH/);
      expect(html).toContain(esc(p.testWalletWords(dep.draw)));
    }
  });

  it("money-network (3, the words; twenty-fifth review 5a: never blames a tab that may not exist): a press that cannot take the send lock is refused with 'A send from this wallet is still settling here or open in another tab. …'; the gate's 'busy' says the same and drops the entry", async () => {
    const p = (await P()) as unknown as { SENDING_ELSEWHERE_WORDS: string; passLastGate: typeof import("../components/world-verify").passLastGate };
    expect(p.SENDING_ELSEWHERE_WORDS).toBe("A send from this wallet is still settling here or open in another tab. Wait a moment and press again; if it stays, finish that send there or close that tab.");
    expect(p.SENDING_ELSEWHERE_WORDS).not.toMatch(/^Another tab is sending/);
    const dropped: string[] = [];
    const ledger = { lastGate: () => "busy", drop: (id: string) => void dropped.push(id), fault: () => null } as unknown as Ledger;
    expect(() => p.passLastGate(ledger, "x", { durable: true, claim: false })).toThrow(p.SENDING_ELSEWHERE_WORDS);
  });

  it("money-network (3): takeSendLock, the pages' step right before the gate: 'busy' drops the entry, leaves it shown and throws the words; 'taken' or 'none' lets the press go on", async () => {
    const p = (await P()) as unknown as { SENDING_ELSEWHERE_WORDS: string; takeSendLock: (l: Ledger, id: string) => Promise<void> };
    const seen: string[] = [];
    const mk = (a: string) => ({ sendLock: async () => a, drop: (id: string) => void seen.push(`drop ${id}`), shown: (id: string) => void seen.push(`shown ${id}`) }) as unknown as Ledger;
    await expect(p.takeSendLock(mk("busy"), "x")).rejects.toThrow(p.SENDING_ELSEWHERE_WORDS);
    expect(seen).toEqual(["drop x", "shown x"]);
    await expect(p.takeSendLock(mk("taken"), "y")).resolves.toBeUndefined();
    await expect(p.takeSendLock(mk("none"), "z")).resolves.toBeUndefined();
    expect(seen).toEqual(["drop x", "shown x"]);
  });
});

describe("the twenty-fifth review of G-D4 (2026-11-26): the hold line names what it holds", () => {
  const P = () => import("../components/world-verify");
  const B = "0x00000000000000000000000000000000000000e3";
  const X = "0x00000000000000000000000000000000000000e1";
  const H: Hex = `0x${"44".repeat(32)}`;
  const tip = { id: "t", chainId: 1, account: B, hash: H, at: 1, askedAt: 1, status: "pending", kind: "jar", call: { name: "tip" } } as const;
  const claim = { id: "c", chainId: 1301, account: X, hash: null, at: 1, askedAt: 1, status: "pending", kind: "claim", voucher: {} } as const;
  type Held = { HeldSends: (p: { sends: unknown[]; live: (id: string) => boolean; drawPage: boolean }) => unknown; PENDING_HOLD_WORDS: string };

  it("words-tests (other.ts B): wallet B's saved Tip on Ethereum: one line naming what (Tip), the wallet (short), the network (Ethereum) and a link to the page that shows it (/draw/); no 'keep this tab open' (this tab does not hold it)", async () => {
    const p = (await P()) as unknown as Held;
    const html = draw(p.HeldSends as never, { sends: [tip], live: () => false, drawPage: true } as never);
    expect(html).toContain("Tip from 0x0000…00e3 on Ethereum");
    expect(html).toMatch(/<a href="[^"]*\/draw\/\?net=test">/);
    expect(html).not.toMatch(/keep this tab open/i);
    expect(html.match(/<li/g)?.length).toBe(1);
  });

  it("words-tests (other.ts C): wallet A's badge claim on 1301, asked and never answered: named as a badge claim on the Unichain Sepolia test network; no page of the site finishes it (the test record names no pot: second review of the switch), so no link", async () => {
    const p = (await P()) as unknown as Held;
    const html = draw(p.HeldSends as never, { sends: [claim], live: () => false, drawPage: true } as never);
    expect(html).toContain("Badge claim from 0x0000…00e1 on the Unichain Sepolia test network");
    expect(html).toContain("the page that finishes it is not on this site now");
    expect(html).not.toMatch(/<a /);
  });

  it("second review of the switch: a badge claim on Base links to Verified humans on Base (?net=base), whatever this load's network", async () => {
    const p = (await P()) as unknown as Held;
    const html = draw(p.HeldSends as never, { sends: [{ ...claim, id: "b", chainId: 8453 }], live: () => false, drawPage: true } as never);
    expect(html).toContain("Badge claim from 0x0000…00e1 on Base");
    expect(html).toMatch(/<a href="\/human\/\?net=base">the Verified humans page<\/a>/);
  });

  it("words-tests: 'Keep this tab open' only beside a send this tab holds live; a jar send is never linked to /draw/ where the draw page is not in the export; one line per send", async () => {
    const p = (await P()) as unknown as Held;
    const both = draw(p.HeldSends as never, { sends: [tip, claim], live: (id: string) => id === "c", drawPage: false } as never);
    expect(both.match(/<li/g)?.length).toBe(2);
    expect(both).not.toMatch(/href="[^"]*\/draw\//);
    expect(both).toContain("Tip from 0x0000…00e3 on Ethereum");
    const lines = both.split("<li").slice(1);
    expect(lines[0]).not.toMatch(/keep this tab open/i);
    expect(lines[1]).toMatch(/Keep this tab open/);
    expect(draw(p.HeldSends as never, { sends: [], live: () => false, drawPage: true } as never)).toBe("");
  });

  // TWENTY-SIXTH REVIEW: the page is chosen by the send's NETWORK: an Ethereum badge claim is finished inside the draw page (its panel runs
  // there with the draw record), never on /human/ (which reads the test network only)
  const ethClaim = { ...claim, id: "e", chainId: 1 } as const;
  it("money-network / human-step / ledger / words-tests (26): an Ethereum badge claim links to /draw/ where that page is in the export, never to /human/; where it is not, to Verified humans on Ethereum (second review of the switch: that page reads Ethereum's same badges there); an Ethereum jar send then has no link", async () => {
    const p = (await P()) as unknown as Held;
    const on = draw(p.HeldSends as never, { sends: [ethClaim], live: () => false, drawPage: true } as never);
    expect(on).toContain("Badge claim from 0x0000…00e1 on Ethereum");
    expect(on).toMatch(/<a href="[^"]*\/draw\/\?net=test">the Daily draw page<\/a>/);
    expect(on).not.toMatch(/\/human\//);
    const off = draw(p.HeldSends as never, { sends: [ethClaim], live: () => false, drawPage: false } as never);
    expect(off).toMatch(/<a href="\/human\/\?net=ethereum">the Verified humans page<\/a>/);
    const tipOff = draw(p.HeldSends as never, { sends: [tip], live: () => false, drawPage: false } as never);
    expect(tipOff).not.toMatch(/<a /);
    expect(tipOff).toContain("the page that finishes it is not on this site now");
  });

  it("words-tests (26): on the draw page itself (here=draw) an Ethereum send says 'on this page' and links nowhere; a test-network claim has no page (the test record names no pot); a Base claim on the test network's Verified humans links to Base's", async () => {
    const p = (await P()) as unknown as Held;
    const html = draw(p.HeldSends as never, { sends: [tip, ethClaim, claim], live: () => false, drawPage: true, here: "draw" } as never);
    const lines = html.split("<li").slice(1);
    expect(lines).toHaveLength(3);
    expect(lines[0]).toContain("finish or unlock it with that wallet on this page.");
    expect(lines[0]).not.toMatch(/<a /);
    expect(lines[1]).toContain("finish or unlock it with that wallet on this page.");
    expect(lines[1]).not.toMatch(/<a /);
    // the test network's claim: no page finishes it (the test record names no pot)
    expect(lines[2]).toContain("the page that finishes it is not on this site now");
    // on Verified humans of the test network (this load, built), a Base claim is not "on this page": it links to Base's
    const onHuman = draw(p.HeldSends as never, { sends: [{ ...claim, id: "b", chainId: 8453 }], live: () => false, drawPage: true, here: "human" } as never);
    expect(onHuman).not.toContain("on this page.");
    expect(onHuman).toMatch(/<a href="\/human\/\?net=base">/);
  });

  it("words-tests (26): a send this tab holds live has NO link at all (following one drops the tab's hold, as a reload): only that this tab holds it", async () => {
    const p = (await P()) as unknown as Held;
    for (const e of [tip, ethClaim, claim]) {
      const html = draw(p.HeldSends as never, { sends: [e], live: () => true, drawPage: true } as never);
      expect(html).not.toMatch(/<a /);
      expect(html).toContain("this tab holds it. Keep this tab open until it ends.");
    }
  });

  it("words-tests nit (26): only an unreadable record held: one line says so (never an empty list under 'named below'); nothing held and nothing unread: nothing drawn", async () => {
    const p = (await P()) as unknown as Held;
    const one = draw(p.HeldSends as never, { sends: [], live: () => false, drawPage: true, unread: 1 } as never);
    expect(one.match(/<li/g)?.length).toBe(1);
    expect(one).toContain("A record of a send in site data cannot be read: forget it where this page shows it.");
    expect(draw(p.HeldSends as never, { sends: [], live: () => false, drawPage: true, unread: 0 } as never)).toBe("");
  });
});
