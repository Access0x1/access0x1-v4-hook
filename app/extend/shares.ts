// SHARES, the way the hook counts them (src/libraries/PoolMath.sol): a JOIN pays its slice of each amount rounded UP (costOf), an exit is
// paid its slice rounded DOWN (payoutOf), so the pool never gives out more than it holds. The first deposit locks 1,000 shares for ever.
// The page uses these to say what a number of shares is, and extend/tests/shares.test.ts checks them against a plain reimplementation.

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

/** Whole units with decimals, exact (no float): 1234500n with 6 decimals is "1.2345". */
export function formatUnitsExact(value: bigint, decimals: number): string {
  const negative = value < 0n;
  const v = negative ? -value : value;
  const base = 10n ** BigInt(decimals);
  const whole = v / base;
  const rest = decimals === 0 ? "" : String(v % base).padStart(decimals, "0").replace(/0+$/, "");
  return `${negative ? "-" : ""}${whole.toLocaleString("en-US")}${rest ? "." + rest : ""}`;
}

/** A typed amount in whole units ("1.5") to the token's smallest units, exact; null when it is not a plain non-negative number or has too many decimals. */
export function parseUnitsExact(text: string, decimals: number): bigint | null {
  const t = text.trim().replace(/,/g, "");
  if (!/^\d+(\.\d+)?$/.test(t)) return null;
  const [whole = "0", frac = ""] = t.split(".");
  if (frac.length > decimals) return null;
  return BigInt(whole) * 10n ** BigInt(decimals) + BigInt(frac.padEnd(decimals, "0") || "0");
}
