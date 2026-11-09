import { describe, expect, it } from "vitest";
import {
  amountsFor,
  changed,
  clawAt,
  clawback,
  computeEarnings,
  decodeFeeWords,
  duration,
  feeGrowthInside,
  feeShares,
  feeSlots,
  marksOf,
  nextCheckpoint,
  ONE,
  pendingFees,
  positionKey,
  HOOK_SALT,
  RATIO_DEADBAND,
  receivedBy,
  splitPayout,
  valueIn1,
  type FeeWords,
  type RawEarnings,
} from "./earnings";
import { sqrtPriceAtTick } from "./ticks";

const A = "0x00000000000000000000000000000000000000a1" as const;
const B = "0x00000000000000000000000000000000000000b2" as const;
const C = "0x00000000000000000000000000000000000000c3" as const;

// ── fixtures read from the live Unichain Sepolia pool at block 67,391,224 (cast call, 2026-11-09) ─────────────────
const LIVE = {
  id: "0x527d30a4fdb7ea6ae83b217d0154857a75178f1fa8b06e2174da07df2cb055bc",
  hook: "0xFD1600C94658C1cBe3DDba293aafbb01b2A8E8C0",
  lower: -199770,
  upper: -198570,
  liquidity: 1240841500253n,
  chainlinkSqrtP: 3652202898513184306495488n,
  spotSqrtP: 0x319c261a6666e750ff6e2n,
  // lens.holdings at the pool's spot price, lens.ratio and lens.valueAndCap at Chainlink's, same block:
  holdingsAtSpot: [806889025051655n, 1692208n] as const,
  ratio: 987838738713108909n,
  value: 3368132n,
  state: { idle0: 12723829101197n, idle1: 1n, hold0: 781684259207748n, hold1: 1748550n, hwm: 1000037411095102716n },
  // PoolManager.extsload of the ten words at that block:
  words: [
    "0x0000000001f4000000fcf5ef0000000000000000000319c261a6666e750ff6e2",
    "0x000000000000000000000000000000000756a03e729de005ae7836c3d7fd0b85",
    "0x00000000000000000000000000000000000000002ec0c7ff88ff339d5bbe5751",
    "0x000000000000000000000000000000000756a03e729de005ae7836c3d7fd0b85",
    "0x00000000000000000000000000000000000000002ec0c7ff88ff339d5bbe5751",
    "0x0000000000000000000000000000000000000000000000000000000000000000",
    "0x0000000000000000000000000000000000000000000000000000000000000000",
    "0x00000000000000000000000000000000000000000000000000000120e7eab65d",
    "0x0000000000000000000000000000000000000000000000000000000000000000",
    "0x0000000000000000000000000000000000000000000000000000000000000000",
  ],
} as const;

describe("the slots of the PoolManager that hold a position's fees", () => {
  it("are the ones cast keccak/index give for the live pool (computed apart from this code)", () => {
    const slots = feeSlots(LIVE.id, LIVE.hook, LIVE.lower, LIVE.upper);
    const state = BigInt("0x31e9c3548d5a0beeb002668af47c8f3ee2452eea48532e1c4421bc5d26083969");
    const lo = BigInt("0x304b5f2764de497a4461e845329a6ff5e389236747f57a9e42aa44eb2b463914");
    const up = BigInt("0x34ac4de05fbf1dd404081ceb9379589b24573acab5110daf92ce09b5a67b7ed1");
    const pos = BigInt("0xd96a2b996d5ae3e6b1b2200b8167d48882008c06a2a83e69c406c600a4b8e759");
    expect(slots.map((s) => BigInt(s))).toEqual([state, state + 1n, state + 2n, lo + 1n, lo + 2n, up + 1n, up + 2n, pos, pos + 1n, pos + 2n]);
  });
  it("use the position key keccak(owner, lower, upper, salt) with the hook's salt A0X1", () => {
    expect(positionKey(LIVE.hook, LIVE.lower, LIVE.upper, HOOK_SALT)).toBe("0x54855bd7768d6686dd22fe1db60b69fa4d992a57b991ed46bf60e7bf48131384");
  });
});

describe("the live words decode to what the lens says", () => {
  const w = decodeFeeWords(LIVE.words);
  it("liquidity is lens.liquidity and the tick is the pool's current tick", () => {
    expect(w.liquidity).toBe(LIVE.liquidity);
    expect(w.tick).toBe(-199185);
  });
  it("the range is entered and nothing is waiting: the growth inside equals the position's last growth", () => {
    expect(feeGrowthInside(w, LIVE.lower, LIVE.upper)).toEqual([0n, 0n]);
    expect(pendingFees(w, LIVE.lower, LIVE.upper)).toEqual([0n, 0n]);
  });
  it("rejects a list that is not ten words", () => {
    expect(() => decodeFeeWords(LIVE.words.slice(0, 9))).toThrow(/10 words/);
  });
});

describe("holdings and value reproduce the lens at the same block", () => {
  it("holdings at the pool's spot price are lens.holdings, to the unit", () => {
    const [r0, r1] = amountsFor(LIVE.spotSqrtP, sqrtPriceAtTick(LIVE.lower), sqrtPriceAtTick(LIVE.upper), LIVE.liquidity);
    expect([r0 + LIVE.state.idle0, r1 + LIVE.state.idle1]).toEqual([...LIVE.holdingsAtSpot]);
  });
  it("is zero out of range on the wrong side, and only one token on each side", () => {
    const a = sqrtPriceAtTick(-100);
    const b = sqrtPriceAtTick(100);
    expect(amountsFor(a - 1n, a, b, 10n ** 18n)[1]).toBe(0n);
    expect(amountsFor(b + 1n, a, b, 10n ** 18n)[0]).toBe(0n);
    expect(amountsFor(a, a, b, 0n)).toEqual([0n, 0n]);
  });
  it("valueIn1 is a0 * price + a1 with the price squared from sqrtP", () => {
    const sqrtP = 1n << 96n; // price 1
    expect(valueIn1(7n, 5n, sqrtP)).toBe(12n);
    expect(valueIn1(0n, 5n, sqrtP * 3n)).toBe(5n);
  });
});

describe("the performance fee (CuratorMath.feeShares)", () => {
  it("is supply * feeBps * (ratio - hwm) / (10,000 * ratio), rounded down", () => {
    // supply 1e24, 10% of a rise from 1.0 to 1.2: 1e24 * 1000 * 0.2e18 / (10000 * 1.2e18) = 1.666...e22
    expect(feeShares(10n ** 24n, 12n * 10n ** 17n, ONE, 1000)).toBe(16_666_666_666_666_666_666_666n);
  });
  it("is zero at or under the mark and at zero fee", () => {
    expect(feeShares(10n ** 24n, ONE, ONE, 1000)).toBe(0n);
    expect(feeShares(10n ** 24n, ONE - 1n, ONE, 1000)).toBe(0n);
    expect(feeShares(10n ** 24n, 2n * ONE, ONE, 0)).toBe(0n);
  });
  it("is worth at most feeBps of the gain once it dilutes (the cap CuratorMath's fuzz holds)", () => {
    for (const [supply, ratio, bps] of [[10n ** 24n, 12n * 10n ** 17n, 1000], [5n * 10n ** 20n, 3n * ONE, 2000], [10n ** 30n, ONE + 10n ** 15n, 50]] as const) {
      const fee = feeShares(supply, ratio, ONE, bps);
      const gainShares = ((supply + fee) * (ratio - ONE)) / ratio; // the gain, in shares' worth
      expect(fee * 10_000n).toBeLessThanOrEqual(gainShares * BigInt(bps));
    }
  });
});

describe("clawback (CuratorMath.clawback, and the deadband _checkpoint adds)", () => {
  it("burns nothing at or above the level, all at or under the base, and scales between", () => {
    const base = ONE;
    const level = 12n * 10n ** 17n;
    expect(clawback(1000n, level, base, level)).toBe(0n);
    expect(clawback(1000n, level + 5n, base, level)).toBe(0n);
    expect(clawback(1000n, base, base, level)).toBe(1000n);
    expect(clawback(1000n, base - 1n, base, level)).toBe(1000n);
    expect(clawback(1000n, 11n * 10n ** 17n, base, level)).toBe(500n);
    expect(clawback(0n, base, base, level)).toBe(0n);
  });
  it("clawAt waits for a whole deadband under the level", () => {
    const base = ONE;
    const level = 12n * 10n ** 17n;
    const big = 10n ** 30n;
    expect(clawAt(big, level - RATIO_DEADBAND, base, level)).toBe(0n); // exactly a deadband under: still nothing
    expect(clawAt(big, level - RATIO_DEADBAND - 1n, base, level)).toBe(clawback(big, level - RATIO_DEADBAND - 1n, base, level));
    expect(clawAt(big, level - RATIO_DEADBAND - 1n, base, level)).toBeGreaterThan(0n);
    expect(clawAt(1000n, 11n * 10n ** 17n, base, level)).toBe(500n);
  });
});

describe("what the next checkpoint does with the unvested fee", () => {
  const base = { unvested: 1000n, vestFrom: 100n, vestUntil: 200n, clawBase: ONE, clawLevel: 12n * 10n ** 17n };
  it("releases linearly from the last checkpoint to the end of the window", () => {
    expect(nextCheckpoint({ ...base, now: 125n, ratio: 12n * 10n ** 17n })).toEqual({ claw: 0n, claimable: 250n, stillUnvested: 750n });
    expect(nextCheckpoint({ ...base, now: 100n, ratio: 12n * 10n ** 17n })).toEqual({ claw: 0n, claimable: 0n, stillUnvested: 1000n });
  });
  it("releases everything once the window is over", () => {
    expect(nextCheckpoint({ ...base, now: 200n, ratio: 12n * 10n ** 17n })).toEqual({ claw: 0n, claimable: 1000n, stillUnvested: 0n });
    expect(nextCheckpoint({ ...base, now: 10_000n, ratio: 12n * 10n ** 17n })).toEqual({ claw: 0n, claimable: 1000n, stillUnvested: 0n });
  });
  it("burns first, then releases the share due of what is left", () => {
    // ratio halfway down: half burned, 500 left; a quarter of the window gone: 125 released, 375 wait
    expect(nextCheckpoint({ ...base, now: 125n, ratio: 11n * 10n ** 17n })).toEqual({ claw: 500n, claimable: 125n, stillUnvested: 375n });
  });
  it("burns it all at the base and releases nothing", () => {
    expect(nextCheckpoint({ ...base, now: 150n, ratio: ONE })).toEqual({ claw: 1000n, claimable: 0n, stillUnvested: 0n });
  });
  it("does nothing when there is no ratio (stale price or an empty basket): the hook returns before clawback and vesting", () => {
    expect(nextCheckpoint({ ...base, now: 150n, ratio: null })).toEqual({ claw: 0n, claimable: 0n, stillUnvested: 1000n });
    expect(nextCheckpoint({ ...base, now: 150n, ratio: 0n })).toEqual({ claw: 0n, claimable: 0n, stillUnvested: 1000n });
  });
});

describe("pending fees (PoolManager Position.update)", () => {
  const w = (over: Partial<FeeWords>): FeeWords => ({ tick: 0, global0: 0n, global1: 0n, lowerOut0: 0n, lowerOut1: 0n, upperOut0: 0n, upperOut1: 0n, liquidity: 0n, last0: 0n, last1: 0n, ...over });
  it("inside the range: global - lower - upper, times liquidity, over 2^128", () => {
    const q = 1n << 128n;
    const out = pendingFees(w({ tick: 5, global0: 10n * q, global1: 6n * q, lowerOut0: 2n * q, upperOut0: 1n * q, lowerOut1: 1n * q, upperOut1: 1n * q, liquidity: 1000n, last0: 3n * q, last1: 1n * q }), -10, 10);
    // inside0 = 10-2-1 = 7 (last 3) -> 4 * 1000; inside1 = 6-1-1 = 4 (last 1) -> 3 * 1000
    expect(out).toEqual([4000n, 3000n]);
  });
  it("below the range: lower - upper; above it: upper - lower", () => {
    const q = 1n << 128n;
    expect(pendingFees(w({ tick: -20, lowerOut0: 5n * q, upperOut0: 2n * q, liquidity: 10n }), -10, 10)[0]).toBe(30n);
    expect(pendingFees(w({ tick: 20, lowerOut1: 2n * q, upperOut1: 5n * q, liquidity: 10n }), -10, 10)[1]).toBe(30n);
  });
  it("wraps the subtraction the way the PoolManager does (growth is a wrapping counter)", () => {
    const max = (1n << 256n) - 1n;
    // last = max, inside = 2 -> delta 3 after wrap
    const q = 1n << 128n;
    const out = pendingFees(w({ tick: 0, global0: 2n, last0: max, liquidity: q }), -10, 10);
    expect(out[0]).toBe(3n);
  });
  it("is zero when no liquidity is in the position", () => {
    expect(pendingFees(w({ tick: 0, global0: 99n << 128n }), -10, 10)).toEqual([0n, 0n]);
  });
});

describe("the curator split's payout (CuratorSplit.preview)", () => {
  it("floors every recipient but the first and gives the first the rest", () => {
    expect(splitPayout(101n, [5000, 3000, 2000])).toEqual([51n, 30n, 20n]);
    expect(splitPayout(10n, [3333, 3333, 3334])).toEqual([4n, 3n, 3n]);
    expect(splitPayout(0n, [5000, 5000])).toEqual([0n, 0n]);
    expect(splitPayout(7n, [10_000])).toEqual([7n]);
    expect(splitPayout(7n, [])).toEqual([]);
  });
  it("always adds up to the balance exactly, for any list of up to eight that sums to 10,000", () => {
    let seed = 12345n;
    const rnd = (n: bigint) => {
      seed = (seed * 6364136223846793005n + 1442695040888963407n) % (1n << 64n);
      return seed % n;
    };
    for (let round = 0; round < 500; round++) {
      const n = 1 + Number(rnd(8n));
      const cuts = new Set<number>();
      while (cuts.size < n - 1) cuts.add(1 + Number(rnd(9999n)));
      const pts = [0, ...[...cuts].sort((x, y) => x - y), 10_000];
      const bps = pts.slice(1).map((p, i) => p - pts[i]);
      const balance = rnd(1n << 120n);
      const paid = splitPayout(balance, bps);
      expect(paid.reduce((a, b) => a + b, 0n)).toBe(balance);
      expect(paid[0]).toBeGreaterThanOrEqual((balance * BigInt(bps[0])) / 10_000n);
    }
  });
});

describe("what each recipient has received", () => {
  const split = { recipients: [A, B, C], bps: [5000, 3000, 2000] };
  it("adds the Released logs per recipient, in the split's order, with the next release shown", () => {
    const rows = receivedBy(
      split,
      [
        { block: 1n, tx: "0x01", recipients: [A, B, C], amounts: [50n, 30n, 20n] },
        { block: 2n, tx: "0x02", recipients: [A, B, C], amounts: [5n, 3n, 2n] },
      ],
      101n,
    );
    expect(rows.map((r) => [r.account, r.bps, r.received, r.nextRelease])).toEqual([
      [A, 5000, 55n, 51n],
      [B, 3000, 33n, 30n],
      [C, 2000, 22n, 20n],
    ]);
  });
  it("keeps a former recipient with no basis points, and shows zero for a recipient not yet paid", () => {
    const rows = receivedBy({ recipients: [A], bps: [10_000] }, [{ block: 1n, tx: "0x01", recipients: [B, A], amounts: [9n, 1n] }], 0n);
    expect(rows.find((r) => r.account === B)).toMatchObject({ bps: null, received: 9n, nextRelease: 0n });
    expect(rows.find((r) => r.account === A)).toMatchObject({ bps: 10_000, received: 1n });
  });
});

// ── a whole pool at one block ─────────────────────────────────────────────────────────────────────────────────────
const liveRaw = (over: Partial<RawEarnings> = {}): RawEarnings => ({
  block: 67_391_224n,
  timestamp: 1_000_000n,
  feeBps: 1000,
  vestPeriod: 604_800,
  lower: LIVE.lower,
  upper: LIVE.upper,
  idle0: LIVE.state.idle0,
  idle1: LIVE.state.idle1,
  hold0: LIVE.state.hold0,
  hold1: LIVE.state.hold1,
  hwm: LIVE.state.hwm,
  unvested: 0n,
  clawBase: 0n,
  clawLevel: 0n,
  vestFrom: 0n,
  vestUntil: 0n,
  fees0: 35_568_341_487n,
  fees1: 52n,
  feesValue: 131n,
  priceLive: true,
  sqrtP: LIVE.chainlinkSqrtP,
  supply: 3_652_202_898_513_184_306_495_488n / 1_000_000n,
  curatorShares: 0n,
  fee: decodeFeeWords(LIVE.words),
  ...over,
});

describe("computeEarnings", () => {
  it("reproduces the live pool: the ratio is lens.ratio and the value is lens.valueAndCap, to the unit", () => {
    const e = computeEarnings(liveRaw());
    expect(e.ratioNow).toBe(LIVE.ratio);
    expect(e.holdings?.valueIn1).toBe(LIVE.value);
    expect(e.pending).toMatchObject({ amount0: 0n, amount1: 0n });
    expect(e.status).toBe("belowMark"); // 0.9878 is under the mark 1.000037
    expect(e.accruedFee.shares).toBe(0n);
  });

  it("says empty when no shares exist", () => {
    expect(computeEarnings(liveRaw({ supply: 0n })).status).toBe("empty");
  });
  it("says noPrice when Chainlink is stale, and can value nothing", () => {
    const e = computeEarnings(liveRaw({ priceLive: false }));
    expect(e.status).toBe("noPrice");
    expect(e.holdings).toBeNull();
    expect(e.ratioNow).toBeNull();
    expect(e.vesting.claimable).toBe(0n);
    expect(e.vesting.unvestedWorth).toBeNull();
  });
  it("says noMark while the high-water mark is 0: the first checkpoint only sets it", () => {
    const e = computeEarnings(liveRaw({ hwm: 0n }));
    expect(e.status).toBe("noMark");
    expect(e.accruedFee.shares).toBe(0n);
  });
  it("accrues a fee when the ratio is above the mark by more than the deadband, equal to CuratorMath.feeShares", () => {
    const raw = liveRaw({ hwm: LIVE.ratio - 10n ** 15n }); // the mark is a little under the ratio
    const e = computeEarnings(raw);
    expect(e.status).toBe("accruing");
    expect(e.accruedFee.shares).toBe(feeShares(raw.supply, LIVE.ratio, raw.hwm, 1000));
    expect(e.accruedFee.shares).toBeGreaterThan(0n);
  });
  it("does not accrue inside the deadband", () => {
    const e = computeEarnings(liveRaw({ hwm: LIVE.ratio - RATIO_DEADBAND }));
    expect(e.status).toBe("belowMark");
  });
  it("counts the fees waiting in the PoolManager: they join the pool before the ratio is taken", () => {
    const q = 1n << 128n;
    const words = decodeFeeWords(LIVE.words);
    // growth inside = 5 * 2^128 per unit of liquidity -> pending0 = 5 * liquidity
    const fee: FeeWords = { ...words, global0: words.lowerOut0 + 5n * q, last0: 0n };
    const raw = liveRaw({ fee, hwm: LIVE.ratio - 10n ** 15n });
    const e = computeEarnings(raw);
    expect(e.pending.amount0).toBe(5n * LIVE.liquidity);
    expect(e.ratioAfter).toBeGreaterThan(e.ratioNow as bigint);
    expect(e.holdingsAfter?.amount0).toBe((e.holdings?.amount0 as bigint) + 5n * LIVE.liquidity);
  });
  it("sizes the fee on the supply AFTER a clawback, as _checkpoint does (the burn comes first)", () => {
    // unvested 1000 with the level well above today's ratio: part is burned, the supply the fee is taken on shrinks
    const hwm = LIVE.ratio - 10n ** 15n;
    const raw = liveRaw({ hwm, unvested: 10n ** 12n, vestFrom: 900_000n, vestUntil: 1_500_000n, clawBase: LIVE.ratio - 2n * 10n ** 15n, clawLevel: LIVE.ratio + 10n ** 15n });
    const e = computeEarnings(raw);
    expect(e.vesting.claw).toBeGreaterThan(0n);
    expect(e.accruedFee.shares).toBe(feeShares(raw.supply - e.vesting.claw, LIVE.ratio, hwm, 1000));
  });
  it("vests linearly: rate per second, per day, and time to full", () => {
    const e = computeEarnings(liveRaw({ unvested: 6_048_000n, vestFrom: 1_000_000n - 100_000n, vestUntil: 1_000_000n + 504_800n }));
    // window 604,800 s; 6,048,000 shares -> 10 per second, 864,000 per day
    expect(e.vesting.perSecond).toBe(10n);
    expect(e.vesting.perDay).toBe(864_000n);
    expect(e.vesting.secondsToFull).toBe(504_800n);
    expect(e.vesting.claimable).toBe((6_048_000n * 100_000n) / 604_800n);
  });
  it("has no rate once the window is over, and the whole balance is claimable", () => {
    const e = computeEarnings(liveRaw({ unvested: 500n, vestFrom: 10n, vestUntil: 900_000n }));
    expect(e.vesting.perSecond).toBeNull();
    expect(e.vesting.secondsToFull).toBe(0n);
    expect(e.vesting.claimable).toBe(500n);
  });
  it("values the curator's vested shares as their part of the pool", () => {
    const e = computeEarnings(liveRaw({ curatorShares: 10n ** 18n }));
    const raw = liveRaw();
    expect(e.curatorVested.shares).toBe(10n ** 18n);
    expect(e.curatorVested.valueIn1).toBe(((e.holdingsAfter?.valueIn1 as bigint) * 10n ** 18n) / raw.supply);
  });
  it("exposes the clawback at the level (none), halfway, and the base (all)", () => {
    const e = computeEarnings(liveRaw({ unvested: 1000n, vestFrom: 0n, vestUntil: 9_999_999n, clawBase: ONE, clawLevel: 12n * 10n ** 17n }));
    expect(e.vesting.exposure.map((x) => [x.label, x.claw])).toEqual([["level", 0n], ["half", 500n], ["base", 1000n]]);
  });
});

describe("what changed between two reads", () => {
  const e = computeEarnings(liveRaw());
  const base = marksOf(e, { swaps: 3, splitBalance: null, released: null });
  it("lists only the numbers that moved", () => {
    expect(changed(null, base)).toEqual([]);
    expect(changed(base, base)).toEqual([]);
    expect(changed(base, { ...base, swaps: 4, pending0: 9n })).toEqual(["swaps in the pool", "fees waiting to be collected (token0)"]);
  });
});

describe("durations", () => {
  it("are whole units without empty leading ones", () => {
    expect(duration(0n)).toBe("0 s");
    expect(duration(59n)).toBe("59 s");
    expect(duration(61n)).toBe("1 min 1 s");
    expect(duration(3661n)).toBe("1 h 1 min 1 s");
    expect(duration(90_061n)).toBe("1 d 1 h 1 min 1 s");
    expect(duration(-5n)).toBe("0 s");
  });
});
