// BORROW DOLLARS AGAINST A STOCK, KEEP THE STOCK (owner, 2026-11-29: "do the borrow against your stock and provide liquidity because uniswap
// is the main player in mandate"). The money of it, with no reads and no wallet: what a stock is worth at Morpho's own price, the most a
// market lends against it, what a loan's shares owe, how far the stock can fall before the loan may be liquidated, and the rate in a year.
// Every formula is Morpho Blue's own (src/libraries/SharesMathLib.sol, MathLib.sol, Morpho._isHealthy), so the page shows what Morpho
// will check, rounded the way Morpho rounds: what you may borrow down, what you owe up.
//
// Then the calls, in order, for one press: PUT YOUR STOCK UP and BORROW (with the stock's approval when it is not already there), PAY BACK
// (with the dollars' approval), TAKE YOUR STOCK BACK. Each list is run first on the chain from the person's own account (lens.ts
// rehearseBorrow) and only then handed to the wallet: together when the wallet sends calls together, else one by one.

import type { Address, Hex } from "viem";
import { batchRefused, batchOutcome, sendBorrowBatch, sendBorrowCall, type Eip1193 } from "./wallet";
import { buildBorrowApprove, buildBorrowCall, type BorrowCall, type BorrowContext, type Built } from "./calls";
import type { BorrowMarket, BorrowRecord } from "./deployment";
import type { Rehearsal } from "./lens";

export const ORACLE_SCALE = 10n ** 36n;
export const WAD = 10n ** 18n;
/** Morpho's virtual shares and assets (SharesMathLib): what keeps a share's price from being pushed around in an empty market. */
const VIRTUAL_SHARES = 10n ** 6n;
const VIRTUAL_ASSETS = 1n;
export const YEAR_SECONDS = 365n * 24n * 3600n;

const mulDivDown = (x: bigint, y: bigint, d: bigint): bigint => (x * y) / d;
const mulDivUp = (x: bigint, y: bigint, d: bigint): bigint => (x * y + (d - 1n)) / d;

/** What `collateral` of the stock is worth in the loan coin, at Morpho's price (rounded down, as Morpho does). */
export const worthOf = (collateral: bigint, price: bigint): bigint => mulDivDown(collateral, price, ORACLE_SCALE);
/** The most Morpho lets you owe against `collateral`: its worth times the market's limit (lltv). Morpho._isHealthy, to the unit. */
export const maxBorrowOf = (collateral: bigint, price: bigint, lltv: bigint): bigint => mulDivDown(worthOf(collateral, price), lltv, WAD);
/** What a loan of `borrowShares` owes now, rounded up (SharesMathLib.toAssetsUp), before the interest since the market was last touched. */
export const debtOf = (borrowShares: bigint, totalBorrowAssets: bigint, totalBorrowShares: bigint): bigint =>
  borrowShares === 0n ? 0n : mulDivUp(borrowShares, totalBorrowAssets + VIRTUAL_ASSETS, totalBorrowShares + VIRTUAL_SHARES);
/** A loan Morpho would let stand: what you owe at most what you may owe. */
export const healthy = (debt: bigint, collateral: bigint, price: bigint, lltv: bigint): boolean => debt <= maxBorrowOf(collateral, price, lltv);

/** Morpho's price at which a loan of `debt` against `collateral` may be liquidated (rounded up: at this price or below, it may be). */
export function liquidationPriceOf(debt: bigint, collateral: bigint, lltv: bigint): bigint | null {
  if (debt === 0n) return 0n;
  if (collateral === 0n) return null;
  return mulDivUp(debt * WAD, ORACLE_SCALE, collateral * lltv);
}

/** How far the stock can fall, in basis points of today's price, before the loan may be liquidated: 0 when it already may be. */
export function roomBps(debt: bigint, collateral: bigint, price: bigint, lltv: bigint): bigint {
  const liq = liquidationPriceOf(debt, collateral, lltv);
  if (liq === null || price === 0n) return 0n;
  if (liq >= price) return 0n;
  return ((price - liq) * 10_000n) / price;
}

/** The loan the page suggests: half the most, so the stock can fall by half before anyone may sell any of it. */
export const suggestedOf = (maxBorrow: bigint): bigint => maxBorrow / 2n;

/** A whole share's price in dollars, from Morpho's price: `price` is loan raw per stock raw, scaled by 1e36. Cents, rounded down. */
export const centsPerShare = (price: bigint, stockDecimals: number, loanDecimals: number): bigint =>
  (price * 10n ** BigInt(stockDecimals) * 100n) / (ORACLE_SCALE * 10n ** BigInt(loanDecimals));

/** The rate a year, in basis points, from the rate per second (scaled by 1e18): simple, as Morpho's rate is quoted (APR). */
export const yearBps = (ratePerSecond: bigint): bigint => (ratePerSecond * YEAR_SECONDS * 10_000n) / WAD;

export type BorrowStep = { call: Built; ctx?: Omit<BorrowContext, "from"> };

/** The calls for PUT YOUR STOCK UP and BORROW: the stock's approval first when the one there is short, then the two Morpho calls. Either
 *  amount may be zero to do only the other (put more stock up, or borrow more against what is there). */
export function borrowSteps(rec: BorrowRecord, m: BorrowMarket, who: Address, a: { collateral: bigint; borrow: bigint; allowance: bigint }, code: string | null): BorrowStep[] {
  const out: BorrowStep[] = [];
  if (a.collateral > 0n) {
    const supply = buildBorrowCall(rec, "supplyCollateral", m, a.collateral, who, code);
    if (a.allowance < a.collateral) out.push({ call: buildBorrowApprove(rec, m.collateralToken, a.collateral, code), ctx: { forCall: supply } });
    out.push({ call: supply });
  }
  if (a.borrow > 0n) out.push({ call: buildBorrowCall(rec, "borrowUsdg", m, a.borrow, who, code) });
  return out;
}

/** The calls for PAY BACK (with the dollars' approval when short) and TAKE YOUR STOCK BACK; either may be zero. */
export function repaySteps(rec: BorrowRecord, m: BorrowMarket, who: Address, a: { repay: bigint; withdraw: bigint; allowance: bigint }, code: string | null): BorrowStep[] {
  const out: BorrowStep[] = [];
  if (a.repay > 0n) {
    const repay = buildBorrowCall(rec, "repay", m, a.repay, who, code);
    if (a.allowance < a.repay) out.push({ call: buildBorrowApprove(rec, m.loanToken, a.repay, code), ctx: { forCall: repay } });
    out.push({ call: repay });
  }
  if (a.withdraw > 0n) out.push({ call: buildBorrowCall(rec, "withdrawCollateral", m, a.withdraw, who, code) });
  return out;
}

/** What a refused rehearsal means, in words. Morpho's errors are strings (ErrorsLib), so the message carries them. */
const REFUSALS: readonly [string, string][] = [
  ["insufficient collateral", "That loan is more than this market lends against the stock you put up. Nothing was sent: borrow less or put up more."],
  ["insufficient liquidity", "This market does not hold that many dollars to lend right now. Nothing was sent: borrow less."],
  ["transferFrom reverted", "Your wallet does not hold that much, or did not allow it. Nothing was sent."],
  ["transfer reverted", "The coin refused the move. Nothing was sent."],
];
export function borrowRefusalWords(r: Extract<Rehearsal, { ok: false }>): string {
  const hay = `${r.message} ${r.revert ?? ""}`.toLowerCase();
  for (const [needle, words] of REFUSALS) if (hay.includes(needle)) return words;
  return `The network would refuse this (${r.message.slice(0, 160) || "no reason given"}). Nothing was sent.`;
}

export type BorrowDeps = {
  provider: Eip1193;
  rec: BorrowRecord;
  account: Address;
  canBatch: boolean;
  rehearse: (from: Address, calls: readonly { to: Address; data: Hex; value: bigint }[]) => Promise<Rehearsal>;
  receipt: (hash: Hex) => Promise<{ status: "success" | "reverted"; block: bigint } | null>;
  onPhase?: (p: "wallet" | "network", step: number, of: number) => void;
  pause?: (ms: number) => Promise<void>;
};
const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

async function waitFor(d: BorrowDeps, hash: Hex): Promise<bigint> {
  const pause = d.pause ?? sleep;
  for (let i = 0; i < 90; i++) {
    const r = await d.receipt(hash);
    if (r) {
      if (r.status !== "success") throw new Error("The network refused the transaction. Check it on the explorer; nothing else was sent.");
      return r.block;
    }
    await pause(2000);
  }
  throw new Error("The transaction is not in a block after three minutes. Check your wallet's activity before sending again.");
}

/** Sends a list of steps the way the wallet allows: together (one confirmation, all or nothing) or one by one, each tried first. */
export async function sendSteps(d: BorrowDeps, steps: readonly BorrowStep[]): Promise<{ hashes: Hex[]; block: bigint }> {
  if (steps.length === 0) throw new Error("Type an amount first.");
  const first = await d.rehearse(d.account, steps.map((s) => s.call));
  if (!first.ok) throw new Error(borrowRefusalWords(first));
  if (d.canBatch && steps.length > 1) {
    d.onPhase?.("wallet", 1, 1);
    let id: string;
    try {
      id = await sendBorrowBatch(d.provider, d.rec, d.account, steps);
    } catch (err) {
      if (batchRefused(err)) throw new Error("Your wallet cannot send these together here. Nothing was sent: press again to do them one by one.");
      throw err;
    }
    d.onPhase?.("network", 1, 1);
    const pause = d.pause ?? sleep;
    for (let i = 0; i < 90; i++) {
      const o = await batchOutcome(d.provider, id);
      if (o) {
        if (!o.ok || !o.hash) throw new Error("Your wallet says the calls sent together did not go through. Nothing was kept: check your wallet's activity.");
        return { hashes: [o.hash], block: await waitFor(d, o.hash) };
      }
      await pause(2000);
    }
    throw new Error("Your wallet has not reported the calls sent together after three minutes. Check your wallet's activity before sending again.");
  }
  const hashes: Hex[] = [];
  let block = 0n;
  for (let i = 0; i < steps.length; i++) {
    if (i > 0) {
      // each later step is tried again from the chain as it is now, with the earlier ones landed
      const again = await d.rehearse(d.account, steps.slice(i).map((s) => s.call));
      if (!again.ok) throw new Error(`Step ${i + 1} of ${steps.length}: ${borrowRefusalWords(again)}`);
    }
    d.onPhase?.("wallet", i + 1, steps.length);
    const h = await sendBorrowCall(d.provider, d.rec, d.account, steps[i]!.call, steps[i]!.ctx);
    d.onPhase?.("network", i + 1, steps.length);
    block = await waitFor(d, h);
    hashes.push(h);
  }
  return { hashes, block };
}

export const BORROW_NAMES: Record<BorrowCall, string> = {
  supplyCollateral: "put your stock up",
  borrowUsdg: "borrow",
  repay: "pay back",
  withdrawCollateral: "take your stock back",
};
