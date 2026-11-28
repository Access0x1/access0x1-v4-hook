// ONE POOL AS THE PAGES SEE IT: every number a Reading (value, unit, call, block), all read at ONE block through the lens. While nothing is
// deployed it is the sample, flagged `sample: true`, and every page that shows it says so. The fee and the range band are worked out from
// these readings by extend/fee.ts and extend/math.ts, never read twice.

import type { Address, Hex } from "viem";
import { fullKey, readable, type MandateRecord, type PoolKey } from "./deployment";
import { bookOf, head, lensClient, listsOf, permissionsOf, positionLiquidityOf, referencePrice, settingsOf, slot0Of, supplyOf, tokenOf, type Book, type Reader, type Reading, type RefPrice, type Settings, type Slot0, type Split } from "./lens";
import { poolIdOf, tickAtSqrt } from "./math";
import type { Permissions } from "./record";
import { restorePlan, type Restore } from "./restore";
import { SAMPLE_BLOCK, SAMPLE_BOOK, SAMPLE_KEY, SAMPLE_LIQUIDITY, SAMPLE_NOW, SAMPLE_POOL_ID, SAMPLE_REF, SAMPLE_SETTINGS, SAMPLE_SLOT0, SAMPLE_SUPPLY, SAMPLE_TOKENS } from "./sample";

export type Token = { symbol: string; decimals: number };
export type PoolView = {
  sample: boolean;
  label: string;
  key: PoolKey;
  poolId: Hex;
  block: bigint;
  now: Reading<bigint>;
  settings: Reading<Settings>;
  book: Reading<Book>;
  slot0: Reading<Slot0>;
  ref: Reading<RefPrice>;
  /** Chainlink's tick, worked out from ref by TickMath.getTickAtSqrtPrice (null when the source gave no price). */
  refTick: number | null;
  supply: Reading<bigint>;
  /** The liquidity of the hook's range, read from the PoolManager's storage (what a join buys a slice of). */
  liquidity: Reading<bigint>;
  token0: Reading<Token>;
  token1: Reading<Token>;
  /** The two lists fixed at OPEN: who shares the curator's fee, and who is paid a part of every swap fee (settings.shareBps). */
  lists: Reading<{ split: Split; share: Split }>;
  /** What the hook's own getHookPermissions() returned (null for the sample: nothing was read). */
  permissions: Reading<Permissions> | null;
};

const sampled = <T>(value: T, unit: string): Reading<T> => ({ value, unit, call: "sample", block: SAMPLE_BLOCK });

export function sampleView(): PoolView {
  const key = { ...SAMPLE_KEY, hooks: "0x00000000000000000000000000000000000028C8" as Address };
  return {
    sample: true,
    label: "Sample pool",
    key,
    poolId: SAMPLE_POOL_ID,
    block: SAMPLE_BLOCK,
    now: sampled(SAMPLE_NOW, "unix seconds"),
    settings: sampled(SAMPLE_SETTINGS, "ticks, pips, seconds, basis points"),
    book: sampled(SAMPLE_BOOK, "ticks, blocks, token units"),
    slot0: sampled(SAMPLE_SLOT0, "Q64.96 square-root price, tick, pips"),
    ref: sampled(SAMPLE_REF, "Q64.96 square-root price, unix seconds"),
    refTick: tickAtSqrt(SAMPLE_REF.sqrtPriceX96),
    supply: sampled(SAMPLE_SUPPLY, "shares"),
    liquidity: sampled(SAMPLE_LIQUIDITY, "liquidity"),
    lists: sampled({ split: { to: [], bps: [] }, share: { to: [], bps: [] } }, "addresses, basis points"),
    token0: sampled(SAMPLE_TOKENS.token0, "symbol, decimals"),
    token1: sampled(SAMPLE_TOKENS.token1, "symbol, decimals"),
    permissions: null,
  };
}

/** Reads one pool of the record at the latest block. Throws when the record cannot be read; the page then says why. */
export async function loadPoolView(rec: MandateRecord, index: number, c: Reader = lensClient()): Promise<PoolView> {
  if (!readable(rec) || !rec.hook || !rec.poolManager) throw new Error("The hook is not deployed in this copy's record.");
  const entry = rec.pools[index];
  if (!entry) throw new Error("The record lists no such pool.");
  const key = fullKey(rec, entry.key);
  const poolId = poolIdOf(key);
  if (poolId.toLowerCase() !== entry.id.toLowerCase()) throw new Error(`The record's pool id ${entry.id} is not the hash of its key (${poolId}).`);
  const h = await head(c);
  const block = h.value.number;
  const [settings, book, slot0, supply, token0, token1, permissions, lists] = await Promise.all([
    settingsOf(rec.hook, poolId, block, c),
    bookOf(rec.hook, poolId, block, c),
    slot0Of(rec.poolManager, poolId, block, c),
    supplyOf(rec.hook, poolId, block, c),
    tokenOf(key.currency0, block, c),
    tokenOf(key.currency1, block, c),
    permissionsOf(rec.hook, block, c),
    listsOf(rec.hook, poolId, block, c),
  ]);
  if (settings.value.curator === "0x0000000000000000000000000000000000000000") throw new Error("This pool was never opened on the hook (no curator in its settings).");
  const [ref, liquidity] = await Promise.all([
    referencePrice(settings.value.source, key, block, c),
    positionLiquidityOf(rec.poolManager, poolId, rec.hook, book.value.lower, book.value.upper, block, c),
  ]);
  const refTick = ref.value.sqrtPriceX96 === 0n ? null : tickAtSqrt(ref.value.sqrtPriceX96);
  return {
    sample: false,
    label: entry.label,
    key,
    poolId,
    block,
    now: { value: h.value.timestamp, unit: "unix seconds", call: h.call, block },
    settings,
    book,
    slot0,
    ref,
    refTick,
    supply,
    liquidity,
    lists,
    token0,
    token1,
    permissions,
  };
}

/** What a join is priced from, taken from one view (shares.ts joinCost). */
export const joinInputs = (view: PoolView) => ({
  sqrtPriceX96: view.slot0.value.sqrtPriceX96,
  tick: view.slot0.value.tick,
  lower: view.book.value.lower,
  upper: view.book.value.upper,
  liquidity: view.liquidity.value,
  supply: view.supply.value,
  idle0: view.book.value.idle0,
  idle1: view.book.value.idle1,
});

/** How far the pool's tick is from Chainlink's, and whether a join is let in: src/libraries/Money.sol `_near` (|spot - ref| <= offsetMax),
 *  the same two ticks from the same block. No reference price is never near. */
export function priceGap(view: PoolView): { gap: number | null; offsetMax: number; near: boolean } {
  const offsetMax = view.settings.value.offsetMax;
  if (view.refTick === null) return { gap: null, offsetMax, near: false };
  const gap = view.slot0.value.tick - view.refTick;
  return { gap, offsetMax, near: Math.abs(gap) <= offsetMax };
}

/** A tick distance as a price difference in per cent, two decimals (each tick is 0.01%, compounded). */
export const ticksAsPercent = (ticks: number): string => ((Math.pow(1.0001, Math.abs(ticks)) - 1) * 100).toFixed(2);

// no thousands separators in a price (the owner's rule, 2026-11-23): 1655.24, never 1,655.24
const human = (n: number): string => n.toLocaleString("en-US", { maximumFractionDigits: n >= 100 ? 2 : 6, useGrouping: false });

/** A human price from a Q64.96 square-root price: token1 per token0, decimals applied. For reading only (a tick is rounded down to a whole
 *  tick, so it would show the pool's 1655.24 as 1655.13). */
export const priceOfSqrt = (sqrtPriceX96: bigint, decimals0: number, decimals1: number): number =>
  Math.pow(Number(sqrtPriceX96) / 2 ** 96, 2) * Math.pow(10, decimals0 - decimals1);

/** Why the hook would refuse a join right now, in words, or null when it would let one in. The two rules the hook checks before it takes
 *  any money (Price.sol `read`, Money.sol `_near`), from the same readings; the page says this before anyone presses, never after. With a
 *  swap router in the record, a pool too far from Chainlink's price does not stop a join: the join puts the price back first, in the same
 *  confirmation (extend/restore.ts), unless that swap is refused (Chainlink's price outside the hook's range). */
export function joinBlocker(view: PoolView, router: Address | null = null): string | null {
  const age = priceAge(view);
  if (!age.live) {
    return age.age === null
      ? "Chainlink's price cannot be read right now, so the hook takes no new money. Leaving is always open."
      : `Chainlink's price is ${age.age} seconds old and this pool takes new money only while it is under ${age.maxAge} seconds old. A join opens again when Chainlink updates. Leaving is always open.`;
  }
  const g = priceGap(view);
  if (g.gap === null || view.refTick === null) return null;
  const r = restorePlan(view, router);
  if (g.near || r.kind === "swap") return null;
  const t0 = view.token0.value;
  const t1 = view.token1.value;
  const pool = human(priceOfSqrt(view.slot0.value.sqrtPriceX96, t0.decimals, t1.decimals));
  const ref = human(priceOfSqrt(view.ref.value.sqrtPriceX96, t0.decimals, t1.decimals));
  if (r.kind === "refused" && r.reason === "outside-range") {
    return (
      `Joining is paused: the pool prices ${t0.symbol} at ${pool} ${t1.symbol} and Chainlink at ${ref} ${t1.symbol}, ${ticksAsPercent(g.gap)}% apart, and Chainlink's price is ` +
      `outside the pool's range, so putting the pool back would sell all of one of its coins. This pool takes new money only within ` +
      `${ticksAsPercent(g.offsetMax)}% of Chainlink's price. It opens again as soon as Chainlink's price comes back inside the range. Leaving is always open.`
    );
  }
  if (r.kind === "refused" && r.reason === "range-moves") {
    return (
      `Joining is paused: the pool prices ${t0.symbol} at ${pool} ${t1.symbol} and Chainlink at ${ref} ${t1.symbol}, ${ticksAsPercent(g.gap)}% apart, and the pool's price is ` +
      `outside the hook's range, so the next swap may first move the range by what the pool holds. This pool takes new money only within ` +
      `${ticksAsPercent(g.offsetMax)}% of Chainlink's price. It opens again as soon as a swap brings the two prices that close. Leaving is always open.`
    );
  }
  return (
    `Joining is paused: the pool prices ${t0.symbol} at ${pool} ${t1.symbol} and Chainlink at ${ref} ${t1.symbol}, ${ticksAsPercent(g.gap)}% apart. ` +
    `This pool takes new money only within ${ticksAsPercent(g.offsetMax)}% of Chainlink's price, so a deposit is never put in at a price that was pushed away. ` +
    `It opens again as soon as the two prices are that close again. Leaving is always open.`
  );
}

/** Why the hook would refuse a join at the chain's head, read again when a person presses: the page's own reading can be minutes old, and
 *  Chainlink moves while the pool stands still. 2026-11-21 on access0x1.com/hook: read at block 68424596 the pool was 22 ticks from Chainlink
 *  (limit 60); Chainlink's ETH price moved before block 68424700 (73 apart), and a join made from the first reading reached MetaMask, which
 *  could not work out its fee. The sample never blocks: nothing is sent from it. */
export async function joinBlockerNow(
  rec: MandateRecord,
  index: number,
  load: (rec: MandateRecord, index: number) => Promise<PoolView> = loadPoolView,
): Promise<{ view: PoolView; blocked: string | null; restore: Restore }> {
  const view = await load(rec, index);
  return { view, blocked: view.sample ? null : joinBlocker(view, rec.swapRouter), restore: restorePlan(view, rec.swapRouter) };
}

/** The price is live when it is not from the future and not older than maxAge (src/libraries/Price.sol `read`). */
export function priceAge(view: PoolView): { age: bigint | null; maxAge: number; live: boolean } {
  const updated = view.ref.value.updatedAt;
  const maxAge = view.settings.value.maxAge;
  if (view.ref.value.sqrtPriceX96 === 0n) return { age: null, maxAge, live: false };
  if (updated > view.now.value) return { age: null, maxAge, live: false };
  const age = view.now.value - updated;
  return { age, maxAge, live: age <= BigInt(maxAge) };
}
