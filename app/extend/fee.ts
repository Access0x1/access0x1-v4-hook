// THE SWAP FEE, the way the hook works it out (src/libraries/Swapping.sol `_fee` and src/libraries/FeeCurve.sol `lpFee`):
//
//   a pool with no curve (feeCap 0)    the fee in its key, always
//   a changing-fee pool, price stale   feeBase (the hook cannot measure a gap without a live price)
//   a changing-fee pool, price live    min(feeCap, feeBase + gap x gapSlope + move x moveSlope)
//       gap   = |pool tick - Chainlink tick|
//       move  = |Chainlink tick - lastRefTick|, plus moveTicks when the swap is in the block the hook last looked in
//
// The page shows each part (base, gap, move) with its own number, and what the cap took off. Fees are in pips: 1 pip is 0.0001%,
// 10,000 pips is 1%. extend/tests/fee.test.ts checks this against a plain reimplementation.

export const MAX_SWAP_FEE = 10_000;

export type Curve = { feeBase: number; feeCap: number; gapSlope: number; moveSlope: number };
export type FeeInput = Curve & {
  keyFee: number;
  live: boolean;
  poolTick: number;
  refTick: number;
  lastRefTick: number;
  moveTicks: number;
  /** True when the swap lands in the block the hook last looked in (book.lookedBlock). */
  sameBlock: boolean;
};
export type FeeParts = {
  kind: "fixed" | "base only: no live price" | "curve";
  fee: number;
  base: number;
  gapTicks: number;
  gapPart: number;
  moveTicks: number;
  movePart: number;
  /** How much the cap took off (0 when under the cap). */
  capped: number;
  cap: number;
};

const UINT24_MAX = 0xffffff;

export function feeParts(i: FeeInput): FeeParts {
  if (i.feeCap === 0) return { kind: "fixed", fee: i.keyFee, base: i.keyFee, gapTicks: 0, gapPart: 0, moveTicks: 0, movePart: 0, capped: 0, cap: 0 };
  if (!i.live) return { kind: "base only: no live price", fee: i.feeBase, base: i.feeBase, gapTicks: 0, gapPart: 0, moveTicks: 0, movePart: 0, capped: 0, cap: i.feeCap };
  const gapTicks = Math.abs(i.poolTick - i.refTick);
  let moveTicks = (i.sameBlock ? i.moveTicks : 0) + Math.abs(i.refTick - i.lastRefTick);
  if (moveTicks > UINT24_MAX) moveTicks = UINT24_MAX;
  const gapPart = gapTicks * i.gapSlope;
  const movePart = moveTicks * i.moveSlope;
  const sum = i.feeBase + gapPart + movePart;
  const fee = sum > i.feeCap ? i.feeCap : sum;
  return { kind: "curve", fee, base: i.feeBase, gapTicks, gapPart, moveTicks, movePart, capped: sum - fee, cap: i.feeCap };
}

/** Pips as a percent, exact: 3000 pips is "0.3%", 50 is "0.005%". */
export function pipsToPercent(pips: number): string {
  if (!Number.isInteger(pips) || pips < 0) throw new Error("pips are a whole number");
  const whole = Math.floor(pips / 10_000);
  const rest = String(pips % 10_000).padStart(4, "0").replace(/0+$/, "");
  return rest ? `${whole}.${rest}%` : `${whole}%`;
}
