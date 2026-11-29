// THE PATH A VISITOR WALKS (owner, 2026-11-29: "gamify so its easier to click buttons"): five steps, each done, current or next, worked out
// from REAL reads only: a wallet the page can see, that wallet's balances of the pool's two coins, and its shares of the pool. Nothing is
// stored or typed: a page that has not read something counts it as not done. No points, no timers, no invented number: the game is the
// visible path and one obvious next press.

export const STEPS = ["Connect a wallet", "Get the coins", "Put money in", "Hold shares", "Take money out"] as const;
export type StepNo = 1 | 2 | 3 | 4 | 5;
export type StepState = "done" | "current" | "next";

/** What was read: the wallet (null: none the page can see), its two balances and its shares (null: not read yet). */
export type JourneyReads = { account: string | null; bal0: bigint | null; bal1: bigint | null; shares: bigint | null };

/**
 * The current step. No wallet: 1. Shares above zero: 5 (connected, coins got, money put in and shares held are all shown by holding them).
 * Both coins above zero: 3. Otherwise 2 (a balance or the shares not read yet count as not done).
 */
export function currentStep(r: JourneyReads): StepNo {
  if (!r.account) return 1;
  if (r.shares !== null && r.shares > 0n) return 5;
  if (r.bal0 !== null && r.bal1 !== null && r.bal0 > 0n && r.bal1 > 0n) return 3;
  return 2;
}

export function stepStates(current: StepNo): StepState[] {
  return STEPS.map((_, i) => (i + 1 < current ? "done" : i + 1 === current ? "current" : "next"));
}
