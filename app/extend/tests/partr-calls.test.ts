// PART R'S CALLS (plan 13 part M, slice M2): the pot's swap and collect, the jar's donate, tip and daily draw, the floor sale. Each goes
// only to the contract the record names, only once the record check passed on a read of the chain, with exactly the value its contract
// demands (HumanRebate.swap, TipJar.donate and TipJar.tip refuse any other with BadValue; the rest are not payable), and an approval for
// one names that contract for exactly what the call takes of that coin. Every rule is broken here once, from the outside.

import { encodeFunctionData, getAddress, parseAbi, type Address, type Hex } from "viem";
import { describe, expect, it } from "vitest";
import {
  assertOurCall,
  buildApprove,
  buildClaimPrize,
  buildClose,
  buildCollect,
  buildDonate,
  buildEnter,
  buildExpire,
  buildExit,
  buildSell,
  buildSwapWithRebate,
  buildTip,
  NotOurCall,
  PARTR_ABI,
  pullsOf,
  type Built,
  type Context,
} from "../calls";
import { fullKey, mandate, parseRecord, type MandateRecord, type PoolKey } from "../deployment";
import { checkPartR, ZERO_ADDRESS, type PartRRead } from "../record";
import { DEPLOYED, MADE_UP_HOOK } from "./helpers";

const a = (n: number): Address => getAddress("0x" + n.toString(16).padStart(40, "0"));
const HOOK = getAddress(MADE_UP_HOOK);
const PM = a(0x04);
const SAFE = a(0x5afe);
const HUMAN = a(0x4c);
const BADGES = a(0xb4);
const POT = a(0x907);
const JAR = a(0x1a2);
const FLOOR = a(0xf100);
const VRF = a(0x5f2);
const ME = a(0xe1);
const USDC = a(0x0b);
const FLETH = a(0xf1e7);
const FLOOR_TOKEN = a(0xf10);
const ETH = ZERO_ADDRESS;

const record = (extra: Record<string, unknown> = {}): MandateRecord =>
  parseRecord({
    mandate: {
      chainId: 1301,
      chainName: "Unichain Sepolia",
      deployed: true,
      poolManager: PM,
      hook: HOOK,
      lens: null,
      priceSource: null,
      mask: "0x28C8",
      pools: [],
      humanCheck: HUMAN,
      badges: BADGES,
      pot: POT,
      tipJar: { address: JAR, draw: true },
      floorToDollars: FLOOR,
      ...extra,
    },
  });

/** The record check on a chain that agrees with every name: the only way a part R call is let through. */
const liveFor = (rec: MandateRecord) => {
  const read: PartRRead = {
    code: { humanCheck: true, badges: true, pot: true, tipJar: true, floorToDollars: true },
    pot: { hook: HOOK, poolManager: PM, safe: SAFE, human: HUMAN },
    tipJar: { hook: HOOK, poolManager: PM, safe: SAFE, human: ZERO_ADDRESS, coordinator: rec.tipJar?.draw ? VRF : ZERO_ADDRESS },
    floorToDollars: { hook: HOOK, poolManager: PM },
    humanCheck: { badges: BADGES },
  };
  const c = checkPartR(rec, read);
  expect(c.live, c.says).toBe(true);
  return c;
};

const REC = record();
const LIVE = liveFor(REC);
const ok: Context = { partR: LIVE };
const tokens = fullKey(DEPLOYED, DEPLOYED.pools[0]!.key); // two tokens, the made-up hook
const ethKey: PoolKey = { ...tokens, currency0: ETH, currency1: USDC };
const floorPool: PoolKey = { currency0: FLOOR_TOKEN, currency1: FLETH, fee: 0, tickSpacing: 60, hooks: a(0xf1a) };
const D = 99n;

/** One of each part R call, as the pages build it, with nothing odd in it. */
const each = (rec = REC): [string, Built][] => [
  ["swapWithRebate", buildSwapWithRebate(rec, ethKey, { zeroForOne: true, amountIn: 1000n, minOut: 1n, deadline: D }, null)],
  ["collect", buildCollect(rec, ethKey, null)],
  ["donate", buildDonate(rec, ethKey, { amount0: 7n, amount1: 8n }, null)],
  ["tip", buildTip(rec, { coin: USDC, amount: 5n }, null)],
  ["enter", buildEnter(rec, null)],
  ["close", buildClose(rec, null)],
  ["expire", buildExpire(rec, 3n, null)],
  ["claimPrize", buildClaimPrize(rec, { day: 3n, coin: USDC, to: ME }, null)],
  ["sell", buildSell(rec, floorPool, ethKey, { amountIn: 40n, minOut: 1n, to: ME, deadline: D }, null)],
];

describe("part R's calls go where the record says, once the record check passed", () => {
  it("each call it builds passes, to its own contract, and the same call with a builder-code suffix passes", () => {
    const where: Record<string, Address> = { swapWithRebate: POT, collect: POT, sell: FLOOR };
    for (const [name, call] of each()) {
      expect(call.name).toBe(name);
      expect(call.to, name).toBe(where[name] ?? JAR);
      expect(assertOurCall(REC, call, ok).name, name).toBe(name);
    }
    const tagged = buildEnter(REC, "bc_5f824aso");
    expect(tagged.suffix).toBe("bc_5f824aso");
    expect(assertOurCall(REC, tagged, ok).name).toBe("enter");
  });

  it("with no check, a failed check or a check of nothing, none is let through", () => {
    const failed = checkPartR(REC, null);
    expect(failed.live).toBe(false);
    for (const [name, call] of each()) {
      expect(() => assertOurCall(REC, call), name).toThrow(/not checked on this network/);
      expect(() => assertOurCall(REC, call, { partR: failed }), name).toThrow(/not checked on this network/);
      expect(() => assertOurCall(REC, call, { partR: { ...LIVE, live: false } }), name).toThrow(/not checked on this network/);
    }
  });

  it("a network whose record names none of them builds none: the live test network today", () => {
    expect(mandate.pot).toBeNull();
    expect(mandate.tipJar).toBeNull();
    expect(mandate.floorToDollars).toBeNull();
    const bare = record({ humanCheck: null, badges: null, pot: null, tipJar: null, floorToDollars: null });
    expect(() => buildSwapWithRebate(bare, ethKey, { zeroForOne: true, amountIn: 1n, minOut: 0n, deadline: D }, null)).toThrow(/Not on this network yet: the record names no pot/);
    expect(() => buildDonate(bare, ethKey, { amount0: 1n, amount1: 0n }, null)).toThrow(/Not on this network yet: the record names no tipJar/);
    expect(() => buildSell(bare, floorPool, ethKey, { amountIn: 1n, minOut: 0n, to: ME, deadline: D }, null)).toThrow(/Not on this network yet: the record names no floorToDollars/);
    // a call built for a full record is refused against a record that names none, whatever the check says
    const [, swap] = each()[0]!;
    expect(() => assertOurCall(bare, swap, ok)).toThrow(/Not on this network yet/);
  });

  it("each refuses another target: the hook, another part R contract, anything else", () => {
    for (const [name, call] of each()) {
      for (const to of [HOOK, POT, JAR, FLOOR, a(0xbad)]) {
        if (to === call.to) continue;
        expect(() => assertOurCall(REC, { ...call, to }, ok), `${name} to ${to}`).toThrow(NotOurCall);
      }
    }
  });

  it("each refuses hidden bytes after its arguments", () => {
    for (const [name, call] of each()) expect(() => assertOurCall(REC, { ...call, data: (call.data + "00") as Hex }, ok), name).toThrow(NotOurCall);
  });

  it("the hook's own calls are still refused at a part R contract, and a part R call is refused at the hook", () => {
    const exit = buildExit(REC, ethKey, { shares: 1n, min0: 0n, min1: 0n, to: ME, deadline: D }, null);
    expect(() => assertOurCall(REC, { ...exit, to: POT }, ok)).toThrow(/goes to the hook/);
    const [, enter] = each()[4]!;
    expect(() => assertOurCall(REC, { ...enter, to: HOOK }, ok)).toThrow(/goes to the tipJar/);
  });
});

describe("each part R call carries exactly the value its contract demands", () => {
  it("the pot's swap: exactly amountIn when ETH goes in, none when a token goes in", () => {
    const ethIn = buildSwapWithRebate(REC, ethKey, { zeroForOne: true, amountIn: 1000n, minOut: 1n, deadline: D }, null);
    expect(ethIn.value).toBe(1000n);
    for (const v of [0n, 999n, 1001n]) expect(() => assertOurCall(REC, { ...ethIn, value: v }, ok)).toThrow(/exactly its amount when ETH goes in/);
    const usdcIn = buildSwapWithRebate(REC, ethKey, { zeroForOne: false, amountIn: 1000n, minOut: 1n, deadline: D }, null);
    expect(usdcIn.value).toBe(0n);
    expect(assertOurCall(REC, usdcIn, ok).name).toBe("swapWithRebate");
    expect(() => assertOurCall(REC, { ...usdcIn, value: 1000n }, ok)).toThrow(/exactly its amount when ETH goes in/);
    const tokenPool = buildSwapWithRebate(REC, tokens, { zeroForOne: true, amountIn: 1000n, minOut: 1n, deadline: D }, null);
    expect(tokenPool.value).toBe(0n);
    expect(() => assertOurCall(REC, { ...tokenPool, value: 1n }, ok)).toThrow(/exactly its amount/);
  });

  it("a donation: exactly amount0 when the pool's first coin is ETH, none in a pool of two tokens", () => {
    const eth = buildDonate(REC, ethKey, { amount0: 7n, amount1: 8n }, null);
    expect(eth.value).toBe(7n);
    for (const v of [0n, 6n, 8n, 15n]) expect(() => assertOurCall(REC, { ...eth, value: v }, ok)).toThrow(/exactly its ETH amount/);
    const two = buildDonate(REC, tokens, { amount0: 7n, amount1: 8n }, null);
    expect(two.value).toBe(0n);
    expect(assertOurCall(REC, two, ok).name).toBe("donate");
    expect(() => assertOurCall(REC, { ...two, value: 7n }, ok)).toThrow(/exactly its ETH amount/);
  });

  it("a tip: exactly its amount in ETH, none in a token", () => {
    const eth = buildTip(REC, { coin: ETH, amount: 5n }, null);
    expect(eth.value).toBe(5n);
    expect(assertOurCall(REC, eth, ok).name).toBe("tip");
    for (const v of [0n, 4n, 6n]) expect(() => assertOurCall(REC, { ...eth, value: v }, ok)).toThrow(/tip in ETH carries exactly its amount/);
    const token = buildTip(REC, { coin: USDC, amount: 5n }, null);
    expect(token.value).toBe(0n);
    expect(() => assertOurCall(REC, { ...token, value: 5n }, ok)).toThrow(/tip in a token carries none/);
  });

  it("ENTER carries no value: its builder has no value to give, and an entry with any value is refused", () => {
    const enter = buildEnter(REC, null);
    expect(enter.value).toBe(0n);
    expect(buildEnter.length).toBe(1); // the record, and the builder code only (which has a default)
    expect(enter.data).toBe(encodeFunctionData({ abi: PARTR_ABI.TipJar, functionName: "enter" }));
    for (const v of [1n, 10n ** 18n]) expect(() => assertOurCall(REC, { ...enter, value: v }, ok)).toThrow(/enter carries no value/);
  });

  it("collect, close, expire, claim and sell carry none", () => {
    for (const [name, call] of each()) {
      if (["swapWithRebate", "donate", "tip", "enter"].includes(name)) continue;
      expect(call.value, name).toBe(0n);
      expect(() => assertOurCall(REC, { ...call, value: 1n }, ok), name).toThrow(new RegExp(`${name} carries no value`));
    }
  });
});

describe("each part R call keeps to its own pool and its own arguments", () => {
  const elsewhere: PoolKey = { ...ethKey, hooks: a(0x4444) };
  const raw = (to: Address, fn: string, args: unknown[], value = 0n) =>
    ({ to, value, data: encodeFunctionData({ abi: fn === "sell" ? PARTR_ABI.FloorToDollars : fn === "swap" || fn === "collect" ? PARTR_ABI.HumanRebate : PARTR_ABI.TipJar, functionName: fn, args } as never) });
  const t = (k: PoolKey) => ({ currency0: k.currency0, currency1: k.currency1, fee: k.fee, tickSpacing: k.tickSpacing, hooks: k.hooks });

  it("the pot's swap, collect and a donation are in a pool of the hook in the record only, built or sent", () => {
    expect(() => buildSwapWithRebate(REC, elsewhere, { zeroForOne: false, amountIn: 1n, minOut: 0n, deadline: D }, null)).toThrow(/hook in the record only/);
    expect(() => buildCollect(REC, elsewhere, null)).toThrow(/hook in the record only/);
    expect(() => buildDonate(REC, elsewhere, { amount0: 0n, amount1: 1n }, null)).toThrow(/hook in the record only/);
    expect(() => assertOurCall(REC, raw(POT, "swap", [t(elsewhere), false, 1n, 0n, D]), ok)).toThrow(/hook in the record only/);
    expect(() => assertOurCall(REC, raw(POT, "collect", [t(elsewhere)]), ok)).toThrow(/hook in the record only/);
    expect(() => assertOurCall(REC, raw(JAR, "donate", [t(elsewhere), 0n, 1n]), ok)).toThrow(/hook in the record only/);
  });

  it("refuses a swap, a sale or a tip of nothing, a donation of nothing, and a prize or dollars sent to nobody", () => {
    expect(() => assertOurCall(REC, raw(POT, "swap", [t(ethKey), false, 0n, 0n, D]), ok)).toThrow(/more than nothing/);
    expect(() => assertOurCall(REC, raw(JAR, "donate", [t(ethKey), 0n, 0n]), ok)).toThrow(/more than nothing/);
    expect(() => assertOurCall(REC, raw(JAR, "tip", [USDC, 0n]), ok)).toThrow(/more than nothing/);
    expect(() => assertOurCall(REC, raw(FLOOR, "sell", [t(floorPool), t(ethKey), 0n, 0n, ME, D]), ok)).toThrow(/more than nothing/);
    expect(() => assertOurCall(REC, raw(JAR, "claim", [3n, USDC, ETH]), ok)).toThrow(/never to nobody/);
    expect(() => assertOurCall(REC, raw(FLOOR, "sell", [t(floorPool), t(ethKey), 1n, 0n, ETH, D]), ok)).toThrow(/never to nobody/);
  });

  it("the floor sale's dollars come from an ETH pool of the hook in the record only", () => {
    expect(() => buildSell(REC, floorPool, tokens, { amountIn: 1n, minOut: 0n, to: ME, deadline: D }, null)).toThrow(/ETH pool of the hook/);
    expect(() => buildSell(REC, floorPool, elsewhere, { amountIn: 1n, minOut: 0n, to: ME, deadline: D }, null)).toThrow(/ETH pool of the hook/);
    expect(() => assertOurCall(REC, raw(FLOOR, "sell", [t(floorPool), t(elsewhere), 1n, 0n, ME, D]), ok)).toThrow(/hook in the record only/);
    expect(() => assertOurCall(REC, raw(FLOOR, "sell", [t(floorPool), t(tokens), 1n, 0n, ME, D]), ok)).toThrow(/is an ETH pool/);
  });

  it("tip, enter, close, expire and claim need the daily draw; a donation does not", () => {
    const noDraw = record({ tipJar: { address: JAR, draw: false } });
    const live = { partR: liveFor(noDraw) };
    expect(() => buildTip(noDraw, { coin: USDC, amount: 1n }, null)).toThrow(/daily draw does not run/);
    expect(() => buildEnter(noDraw, null)).toThrow(/daily draw does not run/);
    expect(() => buildClose(noDraw, null)).toThrow(/daily draw does not run/);
    expect(() => buildExpire(noDraw, 1n, null)).toThrow(/daily draw does not run/);
    expect(() => buildClaimPrize(noDraw, { day: 1n, coin: USDC, to: ME }, null)).toThrow(/daily draw does not run/);
    for (const [name, call] of each()) {
      if (!["tip", "enter", "close", "expire", "claimPrize"].includes(name)) continue;
      expect(() => assertOurCall(noDraw, call, live), name).toThrow(/daily draw does not run/);
    }
    expect(assertOurCall(noDraw, buildDonate(noDraw, ethKey, { amount0: 1n, amount1: 0n }, null), live).name).toBe("donate");
  });
});

describe("an approval for a part R call: that contract, that coin, exactly what the call takes", () => {
  const swapUsdc = buildSwapWithRebate(REC, ethKey, { zeroForOne: false, amountIn: 1000n, minOut: 1n, deadline: D }, null);
  const forSwap: Context = { partR: LIVE, spender: "pot", forCall: swapUsdc };

  it("what each call takes, from the outside: ETH is never in it", () => {
    expect(pullsOf(REC, "swapWithRebate", [ethKey, false, 1000n])).toEqual([{ spender: POT, token: USDC, amount: 1000n }]);
    expect(pullsOf(REC, "swapWithRebate", [ethKey, true, 1000n])).toEqual([]);
    expect(pullsOf(REC, "donate", [ethKey, 7n, 8n])).toEqual([{ spender: JAR, token: USDC, amount: 8n }]);
    expect(pullsOf(REC, "donate", [tokens, 7n, 0n])).toEqual([{ spender: JAR, token: getAddress(tokens.currency0), amount: 7n }]);
    expect(pullsOf(REC, "tip", [USDC, 5n])).toEqual([{ spender: JAR, token: USDC, amount: 5n }]);
    expect(pullsOf(REC, "tip", [ETH, 5n])).toEqual([]);
    expect(pullsOf(REC, "sell", [floorPool, ethKey, 40n], FLETH)).toEqual([{ spender: FLOOR, token: FLOOR_TOKEN, amount: 40n }]);
    for (const n of ["enter", "close", "expire", "claimPrize", "collect"] as const) expect(pullsOf(REC, n, [])).toEqual([]);
  });

  it("the pot's swap of a token: approve the pot for exactly amountIn of that token", () => {
    const good = buildApprove(REC, USDC, 1000n, null, "pot");
    expect(good.to).toBe(USDC);
    expect(assertOurCall(REC, good, forSwap).name).toBe("approve");
    for (const amount of [999n, 1001n, 2n ** 256n - 1n]) expect(() => assertOurCall(REC, buildApprove(REC, USDC, amount, null, "pot"), forSwap)).toThrow(/exact amount the call takes/);
    expect(() => assertOurCall(REC, buildApprove(REC, a(0x0c), 1000n, null, "pot"), forSwap)).toThrow(/does not take from you/);
    expect(() => assertOurCall(REC, { ...good, value: 1n }, forSwap)).toThrow(/no native value/);
  });

  it("refuses an approval with no call it goes with, a call that would itself be refused, and a call that is not checked", () => {
    const good = buildApprove(REC, USDC, 1000n, null, "pot");
    expect(() => assertOurCall(REC, good, { partR: LIVE, spender: "pot" })).toThrow(/goes with that call/);
    expect(() => assertOurCall(REC, good, { ...forSwap, forCall: { ...swapUsdc, value: 1000n } })).toThrow(/exactly its amount/);
    expect(() => assertOurCall(REC, good, { ...forSwap, partR: undefined })).toThrow(/not checked on this network/);
    expect(() => assertOurCall(REC, good, { ...forSwap, forCall: { ...swapUsdc, to: JAR } })).toThrow(NotOurCall);
  });

  it("refuses a spender other than the contract the call goes to, and the contract named for another call's coin", () => {
    const approveAbi = parseAbi(["function approve(address,uint256) returns (bool)"]);
    const naming = (spender: Address) => ({ to: USDC, value: 0n, data: encodeFunctionData({ abi: approveAbi, functionName: "approve", args: [spender, 1000n] }) });
    for (const s of [HOOK, JAR, FLOOR, ME]) expect(() => assertOurCall(REC, naming(s), forSwap), s).toThrow(/names the pot in the record as the spender/);
    // the jar named, for the pot's swap: the jar does not take this coin for that call
    expect(() => assertOurCall(REC, buildApprove(REC, USDC, 1000n, null, "tipJar"), { ...forSwap, spender: "tipJar" })).toThrow(/does not take from you/);
    // an ETH-in swap takes no token at all
    const ethIn = buildSwapWithRebate(REC, ethKey, { zeroForOne: true, amountIn: 1000n, minOut: 1n, deadline: D }, null);
    expect(() => assertOurCall(REC, buildApprove(REC, USDC, 1000n, null, "pot"), { ...forSwap, forCall: ethIn })).toThrow(/does not take from you/);
  });

  it("ETH is never approved, to any part R contract", () => {
    for (const s of ["pot", "tipJar", "floorToDollars"] as const) expect(() => buildApprove(REC, ETH, 1n, null, s)).toThrow(/needs no approval/);
    const approveAbi = parseAbi(["function approve(address,uint256) returns (bool)"]);
    const toZero = { to: ETH, value: 0n, data: encodeFunctionData({ abi: approveAbi, functionName: "approve", args: [POT, 1000n] }) };
    expect(() => assertOurCall(REC, toZero, forSwap)).toThrow(/needs no approval/);
  });

  it("a donation of two tokens: one exact approval of the jar for each; a tip in a token: the jar for its amount", () => {
    const donate = buildDonate(REC, tokens, { amount0: 7n, amount1: 8n }, null);
    const ctx: Context = { partR: LIVE, spender: "tipJar", forCall: donate };
    expect(assertOurCall(REC, buildApprove(REC, tokens.currency0, 7n, null, "tipJar"), ctx).name).toBe("approve");
    expect(assertOurCall(REC, buildApprove(REC, tokens.currency1, 8n, null, "tipJar"), ctx).name).toBe("approve");
    expect(() => assertOurCall(REC, buildApprove(REC, tokens.currency0, 8n, null, "tipJar"), ctx)).toThrow(/exact amount/);
    const tip = buildTip(REC, { coin: USDC, amount: 5n }, null);
    expect(assertOurCall(REC, buildApprove(REC, USDC, 5n, null, "tipJar"), { partR: LIVE, spender: "tipJar", forCall: tip }).name).toBe("approve");
    expect(() => assertOurCall(REC, buildApprove(REC, USDC, 5n, null, "pot"), { partR: LIVE, spender: "pot", forCall: tip })).toThrow(/does not take from you/);
  });

  it("the floor sale: the floor token (the floor pool's side that is not flETH), to the floor sale, read with flETH's address", () => {
    const sell = buildSell(REC, floorPool, ethKey, { amountIn: 40n, minOut: 1n, to: ME, deadline: D }, null);
    const ctx: Context = { partR: LIVE, spender: "floorToDollars", forCall: sell, flEth: FLETH };
    expect(assertOurCall(REC, buildApprove(REC, FLOOR_TOKEN, 40n, null, "floorToDollars"), ctx).name).toBe("approve");
    expect(() => assertOurCall(REC, buildApprove(REC, FLETH, 40n, null, "floorToDollars"), ctx)).toThrow(/does not take from you/);
    expect(() => assertOurCall(REC, buildApprove(REC, FLOOR_TOKEN, 40n, null, "floorToDollars"), { ...ctx, flEth: undefined })).toThrow(/flETH's address/);
    expect(() => pullsOf(REC, "sell", [{ ...floorPool, currency0: FLETH }, ethKey, 40n], FLETH)).toThrow(/exactly one side/);
    expect(() => pullsOf(REC, "sell", [floorPool, ethKey, 40n], a(0x777))).toThrow(/exactly one side/);
  });
});
