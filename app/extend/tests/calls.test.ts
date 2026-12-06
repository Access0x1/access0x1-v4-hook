// OUR CALLS TABLE, enforced: every selector equals its signature and is in the ABI `forge inspect Mandate abi` wrote; anything outside the
// table, to another target, with value, with hidden bytes, or an approval that is not exact, is refused before a wallet sees it.

import { readFileSync } from "node:fs";
import { join } from "node:path";
import { encodeFunctionData, getAddress, parseAbi, toFunctionSelector, type Address, type Hex } from "viem";
import { describe, expect, it } from "vitest";
import { decodeSuffix } from "../../../sdk/attribution";
import { CALLS, FLETH_ABI, MANDATE_ABI, MORPHO_ABI, PARTR_ABI, STOCK_GATE_ABI, SWAP_ROUTER_ABI, assertOurCall, buildApprove, buildExit, buildJoin, buildRestore, buildSteer, builderCode, NotOurCall, type RestoreCall } from "../calls";
import { fullKey } from "../deployment";
import { DEPLOYED, NOT_DEPLOYED } from "./helpers";

const pool = DEPLOYED.pools[0]!;
const key = fullKey(DEPLOYED, pool.key);
const ME = "0x00000000000000000000000000000000000000e1" as const;
const STOCK_LEND_FORGE = (JSON.parse(readFileSync(join(process.cwd(), "..", ".forge", "out", "StockLend.sol", "StockLend.json"), "utf8")) as { abi: { type: string; name?: string }[] }).abi;
const LENDER_POT_FORGE = (JSON.parse(readFileSync(join(process.cwd(), "..", ".forge", "out", "LenderPot.sol", "LenderPot.json"), "utf8")) as { abi: { type: string; name?: string }[] }).abi;
const STOCK_STARTER_FORGE = (JSON.parse(readFileSync(join(process.cwd(), "..", ".forge", "out", "StockStarter.sol", "StockStarter.json"), "utf8")) as { abi: { type: string; name?: string }[] }).abi;

describe("the table matches the hook", () => {
  it("each selector is the hash of its signature, and each hook, part R or StockGate call is in its contract's forge-built ABI with that signature", () => {
    expect(CALLS.map((c) => c.name).sort()).toEqual(
      ["approve", "borrowUsdg", "bring", "claimPrize", "claimStake", "close", "collect", "donate", "enter", "enterWithPermit", "enterWithStock", "exit", "exitLoan", "expire", "join", "lendUsdg", "lendWith", "repay", "repayLoan", "sell", "splitPot", "stakeLend", "startPool", "steer", "supplyCollateral", "swap", "swapWithRebate", "tip", "unstakeLend", "withdrawCollateral", "withdrawLend", "wrapFlEth"],
    );
    expect(new Set(CALLS.map((c) => c.selector)).size).toBe(CALLS.length);
    for (const c of CALLS) {
      expect(toFunctionSelector(`function ${c.signature}`), c.name).toBe(c.selector);
      if (c.name === "approve" || c.name === "swap") continue;
      if ("contract" in c) {
        // StockLend's calls are checked against forge's own build of src/helpers/StockLend.sol, not the page's hand-written ABI
        const abi = c.contract === "flETH" ? FLETH_ABI : c.contract === "StockGate" ? STOCK_GATE_ABI : c.contract === "Morpho" ? MORPHO_ABI : c.contract === "StockLend" ? STOCK_LEND_FORGE : c.contract === "StockStarter" ? STOCK_STARTER_FORGE : c.contract === "LenderPot" ? LENDER_POT_FORGE : PARTR_ABI[c.contract as keyof typeof PARTR_ABI];
        const fn = abi.filter((x) => x.type === "function" && toFunctionSelector(x as never) === c.selector);
        expect(fn.length, c.name).toBe(1);
        expect(c.signature.startsWith(`${(fn[0] as { name: string }).name}(`), c.name).toBe(true);
        continue;
      }
      const inAbi = MANDATE_ABI.filter((x) => x.type === "function" && x.name === c.name);
      expect(inAbi.length, c.name).toBe(1);
      expect(toFunctionSelector(inAbi[0] as never), c.name).toBe(c.selector);
    }
  });

  it("the one swap is v4-core's PoolSwapTest.swap, read from its pinned source: the same arguments in the same order, payable", () => {
    const swap = CALLS.find((c) => c.name === "swap")!;
    expect(swap.selector).toBe("0x2229d0b4");
    expect(swap.target).toBe("swapRouter");
    expect(toFunctionSelector(SWAP_ROUTER_ABI[0] as never)).toBe(swap.selector);
    const v4 = join(process.cwd(), "..", "lib", "uniswap-hooks", "lib", "v4-core", "src");
    const router = readFileSync(join(v4, "test", "PoolSwapTest.sol"), "utf8");
    const params = readFileSync(join(v4, "types", "PoolOperation.sol"), "utf8");
    expect(router).toMatch(/function swap\(PoolKey memory key, SwapParams memory params, TestSettings memory testSettings, bytes memory hookData\)\s*external\s*payable/);
    expect(router).toMatch(/struct TestSettings \{\s*bool takeClaims;\s*bool settleUsingBurn;\s*\}/);
    expect(params).toMatch(/struct SwapParams \{[^}]*bool zeroForOne;[^}]*int256 amountSpecified;[^}]*uint160 sqrtPriceLimitX96;\s*\}/);
    // it sends back the ETH a swap did not use, to whoever called it, in the same call
    expect(router).toMatch(/if \(ethBalance > 0\) CurrencyLibrary\.ADDRESS_ZERO\.transfer\(msg\.sender, ethBalance\);/);
    expect(SWAP_ROUTER_ABI[0].stateMutability).toBe("payable");
    expect(SWAP_ROUTER_ABI[0].inputs.map((i) => i.name)).toEqual(["key", "params", "testSettings", "hookData"]);
    // the same router buys a floor token (the floor sale's Buy step): its words are the table's floorWords, the one swap of a floor pool
    expect((swap as { floorWords?: string }).floorWords).toMatch(/^BUY A FLOOR TOKEN: one swap in a floor pool the record lists/);
  });

  it("the floor buy's wrap is flETH's deposit(uint256), selector 0xb6b55f25, payable, with a value rule, to the floor sale's own flETH", () => {
    const w = CALLS.find((c) => c.name === "wrapFlEth")! as { contract?: string; selector: string; target: string; value?: string };
    expect(w.contract).toBe("flETH");
    expect(w.selector).toBe("0xb6b55f25");
    expect(toFunctionSelector(FLETH_ABI[0] as never)).toBe(w.selector);
    expect(FLETH_ABI[0].stateMutability).toBe("payable");
    expect(w.target).toBe("flEth");
    expect(w.value).toMatch(/^exactly the ETH wrapped/);
  });

  it("the exit, the approval, every part R call, the Borrow page's Morpho calls and the Lend page's calls that swap nothing need no price of ours (a Mandate swap falls back to the base fee; Morpho reads its own), and nothing else", () => {
    expect(CALLS.filter((c) => !c.needsPrice).map((c) => c.name).sort()).toEqual(
      ["approve", "borrowUsdg", "claimPrize", "claimStake", "close", "collect", "donate", "enter", "exit", "exitLoan", "expire", "lendUsdg", "repay", "repayLoan", "sell", "splitPot", "stakeLend", "supplyCollateral", "swapWithRebate", "tip", "unstakeLend", "withdrawCollateral", "withdrawLend", "wrapFlEth"],
    );
  });
});

describe("what the table refuses", () => {
  const exit = buildExit(DEPLOYED, key, { shares: 10n, min0: 1n, min1: 2n, to: ME, deadline: 99n }, null);

  it("accepts the exit it built, and the same exit with a builder-code suffix", () => {
    expect(assertOurCall(DEPLOYED, exit).name).toBe("exit");
    const tagged = buildExit(DEPLOYED, key, { shares: 10n, min0: 1n, min1: 2n, to: ME, deadline: 99n }, "bc_5f824aso");
    expect(decodeSuffix(tagged.data)?.codes).toEqual(["bc_5f824aso"]);
    expect(decodeSuffix(tagged.data)?.txData).toBe(exit.data);
    expect(assertOurCall(DEPLOYED, tagged).name).toBe("exit");
  });

  it("refuses value, another target, hidden bytes, a selector not in the table, and a key naming another hook", () => {
    expect(() => assertOurCall(DEPLOYED, { ...exit, value: 1n })).toThrow(NotOurCall);
    expect(() => assertOurCall(DEPLOYED, { ...exit, to: "0x0000000000000000000000000000000000000bad" })).toThrow(NotOurCall);
    expect(() => assertOurCall(DEPLOYED, { ...exit, data: (exit.data + "00") as Hex })).toThrow(NotOurCall);
    const transfer = encodeFunctionData({ abi: parseAbi(["function transfer(address,uint256,uint256) returns (bool)"]), functionName: "transfer", args: [ME, 1n, 1n] });
    expect(() => assertOurCall(DEPLOYED, { to: DEPLOYED.hook!, data: transfer })).toThrow(NotOurCall);
    const otherHook = buildExit(DEPLOYED, { ...key, hooks: "0x0000000000000000000000000000000000004444" }, { shares: 1n, min0: 0n, min1: 0n, to: ME, deadline: 1n }, null);
    expect(() => assertOurCall(DEPLOYED, otherHook)).toThrow(/must name the hook/);
  });

  it("an approval: only to the pool's tokens, only to the hook, only the exact amount shown", () => {
    const a = buildApprove(DEPLOYED, key.currency0, 500n, null);
    expect(assertOurCall(DEPLOYED, a, { key, exactApproval: 500n }).name).toBe("approve");
    expect(() => assertOurCall(DEPLOYED, a, { key, exactApproval: 499n })).toThrow(/exact amount/);
    expect(() => assertOurCall(DEPLOYED, a, { key })).toThrow(/exact amount/);
    expect(() => assertOurCall(DEPLOYED, { ...a, to: "0x0000000000000000000000000000000000000bad" }, { key, exactApproval: 500n })).toThrow(/two tokens/);
    const toSomeoneElse = encodeFunctionData({ abi: parseAbi(["function approve(address,uint256) returns (bool)"]), functionName: "approve", args: [ME, 500n] });
    expect(() => assertOurCall(DEPLOYED, { to: key.currency0, data: toSomeoneElse }, { key, exactApproval: 500n })).toThrow(/spender/);
  });

  it("join and steer go to the hook and pass", () => {
    expect(assertOurCall(DEPLOYED, buildJoin(DEPLOYED, key, { shares: 2000n, max0: 5n, max1: 6n, to: ME, deadline: 9n }, null)).name).toBe("join");
    expect(assertOurCall(DEPLOYED, buildSteer(DEPLOYED, key, { width: 120, sender: "0x0000000000000000000000000000000000000000", deadline: 9n, signature: "0x1234" }, null)).name).toBe("steer");
  });

  it("a JOIN into an ETH pool carries exactly its ETH maximum, and nothing else carries value", () => {
    const ethKey = { ...key, currency0: "0x0000000000000000000000000000000000000000" as const };
    const join = buildJoin(DEPLOYED, ethKey, { shares: 2000n, max0: 5n, max1: 6n, to: ME, deadline: 9n }, null);
    expect(join.value).toBe(5n);
    expect(assertOurCall(DEPLOYED, join).name).toBe("join");
    for (const wrong of [0n, 4n, 6n]) expect(() => assertOurCall(DEPLOYED, { ...join, value: wrong })).toThrow(/exactly its ETH maximum/);
    // the same join into a pool of two tokens carries none
    const tokens = buildJoin(DEPLOYED, key, { shares: 2000n, max0: 5n, max1: 6n, to: ME, deadline: 9n }, null);
    expect(tokens.value).toBe(0n);
    expect(() => assertOurCall(DEPLOYED, { ...tokens, value: 5n })).toThrow(/no native value/);
    // an exit or a steer of an ETH pool carries none either
    const ethExit = buildExit(DEPLOYED, ethKey, { shares: 1n, min0: 0n, min1: 0n, to: ME, deadline: 1n }, null);
    expect(ethExit.value).toBe(0n);
    expect(() => assertOurCall(DEPLOYED, { ...ethExit, value: 1n })).toThrow(/no native value/);
    // ETH is never approved, and an approval never carries value
    expect(() => buildApprove(DEPLOYED, ethKey.currency0, 5n, null)).toThrow(/needs no approval/);
    const usdc = buildApprove(DEPLOYED, ethKey.currency1, 6n, null);
    expect(assertOurCall(DEPLOYED, usdc, { key: ethKey, exactApproval: 6n }).name).toBe("approve");
    expect(() => assertOurCall(DEPLOYED, { ...usdc, value: 1n }, { key: ethKey, exactApproval: 6n })).toThrow(/no native value/);
    expect(() => assertOurCall(DEPLOYED, { ...usdc, to: ethKey.currency0 }, { key: ethKey, exactApproval: 6n })).toThrow(/needs no approval/);
  });

  it("nothing can be built or sent while the hook is not deployed", () => {
    expect(() => buildExit(NOT_DEPLOYED, key, { shares: 1n, min0: 0n, min1: 0n, to: ME, deadline: 1n }, null)).toThrow(/not deployed/);
    expect(() => assertOurCall(NOT_DEPLOYED, exit)).toThrow(/not deployed/);
  });
});

describe("the builder code is optional", () => {
  it("none set means no suffix; a code with a comma is refused", () => {
    expect(builderCode("")).toBeNull();
    expect(builderCode(" bc_5f824aso ")).toBe("bc_5f824aso");
    expect(() => builderCode("a,b")).toThrow(/comma/);
    expect(buildExit(DEPLOYED, key, { shares: 1n, min0: 0n, min1: 0n, to: ME, deadline: 1n }, null).suffix).toBeNull();
  });
});

// THE ONE SWAP THE PAGE MAY SEND: to the router in the record, in this pool, exact input of the planned most, its limit
// Chainlink's price, settled in the coins themselves, no hook data, and the approval for it to that router only, for that coin only.
describe("the price-restoring swap and its approval", () => {
  const ROUTER = "0x000000000000000000000000000000000000c0de" as Address;
  const rec = { ...DEPLOYED, swapRouter: ROUTER };
  const ethKey = { ...key, currency0: "0x0000000000000000000000000000000000000000" as Address };
  const usdcIn: RestoreCall = { zeroForOne: false, maxIn: 5_000_000n, limit: 3_244_431_790_938_961_898_597_487n };
  const ethIn: RestoreCall = { zeroForOne: true, maxIn: 10n ** 15n, limit: 3_244_431_790_938_961_898_597_487n };

  it("accepts the swap it built, both ways, ETH paid with the call only when ETH goes in", () => {
    const a = buildRestore(rec, key, usdcIn, null);
    expect(a.to).toBe(getAddress(ROUTER));
    expect(a.value).toBe(0n);
    expect(assertOurCall(rec, a, { key, restore: usdcIn }).name).toBe("swap");
    const b = buildRestore(rec, ethKey, ethIn, null);
    expect(b.value).toBe(ethIn.maxIn);
    expect(assertOurCall(rec, b, { key: ethKey, restore: ethIn }).name).toBe("swap");
    // a token pool that puts token0 in: no value either
    expect(buildRestore(rec, key, { ...ethIn }, null).value).toBe(0n);
  });

  it("refuses a record with no router, a swap to anything else, and a swap with no plan", () => {
    expect(() => buildRestore(DEPLOYED, key, usdcIn, null)).toThrow(NotOurCall);
    const a = buildRestore(rec, key, usdcIn, null);
    expect(() => assertOurCall(rec, { ...a, to: "0x000000000000000000000000000000000000bad1" }, { key, restore: usdcIn })).toThrow(/swap router in the record/);
    expect(() => assertOurCall(rec, a, { key })).toThrow(/put the pool's price back/);
    expect(() => assertOurCall(rec, a, { restore: usdcIn })).toThrow(/put the pool's price back/);
  });

  it("refuses another direction, another amount, another limit, another pool", () => {
    const a = buildRestore(rec, key, usdcIn, null);
    expect(() => assertOurCall(rec, a, { key, restore: { ...usdcIn, zeroForOne: true } })).toThrow(/planned direction/);
    expect(() => assertOurCall(rec, a, { key, restore: { ...usdcIn, maxIn: usdcIn.maxIn + 1n } })).toThrow(/planned direction/);
    expect(() => assertOurCall(rec, a, { key, restore: { ...usdcIn, limit: usdcIn.limit + 1n } })).toThrow(/planned direction/);
    expect(() => assertOurCall(rec, a, { key: { ...key, fee: 3000 }, restore: usdcIn })).toThrow(/in this pool only/);
    const elsewhere = { ...key, hooks: "0x0000000000000000000000000000000000000bad" as Address };
    expect(() => buildRestore(rec, elsewhere, usdcIn, null)).toThrow(NotOurCall);
  });

  it("refuses claims, hook data, an exact-output swap, and any other value", () => {
    const keyT = { currency0: key.currency0, currency1: key.currency1, fee: key.fee, tickSpacing: key.tickSpacing, hooks: key.hooks };
    const raw = (params: object, settings: object, hookData: Hex) =>
      ({ to: ROUTER, value: 0n, data: encodeFunctionData({ abi: SWAP_ROUTER_ABI, functionName: "swap", args: [keyT, params, settings, hookData] as never }) });
    const p = { zeroForOne: false, amountSpecified: -usdcIn.maxIn, sqrtPriceLimitX96: usdcIn.limit };
    const t = { takeClaims: false, settleUsingBurn: false };
    expect(assertOurCall(rec, raw(p, t, "0x"), { key, restore: usdcIn }).name).toBe("swap");
    expect(() => assertOurCall(rec, raw(p, { ...t, takeClaims: true }, "0x"), { key, restore: usdcIn })).toThrow(/never in claims/);
    expect(() => assertOurCall(rec, raw(p, { ...t, settleUsingBurn: true }, "0x"), { key, restore: usdcIn })).toThrow(/never in claims/);
    expect(() => assertOurCall(rec, raw(p, t, "0x01"), { key, restore: usdcIn })).toThrow(/no data for the hook/);
    expect(() => assertOurCall(rec, raw({ ...p, amountSpecified: usdcIn.maxIn }, t, "0x"), { key, restore: usdcIn })).toThrow(/exact input/);
    expect(() => assertOurCall(rec, { ...raw(p, t, "0x"), value: 1n }, { key, restore: usdcIn })).toThrow(/carries exactly its most/);
    const b = buildRestore(rec, ethKey, ethIn, null);
    expect(() => assertOurCall(rec, { ...b, value: ethIn.maxIn - 1n }, { key: ethKey, restore: ethIn })).toThrow(/carries exactly its most/);
    expect(() => assertOurCall(rec, { ...b, value: ethIn.maxIn + 1n }, { key: ethKey, restore: ethIn })).toThrow(/carries exactly its most/);
  });

  it("the approval for it: to the router in the record, for the coin the swap puts in, for exactly its most", () => {
    const ok = buildApprove(rec, key.currency1, usdcIn.maxIn, null, "router");
    expect(assertOurCall(rec, ok, { key, exactApproval: usdcIn.maxIn, spender: "router", restore: usdcIn }).name).toBe("approve");
    // to the hook instead, with the router's context: refused
    const toHook = buildApprove(rec, key.currency1, usdcIn.maxIn, null);
    expect(() => assertOurCall(rec, toHook, { key, exactApproval: usdcIn.maxIn, spender: "router", restore: usdcIn })).toThrow(/swap router in the record as the spender/);
    // to the router, read as an approval to the hook: refused
    expect(() => assertOurCall(rec, ok, { key, exactApproval: usdcIn.maxIn })).toThrow(/names the hook as the spender/);
    // the other coin: refused
    const other = buildApprove(rec, key.currency0, usdcIn.maxIn, null, "router");
    expect(() => assertOurCall(rec, other, { key, exactApproval: usdcIn.maxIn, spender: "router", restore: usdcIn })).toThrow(/coin the swap puts in only/);
    // more than the most: refused; with no swap it is for: refused
    expect(() => assertOurCall(rec, ok, { key, exactApproval: usdcIn.maxIn - 1n, spender: "router", restore: usdcIn })).toThrow(/exact amount/);
    expect(() => assertOurCall(rec, ok, { key, exactApproval: usdcIn.maxIn, spender: "router" })).toThrow(/goes with the swap/);
    // ETH is never approved
    expect(() => buildApprove(rec, ethKey.currency0, 1n, null, "router")).toThrow(NotOurCall);
  });
});
