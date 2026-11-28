// THE DIFFERENTIAL TEST FOR THE FEE: the page's own arithmetic (extend/fee.ts) against a plain reimplementation of FeeCurve.lpFee and
// Swapping._fee written here from the Solidity, over fixed edge cases and 5,000 seeded random cases. They must agree to the pip. The
// formula itself is read from src/libraries/FeeCurve.sol, so a change there that this page does not follow fails this file.

import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { feeParts, pipsToPercent, type FeeInput } from "../fee";

/** The Solidity, transcribed as plainly as possible. */
function plainFee(i: FeeInput): number {
  if (i.feeCap === 0) return i.keyFee;
  if (!i.live) return i.feeBase;
  const dist = (a: number, b: number) => (a > b ? a - b : b - a);
  // Swapping._rule: since = 0 for a later swap of the block, max for a pool never swapped in or looked at in a later block
  const since = i.lookedBlock === i.block ? 0n : i.lookedBlock === 0n || i.lookedBlock > i.block ? 2n ** 256n - 1n : i.block - i.lookedBlock;
  // Swapping._curve: the running move is forgotten 5 blocks after it last grew; the distance counts only when since <= 5
  const moveTicks = i.moveBlock > i.block || i.block - i.moveBlock > 5n ? 0 : i.moveTicks;
  let move = (since <= 5n ? dist(i.refTick, i.lastRefTick) : 0) + moveTicks;
  if (move > 16777215) move = 16777215;
  // FeeCurve.gap: flow 0 every swap; else the swap pays the gap only when it is on the pool's side (away when the tick moves off ref)
  const flow = i.flow ?? 0;
  const zeroForOne = i.zeroForOne ?? true;
  let gap = i.poolTick === i.refTick ? 0 : dist(i.poolTick, i.refTick);
  if (flow !== 0) {
    const away = i.poolTick > i.refTick ? !zeroForOne : zeroForOne;
    if ((flow === 1) !== away) gap = 0;
  }
  const fee = i.feeBase + gap * i.gapSlope + move * i.moveSlope;
  return fee > i.feeCap ? i.feeCap : fee;
}

/** A small seeded generator, so a failure names a case that can be run again. */
function rng(seed: number) {
  let s = seed >>> 0;
  return (n: number) => {
    s = (Math.imul(s ^ (s >>> 15), 0x2c1b3c6d) + 0x9e3779b9) >>> 0;
    return s % n;
  };
}

describe("the fee: the page equals a plain reimplementation", () => {
  it("the formula the page copies is the one in src/libraries/FeeCurve.sol", () => {
    const src = readFileSync(join(process.cwd(), "../src/libraries/FeeCurve.sol"), "utf8");
    expect(src).toContain("uint256 fee = uint256(base) + gapTicks * gapSlope + moveTicks * moveSlope;");
    expect(src).toContain("return fee > cap ? cap : uint24(fee);");
    expect(src).toContain("uint24 internal constant MAX_SWAP_FEE = 10_000;");
    expect(src).toContain("bool away = (spot > ref) != zeroForOne;");
    expect(src).toContain("return (flow == AWAY) == away ? d : 0;");
    const swapping = readFileSync(join(process.cwd(), "../src/libraries/Swapping.sol"), "utf8");
    expect(swapping).toContain("uint256 private constant MOVE_BLOCKS = 5;");
    expect(swapping).toContain("if (book.moveBlock > block.number || block.number - book.moveBlock > MOVE_BLOCKS) book.moveTicks = 0; // forgotten");
    expect(swapping).toContain("uint256 move = since <= MOVE_BLOCKS ? _distance(refTick, book.lastRefTick) : 0;");
  });

  it("flow: above Chainlink's price a swap that raises the tick moves away; flow 1 charges it the gap, flow 2 the other side", () => {
    const base: FeeInput = { feeBase: 500, feeCap: 10_000, gapSlope: 10, moveSlope: 20, keyFee: 8388608, live: true, poolTick: 160, refTick: 120, lastRefTick: 120, moveTicks: 0, lookedBlock: 99n, moveBlock: 0n, block: 100n };
    expect(feeParts({ ...base, flow: 1, zeroForOne: false })).toMatchObject({ gapTicks: 40, fee: 900 }); // away
    expect(feeParts({ ...base, flow: 1, zeroForOne: true })).toMatchObject({ gapTicks: 0, fee: 500 }); // back toward
    expect(feeParts({ ...base, flow: 2, zeroForOne: true })).toMatchObject({ gapTicks: 40, fee: 900 });
    expect(feeParts({ ...base, flow: 2, zeroForOne: false })).toMatchObject({ gapTicks: 0, fee: 500 });
    // below Chainlink's price the sides swap
    expect(feeParts({ ...base, poolTick: 80, flow: 1, zeroForOne: true })).toMatchObject({ gapTicks: 40 });
    expect(feeParts({ ...base, poolTick: 80, flow: 1, zeroForOne: false })).toMatchObject({ gapTicks: 0 });
    // no flow or flow 0: every swap pays it
    expect(feeParts(base).gapTicks).toBe(40);
    expect(feeParts({ ...base, flow: 0, zeroForOne: false }).gapTicks).toBe(40);
  });

  it("fixed, stale and capped cases", () => {
    const base: FeeInput = { feeBase: 500, feeCap: 10_000, gapSlope: 2, moveSlope: 5, keyFee: 3000, live: true, poolTick: 160, refTick: 120, lastRefTick: 100, moveTicks: 7, lookedBlock: 99n, moveBlock: 90n, block: 100n };
    expect(feeParts(base)).toMatchObject({ kind: "curve", fee: 680, gapTicks: 40, gapPart: 80, moveTicks: 20, movePart: 100, capped: 0 });
    // the running move is owed for 5 blocks from the block it last grew in, then forgotten (D10)
    expect(feeParts({ ...base, moveBlock: 95n }).moveTicks).toBe(27);
    expect(feeParts({ ...base, moveBlock: 94n }).moveTicks).toBe(20);
    // the distance since the pool's last swap counts only when that swap is at most 5 blocks back (D7): a quiet pool pays the base
    expect(feeParts({ ...base, lookedBlock: 94n }).moveTicks).toBe(0);
    expect(feeParts({ ...base, lookedBlock: 95n }).moveTicks).toBe(20);
    expect(feeParts({ ...base, lookedBlock: 0n }).moveTicks).toBe(0);
    // a later swap of the same block: the distance from the last look (0 when Chainlink has not moved since) plus what is owed
    expect(feeParts({ ...base, lookedBlock: 100n, moveBlock: 100n }).moveTicks).toBe(27);
    expect(feeParts({ ...base, feeCap: 0 })).toMatchObject({ kind: "fixed", fee: 3000 });
    expect(feeParts({ ...base, live: false })).toMatchObject({ kind: "base only: no live price", fee: 500 });
    expect(feeParts({ ...base, poolTick: 100_000 })).toMatchObject({ fee: 10_000 });
    expect(feeParts({ ...base, poolTick: 100_000 }).capped).toBe(500 + 99_880 * 2 + 100 - 10_000);
  });

  it("5,000 random cases agree to the pip, and the parts add up to the fee plus what the cap took", () => {
    const r = rng(1);
    for (let n = 0; n < 5000; n++) {
      const feeCap = r(4) === 0 ? 0 : 1 + r(10_000);
      const i: FeeInput = {
        feeBase: feeCap === 0 ? 0 : r(feeCap + 1),
        feeCap,
        gapSlope: r(50),
        moveSlope: r(50),
        keyFee: r(1_000_000),
        live: r(5) !== 0,
        poolTick: r(200_000) - 100_000,
        refTick: r(200_000) - 100_000,
        lastRefTick: r(200_000) - 100_000,
        moveTicks: r(1000),
        lookedBlock: r(4) === 0 ? 0n : BigInt(990 + r(20)),
        moveBlock: BigInt(990 + r(20)),
        block: 1000n,
        flow: r(3),
        zeroForOne: r(2) === 0,
      };
      const p = feeParts(i);
      expect(p.fee, JSON.stringify(i, (_k, v) => (typeof v === "bigint" ? v.toString() : v))).toBe(plainFee(i));
      if (p.kind === "curve") expect(p.base + p.gapPart + p.movePart).toBe(p.fee + p.capped);
      if (feeCap !== 0) expect(p.fee).toBeLessThanOrEqual(feeCap);
    }
  });

  it("pips as a percent, exact", () => {
    expect(pipsToPercent(3000)).toBe("0.3%");
    expect(pipsToPercent(500)).toBe("0.05%");
    expect(pipsToPercent(10_000)).toBe("1%");
    expect(pipsToPercent(1)).toBe("0.0001%");
    expect(pipsToPercent(0)).toBe("0%");
    expect(() => pipsToPercent(1.5)).toThrow();
  });
});
