// THE DIFFERENTIAL TEST FOR SHARES: the page's costOf, payoutOf and part-of-pool against a plain reimplementation of PoolMath (mulDiv rounding
// down, mulDivRoundingUp rounding up) over seeded random values up to 2^200, plus the rounding direction the hook relies on: a join pays at
// least, an exit gets at most, the exact share.

import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { LOCKED_SHARES, costOf, formatUnitsExact, parseUnitsExact, partOfPool, payoutOf } from "../shares";

const plainDown = (a: bigint, b: bigint, d: bigint) => (a * b) / d;
const plainUp = (a: bigint, b: bigint, d: bigint) => {
  const q = (a * b) / d;
  return q * d === a * b ? q : q + 1n;
};

function rng(seed: bigint) {
  let s = seed;
  return (bits: number): bigint => {
    let out = 0n;
    for (let i = 0; i < Math.ceil(bits / 32); i++) {
      s = (s * 6364136223846793005n + 1442695040888963407n) & ((1n << 64n) - 1n);
      out = (out << 32n) | (s >> 32n);
    }
    return out & ((1n << BigInt(bits)) - 1n);
  };
}

describe("shares: the page equals a plain reimplementation of PoolMath", () => {
  it("PoolMath rounds a join up and an exit down, and locks 1,000 shares", () => {
    const src = readFileSync(join(process.cwd(), "../src/libraries/PoolMath.sol"), "utf8");
    expect(src).toMatch(/function costOf[\s\S]*?mulDivRoundingUp\(amount, shares, supply\)/);
    expect(src).toMatch(/function payoutOf[\s\S]*?mulDiv\(amount, shares, supply\)/);
    expect(src).toContain("LOCKED_SHARES = 1000");
    expect(LOCKED_SHARES).toBe(1000n);
  });

  it("5,000 seeded cases agree, and cost >= exact >= payout", () => {
    const r = rng(42n);
    for (let i = 0; i < 5000; i++) {
      const supply = r(1 + Number(r(7))) + 1n;
      const shares = r(8) % 2n === 0n ? r(60) % supply : supply;
      const amount = r(200);
      expect(costOf(amount, shares, supply)).toBe(plainUp(amount, shares, supply));
      expect(payoutOf(amount, shares, supply)).toBe(plainDown(amount, shares, supply));
      expect(costOf(amount, shares, supply) >= payoutOf(amount, shares, supply)).toBe(true);
      expect(costOf(amount, shares, supply) - payoutOf(amount, shares, supply) <= 1n).toBe(true);
    }
  });

  it("part of the pool, rounded down to 0.0001%", () => {
    expect(partOfPool(25n, 1000n).text).toBe("2.5%");
    expect(partOfPool(1n, 3n).text).toBe("33.3333%");
    expect(partOfPool(0n, 0n).text).toBe("0%");
    expect(partOfPool(7n, 7n).text).toBe("100%");
  });

  it("units, exact both ways", () => {
    expect(formatUnitsExact(1_234_500n, 6)).toBe("1.2345");
    // the owner's rule: amounts are printed with no thousands separators (prices without commas)
    expect(formatUnitsExact(10n ** 24n, 18)).toBe("1000000");
    expect(formatUnitsExact(-(10n ** 21n) - 5n * 10n ** 17n, 18)).toBe("-1000.5");
    expect(parseUnitsExact("1.2345", 6)).toBe(1_234_500n);
    expect(parseUnitsExact("1.23456789", 6)).toBeNull();
    expect(parseUnitsExact("1e5", 6)).toBeNull();
    for (const v of [0n, 1n, 999_999n, 10n ** 30n + 7n]) expect(parseUnitsExact(formatUnitsExact(v, 18), 18)).toBe(v);
  });

  it("no shares yet is an error, never a division by zero", () => {
    expect(() => costOf(1n, 1n, 0n)).toThrow();
    expect(() => payoutOf(1n, 1n, 0n)).toThrow();
  });
});
