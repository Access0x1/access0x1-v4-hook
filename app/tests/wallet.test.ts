// THE WALLET DOOR'S NETWORK RULES, tested with a fake wallet that speaks the way a real one does (MetaMask rejects with plain objects, not Errors).
// Found by looking, not by reading: the router has the same address on the live networks, so a transaction sent from a wallet that was moved
// to one of them after it connected would be a REAL one. The door re-checks the network at the moment of sending and sends nothing otherwise.

import { ROUTER_ABI } from "@access0x1/react";
import type { Address, Hex } from "viem";
import { describe, expect, it } from "vitest";

import { buildRegisterMerchant } from "../lib/calls";
import { record as rec } from "../lib/chain";
import { assertOnChain, chainOf, ensureChain, guardedWallet, restoreAccount, sendListed, type Eip1193 } from "../lib/kit/wallet";

const me = "0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC" as Address;
const HEX = (n: number) => `0x${n.toString(16)}`;

/** A wallet on `chain`; `switchTo` says what happens when it is asked to switch (a code to reject with, or "ok", or "ignore" to say yes and not move). */
function fakeWallet(chain: number, switchTo: number | "ok" | "ignore" = "ok", accounts: string[] = [me]) {
  const calls: { method: string; params?: unknown[] }[] = [];
  let current = chain;
  const provider: Eip1193 = {
    async request(args) {
      calls.push(args);
      if (args.method === "eth_chainId") return HEX(current);
      if (args.method === "eth_accounts" || args.method === "eth_requestAccounts") return accounts;
      if (args.method === "wallet_switchEthereumChain") {
        if (typeof switchTo === "number") throw { code: switchTo, message: "wallet said no", stack: "" }; // a plain object, as MetaMask throws it
        if (switchTo === "ok") current = rec.chainId;
        return null;
      }
      if (args.method === "eth_sendTransaction") return `0x${"ab".repeat(32)}`;
      throw new Error(`unexpected ${args.method}`);
    },
  };
  return { provider, calls, chainNow: () => current };
}

describe("ensureChain: moving the wallet to the recorded network, with words for each way it can go wrong", () => {
  it("does nothing when the wallet is already there, and switches (then checks) when it is not", async () => {
    const there = fakeWallet(rec.chainId);
    await ensureChain(there.provider, rec);
    expect(there.calls.map((c) => c.method)).toEqual(["eth_chainId"]);

    const elsewhere = fakeWallet(1);
    await ensureChain(elsewhere.provider, rec);
    expect(elsewhere.calls.map((c) => c.method)).toEqual(["eth_chainId", "wallet_switchEthereumChain", "eth_chainId"]);
    expect(elsewhere.chainNow()).toBe(rec.chainId);
  });

  it("a wallet that does not know the network, one that is declined, and one that says yes and does not move", async () => {
    await expect(ensureChain(fakeWallet(1, 4902).provider, rec)).rejects.toThrow(/does not have Base Sepolia yet.*chain 84532/);
    await expect(ensureChain(fakeWallet(1, 4001).provider, rec)).rejects.toThrow(/declined switching to Base Sepolia/);
    await expect(ensureChain(fakeWallet(1, -32603).provider, rec)).rejects.toThrow(/Switch your wallet to Base Sepolia/);
    await expect(ensureChain(fakeWallet(1, "ignore").provider, rec)).rejects.toThrow(/Switch your wallet to Base Sepolia/);
  });
});

describe("sending: only from the recorded network, checked at the moment of sending", () => {
  const call = () => buildRegisterMerchant(rec, { payout: me });

  it("assertOnChain refuses another network and says nothing was sent", async () => {
    await expect(assertOnChain(fakeWallet(1).provider, rec)).rejects.toThrow(/another network \(chain 1\).*nothing was sent/);
    await expect(assertOnChain(fakeWallet(8453).provider, rec)).rejects.toThrow(/chain 8453/);
    await expect(assertOnChain(fakeWallet(rec.chainId).provider, rec)).resolves.toBeUndefined();
  });

  it("sendListed from a wallet on a live network never reaches eth_sendTransaction (the router has the same address there)", async () => {
    for (const chain of [1, 8453, 130, 10]) {
      const w = fakeWallet(chain);
      await expect(sendListed(w.provider, rec, me, call())).rejects.toThrow(/nothing was sent/);
      expect(w.calls.some((c) => c.method === "eth_sendTransaction"), `chain ${chain}`).toBe(false);
    }
  });

  it("sendListed from a wallet on the recorded network sends exactly one transaction, to the router, with no value", async () => {
    const w = fakeWallet(rec.chainId);
    const hash = await sendListed(w.provider, rec, me, call());
    expect(hash).toMatch(/^0x[0-9a-f]{64}$/);
    const sent = w.calls.filter((c) => c.method === "eth_sendTransaction");
    expect(sent).toHaveLength(1);
    expect(sent[0]?.params?.[0]).toMatchObject({ from: me, to: rec.router.address, value: "0x0" });
  });

  it("a call the table does not list is refused before the network is even asked", async () => {
    const w = fakeWallet(rec.chainId);
    await expect(sendListed(w.provider, rec, me, { to: rec.router.address, data: "0xdeadbeef" as Hex, value: 0n } as never)).rejects.toThrow();
    expect(w.calls).toEqual([]);
  });
});

describe("a returning visitor: the page asks only what the wallet already allows", () => {
  it("restoreAccount reads eth_accounts and nothing else: no popup, no network move, no sending", async () => {
    // Found in Chrome with MetaMask: after approving the site, a reload still said "Connect wallet".
    const w = fakeWallet(1);
    expect(await restoreAccount(w.provider)).toBe(me);
    expect(w.calls.map((c) => c.method)).toEqual(["eth_accounts"]);
    expect(w.chainNow(), "the network was not moved").toBe(1);
  });

  it("the answer is the checksummed address, whatever case the wallet used", async () => {
    expect(await restoreAccount(fakeWallet(1, "ok", [me.toLowerCase()]).provider)).toBe(me);
  });

  it("a site never connected, and a wallet that will not say (locked, busy): null, quietly", async () => {
    expect(await restoreAccount(fakeWallet(1, "ok", []).provider)).toBeNull();
    const locked: Eip1193 = {
      async request() {
        throw { code: -32603, message: "wallet is locked", stack: "" };
      },
    };
    expect(await restoreAccount(locked)).toBeNull();
  });

  it("the header can ask the network alone, so it says when the wallet is not on the recorded one", async () => {
    expect(await chainOf(fakeWallet(1).provider)).toBe(1);
    expect(await chainOf(fakeWallet(rec.chainId).provider)).toBe(rec.chainId);
  });
});

describe("the pay button's wallet client: the same rule", () => {
  const write = { address: rec.router.address, abi: ROUTER_ABI, functionName: "payToken", args: [5n, rec.usdc.address, 100_000_000n, `0x${"ab".repeat(32)}` as Hex] };

  it("a viem wallet on another network is refused before anything reaches it; on the recorded one it goes through", async () => {
    const reached: unknown[] = [];
    const make = (id: number) => ({ account: me, getChainId: async () => id, writeContract: async (args: never) => (reached.push(args), "0xabc" as Hex) });

    const wrong = guardedWallet(make(1), rec, () => ({}));
    await expect(wrong.writeContract(write as never)).rejects.toThrow(/another network \(chain 1\).*nothing was sent/);
    expect(reached).toHaveLength(0);

    const right = guardedWallet(make(rec.chainId), rec, () => ({}));
    expect(await right.writeContract(write as never)).toBe("0xabc");
    expect(reached).toHaveLength(1);
  });

  it("a wallet client with no way to say its network is left to viem's own check (it asserts the chain itself)", async () => {
    const reached: unknown[] = [];
    const plain = { account: me, writeContract: async (args: never) => (reached.push(args), "0xabc" as Hex) };
    expect(await guardedWallet(plain, rec, () => ({})).writeContract(write as never)).toBe("0xabc");
  });
});
