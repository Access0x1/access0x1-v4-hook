// THE THREE DOORS, ON A LOCAL FORK: the same four actions through the code door and through the wallet door give the same
// books. Skipped unless FORK_RPC points at an anvil fork of Base Sepolia (`npm run chain`); `npm run prove` starts one.
//
// Only anvil's public dev accounts are used (printed by every anvil, local test money only). The test refuses to run on
// anything that is not anvil, because it writes token balances straight into storage.

import { ROUTER_ABI } from "@access0x1/react";
import { createPublicClient, createWalletClient, encodeAbiParameters, http, keccak256, parseAbi, type Address, type Hex } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { describe, expect, it, vi } from "vitest";

import { orderIdHex, usdToAmount8 } from "../lib/calls";
import { chain, record as rec } from "../lib/chain";
import { claim, owed, pay, quote, readMerchant, registerMerchant, type Reader } from "../lib/kit/code";
import { guardedWallet } from "../lib/kit/wallet";

// The fork reads the recorded network over the internet the first time it is asked for a piece of state, so the test that does the most (3.8 s measured on a cold fork)
// has only 1.2 s of room under the 5 s default, and fails by time alone when the machine is busy. These tests wait for the network; they do not race it.
vi.setConfig({ testTimeout: 60_000 });

const RPC = process.env.FORK_RPC;
const KEYS = {
  merchant: "0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a", // anvil account 2
  payerCode: "0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d", // anvil account 1
  payerWallet: "0x7c852118294e51e653712a81e05800f419141751be58f605c371e15141b007a6", // anvil account 3
} as const;
const erc20 = parseAbi(["function balanceOf(address) view returns (uint256)", "function allowance(address,address) view returns (uint256)"]);

describe.skipIf(!RPC)("the code door and the wallet door on a local fork of the recorded network", () => {
  const url = RPC as string;
  const reader = createPublicClient({ chain, transport: http(url) });
  const io = (key: Hex) => {
    const account = privateKeyToAccount(key);
    const wallet = createWalletClient({ account, chain, transport: http(url) });
    return { account, wallet, sender: { account: account.address, sendTransaction: (a: { to: Address; data: Hex; value: bigint }) => wallet.sendTransaction({ ...a, account, chain }) } };
  };
  const usdcOf = (a: Address) => reader.readContract({ address: rec.usdc.address, abi: erc20, functionName: "balanceOf", args: [a] }) as Promise<bigint>;
  async function fund(a: Address, units: bigint) {
    // USDC keeps balances in storage slot 9 (mapping address => balance)
    const slot = keccak256(encodeAbiParameters([{ type: "address" }, { type: "uint256" }], [a, 9n]));
    await reader.request({ method: "anvil_setStorageAt" as never, params: [rec.usdc.address, slot, `0x${units.toString(16).padStart(64, "0")}`] as never });
  }

  it("is an anvil fork of the recorded network, with the recorded contracts on it", async () => {
    expect(await reader.getChainId()).toBe(rec.chainId);
    expect(String(await reader.request({ method: "web3_clientVersion" as never }))).toMatch(/^anvil/i);
    for (const a of [rec.router.address, rec.lanes.address, rec.usdc.address]) expect((await reader.getCode({ address: a }))?.length).toBeGreaterThan(2);
  });

  it("registers, pays, reads and claims through the code door, and through the wallet door gives the same books", async () => {
    const merchant = io(KEYS.merchant);
    const codePayer = io(KEYS.payerCode);
    const walletPayer = io(KEYS.payerWallet);
    const door = reader as unknown as Reader;
    await fund(codePayer.account.address, 10_000_000n);
    await fund(walletPayer.account.address, 10_000_000n);

    // CODE door: register
    const { merchantId, hash } = await registerMerchant({ sender: merchant.sender, reader: door }, rec, { payout: merchant.account.address });
    expect(hash).toMatch(/^0x[0-9a-f]{64}$/);
    const config = await readMerchant(door, rec, merchantId);
    expect(config).toMatchObject({ payout: merchant.account.address, owner: merchant.account.address, active: true });
    expect(await owed(door, rec, merchant.account.address)).toBe(0n);

    // CODE door: pay $1
    const usd8 = usdToAmount8(1);
    const order = orderIdHex("code-door");
    const grossCode = await quote(door, rec, merchantId, usd8);
    const paidCode = await pay({ sender: codePayer.sender, reader: door }, rec, { merchantId, usdAmount8: usd8, orderId: order });
    expect(paidCode.gross).toBe(grossCode);
    const owedAfterCode = await owed(door, rec, merchant.account.address);
    expect(owedAfterCode).toBeGreaterThan(0n);
    expect(owedAfterCode).toBeLessThanOrEqual(grossCode);

    // WALLET door: exactly what the pay button does, through the guarded wallet (every write is checked against the table)
    const grossWallet = await quote(door, rec, merchantId, usd8);
    const guarded = guardedWallet(walletPayer.wallet, rec, () => ({ exactApproval: grossWallet }));
    const approve = await guarded.writeContract({ address: rec.usdc.address, abi: parseAbi(["function approve(address spender, uint256 amount) returns (bool)"]), functionName: "approve", args: [rec.router.address, grossWallet], account: walletPayer.account, chain } as never);
    await reader.waitForTransactionReceipt({ hash: approve });
    const payHash = await guarded.writeContract({ address: rec.router.address, abi: ROUTER_ABI, functionName: "payToken", args: [merchantId, rec.usdc.address, usd8, orderIdHex("wallet-door")], account: walletPayer.account, chain } as never);
    const receipt = await reader.waitForTransactionReceipt({ hash: payHash });
    expect(receipt.status).toBe("success");

    // the books: the second payment added exactly what the first did, to the unit
    const owedAfterWallet = await owed(door, rec, merchant.account.address);
    expect(owedAfterWallet - owedAfterCode).toBe(owedAfterCode);
    expect(grossWallet).toBe(grossCode);
    expect(await reader.readContract({ address: rec.usdc.address, abi: erc20, functionName: "allowance", args: [walletPayer.account.address, rec.router.address] })).toBe(0n); // the approval was exactly used up

    // CODE door: claim. The merchant's wallet receives exactly what it was owed; nothing is left owed.
    const before = await usdcOf(merchant.account.address);
    await claim({ sender: merchant.sender, reader: door }, rec);
    expect((await usdcOf(merchant.account.address)) - before).toBe(owedAfterWallet);
    expect(await owed(door, rec, merchant.account.address)).toBe(0n);
  }, 60_000);

  it("a call the table does not list never reaches the chain", async () => {
    const payer = io(KEYS.payerWallet);
    const guarded = guardedWallet(payer.wallet, rec, () => ({}));
    const before = await reader.getTransactionCount({ address: payer.account.address });
    await expect(guarded.writeContract({ address: rec.usdc.address, abi: parseAbi(["function approve(address spender, uint256 amount)"]), functionName: "approve", args: [rec.router.address, 2n ** 256n - 1n], account: payer.account, chain } as never)).rejects.toThrow(/exact amount/);
    expect(await reader.getTransactionCount({ address: payer.account.address })).toBe(before);
  });
});
