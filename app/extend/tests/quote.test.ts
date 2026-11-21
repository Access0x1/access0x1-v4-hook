// WHAT A JOIN COSTS, worked out the way the PoolManager charges it (v4-core SqrtPriceMath and Pool.modifyLiquidity) and the hook prices a
// later join (src/libraries/Money.sol `_more`). The pinned case is the live first join of the ETH/USDC pool on Unichain Sepolia: its
// readings were taken at block 68419169 (the block it opened and was seeded in) and the amounts are what that join's receipt (its Joined
// event) says the hook took.

import { describe, expect, it } from "vitest";
import { positionKeyOf, positionSlotOf, slot0SlotOf } from "../lens";
import { amount0Delta, amount1Delta, amountsForLiquidity, sqrtAtTick } from "../math";
import { formatAbout, joinCost, quoteJoin } from "../shares";

// Unichain Sepolia, block 68419169, pool 0x28c7...0150 (ETH/USDC, spacing 20): slot0, the hook's range (its PoolOpened event), its position's
// liquidity, its share supply.
const LIVE = { sqrtPriceX96: 3257753198317094013496062n, tick: -201992, lower: -203000, upper: -201000, liquidity: 2n * 10n ** 12n, supply: 2n * 10n ** 12n };
// The first join (one share per unit of liquidity, Money._first): what the hook took, rounded up by the PoolManager.
const FIRST_JOIN_PAID: [bigint, bigint] = [2351447814999798n, 4045420n];

const Q96 = 1n << 96n;
const ceilDiv = (a: bigint, b: bigint) => (a + b - 1n) / b;

describe("the position the hook's range is", () => {
  // From `cast keccak $(cast abi-encode "f(bytes32,uint256)" <id> 6)` and `cast keccak $(cast concat-hex <key> <stateSlot + 6>)`; the
  // PoolManager's storage at that slot at block 68419169 read 0x...01d1a94a2000 = 2e12, the liquidity above.
  const HOOK = "0x2a66693F77B68fefAF8C4d4f5646FEa3618968C8";
  const POOL = "0x28c72b0e782b37cc59b91fae109b1aaec7e767ba38a6ba9a658a852349ad0150";
  it("has the key and the storage slot v4 gives it", () => {
    expect(slot0SlotOf(POOL)).toBe("0xc1fe2a521b1fa4567da6b5ec6d3a80efcfb6a21125eb7bf71a81495794760326");
    const key = positionKeyOf(HOOK, LIVE.lower, LIVE.upper);
    expect(key).toBe("0xcd9131966fa48eaaebae3e4a764e8b23e0051a5c2e7cb60feecf7023432efdc1");
    expect(positionSlotOf(POOL, key)).toBe("0x218e67341e38645feb8e5617f762d4da06eb1eb86fc7363202b5ea723dfdda60");
    expect(positionKeyOf(HOOK, LIVE.lower, LIVE.upper + 20)).not.toBe(key);
  });
});

describe("the amounts for a liquidity", () => {
  it("equal what the live first join paid, to the unit", () => {
    expect(amountsForLiquidity(LIVE.sqrtPriceX96, LIVE.tick, LIVE.lower, LIVE.upper, LIVE.liquidity)).toEqual(FIRST_JOIN_PAID);
  });

  it("round up when adding and down when not, and take the branch from the tick", () => {
    const a = sqrtAtTick(LIVE.lower);
    const b = sqrtAtTick(LIVE.upper);
    const [up0, up1] = amountsForLiquidity(LIVE.sqrtPriceX96, LIVE.tick, LIVE.lower, LIVE.upper, LIVE.liquidity, true);
    const [down0, down1] = amountsForLiquidity(LIVE.sqrtPriceX96, LIVE.tick, LIVE.lower, LIVE.upper, LIVE.liquidity, false);
    expect(up0 - down0).toBe(1n);
    expect(up1 - down1).toBe(1n);
    // below the range: token0 only, the whole width; above it: token1 only
    expect(amountsForLiquidity(a, LIVE.lower - 1, LIVE.lower, LIVE.upper, LIVE.liquidity)).toEqual([amount0Delta(a, b, LIVE.liquidity, true), 0n]);
    expect(amountsForLiquidity(b, LIVE.upper, LIVE.lower, LIVE.upper, LIVE.liquidity)).toEqual([0n, amount1Delta(a, b, LIVE.liquidity, true)]);
  });

  it("each delta equals a plain transcription of SqrtPriceMath, in 2,000 seeded cases", () => {
    let seed = 0x2b1dn;
    const next = () => (seed = (seed * 6364136223846793005n + 1442695040888963407n) % (1n << 64n));
    for (let n = 0; n < 2000; n++) {
      const t1 = Number(next() % 400000n) - 200000;
      const t2 = t1 + 1 + Number(next() % 20000n);
      const L = next() * next();
      const [a, b] = [sqrtAtTick(t1), sqrtAtTick(t2)];
      expect(amount0Delta(a, b, L, true)).toBe(ceilDiv(ceilDiv((L << 96n) * (b - a), b), a));
      expect(amount0Delta(b, a, L, false)).toBe(((L << 96n) * (b - a)) / b / a);
      expect(amount1Delta(a, b, L, true)).toBe(ceilDiv(L * (b - a), Q96));
      expect(amount1Delta(b, a, L, false)).toBe((L * (b - a)) / Q96);
    }
  });
});

describe("a later join", () => {
  const pool = { ...LIVE, idle0: 0n, idle1: 0n };

  it("costs its slice of the range's liquidity, priced by the PoolManager, plus its slice of idle, each rounded up (Money._more)", () => {
    const [c0, c1] = joinCost(pool, 10n ** 11n);
    expect([c0, c1]).toEqual(amountsForLiquidity(LIVE.sqrtPriceX96, LIVE.tick, LIVE.lower, LIVE.upper, 10n ** 11n));
    const withIdle = joinCost({ ...pool, idle0: 7n, idle1: 1_000_001n }, 10n ** 11n);
    expect(withIdle[0]).toBe(c0 + 1n); // 7 x 1e11 / 2e12 = 0.35, up to 1
    expect(withIdle[1]).toBe(c1 + 50_001n); // 1,000,001 x 1e11 / 2e12 = 50,000.05, up to 50,001
  });

  it("from one typed amount: the most shares that amount pays for with 1% to spare, and the other coin's maximum 2% above its cost", () => {
    const typed = 10n ** 16n; // 0.01 of token0
    const q = quoteJoin(pool, 0, typed);
    if ("problem" in q) throw new Error(q.problem);
    expect(q.max0).toBe(typed);
    expect(q.cost0 * 100n).toBeLessThanOrEqual(typed * 99n);
    expect(joinCost(pool, q.shares + 1n)[0] * 100n).toBeGreaterThan(typed * 99n); // one more share would pass the 99%
    expect(q.max1).toBe((q.cost1 * 102n) / 100n + 1n);
    const byOther = quoteJoin(pool, 1, 5_000_000n);
    if ("problem" in byOther) throw new Error(byOther.problem);
    expect(byOther.max1).toBe(5_000_000n);
    expect(byOther.cost1 * 100n).toBeLessThanOrEqual(5_000_000n * 99n);
  });

  it("says why when a join cannot be quoted", () => {
    expect(quoteJoin(pool, 0, 0n)).toHaveProperty("problem");
    expect(quoteJoin({ ...pool, supply: 0n }, 0, 10n ** 16n)).toHaveProperty("problem");
    expect(quoteJoin(pool, 0, 1n)).toHaveProperty("problem"); // too little for one share
    // above the range the pool holds token1 only: an amount of token0 buys nothing
    expect(quoteJoin({ ...pool, tick: LIVE.upper, sqrtPriceX96: sqrtAtTick(LIVE.upper) }, 0, 10n ** 16n)).toHaveProperty("problem");
  });
});

describe("an estimate for reading", () => {
  it("keeps six significant digits, rounded to the nearest; short amounts stay exact", () => {
    expect(formatAbout(9899999999999767n, 18)).toBe("0.0099"); // the page showed 0.009899999999999767 before
    expect(formatAbout(16098228n, 6)).toBe("16.0982");
    expect(formatAbout(16098250n, 6)).toBe("16.0983");
    expect(formatAbout(5n, 6)).toBe("0.000005");
    expect(formatAbout(0n, 6)).toBe("0");
    expect(formatAbout(1234567890123n, 6)).toBe("1,234,570");
  });
});
