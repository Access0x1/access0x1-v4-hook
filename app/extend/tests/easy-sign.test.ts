// EASY SIGN (owner, 2026-11-21): the approval and the join go to the wallet together, as ONE all-or-nothing batch (EIP-5792
// wallet_sendCalls, atomicRequired), so a person confirms once; if the join fails, the approval is not kept either. Only when the wallet
// says it can (wallet_getCapabilities: atomic "ready" or "supported" on this chain); otherwise, and whenever the person chooses, one at a
// time as before. The owner's MetaMask said {"0x515":{"atomic":{"status":"ready"}}} for the owner's wallet the same day. Every call in a batch passes
// the same check a single call does, before the wallet is asked anything.

import { describe, expect, it } from "vitest";
import { buildApprove, buildJoin, NotOurCall } from "../calls";
import { fullKey } from "../deployment";
import { batchSteps } from "../screens/money";
import { batchOutcome, batchRefused, batchSupport, sendOurBatch, type Eip1193 } from "../wallet";
import { DEPLOYED } from "./helpers";

const ME = "0x00000000000000000000000000000000000000e1";
const KEY = fullKey(DEPLOYED, DEPLOYED.pools[0]!.key);
const ETH_KEY = { ...KEY, currency0: "0x0000000000000000000000000000000000000000" as const };
const HASH = ("0x" + "cd".repeat(32)) as `0x${string}`;

function wallet(opts: { chain?: string; caps?: unknown; capsError?: unknown; sendResult?: unknown; sendError?: unknown; status?: unknown } = {}) {
  const asked: { method: string; params?: unknown[] }[] = [];
  const provider = {
    request: async ({ method, params }: { method: string; params?: unknown[] }) => {
      asked.push({ method, params });
      if (method === "eth_chainId") return opts.chain ?? "0x515";
      if (method === "wallet_getCapabilities") {
        if (opts.capsError) throw opts.capsError;
        return opts.caps;
      }
      if (method === "wallet_sendCalls") {
        if (opts.sendError) throw opts.sendError;
        return opts.sendResult ?? { id: "batch-1" };
      }
      if (method === "wallet_getCallsStatus") return opts.status;
      throw new Error(`unexpected ${method}`);
    },
  } as unknown as Eip1193;
  return { provider, asked, methods: () => asked.map((a) => a.method) };
}

const approve = (amount: bigint) => buildApprove(DEPLOYED, KEY.currency1, amount, null);
const join = (key = KEY, max0 = 5n) => buildJoin(DEPLOYED, key, { shares: 2000n, max0, max1: 6n, to: ME, deadline: 9n }, null);

describe("whether the wallet can: asked without a prompt, and a wallet that cannot say, cannot", () => {
  it("ready and supported are yes; anything else, or an error, is no; only wallet_getCapabilities is asked, for this chain", async () => {
    const ready = wallet({ caps: { "0x515": { atomic: { status: "ready" } } } });
    expect(await batchSupport(ready.provider, ME, 1301)).toBe("ready");
    expect(ready.asked).toEqual([{ method: "wallet_getCapabilities", params: [ME, ["0x515"]] }]);
    expect(await batchSupport(wallet({ caps: { "0x515": { atomic: { status: "supported" } } } }).provider, ME, 1301)).toBe("supported");
    expect(await batchSupport(wallet({ caps: { "0x515": { atomic: { status: "unsupported" } } } }).provider, ME, 1301)).toBeNull();
    expect(await batchSupport(wallet({ caps: { "0x1": { atomic: { status: "ready" } } } }).provider, ME, 1301)).toBeNull();
    expect(await batchSupport(wallet({ caps: null }).provider, ME, 1301)).toBeNull();
    expect(await batchSupport(wallet({ capsError: { code: -32601 } }).provider, ME, 1301)).toBeNull();
  });
});

describe("what goes to the wallet", () => {
  it("one wallet_sendCalls: version 2.0.0, this chain, all or nothing, the calls in order with their exact values", async () => {
    const w = wallet();
    const a = approve(6n);
    const j = join(ETH_KEY, 2_500_000_000_000_000n);
    const id = await sendOurBatch(w.provider, DEPLOYED, ME, [
      { call: a, ctx: { key: ETH_KEY, exactApproval: 6n } },
      { call: j, ctx: { key: ETH_KEY } },
    ]);
    expect(id).toBe("batch-1");
    const sent = w.asked.filter((x) => x.method === "wallet_sendCalls");
    expect(sent.length).toBe(1);
    expect(sent[0]!.params).toEqual([
      {
        version: "2.0.0",
        from: ME,
        chainId: "0x515",
        atomicRequired: true,
        calls: [
          { to: a.to, data: a.data, value: "0x0" },
          { to: j.to, data: j.data, value: "0x8e1bc9bf04000" },
        ],
      },
    ]);
  });

  it("takes the id as a plain string too, and refuses a wallet that gives none", async () => {
    const items = [{ call: approve(6n), ctx: { key: KEY, exactApproval: 6n } }, { call: join(), ctx: { key: KEY } }];
    expect(await sendOurBatch(wallet({ sendResult: "0xabc" }).provider, DEPLOYED, ME, items)).toBe("0xabc");
    await expect(sendOurBatch(wallet({ sendResult: {} }).provider, DEPLOYED, ME, items)).rejects.toThrow(/no batch id/);
  });

  it("a call that is not ours (an approval for more than shown) stops everything before the wallet is asked to send", async () => {
    const w = wallet();
    await expect(sendOurBatch(w.provider, DEPLOYED, ME, [{ call: approve(7n), ctx: { key: KEY, exactApproval: 6n } }, { call: join(), ctx: { key: KEY } }])).rejects.toThrow(
      NotOurCall,
    );
    expect(w.methods()).not.toContain("wallet_sendCalls");
  });

  it("a wallet on another network is asked nothing to send", async () => {
    const w = wallet({ chain: "0x1" });
    await expect(sendOurBatch(w.provider, DEPLOYED, ME, [{ call: approve(6n), ctx: { key: KEY, exactApproval: 6n } }, { call: join(), ctx: { key: KEY } }])).rejects.toThrow(
      /nothing was sent/,
    );
    expect(w.methods()).not.toContain("wallet_sendCalls");
  });

  it("a batch is two calls or more: one call goes the usual way", async () => {
    const w = wallet();
    await expect(sendOurBatch(w.provider, DEPLOYED, ME, [{ call: join(), ctx: { key: KEY } }])).rejects.toThrow(/two calls or more/);
    await expect(sendOurBatch(w.provider, DEPLOYED, ME, [])).rejects.toThrow(/two calls or more/);
    expect(w.methods()).toEqual([]);
  });
});

describe("how a batch ended, as the wallet says (the page then reads the chain's receipt for the hash)", () => {
  it("pending is null; confirmed gives the last receipt's hash; a failure or a reverted receipt is failed", async () => {
    expect(await batchOutcome(wallet({ status: { status: 100 } }).provider, "b")).toBeNull();
    expect(await batchOutcome(wallet({ status: null }).provider, "b")).toBeNull();
    expect(await batchOutcome(wallet({ status: { status: 200, receipts: [{ transactionHash: HASH, status: "0x1" }] } }).provider, "b")).toEqual({ ok: true, hash: HASH });
    expect(await batchOutcome(wallet({ status: { status: "CONFIRMED", receipts: [{ transactionHash: HASH, status: "0x1" }] } }).provider, "b")).toEqual({
      ok: true,
      hash: HASH,
    });
    expect(await batchOutcome(wallet({ status: { status: 400 } }).provider, "b")).toEqual({ ok: false, hash: null });
    expect(await batchOutcome(wallet({ status: { status: 500, receipts: [{ transactionHash: HASH, status: "0x0" }] } }).provider, "b")).toEqual({ ok: false, hash: HASH });
    expect(await batchOutcome(wallet({ status: { status: 200, receipts: [{ transactionHash: HASH, status: "0x0" }] } }).provider, "b")).toEqual({ ok: false, hash: HASH });
  });

  it("knows a wallet that cannot batch here (so the page goes back to one at a time) from a person saying no (which stops)", () => {
    for (const code of [4200, -32601, 5700, 5710, 5740, 5750, 5760]) expect(batchRefused({ code }), String(code)).toBe(true);
    expect(batchRefused({ code: 4001 })).toBe(false);
    expect(batchRefused(new Error("boom"))).toBe(false);
  });
});

describe("what goes in the batch: the approvals still needed, then the join", () => {
  const plan = { max0: 10n, max1: 20n };
  it("a token pair short of both approvals; one approval; ETH (never approved) short of the token's", () => {
    expect(batchSteps({ bal0: 99n, bal1: 99n, allow0: 0n, allow1: 0n }, plan)).toEqual(["approve0", "approve1", "join"]);
    expect(batchSteps({ bal0: 99n, bal1: 99n, allow0: 10n, allow1: 19n }, plan)).toEqual(["approve1", "join"]);
    expect(batchSteps({ bal0: 99n, bal1: 99n, allow0: null, allow1: 0n }, plan)).toEqual(["approve1", "join"]);
  });

  it("nothing to batch when no approval is needed, when the wallet is short, or before it was read", () => {
    expect(batchSteps({ bal0: 99n, bal1: 99n, allow0: null, allow1: 20n }, plan)).toBeNull();
    expect(batchSteps({ bal0: 9n, bal1: 99n, allow0: 0n, allow1: 0n }, plan)).toBeNull();
    expect(batchSteps({ bal0: 99n, bal1: 19n, allow0: 0n, allow1: 0n }, plan)).toBeNull();
    expect(batchSteps(null, plan)).toBeNull();
  });
});
