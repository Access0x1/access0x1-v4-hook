// SHARES, the way the hook counts them (src/libraries/PoolMath.sol): a JOIN pays its slice of each amount rounded UP (costOf), an exit is
// paid its slice rounded DOWN (payoutOf), so the pool never gives out more than it holds. The first deposit locks 1,000 shares for ever.
// The page uses these to say what a number of shares is, and extend/tests/shares.test.ts checks them against a plain reimplementation.
// joinCost and quoteJoin turn one amount a person types (of ETH, or of USDC) into the shares it pays for: extend/tests/quote.test.ts.

import { amountsForLiquidity } from "./math";

export const LOCKED_SHARES = 1000n;

export const costOf = (amount: bigint, shares: bigint, supply: bigint): bigint => {
  if (supply === 0n) throw new Error("no shares yet");
  const product = amount * shares;
  return product / supply + (product % supply === 0n ? 0n : 1n);
};

export const payoutOf = (amount: bigint, shares: bigint, supply: bigint): bigint => {
  if (supply === 0n) throw new Error("no shares yet");
  return (amount * shares) / supply;
};

/** A holder's part of the pool in millionths (1 = 0.0001%), rounded down, and as text. */
export function partOfPool(shares: bigint, supply: bigint): { millionths: bigint; text: string } {
  if (supply === 0n) return { millionths: 0n, text: "0%" };
  const millionths = (shares * 1_000_000n) / supply;
  const whole = millionths / 10_000n;
  const rest = String(millionths % 10_000n).padStart(4, "0").replace(/0+$/, "");
  return { millionths, text: rest ? `${whole}.${rest}%` : `${whole}%` };
}

/** Whole units with decimals, exact (no float): 1234500n with 6 decimals is "1.2345". No thousands separators, ever (the owner's rule:
 *  prices without commas): 10n ** 24n with 18 decimals is "1000000". */
export function formatUnitsExact(value: bigint, decimals: number): string {
  const negative = value < 0n;
  const v = negative ? -value : value;
  const base = 10n ** BigInt(decimals);
  const whole = v / base;
  const rest = decimals === 0 ? "" : String(v % base).padStart(decimals, "0").replace(/0+$/, "");
  return `${negative ? "-" : ""}${whole.toString()}${rest ? "." + rest : ""}`;
}

/** An estimate for reading: at most `digits` significant digits, rounded to the nearest ("about 0.0099", not 0.009899999999999767). Never
 *  for an amount that is sent: those are shown exact. */
export function formatAbout(value: bigint, decimals: number, digits = 6): string {
  if (value <= 0n) return formatUnitsExact(value, decimals);
  const drop = value.toString().length - digits;
  if (drop <= 0) return formatUnitsExact(value, decimals);
  const p = 10n ** BigInt(drop);
  return formatUnitsExact(((value + p / 2n) / p) * p, decimals);
}

/** A typed amount in whole units ("1.5") to the token's smallest units, exact; null when it is not a plain non-negative number or has too many decimals. */
export function parseUnitsExact(text: string, decimals: number): bigint | null {
  const t = text.trim().replace(/,/g, "");
  if (!/^\d+(\.\d+)?$/.test(t)) return null;
  const [whole = "0", frac = ""] = t.split(".");
  if (frac.length > decimals) return null;
  return BigInt(whole) * 10n ** BigInt(decimals) + BigInt(frac.padEnd(decimals, "0") || "0");
}

/** What an amount box holds: an empty box is nothing yet (0), never "not an amount"; anything else is read exactly or is null. */
export const boxAmount = (text: string, decimals: number): bigint | null => (text.trim() === "" ? 0n : parseUnitsExact(text, decimals));

/** The readings a later join is priced from: the pool's price (slot0), the hook's range and its position's liquidity, idle, the share supply. */
export type JoinInputs = { sqrtPriceX96: bigint; tick: number; lower: number; upper: number; liquidity: bigint; supply: bigint; idle0: bigint; idle1: bigint };

/**
 * What `shares` cost in a pool that already has shares (Money._more): the slice of the range's liquidity, rounded up, priced by the PoolManager
 * (rounded up again), plus the slice of each idle amount, rounded up.
 */
export function joinCost(p: JoinInputs, shares: bigint): [bigint, bigint] {
  const [r0, r1] = amountsForLiquidity(p.sqrtPriceX96, p.tick, p.lower, p.upper, costOf(p.liquidity, shares, p.supply));
  return [r0 + costOf(p.idle0, shares, p.supply), r1 + costOf(p.idle1, shares, p.supply)];
}

export type JoinQuote = { shares: bigint; cost0: bigint; cost1: bigint; max0: bigint; max1: bigint };

/**
 * One typed amount of one coin (side 0 or 1) to a join: the most shares whose cost of that coin is at most 99% of the amount (the 1% is room
 * for the fees a join collects first and a small move of the price), the typed amount as that coin's maximum, and the other coin's cost plus 2%
 * as its maximum. The hook takes only what the shares cost and never more than the two maxima.
 */
export function quoteJoin(p: JoinInputs, side: 0 | 1, typed: bigint): JoinQuote | { problem: string } {
  if (typed <= 0n) return { problem: "Type an amount above zero." };
  if (p.supply === 0n) return { problem: "This pool has no shares yet: its curator makes the first deposit." };
  const whole = joinCost(p, p.supply)[side];
  if (whole === 0n) return { problem: "At the pool's price right now it holds none of this coin: type an amount of the other one." };
  const budget = (typed * 99n) / 100n;
  const costAt = (s: bigint) => joinCost(p, s)[side];
  let lo = 0n;
  let hi = (budget * p.supply) / whole + 2n;
  while (costAt(hi) <= budget) hi *= 2n;
  while (hi - lo > 1n) {
    const mid = (lo + hi) / 2n;
    if (costAt(mid) <= budget) lo = mid;
    else hi = mid;
  }
  if (lo === 0n) return { problem: "That is too little for even one share." };
  const [cost0, cost1] = joinCost(p, lo);
  const room = (c: bigint) => (c === 0n ? 0n : (c * 102n) / 100n + 1n);
  return side === 0 ? { shares: lo, cost0, cost1, max0: typed, max1: room(cost1) } : { shares: lo, cost0, cost1, max0: room(cost0), max1: typed };
}
