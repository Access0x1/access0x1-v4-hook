// A stand-in client for the Earnings reader's and the Earnings screen's tests: it serves the live Unichain Sepolia pool as it was at block
// 67,391,224 (cast call, 2026-11-09), with switches for the cases the live pool is not in, and records every call. Only tests import this file;
// the app never does.
import type { Address, PublicClient } from "viem";
import { kit } from "./kit";

export const BLOCK = 67_391_224n;
export const CURATOR = "0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73" as Address;
export const SPLIT = "0x5911700000000000000000000000000000000001" as Address;
export const R1 = "0x00000000000000000000000000000000000000a1" as Address;
export const R2 = "0x00000000000000000000000000000000000000b2" as Address;
const ZERO = "0x0000000000000000000000000000000000000000";

/** PoolManager.extsload of the ten fee words of the live pool at that block (nothing waiting: the range is entered and its growth is the position's last). */
export const WORDS = [
  "0x0000000001f4000000fcf5ef0000000000000000000319c261a6666e750ff6e2",
  "0x000000000000000000000000000000000756a03e729de005ae7836c3d7fd0b85",
  "0x00000000000000000000000000000000000000002ec0c7ff88ff339d5bbe5751",
  "0x000000000000000000000000000000000756a03e729de005ae7836c3d7fd0b85",
  "0x00000000000000000000000000000000000000002ec0c7ff88ff339d5bbe5751",
  "0x0000000000000000000000000000000000000000000000000000000000000000",
  "0x0000000000000000000000000000000000000000000000000000000000000000",
  "0x00000000000000000000000000000000000000000000000000000120e7eab65d",
  "0x0000000000000000000000000000000000000000000000000000000000000000",
  "0x0000000000000000000000000000000000000000000000000000000000000000",
] as const;

const STATE = {
  lower: -199770,
  upper: -198570,
  lastObserved: 67115385n,
  lastMoved: 67115421n,
  moves: 1,
  intentMoves: 1,
  idle0: 12723829101197n,
  idle1: 1n,
  hold0: 781684259207748n,
  hold1: 1748550n,
  hwm: 1000037411095102716n,
  unvested: 0n,
  clawBase: 0n,
  clawLevel: 0n,
  vestFrom: 0n,
  vestUntil: 0n,
  fees0: 35568341487n,
  fees1: 52n,
  feesValue: 131n,
};

export type Call = { kind: string; address?: Address; name?: string; block?: bigint };
export type FakeOptions = {
  /** The curator is a CuratorSplit at SPLIT with recipients R1 (60%) and R2 (40%). */
  split?: boolean;
  /** Chainlink's answer is stale for this pool. */
  stale?: boolean;
  /** Nobody opened the pool. */
  unopened?: boolean;
  /** Shares in the pool (the live pool has 1,240,804,122,922). */
  supply?: bigint;
  /** Overrides of lens.state fields. */
  state?: Partial<typeof STATE>;
  /** Overrides of the ten fee words. */
  words?: readonly string[];
  /** The block timestamp. */
  timestamp?: bigint;
  /** The curator's own balance of shares. */
  curatorShares?: bigint;
};

export function fakeClient(opts: FakeOptions = {}) {
  const curator = opts.split ? SPLIT : CURATOR;
  const calls: Call[] = [];
  const windows: [bigint, bigint, string][] = [];
  const client = {
    getBlockNumber: async () => {
      calls.push({ kind: "getBlockNumber" });
      return BLOCK;
    },
    getBlock: async ({ blockNumber }: { blockNumber: bigint }) => {
      calls.push({ kind: "getBlock", block: blockNumber });
      return { timestamp: opts.timestamp ?? 1_800_000_000n };
    },
    getCode: async ({ address, blockNumber }: { address: Address; blockNumber: bigint }) => {
      calls.push({ kind: "getCode", address, block: blockNumber });
      return opts.split && address === SPLIT ? "0x6001" : "0x";
    },
    getLogs: async (a: { address: Address; fromBlock: bigint; toBlock: bigint; event?: { name?: string } }) => {
      calls.push({ kind: "getLogs", address: a.address, name: a.event?.name, block: a.toBlock });
      windows.push([a.fromBlock, a.toBlock, a.address]);
      if (opts.split && a.address === SPLIT) {
        return [{ eventName: "Released", args: { recipients: [R1, R2], amounts: [60n, 40n] }, blockNumber: a.fromBlock, transactionHash: "0x77", logIndex: 0 }];
      }
      if (a.event?.name === "PoolOpened") return [{ blockNumber: BLOCK - 3000n }];
      return [];
    },
    readContract: async ({ address, functionName, args, blockNumber }: { address: Address; functionName: string; args?: unknown[]; blockNumber: bigint }) => {
      calls.push({ kind: "readContract", address, name: functionName, block: blockNumber });
      if (address === kit.lens) {
        switch (functionName) {
          case "rules":
            return { curator: opts.unopened ? ZERO : curator, credential: ZERO, credentialId: "0x" + "00".repeat(32), minMove: 60, feeBps: 1000, vestPeriod: 604800, capStart: 1n, capMax: 2n, plugin: ZERO };
          case "state":
            return { ...STATE, ...opts.state };
          case "bounds":
            return { strategy: kit.strategy, registry: kit.registry, wMin: 600, wMax: 6000, oMax: 300, maxAge: 90000 };
          case "price":
            return opts.stale ? [false, 0n, 0] : [true, 3652202898513184306495488n, -199706];
          case "priceTick":
            return -199166;
          case "nonce":
            return 1n;
          case "closeOnly":
            return false;
          case "liquidity":
            return 1240841500253n;
          case "holdings":
            return [806889025051655n, 1692208n];
          case "ratio":
            if (opts.stale) throw new Error("reverted: NoPrice");
            return 987838738713108909n;
          case "valueAndCap":
            if (opts.stale) throw new Error("reverted: NoPrice");
            return [3368132n, 85070591730234615865843651857942054173n];
        }
      }
      if (address === kit.poolManager && functionName === "extsload") return opts.words ?? WORDS;
      if (address === kit.hook && functionName === "totalSupply") return opts.supply ?? 1240804122922n;
      if (address === kit.hook && functionName === "balanceOf") return (args as Address[])[0] === CURATOR ? (opts.curatorShares ?? 1240804121922n) : (opts.curatorShares ?? 700n);
      if (address === SPLIT) {
        switch (functionName) {
          case "hook":
            return kit.hook;
          case "split":
            return [[R1, R2], [6000, 4000]];
          case "version":
            return 2n;
          case "preview":
            return [[R1, R2], [420n, 280n]];
        }
      }
      throw new Error(`unexpected read ${address} ${functionName}`);
    },
  };
  return { client: client as unknown as PublicClient, calls, windows };
}
