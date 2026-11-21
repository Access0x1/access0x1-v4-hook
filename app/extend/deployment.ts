// THE MANDATE RECORD these pages read: deployment.json, key "mandate": the hook, its price source and its pools on Unichain Sepolia, each
// address read back from the chain before it was written there. A copy whose record says deployed false shows the not-deployed state and
// sample numbers marked Sample. A page claims a live number only after a read of the chain ran (extend/lens.ts), never because the record says deployed.

import { getAddress, isAddress, type Address, type Hex } from "viem";
import raw from "../deployment.json";

/** The network these pages use, written once: the wallet is asked to add it if it does not know it, and the reads use both
 *  addresses in turn (each was checked to answer eth_chainId 0x515 on 2026-11-20). Public values, no key. */
export const NETWORK = {
  chainId: 1301,
  chainName: "Unichain Sepolia",
  rpcUrls: ["https://sepolia.unichain.org", "https://unichain-sepolia-rpc.publicnode.com"],
  explorer: "https://sepolia.uniscan.xyz",
  nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
} as const;

export type PoolKey = { currency0: Address; currency1: Address; fee: number; tickSpacing: number; hooks: Address };
/** One pool of the record. `note` is shown with it wherever it can be picked (for a pool of demo coins, who holds them). */
export type PoolEntry = { id: Hex; label: string; note: string | null; key: Omit<PoolKey, "hooks"> };
export type MandateRecord = {
  chainId: number;
  chainName: string;
  deployed: boolean;
  poolManager: Address | null;
  hook: Address | null;
  lens: Address | null;
  priceSource: Address | null;
  /** v4-core's PoolSwapTest router (not ours): the one swap the money page may send, to put the pool's price back at Chainlink's before a
   *  join (extend/restore.ts). Null: the page never swaps, and a pool too far from Chainlink's price waits for it. */
  swapRouter: Address | null;
  mask: string;
  pools: PoolEntry[];
};

const addressOrNull = (value: unknown, name: string): Address | null => {
  if (value === null || value === undefined) return null;
  if (typeof value !== "string" || !isAddress(value)) throw new Error(`deployment.json mandate.${name} is not an address`);
  return getAddress(value);
};

/** Reads and checks the record. A wrong shape is an error, never a guess. */
export function parseRecord(value: unknown): MandateRecord {
  const m = (value as { mandate?: Record<string, unknown> })?.mandate;
  if (!m) throw new Error("deployment.json has no mandate record");
  if (m.chainId !== 1301) throw new Error("these pages are built for Unichain Sepolia (chain 1301) only");
  const pools = Array.isArray(m.pools) ? m.pools : [];
  const rec: MandateRecord = {
    chainId: 1301,
    chainName: String(m.chainName ?? "Unichain Sepolia"),
    deployed: m.deployed === true,
    poolManager: addressOrNull(m.poolManager, "poolManager"),
    hook: addressOrNull(m.hook, "hook"),
    lens: addressOrNull(m.lens, "lens"),
    priceSource: addressOrNull(m.priceSource, "priceSource"),
    swapRouter: addressOrNull(m.swapRouter, "swapRouter"),
    mask: String(m.mask ?? "0x28C8"),
    pools: pools.map((p, i) => {
      const e = p as { id?: unknown; label?: unknown; note?: unknown; key?: Record<string, unknown> };
      if (typeof e.id !== "string" || !/^0x[0-9a-fA-F]{64}$/.test(e.id) || !e.key) throw new Error(`deployment.json mandate.pools[${i}] needs an id and a key`);
      return {
        id: e.id as Hex,
        label: String(e.label ?? `Pool ${i + 1}`),
        note: typeof e.note === "string" && e.note.trim() ? e.note.trim() : null,
        key: {
          currency0: addressOrNull(e.key.currency0, `pools[${i}].key.currency0`) as Address,
          currency1: addressOrNull(e.key.currency1, `pools[${i}].key.currency1`) as Address,
          fee: Number(e.key.fee),
          tickSpacing: Number(e.key.tickSpacing),
        },
      };
    }),
  };
  return rec;
}

export const mandate = parseRecord(raw);

/** True only when the record names everything a read needs. Even then a page says "live" only after its read returned. */
export const readable = (rec: MandateRecord): boolean => rec.deployed && rec.hook !== null && rec.poolManager !== null;

export const fullKey = (rec: MandateRecord, key: Omit<PoolKey, "hooks">): PoolKey => {
  if (!rec.hook) throw new Error("The hook is not deployed yet: there is no pool key to use.");
  return { ...key, hooks: rec.hook };
};
