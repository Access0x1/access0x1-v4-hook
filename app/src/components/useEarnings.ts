"use client";

import { useEffect, useState } from "react";
import { client, shortError } from "@/lib/chain";
import { changed, marksOf, type Marks } from "@/lib/earnings";
import { newCache, readEarnings, type EarningsSnapshot } from "@/lib/earnings-read";
import { pools, type PoolChoice } from "@/lib/kit";

/** How long to wait between asking for a new block. A read through Tor takes longer than this, so reads never pile up. */
export const POLL_MS = 3_000;

export type Change = { id: string; block: bigint; names: string[] };

/**
 * Watches one pool of the kit: on every new block it reads the pool's earnings pinned to that block, through chain.ts's client (Anon-RPC,
 * fail closed), and says which numbers moved since the last block it read. It never writes. `readError` is the last read that failed; the
 * screen keeps showing the last good block next to it.
 */
export function useEarnings(which: PoolChoice) {
  const [snap, setSnap] = useState<EarningsSnapshot | null>(null);
  const [readError, setReadError] = useState<string | null>(null);
  const [lastChange, setLastChange] = useState<Change | null>(null);
  const [reads, setReads] = useState(0);

  useEffect(() => {
    let live = true;
    const cache = newCache();
    const { hook, id } = pools[which];
    let lastBlock = -1n;
    let prev: Marks | null = null;
    (async () => {
      while (live) {
        try {
          const head = await client.getBlockNumber({ cacheTime: 0 });
          if (head !== lastBlock) {
            const s = await readEarnings(client, hook, id, cache, { at: head });
            if (!live) return;
            lastBlock = head;
            setSnap(s);
            setReadError(null);
            setReads((n) => n + 1);
            if (s.earnings) {
              const marks = marksOf(s.earnings, {
                swaps: s.swaps,
                splitBalance: s.split ? s.split.balance : null,
                released: s.split ? s.releases.reduce((t, r) => r.amounts.reduce((a, b) => a + b, t), 0n) : null,
              });
              const names = changed(prev, marks);
              if (names.length > 0) setLastChange({ id, block: head, names });
              prev = marks;
            }
          }
        } catch (e) {
          if (live) setReadError(shortError(e));
        }
        await new Promise((r) => setTimeout(r, POLL_MS));
      }
    })();
    return () => {
      live = false;
    };
  }, [which]);

  return { snap, readError, lastChange, reads };
}
