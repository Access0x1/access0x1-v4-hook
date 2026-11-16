// THE PAGES' INTEGER MATH against outside facts: pool ids against `cast keccak $(cast abi-encode ...)` run on 2026-11-16, the tick math
// against TickMath's own constants and its defining property, the slot0 decoder against the example word in v4's StateLibrary comment,
// and the bounds check against Compass.inside's rules.

import { describe, expect, it } from "vitest";
import { decodeSlot0, lensClient, slot0SlotOf } from "../lens";
import { MAX_SQRT_PRICE, MAX_TICK, MIN_SQRT_PRICE, MIN_TICK, bounds, inside, poolIdOf, sqrtAtTick, tickAtSqrt, usable } from "../math";

describe("pool ids equal cast's", () => {
  it("two keys", () => {
    const base = { currency0: "0x000000000000000000000000000000000000000a", currency1: "0x000000000000000000000000000000000000000b", hooks: "0x00000000000000000000000000000000000028c8" } as const;
    expect(poolIdOf({ ...base, fee: 3000, tickSpacing: 60 })).toBe("0x10c9c53d256796d5b548e3710aa4c5a276561c0030e57824a591ceb9bec41878");
    expect(poolIdOf({ ...base, fee: 8388608, tickSpacing: -60 })).toBe("0x88534e9ed1debc63e3997e37a5fb1124e374f17fc7c304a0f138b20a3ee11604");
  });

  it("the slot0 storage slot is keccak256(poolId, 6), as cast computes it", () => {
    expect(slot0SlotOf(("0x" + "5a".repeat(32)) as `0x${string}`)).toBe("0x21d2c5beb950c34474177945f24b82c2c0d748b6c1f93900b8a8f9ff9443a341");
  });
});

describe("slot0, decoded as v4 does", () => {
  it("the example word in StateLibrary's comment: fee 3000, protocol fee 0, tick -139", () => {
    const s = decodeSlot0("0x000000000bb8000000ffff750000000000000000fe3aa841ba359daa0ea9eff7");
    expect(s).toEqual({ lpFee: 3000, protocolFee: 0, tick: -139, sqrtPriceX96: 0xfe3aa841ba359daa0ea9eff7n });
  });
});

describe("tick math", () => {
  it("TickMath's constants", () => {
    expect(sqrtAtTick(0)).toBe(1n << 96n);
    expect(sqrtAtTick(MIN_TICK)).toBe(MIN_SQRT_PRICE);
    expect(sqrtAtTick(MAX_TICK)).toBe(MAX_SQRT_PRICE);
    expect(tickAtSqrt(MIN_SQRT_PRICE)).toBe(MIN_TICK);
    expect(tickAtSqrt(MAX_SQRT_PRICE - 1n)).toBe(MAX_TICK - 1);
    expect(() => tickAtSqrt(MAX_SQRT_PRICE)).toThrow();
    expect(() => sqrtAtTick(MAX_TICK + 1)).toThrow();
  });

  it("getTickAtSqrtPrice's definition: the largest tick whose price is at most the given one, at 400 seeded ticks", () => {
    let s = 3;
    for (let i = 0; i < 400; i++) {
      s = (s * 1103515245 + 12345) % 2147483648;
      const t = (s % (2 * MAX_TICK - 2)) - MAX_TICK + 1;
      const p = sqrtAtTick(t);
      expect(p).toBeLessThan(sqrtAtTick(t + 1));
      expect(tickAtSqrt(p)).toBe(t);
      expect(tickAtSqrt(p - 1n)).toBe(t - 1);
    }
  });
});

describe("the bounds a curator may choose (Compass.inside)", () => {
  const b = { widthMin: 600, widthMax: 6000, offsetMax: 120 };
  it("usable ticks truncate toward zero, like Solidity", () => {
    expect(usable(60)).toEqual({ low: -887220, high: 887220 });
  });
  it("width, grid, order and centre are each enforced", () => {
    expect(inside(b, -540, 660, 120, 60)).toBe(true);
    expect(inside(b, 660, -540, 120, 60)).toBe(false);
    expect(inside(b, -530, 670, 120, 60)).toBe(false);
    expect(inside(b, -120, 360, 120, 60)).toBe(false); // 480 wide, under widthMin
    expect(inside(b, -3060, 3060, 120, 60)).toBe(false); // 6120 wide
    expect(inside(b, -360, 840, 120, 60)).toBe(true); // centre 240: offset exactly 120
    expect(inside(b, -300, 900, 120, 60)).toBe(false); // centre 300: offset 180
    expect(bounds(b, 120)).toEqual({ outerLow: -3000, outerHigh: 3240, centreLow: 0, centreHigh: 240 });
  });
});

describe("the one read client", () => {
  it("is made once: every call returns the same instance", () => {
    expect(lensClient()).toBe(lensClient());
  });
});
