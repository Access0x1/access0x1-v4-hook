// THE SWAP FEE, the way the hook works it out (src/libraries/Swapping.sol `_fee` and src/libraries/FeeCurve.sol `lpFee`):
//
//   a pool with no curve (feeCap 0)    the fee in its key, always
//   a changing-fee pool, price stale   feeBase (the hook cannot measure a gap without a live price)
//   a changing-fee pool, price live    min(feeCap, feeBase + gap x gapSlope + move x moveSlope)
//       gap   = |pool tick - Chainlink tick|, paid by the swaps on the pool's chosen side only (FeeCurve.gap, settings.flow):
//               flow 0 every swap, flow 1 a swap that moves the pool further from Chainlink's price, flow 2 a swap that moves it back
//       move  = |Chainlink tick - lastRefTick| when the pool's last swap (lookedBlock) is at most MOVE_BLOCKS (5) blocks back, else 0,
//               plus moveTicks while it is still owed: from the block it last grew in (moveBlock) for MOVE_BLOCKS blocks (Swapping._curve,
//               fix round D7 and D10), so a dust swap in the block of a move cannot take it from the swaps behind it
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
  /** book.lookedBlock: the block of the pool's last swap (0: never swapped in). */
  lookedBlock: bigint;
  /** book.moveBlock: the last block in which the running move grew. */
  moveBlock: bigint;
  /** The block the swap lands in. */
  block: bigint;
  /** settings.flow; absent is 0 (every swap pays the gap). */
  flow?: number;
  /** The swap's direction: true sells token0 for token1 (the tick goes down). Only matters when flow is not 0. */
  zeroForOne?: boolean;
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
/** Swapping.MOVE_BLOCKS: how many blocks a move of Chainlink's price stays owed. */
export const MOVE_BLOCKS = 5n;

/** Swapping._curve's move term, in ticks, for a swap in block `block`. */
export function moveOf(i: Pick<FeeInput, "refTick" | "lastRefTick" | "moveTicks" | "lookedBlock" | "moveBlock" | "block">): number {
  const owed = i.moveBlock > i.block || i.block - i.moveBlock > MOVE_BLOCKS ? 0 : i.moveTicks; // forgotten after MOVE_BLOCKS
  const since = i.lookedBlock === i.block ? 0n : i.lookedBlock === 0n || i.lookedBlock > i.block ? null : i.block - i.lookedBlock;
  const dist = since !== null && since <= MOVE_BLOCKS ? Math.abs(i.refTick - i.lastRefTick) : 0;
  const move = dist + owed;
  return move > UINT24_MAX ? UINT24_MAX : move;
}
export const FLOW = { BOTH: 0, AWAY: 1, TOWARD: 2 } as const;

/** FeeCurve.gap: the gap this swap pays, in ticks. Above Chainlink's price a swap that raises the tick (oneForZero) moves away; below it, the reverse. */
export function gapOf(flow: number, spot: number, ref: number, zeroForOne: boolean): number {
  if (spot === ref) return 0;
  const d = Math.abs(spot - ref);
  if (flow === FLOW.BOTH) return d;
  const away = spot > ref !== zeroForOne;
  return (flow === FLOW.AWAY) === away ? d : 0;
}

export function feeParts(i: FeeInput): FeeParts {
  if (i.feeCap === 0) return { kind: "fixed", fee: i.keyFee, base: i.keyFee, gapTicks: 0, gapPart: 0, moveTicks: 0, movePart: 0, capped: 0, cap: 0 };
  if (!i.live) return { kind: "base only: no live price", fee: i.feeBase, base: i.feeBase, gapTicks: 0, gapPart: 0, moveTicks: 0, movePart: 0, capped: 0, cap: i.feeCap };
  const gapTicks = gapOf(i.flow ?? FLOW.BOTH, i.poolTick, i.refTick, i.zeroForOne ?? true);
  const moveTicks = moveOf(i);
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
