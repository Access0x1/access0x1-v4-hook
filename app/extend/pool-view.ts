// ONE POOL AS THE PAGES SEE IT: every number a Reading (value, unit, call, block), all read at ONE block through the lens. While nothing is
// deployed it is the sample, flagged `sample: true`, and every page that shows it says so. The fee and the range band are worked out from
// these readings by extend/fee.ts and extend/math.ts, never read twice.

import type { Address, Hex } from "viem";
import { fullKey, readable, type MandateRecord, type PoolKey } from "./deployment";
import { bookOf, head, lensClient, listsOf, permissionsOf, positionLiquidityOf, referencePrice, settingsOf, slot0Of, supplyOf, tokenOf, type Book, type Reader, type Reading, type RefPrice, type Settings, type Slot0, type Split } from "./lens";
import { poolIdOf, tickAtSqrt } from "./math";
import type { Permissions } from "./record";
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

/** The price is live when it is not from the future and not older than maxAge (src/libraries/Price.sol `read`). */
export function priceAge(view: PoolView): { age: bigint | null; maxAge: number; live: boolean } {
  const updated = view.ref.value.updatedAt;
  const maxAge = view.settings.value.maxAge;
  if (view.ref.value.sqrtPriceX96 === 0n) return { age: null, maxAge, live: false };
  if (updated > view.now.value) return { age: null, maxAge, live: false };
  const age = view.now.value - updated;
  return { age, maxAge, live: age <= BigInt(maxAge) };
}
