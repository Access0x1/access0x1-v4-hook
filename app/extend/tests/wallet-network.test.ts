// THE WALLET THAT DOES NOT KNOW THE NETWORK (hard-user review 2026-11-20, a member at 3 a.m.): the page asks the wallet to add Unichain
// Sepolia with the fixed public values, then goes on; any other refusal still says "switch", and a refused add says what to type by hand.

import { describe, expect, it } from "vitest";
import { buildJoin } from "../calls";
import { fullKey } from "../deployment";
import { addChainParams, connectTo, sendOurCall, unknownChain, type Eip1193 } from "../wallet";
import { buildEnter } from "../calls";
import { DEPLOYED } from "./helpers";

const ME = "0x00000000000000000000000000000000000000e1";

function fakeWallet(opts: { switchError?: unknown; addError?: unknown; chain?: string }) {
  const calls: string[] = [];
  const sent: unknown[] = [];
  let chain = opts.chain ?? "0x1";
  const provider = {
    request: async ({ method, params }: { method: string; params?: unknown[] }) => {
      calls.push(method);
      if (method === "eth_requestAccounts") return [ME];
      if (method === "eth_chainId") return chain;
      if (method === "eth_sendTransaction") {
        sent.push(params?.[0]);
        return "0x" + "ab".repeat(32);
      }
      if (method === "wallet_switchEthereumChain") {
        if (opts.switchError) throw opts.switchError;
        chain = (params?.[0] as { chainId: string }).chainId;
        return null;
      }
      if (method === "wallet_addEthereumChain") {
        if (opts.addError) throw opts.addError;
        chain = (params?.[0] as { chainId: string }).chainId; // wallets switch to the chain they just added
        return null;
      }
      throw new Error(`unexpected ${method}`);
    },
  } as unknown as Eip1193;
  return { provider, calls, sent };
}

describe("what the wallet is asked to send", () => {
  it("a JOIN paid in ETH sends its ETH maximum as the value, in hex; a token JOIN sends 0x0", async () => {
    const key = fullKey(DEPLOYED, DEPLOYED.pools[0]!.key);
    const ethKey = { ...key, currency0: "0x0000000000000000000000000000000000000000" as const };
    const w = fakeWallet({ chain: "0x515" });
    await sendOurCall(w.provider, DEPLOYED, ME, buildJoin(DEPLOYED, ethKey, { shares: 2000n, max0: 2_500_000_000_000_000n, max1: 6n, to: ME, deadline: 9n }, null));
    await sendOurCall(w.provider, DEPLOYED, ME, buildJoin(DEPLOYED, key, { shares: 2000n, max0: 5n, max1: 6n, to: ME, deadline: 9n }, null));
    expect(w.sent.map((t) => (t as { value: string }).value)).toEqual(["0x8e1bc9bf04000", "0x0"]);
  });
});

describe("a wallet without the network", () => {
  it("reads 4902 in the shapes wallets use", () => {
    expect(unknownChain({ code: 4902 })).toBe(true);
    expect(unknownChain({ data: { originalError: { code: 4902 } } })).toBe(true);
    expect(unknownChain({ message: "Unrecognized chain ID 0x515" })).toBe(true);
    expect(unknownChain({ code: 4001 })).toBe(false);
  });

  it("asks the wallet to add Unichain Sepolia with only the fixed public values, then connects", async () => {
    const { provider, calls } = fakeWallet({ switchError: { code: 4902 } });
    await expect(connectTo(provider, DEPLOYED)).resolves.toMatch(/^0x/i);
    expect(calls).toContain("wallet_addEthereumChain");
    expect(addChainParams()).toEqual({
      chainId: "0x515",
      chainName: "Unichain Sepolia",
      nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
      rpcUrls: ["https://sepolia.unichain.org", "https://unichain-sepolia-rpc.publicnode.com"],
      blockExplorerUrls: ["https://sepolia.uniscan.xyz"],
    });
  });

  it("a person who refuses the switch is not asked to add anything", async () => {
    const { provider, calls } = fakeWallet({ switchError: { code: 4001 } });
    await expect(connectTo(provider, DEPLOYED)).rejects.toThrow(/Switch your wallet to Unichain Sepolia/);
    expect(calls).not.toContain("wallet_addEthereumChain");
  });

  it("a refused add says exactly what to type by hand", async () => {
    const { provider } = fakeWallet({ switchError: { code: 4902 }, addError: { code: 4001 } });
    await expect(connectTo(provider, DEPLOYED)).rejects.toThrow(/chain 1301, address https:\/\/sepolia\.unichain\.org, explorer https:\/\/sepolia\.uniscan\.xyz/);
  });
});

describe("the chain pin (tenth review of G-D4, 2026-11-25): every send carries its record's chainId, the wallet's network read again right before it", () => {
  const join = () => buildJoin(DEPLOYED, fullKey(DEPLOYED, DEPLOYED.pools[0]!.key), { shares: 2000n, max0: 5n, max1: 6n, to: ME, deadline: 9n }, null);
  it("a 1301 page whose wallet the draw page (same site) left on Ethereum: nothing is sent, and the page says which network the wallet is on", async () => {
    const w = fakeWallet({ chain: "0x1" });
    await expect(sendOurCall(w.provider, DEPLOYED, ME, join())).rejects.toThrow(/Your wallet is on chain 1\. Switch it to Unichain Sepolia \(chain 1301\) first: nothing was sent/);
    expect(w.calls).not.toContain("eth_sendTransaction");
    expect(w.sent).toEqual([]);
  });
  it("on the right network the transaction carries chainId 0x515, and eth_chainId is the last thing read before it", async () => {
    const w = fakeWallet({ chain: "0x515" });
    await sendOurCall(w.provider, DEPLOYED, ME, join());
    expect((w.sent[0] as { chainId: string }).chainId).toBe("0x515");
    expect(w.calls.slice(-2)).toEqual(["eth_chainId", "eth_sendTransaction"]);
  });
  it("the draw's sends: a wallet that moved off Ethereum after the jar's reads (between the reads and the send) sends nothing", async () => {
    const { drawRecord, readyFor, HUMAN } = await import("./partr-fixture");
    const { sendDrawCall } = await import("../wallet");
    const { PARTR_ABI } = await import("../calls");
    const { decodeFunctionData, encodeFunctionResult } = await import("viem");
    const rec = drawRecord();
    const calls: string[] = [];
    let chain = "0x1";
    const provider = {
      request: async ({ method, params }: { method: string; params?: unknown[] }) => {
        calls.push(method);
        if (method === "eth_chainId") return chain;
        if (method === "eth_call") {
          const fn = decodeFunctionData({ abi: PARTR_ABI.TipJar, data: (params as [{ data: `0x${string}` }])[0].data }).functionName as "human" | "subId";
          // the second read done, the wallet moves (another page of the site asked it to)
          if (fn === "subId") chain = "0x515";
          return encodeFunctionResult({ abi: PARTR_ABI.TipJar, functionName: fn, result: fn === "human" ? HUMAN : 42n } as never);
        }
        if (method === "eth_sendTransaction") return `0x${"11".repeat(32)}`;
        throw new Error(`unexpected ${method}`);
      },
    } as unknown as Eip1193;
    await expect(sendDrawCall(provider, rec, ME, buildEnter(rec, null), { draw: readyFor(rec) })).rejects.toThrow(/Your wallet is on chain 1301\. Switch it to Ethereum \(chain 1\) first: nothing was sent/);
    expect(calls).not.toContain("eth_sendTransaction");
  });
  it("beforeSend runs after that read and right before the wallet is asked: a throw there (an unlock during a long network switch) sends nothing", async () => {
    const { drawRecord, readyFor } = await import("./partr-fixture");
    const { sendDrawCall } = await import("../wallet");
    const w = fakeWallet({ chain: "0x1" });
    const rec = drawRecord();
    const order: string[] = [];
    const provider = { request: async (r: { method: string; params?: unknown[] }) => (order.push(r.method), r.method === "eth_call" ? jarAnswer(r) : w.provider.request(r as never)) } as unknown as Eip1193;
    await expect(
      sendDrawCall(provider, rec, ME, buildEnter(rec, null), { draw: readyFor(rec) }, {
        beforeSend: () => {
          order.push("beforeSend");
          throw new Error("unlocked meanwhile: nothing was sent.");
        },
      }),
    ).rejects.toThrow(/unlocked meanwhile/);
    expect(order.slice(-2)).toEqual(["eth_chainId", "beforeSend"]);
    expect(w.calls).not.toContain("eth_sendTransaction");
  });
});

describe("the chain read last (fifteenth review of G-D4, 2026-11-25): beforeSend is a wallet round trip, so the chain is read again after it", () => {
  for (const kind of ["draw tip", "badge claim"] as const) {
    it(`money-network (wallet moves chain during eth_accounts → nothing sent): the ${kind}`, async () => {
      const { drawRecord, readyFor } = await import("./partr-fixture");
      const { sendDrawCall, sendDrawClaim } = await import("../wallet");
      const { buildTip } = await import("../calls");
      const rec = drawRecord();
      const order: string[] = [];
      let chain = "0x1";
      const provider = {
        request: async (r: { method: string; params?: unknown[] }) => {
          order.push(r.method);
          if (r.method === "eth_chainId") return chain;
          if (r.method === "eth_call") return jarAnswer(r);
          if (r.method === "eth_accounts") {
            // the account pin's read: the wallet answers the same account while it moves to another network
            chain = "0x515";
            return [ME];
          }
          if (r.method === "eth_sendTransaction") return `0x${"11".repeat(32)}`;
          throw new Error(`unexpected ${r.method}`);
        },
      } as unknown as Eip1193;
      const beforeSend = async () => void (await provider.request({ method: "eth_accounts" }));
      const sent =
        kind === "draw tip"
          ? sendDrawCall(provider, rec, ME, buildTip(rec as never, { coin: "0x0000000000000000000000000000000000000000", amount: 10n ** 16n }, null), { draw: readyFor(rec) }, { beforeSend })
          : sendDrawClaim(provider, rec, ME, await claimFor(rec.badges!), { beforeSend });
      await expect(sent).rejects.toThrow(/Your wallet is on chain 1301\. Switch it to Ethereum \(chain 1\) first: nothing was sent/);
      expect(order).not.toContain("eth_sendTransaction");
      expect(order.slice(-2)).toEqual(["eth_accounts", "eth_chainId"]);
    });
  }
  it("money-network: on the same network after beforeSend, eth_chainId is the last thing read before eth_sendTransaction", async () => {
    const { drawRecord, readyFor } = await import("./partr-fixture");
    const { sendDrawCall } = await import("../wallet");
    const w = fakeWallet({ chain: "0x1" });
    const rec = drawRecord();
    const order: string[] = [];
    const provider = { request: async (r: { method: string; params?: unknown[] }) => (order.push(r.method), r.method === "eth_call" ? jarAnswer(r) : w.provider.request(r as never)) } as unknown as Eip1193;
    await sendDrawCall(provider, rec, ME, buildEnter(rec, null), { draw: readyFor(rec) }, { beforeSend: async () => void order.push("beforeSend") });
    expect(order.slice(-3)).toEqual(["beforeSend", "eth_chainId", "eth_sendTransaction"]);
  });
});

/** A badge claim from ME to the record's badges, as the site would build it. */
async function claimFor(badges: string): Promise<{ to: string; data: `0x${string}` }> {
  const { CREDENTIAL_ABI, HUMAN_CRED_TYPE } = await import("../calls");
  const { encodeFunctionData, getAddress } = await import("viem");
  const issuer = getAddress("0x39a5774e0d3f4c9c0b941bb0c1bdb0e11adafd4a");
  const data = encodeFunctionData({ abi: CREDENTIAL_ABI, functionName: "claim", args: [issuer, getAddress(ME), HUMAN_CRED_TYPE, 1, 0n, 7n, 1_800_003_600n, `0x${"ab".repeat(65)}`] });
  return { to: badges, data };
}
/** The jar's human() and subId() as a wallet's own node answers them: both set. */
async function jarAnswer(r: { params?: unknown[] }): Promise<unknown> {
  const { HUMAN } = await import("./partr-fixture");
  const { PARTR_ABI } = await import("../calls");
  const { decodeFunctionData, encodeFunctionResult } = await import("viem");
  const fn = decodeFunctionData({ abi: PARTR_ABI.TipJar, data: (r.params as [{ data: `0x${string}` }])[0].data }).functionName as "human" | "subId";
  return encodeFunctionResult({ abi: PARTR_ABI.TipJar, functionName: fn, result: fn === "human" ? HUMAN : 42n } as never);
}
