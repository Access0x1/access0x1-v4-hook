// THE WALLET THAT DOES NOT KNOW THE NETWORK (hard-user review 2026-11-20, a member at 3 a.m.): the page asks the wallet to add Unichain
// Sepolia with the fixed public values, then goes on; any other refusal still says "switch", and a refused add says what to type by hand.

import { describe, expect, it } from "vitest";
import { buildJoin } from "../calls";
import { fullKey } from "../deployment";
import { addChainParams, connectTo, sendOurCall, unknownChain, type Eip1193 } from "../wallet";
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
