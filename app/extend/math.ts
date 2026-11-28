// THE PAGES' OWN ARITHMETIC, each function a copy of one Solidity function, named after it, in exact integers (bigint). The tests compare
// each with a plain reimplementation and with vectors written by `cast` (extend/tests/math.test.ts). Nothing here reads the chain.
//
//   poolIdOf        v4-core PoolIdLibrary.toId: keccak256(abi.encode(key))
//   sqrtAtTick      v4-core TickMath.getSqrtPriceAtTick (the same constants, the same rounding)
//   tickAtSqrt      v4-core TickMath.getTickAtSqrtPrice: the largest tick whose square-root price is at most the given one
//   usable, inside  src/libraries/Compass.sol: the ticks v4 allows, and the bounds a pool's first range must meet at OPEN
//   widthAllowed    Compass.widthAllowed: a width the curator may sign (on the grid, between widthMin and widthMax)
//   moveGap         Curation._moveGap: how far, in ticks, the pool's price may be from Chainlink's when a range is moved
//   bounds          the outermost ticks a range can reach: the centre at most offsetMax from Chainlink's tick, the width at most widthMax
//   amount0Delta    v4-core SqrtPriceMath.getAmount0Delta (unsigned): token0 for a liquidity between two square-root prices
//   amount1Delta    v4-core SqrtPriceMath.getAmount1Delta (unsigned): token1 for the same
//   amountsForLiquidity  v4-core Pool.modifyLiquidity's three branches on the pool's tick: what adding liquidity to a range costs

import { encodeAbiParameters, keccak256, type Hex } from "viem";
import type { PoolKey } from "./deployment";

export const MIN_TICK = -887272;
export const MAX_TICK = 887272;
export const MIN_SQRT_PRICE = 4295128739n;
export const MAX_SQRT_PRICE = 1461446703485210103287273052203988822378723970342n;
const Q32 = 1n << 32n;
const Q96 = 1n << 96n;
const U256_MAX = (1n << 256n) - 1n;

export function poolIdOf(key: PoolKey): Hex {
  return keccak256(
    encodeAbiParameters(
      [{ type: "address" }, { type: "address" }, { type: "uint24" }, { type: "int24" }, { type: "address" }],
      [key.currency0, key.currency1, key.fee, key.tickSpacing, key.hooks],
    ),
  );
}

const STEPS: readonly [number, bigint][] = [
  [0x2, 0xfff97272373d413259a46990580e213an],
  [0x4, 0xfff2e50f5f656932ef12357cf3c7fdccn],
  [0x8, 0xffe5caca7e10e4e61c3624eaa0941cd0n],
  [0x10, 0xffcb9843d60f6159c9db58835c926644n],
  [0x20, 0xff973b41fa98c081472e6896dfb254c0n],
  [0x40, 0xff2ea16466c96a3843ec78b326b52861n],
  [0x80, 0xfe5dee046a99a2a811c461f1969c3053n],
  [0x100, 0xfcbe86c7900a88aedcffc83b479aa3a4n],
  [0x200, 0xf987a7253ac413176f2b074cf7815e54n],
  [0x400, 0xf3392b0822b70005940c7a398e4b70f3n],
  [0x800, 0xe7159475a2c29b7443b29c7fa6e889d9n],
  [0x1000, 0xd097f3bdfd2022b8845ad8f792aa5825n],
  [0x2000, 0xa9f746462d870fdf8a65dc1f90e061e5n],
  [0x4000, 0x70d869a156d2a1b890bb3df62baf32f7n],
  [0x8000, 0x31be135f97d08fd981231505542fcfa6n],
  [0x10000, 0x9aa508b5b7a84e1c677de54f3e99bc9n],
  [0x20000, 0x5d6af8dedb81196699c329225ee604n],
  [0x40000, 0x2216e584f5fa1ea926041bedfe98n],
  [0x80000, 0x48a170391f7dc42444e8fa2n],
];

export function sqrtAtTick(tick: number): bigint {
  if (!Number.isInteger(tick) || tick < MIN_TICK || tick > MAX_TICK) throw new Error(`tick out of range: ${tick}`);
  const abs = Math.abs(tick);
  let price = abs & 0x1 ? 0xfffcb933bd6fad37aa2d162d1a594001n : 1n << 128n;
  for (const [bit, factor] of STEPS) if (abs & bit) price = (price * factor) >> 128n;
  if (tick > 0) price = U256_MAX / price;
  return (price + Q32 - 1n) >> 32n;
}

export function tickAtSqrt(sqrtPriceX96: bigint): number {
  if (sqrtPriceX96 < MIN_SQRT_PRICE || sqrtPriceX96 >= MAX_SQRT_PRICE) throw new Error("square-root price out of range");
  let lo = MIN_TICK;
  let hi = MAX_TICK;
  while (lo < hi) {
    const mid = Math.floor((lo + hi + 1) / 2);
    if (sqrtAtTick(mid) <= sqrtPriceX96) lo = mid;
    else hi = mid - 1;
  }
  return lo;
}

/** Solidity's `a / b` for int: truncates toward zero. */
const sdiv = (a: number, b: number): number => Math.trunc(a / b);

export function usable(spacing: number): { low: number; high: number } {
  return { low: sdiv(MIN_TICK, spacing) * spacing, high: sdiv(MAX_TICK, spacing) * spacing };
}

export type Bounds = { widthMin: number; widthMax: number; offsetMax: number };

/** Compass.inside: on the grid, usable, the width within [widthMin, widthMax], the centre at most offsetMax from Chainlink's tick. */
export function inside(b: Bounds, lower: number, upper: number, refTick: number, spacing: number): boolean {
  const { low, high } = usable(spacing);
  if (lower >= upper || lower < low || upper > high) return false;
  if (lower % spacing !== 0 || upper % spacing !== 0) return false;
  const width = upper - lower;
  if (width < b.widthMin || width > b.widthMax) return false;
  let offset = lower + sdiv(width, 2) - refTick;
  if (offset < 0) offset = -offset;
  return offset <= b.offsetMax;
}

/** Compass.widthAllowed: a width the curator may sign, on the grid and between the pool's narrowest and widest (plan 16, D2). */
export function widthAllowed(b: Pick<Bounds, "widthMin" | "widthMax">, width: number, spacing: number): boolean {
  return Number.isInteger(width) && width >= b.widthMin && width <= b.widthMax && width % spacing === 0;
}

/** v4's flag for a pool whose fee the hook sets (LPFeeLibrary.DYNAMIC_FEE_FLAG). */
export const DYNAMIC_FEE_FLAG = 0x800000;

/** Curation._moveGap: the base fee in pips / 50, rounded down (feeBase for a changing-fee pool, the key's fee for a fixed one). */
export function moveGap(keyFee: number, feeBase: number): number {
  return Math.floor((keyFee === DYNAMIC_FEE_FLAG ? feeBase : keyFee) / 50);
}

/** The outermost ticks any allowed range can touch, and the zone its centre must stay in. */
export function bounds(b: Bounds, refTick: number): { outerLow: number; outerHigh: number; centreLow: number; centreHigh: number } {
  return {
    outerLow: refTick - b.offsetMax - sdiv(b.widthMax, 2),
    outerHigh: refTick + b.offsetMax + sdiv(b.widthMax, 2),
    centreLow: refTick - b.offsetMax,
    centreHigh: refTick + b.offsetMax,
  };
}

/** The distance in ticks, as Swapping._distance. */
export const distance = (a: number, b: number): number => Math.abs(a - b);

/** A human price for a tick: token1 per token0, decimals applied. For reading only; every rule above uses the tick itself. */
export function priceAtTick(tick: number, decimals0: number, decimals1: number): number {
  return Math.pow(1.0001, tick) * Math.pow(10, decimals0 - decimals1);
}

/** a / b rounded up, as v4's UnsafeMath.divRoundingUp (b > 0). */
const divUp = (a: bigint, b: bigint): bigint => a / b + (a % b === 0n ? 0n : 1n);

/** SqrtPriceMath.getAmount0Delta: liquidity x (sqrtB - sqrtA) / sqrtB / sqrtA, scaled by 2^96, in token0's smallest units. */
export function amount0Delta(sqrtA: bigint, sqrtB: bigint, liquidity: bigint, roundUp: boolean): bigint {
  if (sqrtA > sqrtB) [sqrtA, sqrtB] = [sqrtB, sqrtA];
  if (sqrtA <= 0n) throw new Error("square-root price is zero");
  const n1 = liquidity << 96n;
  const n2 = sqrtB - sqrtA;
  return roundUp ? divUp(divUp(n1 * n2, sqrtB), sqrtA) : (n1 * n2) / sqrtB / sqrtA;
}

/** SqrtPriceMath.getAmount1Delta: liquidity x (sqrtB - sqrtA) / 2^96, in token1's smallest units. */
export function amount1Delta(sqrtA: bigint, sqrtB: bigint, liquidity: bigint, roundUp: boolean): bigint {
  if (sqrtA > sqrtB) [sqrtA, sqrtB] = [sqrtB, sqrtA];
  return roundUp ? divUp(liquidity * (sqrtB - sqrtA), Q96) : (liquidity * (sqrtB - sqrtA)) / Q96;
}

/**
 * Pool.modifyLiquidity for an added liquidity: below the range only token0, inside it both (from the pool's price to each edge), above it
 * only token1. The branch is on the pool's TICK, as in v4, not on the square-root price. Adding rounds up: that is what the PoolManager charges.
 */
export function amountsForLiquidity(sqrtPriceX96: bigint, tick: number, lower: number, upper: number, liquidity: bigint, roundUp = true): [bigint, bigint] {
  const a = sqrtAtTick(lower);
  const b = sqrtAtTick(upper);
  if (tick < lower) return [amount0Delta(a, b, liquidity, roundUp), 0n];
  if (tick < upper) return [amount0Delta(sqrtPriceX96, b, liquidity, roundUp), amount1Delta(a, sqrtPriceX96, liquidity, roundUp)];
  return [0n, amount1Delta(a, b, liquidity, roundUp)];
}
