// PUTTING THE PRICE BACK BEFORE A JOIN (owner, 2026-11-21: "make it so nothing fails"). The hook lets new money in only while the pool's
// tick is within offsetMax ticks of Chainlink's (src/libraries/Money.sol `_near`), so nobody joins at a price that was pushed away. On a test
// network nobody trades the pool back while Chainlink moves, so that day joins stayed paused until script/nudge.sh was run by hand. Now a
// join puts the price back itself: when the pool is more than HALF the limit from Chainlink's price, the page sends, in front of the
// approvals and the join, one exact-input swap through v4-core's PoolSwapTest router (the record's swapRouter) whose price limit IS
// Chainlink's price, so the swap stops there and takes only what it needs (the router sends unused ETH back in the same call). Half the
// limit, not the limit: a Chainlink update while the person confirms still leaves the pool inside it.
//
// The swap moves the price TOWARD Chainlink's, which is what the hook's rule asks for; `_near` holds after it. On this pool (flow 1) only a
// swap that moves the price away pays the gap part of the fee, so this one pays at most the fee cap of what it puts in, and the person gets
// the other coin for it. The amounts are nudge.sh's plan in the same integers (v4 SqrtPriceMath, rounded up), with twice the room: waiting
// swaps the other way may fill part of it first without moving the price (Swapping.sol beforeSwap, Waits.matchSwap).
//
// It refuses, as nudge.sh does, when Chainlink's price is outside the hook's range: that swap would sell all of the range's coin on one side
// and leave the pool holding one coin with no liquidity for good (measured on a fork of block 68,416,330). Such a pool waits for Chainlink.
// The join is then priced as the pool will stand after the swap (restoredInputs). extend/tests/restore.test.ts holds the rules.

import type { Address } from "viem";
import { amount0Delta, amount1Delta, sqrtAtTick, tickAtSqrt } from "./math";
import type { PoolView } from "./pool-view";
import type { JoinInputs } from "./shares";

export type RestoreSwap = {
  /** true: the pool prices token0 (ETH) above Chainlink, so token0 goes in and the price comes down to Chainlink's; false: token1 goes in. */
  zeroForOne: boolean;
  /** What the range needs to reach Chainlink's price, before the fee, rounded up (v4 SqrtPriceMath, the pool's own liquidity). */
  need: bigint;
  /** The most the swap may take (its amountSpecified is minus this): twice the need grossed up by the fee cap, plus 100 units. */
  maxIn: bigint;
  /** The most fee it can pay, in the coin that goes in: maxIn x the fee cap, rounded up. It becomes the pool's idle (Range.collect). */
  feeMost: bigint;
  /** The price limit: Chainlink's own square-root price from the same reading. */
  limit: bigint;
  /** Pool tick minus Chainlink's tick, when read. */
  gap: number;
};
export type Restore = { kind: "none" } | { kind: "swap"; swap: RestoreSwap } | { kind: "refused"; reason: "cannot-swap" | "outside-range" | "range-moves" };

const NONE: Restore = { kind: "none" };
const MILLION = 1_000_000n;
const ROOM = 100n;
const DYNAMIC_FEE_FLAG = 0x800000;
const divUp = (a: bigint, b: bigint): bigint => a / b + (a % b === 0n ? 0n : 1n);

/** From how many ticks of Chainlink's price a join puts the price back first: half the pool's limit, rounded down. */
export const restoreFrom = (offsetMax: number): number => Math.floor(offsetMax / 2);

/** The most a swap in this pool pays, in pips: the curve's cap, or the fixed fee in its key; null when it cannot be known from the reading
 *  (a changing-fee key with no curve). */
export function feeCeiling(view: PoolView): number | null {
  const s = view.settings.value;
  if (s.feeCap > 0) return s.feeCap;
  return view.key.fee < DYNAMIC_FEE_FLAG ? view.key.fee : null;
}

/** Whether a join needs the price put back first, and the swap that does it, from one reading. */
export function restorePlan(view: PoolView, router: Address | null): Restore {
  if (view.sample || view.refTick === null) return NONE;
  const ref = view.ref.value;
  const s = view.settings.value;
  // no live price: a swap cannot open joins, and joinBlocker says why
  if (ref.sqrtPriceX96 === 0n || ref.updatedAt > view.now.value || view.now.value - ref.updatedAt > BigInt(s.maxAge)) return NONE;
  const gap = view.slot0.value.tick - view.refTick;
  if (Math.abs(gap) <= restoreFrom(s.offsetMax)) return NONE;
  const far = Math.abs(gap) > s.offsetMax;
  const fee = feeCeiling(view);
  if (!router || fee === null || fee >= 1_000_000) return far ? { kind: "refused", reason: "cannot-swap" } : NONE;
  const { lower, upper } = view.book.value;
  // The first swap of a block asks the rule (Swapping.sol `_rule`, Curation.sol `recentre` and `_due`). While the pool's tick is inside
  // the hook's range the rule is never due, so the swap meets the range the join is priced on. With the tick outside it the rule may move
  // the range in that swap (a pool holding one coin is placed on that coin's side of both prices with no price check; one holding both is
  // placed by its holdings, after a floating price is set to Chainlink's): the join would meet another range. A near pool lets the join in
  // anyway, so it is sent as it is; a far one is refused here and waits for a swap to bring the price back.
  const tick = view.slot0.value.tick;
  if (tick < lower || tick >= upper) {
    // Both prices below the range and the pool's under Chainlink's (2026-12-06 on 1301: pool -204332, Chainlink -204265, range
    // [-203300, -201300]): USDC goes in and the price rises to Chainlink's through no liquidity, so the swap costs nothing but the fee on
    // ROOM, and joins come back without anyone trading. Proven on a fork of the live pool in that state, pushed 80 and 45 ticks under
    // Chainlink's (extend/tests/restore.fork.test.ts): every call through in one block, the shares exactly as quoted; without this branch
    // both cases fail at that block. The other way (the pool's price above Chainlink's, ETH in) is not proven, so it stays refused.
    const risesBelow = tick < lower && view.refTick < lower && tick < view.refTick;
    if (!risesBelow) return far ? { kind: "refused", reason: "range-moves" } : NONE;
  }
  const sl = sqrtAtTick(lower);
  const su = sqrtAtTick(upper);
  const sqrt = view.slot0.value.sqrtPriceX96;
  const target = ref.sqrtPriceX96;
  // Chainlink above the range with the pool inside it is still refused: that way has not been proven on a copy of a network. Chainlink
  // BELOW the range is allowed (owner, 2026-12-04; test/fork/Restore.fork.t.sol on Ethereum and Base): the swap takes the range to its lower
  // end and the price on to Chainlink's, the join then goes in with ETH alone and the exit pays out, and the next block's swaps move the
  // range beside the price, where buying trades in it again.
  if (target > su) return far ? { kind: "refused", reason: "outside-range" } : NONE;
  const liquidity = view.liquidity.value;
  let zeroForOne: boolean;
  let need: bigint;
  if (sqrt < target) {
    // the pool's token0 is cheap: token1 goes in and the price rises to Chainlink's
    zeroForOne = false;
    const from = sqrt > sl ? sqrt : sl;
    need = target > from ? amount1Delta(from, target, liquidity, true) : 0n;
  } else {
    // the pool's token0 is dear: token0 goes in and the price falls to Chainlink's
    zeroForOne = true;
    const from = sqrt < su ? sqrt : su;
    const to = target > sl ? target : sl;
    need = from > to ? amount0Delta(to, from, liquidity, true) : 0n;
  }
  const maxIn = divUp(need * 2n * MILLION, MILLION - BigInt(fee)) + ROOM;
  const feeMost = divUp(maxIn * BigInt(fee), MILLION);
  return { kind: "swap", swap: { zeroForOne, need, maxIn, feeMost, limit: target, gap } };
}

/** The readings a join is priced from, as the pool stands after the swap: at Chainlink's price, the range and its liquidity unchanged (a
 *  swap moves no liquidity, and the rule is never due while the pool's tick is inside the range), the most fee the swap can pay added to idle. */
export function restoredInputs(view: PoolView, swap: RestoreSwap): JoinInputs {
  const b = view.book.value;
  return {
    sqrtPriceX96: swap.limit,
    tick: tickAtSqrt(swap.limit),
    lower: b.lower,
    upper: b.upper,
    liquidity: view.liquidity.value,
    supply: view.supply.value,
    idle0: b.idle0 + (swap.zeroForOne ? swap.feeMost : 0n),
    idle1: b.idle1 + (swap.zeroForOne ? 0n : swap.feeMost),
  };
}
