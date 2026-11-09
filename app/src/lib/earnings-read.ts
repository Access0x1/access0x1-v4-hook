// Reads for the Earnings screen. Every call here is a READ through the client it is given: the page passes chain.ts's `client`
// (Anon-RPC, fail closed); only the fork test passes a plain local one. Nothing in this file signs or sends.
//
// One snapshot = one block. The lens, the hook's balances and the PoolManager's fee words are read pinned to that block, the
// event logs are read up to it, so every number on the screen agrees with every other and the screen can name the block.

import { getAbiItem, type Abi, type Address, type Hex, type PublicClient } from "viem";
import splitAbiJson from "@/abi/CuratorSplit.json";
import { hookAbi, poolOpenedEvent, readPool, scan, type PoolRead } from "./chain";
import {
  computeEarnings,
  decodeFeeWords,
  feeSlots,
  type Earnings,
  type RawEarnings,
  type ReleasedLog,
} from "./earnings";
import { deployBlock, kit, LOG_RANGE } from "./kit";

export const splitAbi = splitAbiJson as Abi;

/** The two PoolManager items the screen uses: extsload of a list of slots, and the Swap event. */
export const poolManagerAbi = [
  {
    type: "function",
    name: "extsload",
    stateMutability: "view",
    inputs: [{ name: "slots", type: "bytes32[]" }],
    outputs: [{ name: "values", type: "bytes32[]" }],
  },
  {
    type: "event",
    name: "Swap",
    inputs: [
      { name: "id", type: "bytes32", indexed: true },
      { name: "sender", type: "address", indexed: true },
      { name: "amount0", type: "int128", indexed: false },
      { name: "amount1", type: "int128", indexed: false },
      { name: "sqrtPriceX96", type: "uint160", indexed: false },
      { name: "liquidity", type: "uint128", indexed: false },
      { name: "tick", type: "int24", indexed: false },
      { name: "fee", type: "uint24", indexed: false },
    ],
  },
] as const satisfies Abi;

/** Without a split, the feed looks back this many blocks (one request per 1,000). With a split it reads from the pool's opening, for the payout totals. */
export const FEED_BLOCKS = 20_000n;

export type ActivityKind =
  | "swap"
  | "collected"
  | "fee"
  | "vested"
  | "clawback"
  | "deposit"
  | "withdraw"
  | "migratedIn"
  | "migratedOut"
  | "moved"
  | "released";

export type Activity = {
  kind: ActivityKind;
  block: bigint;
  index: number;
  tx: Hex;
  /** shares (fee, vested, clawback, deposit, withdraw, migrate), or the ratio for a fee/clawback in `ratio`. */
  shares?: bigint;
  ratio?: bigint;
  amount0?: bigint;
  amount1?: bigint;
  who?: Address;
  /** Swap: the fee tier in hundredths of a basis point. */
  feeTier?: number;
};

export type ScanCache = {
  /** First block read; undefined until the first snapshot decides it. */
  from?: bigint;
  /** Last block read, contiguous from `from`. */
  to: bigint;
  items: Map<string, Activity>;
  releases: Map<string, ReleasedLog>;
  /** The block the pool opened in, found once when a split needs the whole history. */
  opened?: bigint;
};

export const newCache = (): ScanCache => ({ to: -1n, items: new Map(), releases: new Map() });

export type SplitInfo = {
  address: Address;
  recipients: Address[];
  bps: number[];
  version: bigint;
  /** The split's own balance of the pool's shares: vested to it, not yet paid out. */
  balance: bigint;
  /** What CuratorSplit.preview says the next release pays, on chain. */
  preview: { recipients: Address[]; amounts: bigint[] };
};

export type EarningsSnapshot = {
  hook: Address;
  id: Hex;
  block: bigint;
  open: boolean;
  pool: PoolRead;
  raw: RawEarnings | null;
  earnings: Earnings | null;
  curator: Address;
  curatorIsContract: boolean;
  split: SplitInfo | null;
  activity: Activity[];
  releases: ReleasedLog[];
  swaps: number;
  /** The first block the events were read from. */
  scannedFrom: bigint;
  /** Milliseconds this snapshot took to read. */
  tookMs: number;
};

const eventItem = (name: string) => getAbiItem({ abi: hookAbi, name } as never) as never;
const HOOK_EVENTS = ["Deposited", "Withdrawn", "Moved", "FeesCollected", "PerformanceFee", "Clawback", "Vested", "Migrated"].map(eventItem);
const swapEvent = getAbiItem({ abi: poolManagerAbi, name: "Swap" }) as never;
const releasedEvent = getAbiItem({ abi: splitAbi, name: "Released" }) as never;

type RawLog = { eventName?: string; args?: Record<string, unknown>; blockNumber: bigint; transactionHash: Hex; logIndex: number };

function activityOf(l: RawLog, id: Hex): Activity | null {
  const a = (l.args ?? {}) as Record<string, bigint | number | string | Address>;
  const base = { block: l.blockNumber, index: l.logIndex, tx: l.transactionHash };
  const mine = (k: string) => String(a[k]).toLowerCase() === id.toLowerCase();
  switch (l.eventName) {
    case "Swap":
      return { ...base, kind: "swap", amount0: a.amount0 as bigint, amount1: a.amount1 as bigint, who: a.sender as Address, feeTier: Number(a.fee) };
    case "FeesCollected":
      return mine("id") ? { ...base, kind: "collected", amount0: a.amount0 as bigint, amount1: a.amount1 as bigint } : null;
    case "PerformanceFee":
      return mine("id") ? { ...base, kind: "fee", shares: a.shares as bigint, ratio: a.ratio as bigint } : null;
    case "Clawback":
      return mine("id") ? { ...base, kind: "clawback", shares: a.shares as bigint, ratio: a.ratio as bigint } : null;
    case "Vested":
      return mine("id") ? { ...base, kind: "vested", shares: a.shares as bigint, who: a.curator as Address } : null;
    case "Deposited":
      return mine("id") ? { ...base, kind: "deposit", shares: a.shares as bigint, amount0: a.amount0 as bigint, amount1: a.amount1 as bigint, who: a.owner as Address } : null;
    case "Withdrawn":
      return mine("id") ? { ...base, kind: "withdraw", shares: a.shares as bigint, amount0: a.amount0 as bigint, amount1: a.amount1 as bigint, who: a.owner as Address } : null;
    case "Moved":
      return mine("id") ? { ...base, kind: "moved" } : null;
    case "Migrated":
      if (mine("to")) return { ...base, kind: "migratedIn", shares: a.sharesOut as bigint, who: a.owner as Address };
      if (mine("from")) return { ...base, kind: "migratedOut", shares: a.sharesIn as bigint, who: a.owner as Address };
      return null;
    default:
      return null;
  }
}

const key = (l: RawLog) => `${l.transactionHash}-${l.logIndex}`;

/** Reads the events from `cache.to + 1` to `upTo`, 1,000 blocks per request, four windows at a time, and keeps them contiguous. */
async function advance(c: PublicClient, cache: ScanCache, upTo: bigint, src: { hook: Address; id: Hex; split: Address | null }): Promise<void> {
  const start = cache.to + 1n;
  if (upTo < start) return;
  const windows: [bigint, bigint][] = [];
  for (let s = start; s <= upTo; s += LOG_RANGE) windows.push([s, s + LOG_RANGE - 1n > upTo ? upTo : s + LOG_RANGE - 1n]);
  for (let i = 0; i < windows.length; i += 4) {
    const batch = windows.slice(i, i + 4);
    const got = await Promise.all(
      batch.map(async ([fromBlock, toBlock]) => {
        const [hookLogs, swapLogs, releasedLogs] = await Promise.all([
          c.getLogs({ address: src.hook, events: HOOK_EVENTS, fromBlock, toBlock } as never),
          c.getLogs({ address: kit.poolManager, event: swapEvent, args: { id: src.id }, fromBlock, toBlock } as never),
          src.split ? c.getLogs({ address: src.split, event: releasedEvent, args: { id: src.id }, fromBlock, toBlock } as never) : Promise.resolve([]),
        ]);
        return { hookLogs: hookLogs as unknown as RawLog[], swapLogs: swapLogs as unknown as RawLog[], releasedLogs: releasedLogs as unknown as RawLog[] };
      }),
    );
    for (const g of got) {
      for (const l of [...g.hookLogs, ...g.swapLogs]) {
        const act = activityOf(l, src.id);
        if (act) cache.items.set(key(l), act);
      }
      for (const l of g.releasedLogs) {
        const a = l.args as { recipients: Address[]; amounts: bigint[] };
        cache.releases.set(key(l), { block: l.blockNumber, tx: l.transactionHash, recipients: a.recipients, amounts: a.amounts });
      }
    }
    cache.to = batch[batch.length - 1][1];
  }
}

const deployOf = (hook: Address) => (hook.toLowerCase() === kit.cowHook.toLowerCase() ? deployBlock.cowHook : deployBlock.hook);

/** The block the pool opened in: the one PoolOpened log with its id. Needed once, and only when a split's payouts are read from the start. */
async function openedBlock(c: PublicClient, hook: Address, id: Hex, to: bigint): Promise<bigint> {
  const logs = await scan(hook, poolOpenedEvent, deployOf(hook), to, { id }, c);
  if (logs.length === 0) throw new Error("no PoolOpened log for this pool");
  return logs[0].blockNumber as bigint;
}

async function readSplit(c: PublicClient, curator: Address, hook: Address, id: Hex, block: bigint): Promise<SplitInfo | null> {
  const sid = BigInt(id);
  try {
    const read = <T,>(functionName: string, args: unknown[] = []) =>
      c.readContract({ address: curator, abi: splitAbi, functionName, args, blockNumber: block } as never) as Promise<T>;
    const [owned, parts, version, pre] = await Promise.all([
      read<Address>("hook"),
      read<readonly [Address[], number[]]>("split"),
      read<bigint>("version"),
      read<readonly [Address[], bigint[]]>("preview", [id]),
    ]);
    if (owned.toLowerCase() !== hook.toLowerCase()) return null;
    const balance = (await c.readContract({ address: hook, abi: hookAbi, functionName: "balanceOf", args: [curator, sid], blockNumber: block } as never)) as bigint;
    return {
      address: curator,
      recipients: [...parts[0]],
      bps: parts[1].map(Number),
      version,
      balance,
      preview: { recipients: [...pre[0]], amounts: [...pre[1]] },
    };
  } catch {
    return null; // not a split: an account, a Safe, or some other contract
  }
}

/**
 * One pool's earnings at one block. `splitAt` names a split to read even when the pool's curator is not it (used by the fork test, which
 * cannot open a new pool); the page never passes it.
 */
export async function readEarnings(
  c: PublicClient,
  hook: Address,
  id: Hex,
  cache: ScanCache,
  opts: { at?: bigint; splitAt?: Address } = {},
): Promise<EarningsSnapshot> {
  const t0 = Date.now();
  const block = opts.at ?? (await c.getBlockNumber());
  const sid = BigInt(id);
  const [pool, header] = await Promise.all([readPool(hook, id, block, c), c.getBlock({ blockNumber: block })]);
  const empty: EarningsSnapshot = {
    hook, id, block, open: pool.open, pool, raw: null, earnings: null, curator: pool.rules.curator, curatorIsContract: false, split: null,
    activity: [], releases: [], swaps: 0, scannedFrom: cache.from ?? block, tookMs: Date.now() - t0,
  };
  if (!pool.open) return empty;

  const curator = pool.rules.curator;
  const { lower, upper } = pool.state;
  const [words, supply, curatorShares, code] = await Promise.all([
    c.readContract({ address: kit.poolManager, abi: poolManagerAbi, functionName: "extsload", args: [feeSlots(id, hook, lower, upper)], blockNumber: block }),
    c.readContract({ address: hook, abi: hookAbi, functionName: "totalSupply", args: [sid], blockNumber: block } as never) as Promise<bigint>,
    c.readContract({ address: hook, abi: hookAbi, functionName: "balanceOf", args: [curator, sid], blockNumber: block } as never) as Promise<bigint>,
    c.getCode({ address: curator, blockNumber: block }),
  ]);
  const curatorIsContract = !!code && code !== "0x";
  const splitAddress = opts.splitAt ?? (curatorIsContract ? curator : null);
  const split = splitAddress ? await readSplit(c, splitAddress, hook, id, block) : null;

  // Events: from the pool's opening when a split needs its payout totals, otherwise the last FEED_BLOCKS blocks.
  if (cache.from === undefined) {
    cache.opened = split ? await openedBlock(c, hook, id, block) : undefined;
    const floor = deployOf(hook);
    const look = block > FEED_BLOCKS ? block - FEED_BLOCKS : 0n;
    cache.from = cache.opened ?? (look > floor ? look : floor);
    cache.to = cache.from - 1n;
  }
  await advance(c, cache, block, { hook, id, split: split ? split.address : null });

  const fee = decodeFeeWords(words as readonly Hex[]);
  const raw: RawEarnings = {
    block,
    timestamp: header.timestamp,
    feeBps: pool.rules.feeBps,
    vestPeriod: pool.rules.vestPeriod,
    lower,
    upper,
    idle0: pool.state.idle0,
    idle1: pool.state.idle1,
    hold0: pool.state.hold0,
    hold1: pool.state.hold1,
    hwm: pool.state.hwm,
    unvested: pool.state.unvested,
    clawBase: pool.state.clawBase,
    clawLevel: pool.state.clawLevel,
    vestFrom: pool.state.vestFrom,
    vestUntil: pool.state.vestUntil,
    fees0: pool.state.fees0,
    fees1: pool.state.fees1,
    feesValue: pool.state.feesValue,
    priceLive: pool.price.live,
    sqrtP: pool.price.sqrtP,
    supply,
    curatorShares,
    fee,
  };
  const activity = [...cache.items.values()].filter((a) => a.block <= block).sort((x, y) => (x.block === y.block ? y.index - x.index : x.block > y.block ? -1 : 1));
  const releases = [...cache.releases.values()].filter((r) => r.block <= block).sort((x, y) => (x.block > y.block ? -1 : x.block < y.block ? 1 : 0));
  return {
    hook, id, block, open: true, pool, raw, earnings: computeEarnings(raw), curator, curatorIsContract, split,
    activity, releases, swaps: activity.filter((a) => a.kind === "swap").length, scannedFrom: cache.from, tookMs: Date.now() - t0,
  };
}
