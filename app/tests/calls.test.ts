import { ROUTER_ABI } from "@access0x1/react";
import { encodeFunctionData, maxUint256, parseAbi, zeroAddress, zeroHash, type Address, type Hex } from "viem";
import { describe, expect, it } from "vitest";

import {
  CALL_IDS,
  NotListed,
  SELECTORS,
  assertListed,
  buildApprove,
  buildClaim,
  buildPayToken,
  buildRegisterMerchant,
  castLine,
  describe as describeCall,
} from "../lib/calls";
import { record as rec } from "../lib/chain";
import { guardWrite, guardedWallet } from "../lib/kit/wallet";

const router = rec.router.address;
const usdc = rec.usdc.address;
const lanes = rec.lanes.address;
const someone = "0x1111111111111111111111111111111111111111" as Address;
const order = ("0x" + "ab".repeat(32)) as Hex;
const send = (to: string, data: string, value = 0n) => () => assertListed(rec, { to, data, value });

describe("the calls table", () => {
  it("lists exactly four calls, with the selectors the contracts use", () => {
    expect(CALL_IDS.sort()).toEqual(["approve", "claim", "payToken", "registerMerchant"]);
    expect(SELECTORS.claim).toBe("0x1e83409a");
    expect(SELECTORS.approve).toBe("0x095ea7b3");
    expect(SELECTORS.payToken).toBe("0x004bef62");
    expect(SELECTORS.registerMerchant).toBe("0x132a059c");
  });

  it("builds each listed call to the contract the record names", () => {
    expect(buildRegisterMerchant(rec, { payout: someone }).to).toBe(router);
    expect(buildPayToken(rec, { merchantId: 5n, usdAmount8: 100_000_000n, orderId: order }).to).toBe(router);
    expect(buildApprove(rec, 1_000_000n).to).toBe(usdc);
    expect(buildClaim(rec).to).toBe(lanes);
  });

  it("accepts what it builds, and an approval only for the exact amount shown", () => {
    const approval = buildApprove(rec, 1_000_000n);
    expect(assertListed(rec, approval, { exactApproval: 1_000_000n }).id).toBe("approve");
    expect(send(approval.to, approval.data)).toThrow(/exact amount/); // no amount was shown
    expect(() => assertListed(rec, approval, { exactApproval: 1_000_001n })).toThrow(/not the amount shown/);
  });
});

describe("what the table refuses", () => {
  const approve = (spender: Address, amount: bigint) => encodeFunctionData({ abi: parseAbi(["function approve(address,uint256)"]), args: [spender, amount] });
  const payToken = (id: bigint, token: Address, usd: bigint) => encodeFunctionData({ abi: parseAbi(["function payToken(uint256,address,uint256,bytes32)"]), args: [id, token, usd, order] });

  it("any call that is not listed: a transfer, an approval for all tokens, a permit, a call to nowhere", () => {
    const transfer = encodeFunctionData({ abi: parseAbi(["function transfer(address,uint256)"]), args: [someone, 1n] });
    const approveAll = encodeFunctionData({ abi: parseAbi(["function setApprovalForAll(address,bool)"]), args: [someone, true] });
    const transferFrom = encodeFunctionData({ abi: parseAbi(["function transferFrom(address,address,uint256)"]), args: [someone, someone, 1n] });
    for (const data of [transfer, approveAll, transferFrom, "0x", "0x1234", "0xzz", "0x12345678"]) {
      expect(send(usdc, data), data).toThrow(NotListed);
    }
  });

  it("a listed call sent to the wrong contract", () => {
    expect(send(usdc, payToken(5n, usdc, 1n))).toThrow(/must go to/);
    expect(send(router, approve(router, 1n))).toThrow(/must go to/);
    expect(send(someone, buildClaim(rec).data)).toThrow(/must go to/);
  });

  it("native value on any call", () => {
    const pay = buildPayToken(rec, { merchantId: 5n, usdAmount8: 1n, orderId: order });
    expect(send(pay.to, pay.data, 1n)).toThrow(/native value/);
  });

  it("extra bytes after a call, or an encoding that is not the standard one", () => {
    const pay = buildPayToken(rec, { merchantId: 5n, usdAmount8: 1n, orderId: order });
    expect(send(pay.to, pay.data + "00")).toThrow(/extra or non-standard/);
    expect(send(pay.to, pay.data.slice(0, -2))).toThrow(NotListed);
  });

  it("an approval to anyone but the router, for nothing, for everything, or for more than was shown", () => {
    expect(() => assertListed(rec, { to: usdc, data: approve(someone, 5n) }, { exactApproval: 5n })).toThrow(/only go to the router/);
    expect(() => assertListed(rec, { to: usdc, data: approve(router, 0n) }, { exactApproval: 0n })).toThrow(/more than zero/);
    expect(() => assertListed(rec, { to: usdc, data: approve(router, maxUint256) }, { exactApproval: 5n })).toThrow(/not the amount shown/);
    expect(() => assertListed(rec, { to: usdc, data: approve(router, maxUint256) })).toThrow(/exact amount/);
  });

  it("an unlimited approval, unless the person chose a standing allowance (and even then only to the router)", () => {
    expect(assertListed(rec, { to: usdc, data: approve(router, maxUint256) }, { standingAllowance: true }).id).toBe("approve");
    expect(() => assertListed(rec, { to: usdc, data: approve(someone, maxUint256) }, { standingAllowance: true })).toThrow(/only go to the router/);
  });

  it("a payment in any token but USDC, for nothing, or to no merchant", () => {
    expect(send(router, payToken(5n, someone, 1n))).toThrow(/USDC only/);
    expect(send(router, payToken(5n, usdc, 0n))).toThrow(/above zero/);
    expect(send(router, payToken(0n, usdc, 1n))).toThrow(/above zero/);
  });

  it("a merchant with no payout, a fee above 100%, and a claim of any asset but USDC", () => {
    const reg = (payout: Address, bps: number) => encodeFunctionData({ abi: parseAbi(["function registerMerchant(address,address,uint16,bytes32)"]), args: [payout, zeroAddress, bps, zeroHash] });
    expect(send(router, reg(zeroAddress, 0))).toThrow(/payout address/);
    expect(send(router, reg(someone, 10_001))).toThrow(/10,000/);
    expect(assertListed(rec, { to: router, data: reg(someone, 10_000) }).id).toBe("registerMerchant");
    expect(send(lanes, encodeFunctionData({ abi: parseAbi(["function claim(address)"]), args: [someone] }))).toThrow(/USDC only/);
  });
});

describe("what a person is shown before anything is signed", () => {
  it("the call in words with the exact values, and as a command", () => {
    const pay = buildPayToken(rec, { merchantId: 5n, usdAmount8: 100_000_000n, orderId: order });
    const words = describeCall(rec, pay);
    expect(words).toContain("payToken(merchantId 5");
    expect(words).toContain("[$1]");
    expect(words).toContain(router);
    const cast = castLine(rec, pay);
    expect(cast).toContain(`cast send ${router} "payToken(uint256,address,uint256,bytes32)" 5 ${usdc} 100000000 ${order}`);
    expect(describeCall(rec, buildApprove(rec, 1_000_000n))).toContain("[1 USDC]");
    expect(castLine(rec, buildClaim(rec))).toContain(`"claim(address)" ${usdc}`);
  });
});

describe("the wallet door: the pay button's own writes go through the table", () => {
  // What @access0x1/react's pay button sends: viem-style writeContract arguments built with its own ABI.
  const approveWrite = (amount: bigint) => ({ address: usdc, abi: parseAbi(["function approve(address spender, uint256 amount) returns (bool)"]), functionName: "approve", args: [router, amount] });
  const payWrite = { address: router, abi: ROUTER_ABI, functionName: "payToken", args: [5n, usdc, 100_000_000n, order] };

  it("lets the button's approve and payToken through, and they are the same bytes the code door builds (K4)", () => {
    expect(guardWrite(rec, approveWrite(1_000_000n), { exactApproval: 1_000_000n }).id).toBe("approve");
    expect(guardWrite(rec, payWrite).id).toBe("payToken");
    const viaButton = encodeFunctionData({ abi: ROUTER_ABI, functionName: "payToken", args: [5n, usdc, 100_000_000n, order] } as never);
    expect(viaButton.toLowerCase()).toBe(buildPayToken(rec, { merchantId: 5n, usdAmount8: 100_000_000n, orderId: order }).data.toLowerCase());
  });

  it("refuses an approval that is not the amount shown, and the native payment the button also knows how to make", () => {
    expect(() => guardWrite(rec, approveWrite(1_000_001n), { exactApproval: 1_000_000n })).toThrow(/not the amount shown/);
    expect(() => guardWrite(rec, { address: router, abi: ROUTER_ABI, functionName: "payNative", args: [5n, 1n, order], value: 1n })).toThrow(NotListed);
    expect(() => guardWrite(rec, { address: router, abi: ROUTER_ABI, functionName: "doesNotExist", args: [] })).toThrow(/not a call this template can send/);
  });

  it("never lets a refused call reach the wallet", async () => {
    const reached: unknown[] = [];
    const wallet = { account: someone, writeContract: async (args: never) => (reached.push(args), "0xabc" as Hex) };
    const guarded = guardedWallet(wallet, rec, () => ({ exactApproval: 7n }));
    expect(await guarded.writeContract(approveWrite(7n) as never)).toBe("0xabc");
    await expect(guarded.writeContract(approveWrite(8n) as never)).rejects.toThrow(NotListed);
    await expect(guarded.writeContract({ address: usdc, abi: parseAbi(["function transfer(address,uint256)"]), functionName: "transfer", args: [someone, 1n] } as never)).rejects.toThrow(NotListed);
    expect(reached).toHaveLength(1);
    expect(guarded.account).toBe(someone); // everything else of the wallet is passed through
  });
});
