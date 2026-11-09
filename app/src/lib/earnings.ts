// The number logic of the Earnings screen. Pure bigint, no network, no React: every function here mirrors a rule of the
// hook (src/Access0x1V4Hook.sol `_checkpoint`, src/CuratorMath.sol, src/CuratorSplit.sol `preview`) or of v4-core
// (StateLibrary, Position, SqrtPriceMath), and says which. earnings.test.ts holds each one; earnings.fork.test.ts holds the
// whole of it against the real contracts on a fork of Unichain Sepolia.
//
// What this file does NOT do: read the chain (earnings-read.ts) or write to it (nothing in this app writes from here).

import { concat, encodePacked, keccak256, pad, stringToHex, toHex, type Address, type Hex } from "viem";
import { sqrtPriceAtTick } from "./ticks";

export const ONE = 10n ** 18n; // a ratio of 1.0 (CuratorMath.ONE)
export const BPS = 10_000n; // basis points in a whole
export const RATIO_DEADBAND = 10n ** 12n; // Access0x1V4Hook.RATIO_DEADBAND
export const Q96 = 1n << 96n;
export const Q128 = 1n << 128n;
export const MOD = 1n << 256n;

/** floor(a * b / d) (FullMath.mulDiv). */
export function mulDiv(a: bigint, b: bigint, d: bigint): bigint {
  if (d === 0n) throw new RangeError("division by zero");
  return (a * b) / d;
}

// ── valuing ──────────────────────────────────────────────────────────────────────────────────────────────────────

/** A basket's value in token1 at price sqrtP (CuratorMath.value): a0 * (sqrtP^2 / 2^96) / 2^96 + a1. */
export function valueIn1(a0: bigint, a1: bigint, sqrtP: bigint): bigint {
  const priceX96 = mulDiv(sqrtP, sqrtP, Q96);
  return mulDiv(a0, priceX96, Q96) + a1;
}

/** Token amounts `liquidity` holds between two prices at sqrtP, rounded down (CuratorMath.amountsFor, SqrtPriceMath). */
export function amountsFor(sqrtP: bigint, sqrtA: bigint, sqrtB: bigint, liquidity: bigint): [bigint, bigint] {
  if (liquidity === 0n) return [0n, 0n];
  const amount0 = (a: bigint, b: bigint) => {
    const [lo, hi] = a > b ? [b, a] : [a, b];
    return mulDiv(liquidity << 96n, hi - lo, hi) / lo;
  };
  const amount1 = (a: bigint, b: bigint) => {
    const [lo, hi] = a > b ? [b, a] : [a, b];
    return mulDiv(liquidity, hi - lo, Q96);
  };
  if (sqrtP <= sqrtA) return [amount0(sqrtA, sqrtB), 0n];
  if (sqrtP >= sqrtB) return [0n, amount1(sqrtA, sqrtB)];
  return [amount0(sqrtP, sqrtB), amount1(sqrtA, sqrtP)];
}

/** `shares` of a pool with `supply` shares and `total` of something (a token amount or a value): floor(total * shares / supply). */
export function shareOf(total: bigint, shares: bigint, supply: bigint): bigint {
  return supply === 0n ? 0n : mulDiv(total, shares, supply);
}

// ── the performance fee (CuratorMath.feeShares / clawback) ────────────────────────────────────────────────────────

/** New shares for a rise of the ratio from hwm to ratio (CuratorMath.feeShares). */
export function feeShares(supply: bigint, ratio: bigint, hwm: bigint, feeBps: number): bigint {
  if (ratio <= hwm || feeBps === 0) return 0n;
  return mulDiv(supply, BigInt(feeBps) * (ratio - hwm), BPS * ratio);
}

/** Unvested shares burned when the ratio has fallen from `level` towards `base` (CuratorMath.clawback). */
export function clawback(unvested: bigint, ratio: bigint, base: bigint, level: bigint): bigint {
  if (unvested === 0n || ratio >= level) return 0n;
  if (ratio <= base || level <= base) return unvested;
  return mulDiv(unvested, level - ratio, level - base);
}

/** What `_checkpoint` burns at `ratio`: only when the ratio is a whole deadband under the level (RATIO_DEADBAND). */
export function clawAt(unvested: bigint, ratio: bigint, base: bigint, level: bigint): bigint {
  return ratio + RATIO_DEADBAND < level ? clawback(unvested, ratio, base, level) : 0n;
}

// ── v4-core: where the pool keeps its fees ───────────────────────────────────────────────────────────────────────

/** Position.calculatePositionKey: keccak256(abi.encodePacked(owner, tickLower, tickUpper, salt)). */
export function positionKey(owner: Address, lower: number, upper: number, salt: Hex): Hex {
  return keccak256(encodePacked(["address", "int24", "int24", "bytes32"], [owner, lower, upper, salt]));
}

/** bytes32("A0X1"), the salt the hook gives its one position (Access0x1V4Hook.SALT). */
export const HOOK_SALT: Hex = stringToHex("A0X1", { size: 32 });

const plus = (slot: Hex, n: bigint): Hex => pad(toHex(BigInt(slot) + n), { size: 32 });

/**
 * The ten storage words of the PoolManager that say what a hook position has earned and not yet collected, in the order
 * `decodeFeeWords` reads them. Offsets are StateLibrary's: pools at slot 6; inside Pool.State slot0 +0, feeGrowthGlobal0/1
 * +1/+2, ticks +4 (Tick.Info: feeGrowthOutside0/1 at +1/+2), positions +6 (Position.State: liquidity, last0, last1).
 */
export function feeSlots(id: Hex, hook: Address, lower: number, upper: number): Hex[] {
  const stateSlot = keccak256(concat([id, pad("0x06", { size: 32 })]));
  const tickInfo = (tick: number): Hex =>
    keccak256(concat([pad(toHex(BigInt.asUintN(256, BigInt(tick))), { size: 32 }), plus(stateSlot, 4n)]));
  const lo = tickInfo(lower);
  const up = tickInfo(upper);
  const pos = keccak256(concat([positionKey(hook, lower, upper, HOOK_SALT), plus(stateSlot, 6n)]));
  return [stateSlot, plus(stateSlot, 1n), plus(stateSlot, 2n), plus(lo, 1n), plus(lo, 2n), plus(up, 1n), plus(up, 2n), pos, plus(pos, 1n), plus(pos, 2n)];
}

export type FeeWords = {
  /** the pool's current tick (slot0, bits 160 to 183, signed). */
  tick: number;
  global0: bigint;
  global1: bigint;
  lowerOut0: bigint;
  lowerOut1: bigint;
  upperOut0: bigint;
  upperOut1: bigint;
  liquidity: bigint;
  last0: bigint;
  last1: bigint;
};

export function decodeFeeWords(w: readonly Hex[]): FeeWords {
  if (w.length !== 10) throw new RangeError(`expected 10 words, got ${w.length}`);
  const n = w.map((x) => BigInt(x));
  return {
    tick: Number(BigInt.asIntN(24, (n[0] >> 160n) & 0xffffffn)),
    global0: n[1],
    global1: n[2],
    lowerOut0: n[3],
    lowerOut1: n[4],
    upperOut0: n[5],
    upperOut1: n[6],
    liquidity: n[7] & ((1n << 128n) - 1n),
    last0: n[8],
    last1: n[9],
  };
}

/** Fee growth inside [lower, upper) (StateLibrary.getFeeGrowthInside), wrapping as the PoolManager does. */
export function feeGrowthInside(w: FeeWords, lower: number, upper: number): [bigint, bigint] {
  const sub = (a: bigint, b: bigint) => BigInt.asUintN(256, a - b);
  if (w.tick < lower) return [sub(w.lowerOut0, w.upperOut0), sub(w.lowerOut1, w.upperOut1)];
  if (w.tick >= upper) return [sub(w.upperOut0, w.lowerOut0), sub(w.upperOut1, w.lowerOut1)];
  return [sub(sub(w.global0, w.lowerOut0), w.upperOut0), sub(sub(w.global1, w.lowerOut1), w.upperOut1)];
}

/** Fees the position has earned and the next collect would take: (inside - last) * liquidity / 2^128, growth wrapping. */
export function pendingFees(w: FeeWords, lower: number, upper: number): [bigint, bigint] {
  const [in0, in1] = feeGrowthInside(w, lower, upper);
  return [mulDiv(BigInt.asUintN(256, in0 - w.last0), w.liquidity, Q128), mulDiv(BigInt.asUintN(256, in1 - w.last1), w.liquidity, Q128)];
}

// ── the whole pool, at one block ─────────────────────────────────────────────────────────────────────────────────

/** Everything the screen needs from the chain for one pool at one block (earnings-read.ts fills it). */
export type RawEarnings = {
  block: bigint;
  /** The block's timestamp: "now" for vesting. */
  timestamp: bigint;
  feeBps: number;
  vestPeriod: number;
  lower: number;
  upper: number;
  idle0: bigint;
  idle1: bigint;
  hold0: bigint;
  hold1: bigint;
  hwm: bigint;
  unvested: bigint;
  clawBase: bigint;
  clawLevel: bigint;
  vestFrom: bigint;
  vestUntil: bigint;
  fees0: bigint;
  fees1: bigint;
  feesValue: bigint;
  /** Chainlink: live or not, and the square-root price. */
  priceLive: boolean;
  sqrtP: bigint;
  supply: bigint;
  /** The curator address's own (vested) balance of the pool's shares. */
  curatorShares: bigint;
  /** The pool's fee words from the PoolManager. */
  fee: FeeWords;
};

export type Status =
  | "empty" // no shares exist: nobody has deposited
  | "noPrice" // Chainlink is stale: a checkpoint would revert, exits stay open
  | "noMark" // hwm is 0: the first checkpoint only sets the mark, nothing accrues before it
  | "belowMark" // the ratio is not above the mark by more than the deadband
  | "accruing"; // above the mark: a checkpoint would mint a fee

export type Earnings = {
  block: bigint;
  status: Status;
  /** Fees earned and already collected into the pool, ever (lens.state). */
  collected: { amount0: bigint; amount1: bigint; valueIn1: bigint };
  /** Fees the range has earned that the next collect would take (PoolManager, computed). */
  pending: { amount0: bigint; amount1: bigint; valueIn1: bigint | null };
  /** What the pool's LPs own at Chainlink's price, before and after the pending fees are collected. null when the price is stale. */
  holdings: { amount0: bigint; amount1: bigint; valueIn1: bigint } | null;
  holdingsAfter: { amount0: bigint; amount1: bigint; valueIn1: bigint } | null;
  /** value / hold, 1e18 = parity, as lens.ratio shows it (without the pending fees) and as the next checkpoint will see it (with them). */
  ratioNow: bigint | null;
  ratioAfter: bigint | null;
  hwm: bigint;
  /** Shares the next checkpoint would mint to the hook for the curator, and what they would be worth. */
  accruedFee: { shares: bigint; worth0: bigint; worth1: bigint; valueIn1: bigint };
  vesting: Vesting;
  /** The curator's own balance of shares (already vested) and what it is worth. */
  curatorVested: Worth;
  supply: bigint;
};

export type Worth = { shares: bigint; amount0: bigint; amount1: bigint; valueIn1: bigint };

export type Vesting = {
  unvested: bigint;
  vestFrom: bigint;
  vestUntil: bigint;
  /** Seconds until the whole unvested balance is released (0 once the window is over or nothing is unvested). */
  secondsToFull: bigint;
  /** Linear rate from the last checkpoint: unvested / (vestUntil - vestFrom), per second (rounded down) and per day. null when nothing vests. */
  perSecond: bigint | null;
  perDay: bigint | null;
  /** At the next checkpoint: burned by a clawback, then released to the curator, then still waiting. */
  claw: bigint;
  claimable: bigint;
  stillUnvested: bigint;
  /** What the unvested shares are worth now (at Chainlink's price, with the pending fees collected), and the worth of the claimable part. null when the price is stale. */
  unvestedWorth: Worth | null;
  claimableWorth: Worth | null;
  /** How the burn grows as the ratio falls: at the level (none), halfway down, and at the base (all of it). */
  exposure: { at: bigint; claw: bigint; label: "level" | "half" | "base" }[];
};

const worthOf = (shares: bigint, supply: bigint, h: { amount0: bigint; amount1: bigint; valueIn1: bigint } | null): Worth | null =>
  h === null
    ? null
    : { shares, amount0: shareOf(h.amount0, shares, supply), amount1: shareOf(h.amount1, shares, supply), valueIn1: shareOf(h.valueIn1, shares, supply) };

/** The next checkpoint's order of events (Access0x1V4Hook._checkpoint): clawback, then the release of what is due. */
export function nextCheckpoint(args: {
  unvested: bigint;
  vestFrom: bigint;
  vestUntil: bigint;
  now: bigint;
  ratio: bigint | null;
  clawBase: bigint;
  clawLevel: bigint;
}): { claw: bigint; claimable: bigint; stillUnvested: bigint } {
  const { unvested, vestFrom, vestUntil, now, ratio, clawBase, clawLevel } = args;
  // No ratio (stale price, nothing held): the checkpoint does not run its clawback or vesting at all.
  if (ratio === null || ratio === 0n) return { claw: 0n, claimable: 0n, stillUnvested: unvested };
  const claw = clawAt(unvested, ratio, clawBase, clawLevel);
  const left = unvested - claw;
  if (left === 0n) return { claw, claimable: 0n, stillUnvested: 0n };
  const claimable = now >= vestUntil ? left : vestUntil > vestFrom ? mulDiv(left, now - vestFrom, vestUntil - vestFrom) : left;
  return { claw, claimable: claimable > left ? left : claimable, stillUnvested: left - (claimable > left ? left : claimable) };
}

/** Everything the screen shows, from one block's reads. */
export function computeEarnings(raw: RawEarnings): Earnings {
  const collected = { amount0: raw.fees0, amount1: raw.fees1, valueIn1: raw.feesValue };
  const [p0, p1] = pendingFees(raw.fee, raw.lower, raw.upper);
  const empty = raw.supply === 0n;
  const price = raw.priceLive && raw.sqrtP > 0n ? raw.sqrtP : null;

  let holdings: Earnings["holdings"] = null;
  let holdingsAfter: Earnings["holdingsAfter"] = null;
  let ratioNow: bigint | null = null;
  let ratioAfter: bigint | null = null;
  if (price !== null) {
    const [r0, r1] = amountsFor(price, sqrtPriceAtTick(raw.lower), sqrtPriceAtTick(raw.upper), raw.fee.liquidity);
    const a0 = r0 + raw.idle0;
    const a1 = r1 + raw.idle1;
    holdings = { amount0: a0, amount1: a1, valueIn1: valueIn1(a0, a1, price) };
    holdingsAfter = { amount0: a0 + p0, amount1: a1 + p1, valueIn1: valueIn1(a0 + p0, a1 + p1, price) };
    const hold = valueIn1(raw.hold0, raw.hold1, price);
    if (hold > 0n) {
      ratioNow = mulDiv(holdings.valueIn1, ONE, hold);
      ratioAfter = mulDiv(holdingsAfter.valueIn1, ONE, hold);
    }
  }

  // What the next checkpoint does, in the hook's order: collect (the pending fees join the pool), clawback, release, fee.
  const step = empty
    ? { claw: 0n, claimable: 0n, stillUnvested: raw.unvested }
    : nextCheckpoint({
        unvested: raw.unvested,
        vestFrom: raw.vestFrom,
        vestUntil: raw.vestUntil,
        now: raw.timestamp,
        ratio: ratioAfter,
        clawBase: raw.clawBase,
        clawLevel: raw.clawLevel,
      });

  let status: Status = "accruing";
  let fee = 0n;
  const supplyAfterClaw = raw.supply - step.claw;
  if (empty) status = "empty";
  else if (price === null) status = "noPrice";
  else if (ratioAfter === null) status = "empty"; // shares exist but the basket they hold is worth nothing: no ratio to compare
  else if (raw.hwm === 0n) status = "noMark";
  else if (ratioAfter <= raw.hwm + RATIO_DEADBAND) status = "belowMark";
  else fee = feeShares(supplyAfterClaw, ratioAfter, raw.hwm, raw.feeBps);

  const feeWorthBase = holdingsAfter;
  const feeSupply = supplyAfterClaw + fee;
  const accruedFee = {
    shares: fee,
    worth0: feeWorthBase ? shareOf(feeWorthBase.amount0, fee, feeSupply) : 0n,
    worth1: feeWorthBase ? shareOf(feeWorthBase.amount1, fee, feeSupply) : 0n,
    valueIn1: feeWorthBase ? shareOf(feeWorthBase.valueIn1, fee, feeSupply) : 0n,
  };

  // Vesting: the rate is what is left of the window from the last checkpoint.
  const window = raw.vestUntil > raw.vestFrom ? raw.vestUntil - raw.vestFrom : 0n;
  const running = raw.unvested > 0n && raw.timestamp < raw.vestUntil && window > 0n;
  const half = (raw.clawBase + raw.clawLevel) / 2n;
  const exposure: Vesting["exposure"] =
    raw.unvested > 0n && raw.clawLevel > 0n
      ? [
          { at: raw.clawLevel, claw: 0n, label: "level" },
          { at: half, claw: clawAt(raw.unvested, half, raw.clawBase, raw.clawLevel), label: "half" },
          { at: raw.clawBase, claw: clawAt(raw.unvested, raw.clawBase, raw.clawBase, raw.clawLevel), label: "base" },
        ]
      : [];
  const vesting: Vesting = {
    unvested: raw.unvested,
    vestFrom: raw.vestFrom,
    vestUntil: raw.vestUntil,
    secondsToFull: raw.unvested > 0n && raw.vestUntil > raw.timestamp ? raw.vestUntil - raw.timestamp : 0n,
    perSecond: running ? raw.unvested / window : null,
    perDay: running ? mulDiv(raw.unvested, 86_400n, window) : null,
    ...step,
    unvestedWorth: worthOf(raw.unvested, raw.supply, holdingsAfter),
    claimableWorth: worthOf(step.claimable, raw.supply, holdingsAfter),
    exposure,
  };

  return {
    block: raw.block,
    status,
    collected,
    pending: { amount0: p0, amount1: p1, valueIn1: price !== null ? valueIn1(p0, p1, price) : null },
    holdings,
    holdingsAfter,
    ratioNow,
    ratioAfter,
    hwm: raw.hwm,
    accruedFee,
    vesting,
    curatorVested: worthOf(raw.curatorShares, raw.supply, holdingsAfter ?? holdings) ?? { shares: raw.curatorShares, amount0: 0n, amount1: 0n, valueIn1: 0n },
    supply: raw.supply,
  };
}

// ── the curator split (src/CuratorSplit.sol) ─────────────────────────────────────────────────────────────────────

/**
 * What a release of `balance` shares pays each recipient (CuratorSplit.preview): recipient i gets floor(balance * bps[i] / 10,000),
 * and the first also takes what the floors leave, so the payouts add up to the balance exactly.
 */
export function splitPayout(balance: bigint, bps: readonly number[]): bigint[] {
  if (bps.length === 0) return [];
  const out = bps.map((b) => (balance * BigInt(b)) / BPS);
  let paid = 0n;
  for (let i = 1; i < out.length; i++) paid += out[i];
  out[0] = balance - paid;
  return out;
}

export type ReleasedLog = { block: bigint; tx: Hex; recipients: readonly Address[]; amounts: readonly bigint[] };
export type ReceivedRow = { account: Address; bps: number | null; received: bigint; nextRelease: bigint };

/**
 * One row per account that is a recipient now or ever received: its basis points in the split now (null for a former
 * recipient), the shares it has received in all the Released logs, and what the next release would pay it.
 */
export function receivedBy(
  split: { recipients: readonly Address[]; bps: readonly number[] },
  logs: readonly ReleasedLog[],
  nextBalance: bigint,
): ReceivedRow[] {
  const next = splitPayout(nextBalance, split.bps);
  const rows = new Map<string, ReceivedRow>();
  split.recipients.forEach((a, i) => rows.set(a.toLowerCase(), { account: a, bps: split.bps[i], received: 0n, nextRelease: next[i] }));
  for (const l of logs) {
    l.recipients.forEach((a, i) => {
      const k = a.toLowerCase();
      const row = rows.get(k) ?? { account: a, bps: null, received: 0n, nextRelease: 0n };
      row.received += l.amounts[i] ?? 0n;
      rows.set(k, row);
    });
  }
  return [...rows.values()];
}

// ── what changed ─────────────────────────────────────────────────────────────────────────────────────────────────

export type Marks = {
  swaps: number;
  collected0: bigint;
  collected1: bigint;
  pending0: bigint;
  pending1: bigint;
  accruedShares: bigint;
  unvested: bigint;
  claimable: bigint;
  curatorShares: bigint;
  splitBalance: bigint | null;
  released: bigint | null;
  ratioAfter: bigint | null;
  hwm: bigint;
};

const labels: Record<keyof Marks, string> = {
  swaps: "swaps in the pool",
  collected0: "fees collected (token0)",
  collected1: "fees collected (token1)",
  pending0: "fees waiting to be collected (token0)",
  pending1: "fees waiting to be collected (token1)",
  accruedShares: "performance fee accrued",
  unvested: "fee shares vesting",
  claimable: "shares claimable at the next checkpoint",
  curatorShares: "shares the curator holds",
  splitBalance: "shares held by the split",
  released: "shares paid out by the split",
  ratioAfter: "value against holding",
  hwm: "high-water mark",
};

/** The names of the numbers that differ between two reads, in the order of `labels`. */
export function changed(prev: Marks | null, next: Marks): string[] {
  if (!prev) return [];
  return (Object.keys(labels) as (keyof Marks)[]).filter((k) => prev[k] !== next[k]).map((k) => labels[k]);
}

export function marksOf(e: Earnings, extra: { swaps: number; splitBalance: bigint | null; released: bigint | null }): Marks {
  return {
    swaps: extra.swaps,
    collected0: e.collected.amount0,
    collected1: e.collected.amount1,
    pending0: e.pending.amount0,
    pending1: e.pending.amount1,
    accruedShares: e.accruedFee.shares,
    unvested: e.vesting.unvested,
    claimable: e.vesting.claimable,
    curatorShares: e.curatorVested.shares,
    splitBalance: extra.splitBalance,
    released: extra.released,
    ratioAfter: e.ratioAfter,
    hwm: e.hwm,
  };
}

// ── time ─────────────────────────────────────────────────────────────────────────────────────────────────────────

/** 9 d 4 h 3 min 2 s, in whole units, leaving out the empty leading ones. */
export function duration(seconds: bigint): string {
  let s = Number(seconds < 0n ? 0n : seconds);
  const d = Math.floor(s / 86_400);
  s -= d * 86_400;
  const h = Math.floor(s / 3600);
  s -= h * 3600;
  const m = Math.floor(s / 60);
  s -= m * 60;
  const parts = [d ? `${d} d` : "", d || h ? `${h} h` : "", d || h || m ? `${m} min` : "", `${s} s`];
  return parts.filter(Boolean).join(" ");
}

// ── the one call that crystallises ───────────────────────────────────────────────────────────────────────────────

/**
 * The public call that crystallises a pool's fee: `checkpoint(key)` on the hook, which anyone may send. Returned as the pieces of a
 * `cast send` (the function signature and the key tuple) so the screen can print it and a test can encode the same call both ways.
 */
export function checkpointCall(hook: Address, key: { currency0: Address; currency1: Address; fee: number; tickSpacing: number; hooks: Address }) {
  return {
    to: hook,
    signature: "checkpoint((address,address,uint24,int24,address))",
    arg: `(${key.currency0},${key.currency1},${key.fee},${key.tickSpacing},${key.hooks})`,
  };
}
