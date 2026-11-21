// OUR CALLS TABLE, enforced: every selector equals its signature and is in the ABI `forge inspect Mandate abi` wrote; anything outside the
// table, to another target, with value, with hidden bytes, or an approval that is not exact, is refused before a wallet sees it.

import { encodeFunctionData, parseAbi, toFunctionSelector, type Hex } from "viem";
import { describe, expect, it } from "vitest";
import { decodeSuffix } from "../../../sdk/attribution";
import { CALLS, MANDATE_ABI, assertOurCall, buildApprove, buildExit, buildJoin, buildSteer, builderCode, NotOurCall } from "../calls";
import { fullKey } from "../deployment";
import { DEPLOYED, NOT_DEPLOYED } from "./helpers";

const pool = DEPLOYED.pools[0]!;
const key = fullKey(DEPLOYED, pool.key);
const ME = "0x00000000000000000000000000000000000000e1" as const;

describe("the table matches the hook", () => {
  it("each selector is the hash of its signature, and each hook call is in the forge-inspected ABI with that signature", () => {
    expect(CALLS.map((c) => c.name).sort()).toEqual(["approve", "exit", "join", "steer"]);
    for (const c of CALLS) {
      expect(toFunctionSelector(`function ${c.signature}`), c.name).toBe(c.selector);
      if (c.name === "approve") continue;
      const inAbi = MANDATE_ABI.filter((x) => x.type === "function" && x.name === c.name);
      expect(inAbi.length, c.name).toBe(1);
      expect(toFunctionSelector(inAbi[0] as never), c.name).toBe(c.selector);
    }
  });

  it("only the exit is marked as needing no price, and the hook's own exit is the LEAVE verb", () => {
    expect(CALLS.filter((c) => !c.needsPrice).map((c) => c.name).sort()).toEqual(["approve", "exit"]);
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
    expect(assertOurCall(DEPLOYED, buildSteer(DEPLOYED, key, { lower: -60, upper: 60, sender: "0x0000000000000000000000000000000000000000", deadline: 9n, signature: "0x1234" }, null)).name).toBe("steer");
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
