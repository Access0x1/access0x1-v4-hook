// WORLD ID, THE BADGE CLAIM (WORLD-PLAN G-J3): the Verify panel on the verified humans page. The claim call the host site answers with is
// checked here before any wallet sees it (extend/calls.ts assertClaimCall): the record's badges, the wallet that asked, the verified-human
// type, no value, no bytes after the arguments, a named issuer. What the panel sends (lens.ts, the one network file), how each refusal from
// the site reads, the content policy that lets World's widget reach its bridge, and the panel as the server draws it. No network.

import { encodeFunctionData, getAddress, keccak256, toFunctionSelector, toHex, type Address, type Hex } from "viem";
import { describe, expect, it } from "vitest";
import { assertClaimCall, CREDENTIAL_ABI, HUMAN_CRED_TYPE, NotOurCall, verifyOpen } from "../calls";
import { CONTENT_POLICY, WORLD_BRIDGE, contentPolicy } from "../components/site";
import { VERIFY_FALLBACK, VERIFY_WORDS, WorldVerify, verifyProblem } from "../components/world-verify";
import { HUMAN_REQUEST_PATH, HUMAN_VOUCHER_PATH, checkHumanOf, humanRequest, humanVoucher } from "../lens";
import { sendClaim } from "../wallet";
import { draw } from "./helpers";
import { a, BADGES, HUMAN, OTHER, partRRecord } from "./partr-fixture";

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
    for (const reason of ["off", "bad-wallet", "signing-not-set", "taken", "wrong-credential", "wrong-signal", "wrong-action", "bad-action", "bad-proof", "bad-nullifier", "rejected", "unreachable", "slow-down", "cross-site", "too-large"])
      expect(verifyProblem(400, { ok: false, reason })).toBe(VERIFY_WORDS[reason]);
    expect(verifyProblem(409, { ok: false, reason: "taken" })).toMatch(/One person, one badge/);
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
});
