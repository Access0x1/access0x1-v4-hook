// Exact tick math in bigint, ported from v4-core's TickMath.getSqrtPriceAtTick (the constants are copied from
// lib/uniswap-hooks/lib/v4-core/src/libraries/TickMath.sol). The tick at a price is found by binary search over
// that function, so it is the same tick TickMath.getTickAtSqrtPrice returns: the greatest tick whose price is
// at or below the given sqrtPriceX96.

export const MIN_TICK = -887272;
export const MAX_TICK = 887272;

const Q32 = 1n << 32n;
const Q96 = 1n << 96n;
const Q128 = 1n << 128n;
const MAX_U256 = (1n << 256n) - 1n;

const STEPS: [number, bigint][] = [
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

export function sqrtPriceAtTick(tick: number): bigint {
  const abs = Math.abs(tick);
  if (!Number.isInteger(tick) || abs > MAX_TICK) throw new RangeError(`tick ${tick} is outside the usable ticks`);
  let price = abs & 0x1 ? 0xfffcb933bd6fad37aa2d162d1a594001n : Q128;
  for (const [bit, k] of STEPS) if (abs & bit) price = (price * k) >> 128n;
  if (tick > 0) price = MAX_U256 / price;
  return (price + Q32 - 1n) >> 32n;
}

export function tickAtSqrtPrice(sqrtPriceX96: bigint): number {
  let lo = MIN_TICK;
  let hi = MAX_TICK;
  while (lo < hi) {
    const mid = Math.floor((lo + hi + 1) / 2);
    if (sqrtPriceAtTick(mid) <= sqrtPriceX96) lo = mid;
    else hi = mid - 1;
  }
  return lo;
}

/**
 * Dollars per ETH at a sqrtPriceX96 of the ETH/USDC pool (currency0 ETH with 18 decimals, currency1 USDC with
 * 6): raw price = (sqrtP / 2^96)^2 USDC units per wei, times 10^12. Returned with two decimals, rounded down,
 * computed in bigint.
 */
export function usdPerEth(sqrtPriceX96: bigint): string {
  const cents = (sqrtPriceX96 * sqrtPriceX96 * 10n ** 12n * 100n) / (Q96 * Q96);
  const whole = cents / 100n;
  const frac = (cents % 100n).toString().padStart(2, "0");
  return `${whole.toLocaleString("en-US")}.${frac}`;
}

export const usdPerEthAtTick = (tick: number) => usdPerEth(sqrtPriceAtTick(tick));

/** v4's usable ticks for a spacing (CuratorMath.usableTicks): each bound rounded towards zero onto the grid. */
export function usableTicks(spacing: number): [number, number] {
  return [Math.trunc(MIN_TICK / spacing) * spacing, Math.trunc(MAX_TICK / spacing) * spacing];
}

/**
 * CuratorMath.inBounds, the same check the hook makes after a signature passes (Access0x1Compass.allows): the
 * range on the grid, inside the usable ticks, containing the centre (Chainlink's live tick), its full width
 * between 2*wMin and 2*wMax + spacing, its middle no more than oMax + spacing from the centre.
 * Returns null when the range passes, else the reason in plain words.
 */
export function boundsProblem(
  centre: number,
  lower: number,
  upper: number,
  spacing: number,
  wMin: number,
  wMax: number,
  oMax: number,
): string | null {
  if (lower % spacing !== 0 || upper % spacing !== 0) return `Both edges must be multiples of ${spacing}.`;
  const [lo, hi] = usableTicks(spacing);
  if (lower < lo || upper > hi) return "The range goes past the usable ticks.";
  if (lower > centre || upper <= centre) return `The range must contain Chainlink's tick now (${centre}).`;
  const full = upper - lower;
  if (full < 2 * wMin) return `The range is ${full} ticks wide; this pool needs at least ${2 * wMin}.`;
  if (full > 2 * wMax + spacing) return `The range is ${full} ticks wide; this pool allows at most ${2 * wMax + spacing}.`;
  const mid = Math.trunc((lower + upper) / 2);
  const off = Math.abs(mid - centre);
  if (off > oMax + spacing) return `The middle is ${off} ticks from Chainlink's tick; this pool allows ${oMax + spacing}.`;
  return null;
}

/** The farthest an edge may sit from the centre under inBounds: the largest offset plus half the largest width. */
export function reach(spacing: number, wMax: number, oMax: number): number {
  return oMax + spacing + Math.floor((2 * wMax + spacing) / 2);
}
