// BORROW AGAINST YOUR STOCK: the Morpho calls the page builds, the check every one passes (calls.ts assertBorrowCall), and the money
// (borrow.ts) against Morpho Blue's own formulas, worked by hand here. Nothing here reads a chain or asks a wallet.

import { encodeFunctionData, getAddress, toFunctionSelector, type Address, type Hex } from "viem";
import { describe, expect, it } from "vitest";
import raw from "../../deployment.json";
import { assertBorrowCall, buildBorrowApprove, buildBorrowCall, CALLS, ERC20_ABI, MORPHO_ABI, NotOurCall, BORROW_CALLS } from "../calls";
import {
  borrowSteps,
  centsPerShare,
  debtOf,
  healthy,
  liquidationPriceOf,
  maxBorrowOf,
  repaySteps,
  roomBps,
  suggestedOf,
  worthOf,
  yearBps,
} from "../borrow";
import { borrow, parseBorrow, type BorrowRecord } from "../deployment";
import { borrowOpen } from "../components/site";

const rec: BorrowRecord = parseBorrow((raw as { mandate: { stocks: { borrow: unknown } } }).mandate.stocks.borrow);
const m = rec.markets[0]!;
const ME = getAddress("0x1111111111111111111111111111111111111111");
const OTHER = getAddress("0x2222222222222222222222222222222222222222");
const params = { loanToken: m.loanToken, collateralToken: m.collateralToken, oracle: m.oracle, irm: m.irm, lltv: m.lltv };
const refuses = (call: { to: string; data: Hex; value?: bigint }, ctx: Parameters<typeof assertBorrowCall>[2] = { from: ME }) =>
  expect(() => assertBorrowCall(rec, call, ctx)).toThrow(NotOurCall);

describe("the borrow record", () => {
  it("is the record script/borrow.py wrote: Morpho Blue on chain 4663, lending USDG, every market at or above the offer floor", () => {
    expect(rec.morpho).toBe(getAddress("0x9D53d5E3bd5E8d4Cbfa6DB1ca238AEA02E651010"));
    expect(rec.loanToken).toBe(getAddress("0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168"));
    expect(rec.markets.length).toBeGreaterThan(0);
    expect(borrow.markets.map((x) => x.id)).toEqual(rec.markets.map((x) => x.id));
    expect(borrowOpen(rec)).toBe(true);
    expect(borrowOpen(parseBorrow(undefined))).toBe(false);
    for (const x of rec.markets) expect(x.loanToken).toBe(rec.loanToken);
  });
  it("refuses a block for another chain, a market of another loan coin, and an lltv of 1 or more", () => {
    const b = (raw as { mandate: { stocks: { borrow: Record<string, unknown> } } }).mandate.stocks.borrow;
    expect(() => parseBorrow({ ...b, chainId: 1 })).toThrow();
    expect(() => parseBorrow({ ...b, markets: [{ ...(b.markets as object[])[0], loanToken: OTHER }] })).toThrow();
    expect(() => parseBorrow({ ...b, markets: [{ ...(b.markets as object[])[0], lltv: "1000000000000000000" }] })).toThrow();
  });
});

describe("the four Morpho calls are in the table", () => {
  it("each selector is its signature's hash and Morpho's own function", () => {
    for (const n of BORROW_CALLS) {
      const e = CALLS.find((c) => c.name === n)!;
      expect(e, n).toBeTruthy();
      expect(toFunctionSelector(`function ${e.signature}`), n).toBe(e.selector);
      const fn = MORPHO_ABI.filter((x) => x.type === "function" && toFunctionSelector(x as never) === e.selector);
      expect(fn.length, n).toBe(1);
    }
    // read 2026-11-30 from the live Morpho's code on chain 4663: each selector is a PUSH4 in its dispatcher
    expect(BORROW_CALLS.map((n) => CALLS.find((c) => c.name === n)!.selector)).toEqual(["0x238d6579", "0x50d8cd4b", "0x20b76e81", "0x8720316d"]);
  });
});

describe("what the check lets through and refuses", () => {
  const supply = buildBorrowCall(rec, "supplyCollateral", m, 10n ** 18n, ME, null);
  const take = buildBorrowCall(rec, "borrowUsdg", m, 1_000_000n, ME, null);
  const pay = buildBorrowCall(rec, "repay", m, 500_000n, ME, null);
  const out = buildBorrowCall(rec, "withdrawCollateral", m, 10n ** 17n, ME, null);

  it("lets the page's own four calls through, each for the person's own account, and an exact approval with the call it goes with", () => {
    for (const c of [supply, take, pay, out]) expect(assertBorrowCall(rec, c, { from: ME }).market?.id).toBe(m.id);
    expect(assertBorrowCall(rec, buildBorrowApprove(rec, m.collateralToken, 10n ** 18n, null), { from: ME, forCall: supply }).name).toBe("approve");
    expect(assertBorrowCall(rec, buildBorrowApprove(rec, m.loanToken, 500_000n, null), { from: ME, forCall: pay }).name).toBe("approve");
  });

  it("refuses the same call for someone else, to someone else, or checked as someone else's", () => {
    refuses(supply, { from: OTHER });
    const toOther = encodeFunctionData({ abi: MORPHO_ABI, functionName: "borrow", args: [params, 1_000_000n, 0n, ME, OTHER] });
    refuses({ to: rec.morpho!, data: toOther });
    const forOther = encodeFunctionData({ abi: MORPHO_ABI, functionName: "borrow", args: [params, 1_000_000n, 0n, OTHER, ME] });
    refuses({ to: rec.morpho!, data: forOther });
    const outToOther = encodeFunctionData({ abi: MORPHO_ABI, functionName: "withdrawCollateral", args: [params, 1n, ME, OTHER] });
    refuses({ to: rec.morpho!, data: outToOther });
  });

  it("refuses another market, another target, value, shares in place of dollars, callback data, zero, and extra bytes", () => {
    const otherMarket = encodeFunctionData({ abi: MORPHO_ABI, functionName: "borrow", args: [{ ...params, lltv: params.lltv - 1n }, 1_000_000n, 0n, ME, ME] });
    refuses({ to: rec.morpho!, data: otherMarket });
    refuses({ ...take, to: OTHER });
    refuses({ ...take, value: 1n });
    refuses({ to: rec.morpho!, data: encodeFunctionData({ abi: MORPHO_ABI, functionName: "borrow", args: [params, 0n, 5n, ME, ME] }) });
    refuses({ to: rec.morpho!, data: encodeFunctionData({ abi: MORPHO_ABI, functionName: "repay", args: [params, 1n, 1n, ME, "0x"] }) });
    refuses({ to: rec.morpho!, data: encodeFunctionData({ abi: MORPHO_ABI, functionName: "supplyCollateral", args: [params, 1n, ME, "0x01"] }) });
    refuses({ to: rec.morpho!, data: encodeFunctionData({ abi: MORPHO_ABI, functionName: "supplyCollateral", args: [params, 0n, ME, "0x"] }) });
    refuses({ to: rec.morpho!, data: `${take.data}00` as Hex });
  });

  it("refuses an approval that is more than the call, for another coin, to another spender, alone, or with a call that takes nothing", () => {
    refuses(buildBorrowApprove(rec, m.collateralToken, 10n ** 18n + 1n, null), { from: ME, forCall: supply });
    refuses(buildBorrowApprove(rec, m.loanToken, 10n ** 18n, null), { from: ME, forCall: supply });
    refuses({ to: m.collateralToken, data: encodeFunctionData({ abi: ERC20_ABI, functionName: "approve", args: [OTHER, 10n ** 18n] }) }, { from: ME, forCall: supply });
    refuses(buildBorrowApprove(rec, m.collateralToken, 10n ** 18n, null));
    refuses(buildBorrowApprove(rec, m.loanToken, 1_000_000n, null), { from: ME, forCall: take });
  });

  it("builds a market only the record lists", () => {
    expect(() => buildBorrowCall(rec, "borrowUsdg", { ...m, id: `0x${"ab".repeat(32)}` as Hex }, 1n, ME, null)).toThrow(NotOurCall);
    expect(() => buildBorrowCall(parseBorrow(undefined), "borrowUsdg", m, 1n, ME, null)).toThrow(NotOurCall);
  });
});

describe("the steps for one press", () => {
  it("adds the stock's approval only when the one there is short, and leaves out a zero amount", () => {
    expect(borrowSteps(rec, m, ME, { collateral: 10n, borrow: 5n, allowance: 0n }, null).map((s) => s.call.name)).toEqual(["approve", "supplyCollateral", "borrowUsdg"]);
    expect(borrowSteps(rec, m, ME, { collateral: 10n, borrow: 5n, allowance: 10n }, null).map((s) => s.call.name)).toEqual(["supplyCollateral", "borrowUsdg"]);
    // an approval already there but short of the amount is not enough: a new exact one goes first
    expect(borrowSteps(rec, m, ME, { collateral: 10n, borrow: 0n, allowance: 9n }, null).map((s) => s.call.name)).toEqual(["approve", "supplyCollateral"]);
    expect(borrowSteps(rec, m, ME, { collateral: 0n, borrow: 5n, allowance: 0n }, null).map((s) => s.call.name)).toEqual(["borrowUsdg"]);
    expect(repaySteps(rec, m, ME, { repay: 7n, withdraw: 3n, allowance: 6n }, null).map((s) => s.call.name)).toEqual(["approve", "repay", "withdrawCollateral"]);
    expect(repaySteps(rec, m, ME, { repay: 0n, withdraw: 3n, allowance: 0n }, null).map((s) => s.call.name)).toEqual(["withdrawCollateral"]);
    for (const s of [...borrowSteps(rec, m, ME, { collateral: 10n, borrow: 5n, allowance: 0n }, null), ...repaySteps(rec, m, ME, { repay: 7n, withdraw: 3n, allowance: 0n }, null)])
      expect(() => assertBorrowCall(rec, s.call, { from: ME, ...s.ctx })).not.toThrow();
  });
});

describe("the money, as Morpho counts it", () => {
  // NVDA's market as read 2026-11-29 (block 126216363 region): 18-decimal stock, 6-decimal USDG, lltv 62.5%.
  const lltv = 625_000_000_000_000_000n;
  const price = 180_000_000n * 10n ** 18n; // $180 a share: 180e6 USDG raw per 1e18 stock raw, times 1e36 / 1e18
  const ten = 10n * 10n ** 18n;
  it("worth, the most, and half the most", () => {
    expect(worthOf(ten, price)).toBe(1_800_000_000n); // $1800
    expect(maxBorrowOf(ten, price, lltv)).toBe(1_125_000_000n); // 62.5% of $1800
    expect(suggestedOf(1_125_000_000n)).toBe(562_500_000n);
    expect(centsPerShare(price, 18, 6)).toBe(18_000n);
  });
  it("a loan at half the most may be sold when the stock has fallen by half, not before", () => {
    const debt = 562_500_000n;
    const liq = liquidationPriceOf(debt, ten, lltv)!;
    expect(centsPerShare(liq, 18, 6)).toBe(9_000n); // $90
    expect(roomBps(debt, ten, price, lltv)).toBe(5_000n);
    expect(healthy(debt, ten, liq, lltv)).toBe(true);
    expect(healthy(debt, ten, liq - 10n ** 18n, lltv)).toBe(false);
    expect(roomBps(1_125_000_001n, ten, price, lltv)).toBe(0n);
    expect(liquidationPriceOf(1n, 0n, lltv)).toBeNull();
    expect(liquidationPriceOf(0n, ten, lltv)).toBe(0n);
  });
  it("what a loan owes rounds up, with Morpho's virtual shares, and a year's rate in basis points", () => {
    // a fresh market: 1e6 virtual shares per virtual asset, so 1,000,000 USDG raw borrowed is 1e12 shares
    expect(debtOf(10n ** 12n, 10n ** 6n, 10n ** 12n)).toBe(10n ** 6n);
    expect(debtOf(1n, 10n ** 6n, 10n ** 12n)).toBe(1n); // a part of a unit is owed as a whole unit
    expect(debtOf(0n, 10n ** 6n, 10n ** 12n)).toBe(0n);
    expect(yearBps(3_170_979_198n)).toBe(999n); // 0.1e18 / YEAR, floored: just under 10% a year
  });
});
