"use client";

import { useEffect, useState } from "react";
import { readPool, scanMoved, shortError, type Moved, type PoolRead } from "@/lib/chain";
import { kit, liveId } from "@/lib/kit";
import { useShell } from "@/components/Shell";

/** The kit's pool (ETH/USDC, fee 500, spacing 10, the routed hook), read through the lens at the shell's block. */
export function useLivePool(withHistory = false) {
  const { facts } = useShell();
  const [pool, setPool] = useState<PoolRead | null>(null);
  const [history, setHistory] = useState<Moved[]>([]);
  const [error, setError] = useState<string | null>(null);
  const block = facts?.block;

  useEffect(() => {
    if (block === undefined) return;
    let live = true;
    readPool(kit.hook, liveId, block)
      .then(async (p) => {
        if (!live) return;
        setPool(p);
        setError(null);
        if (withHistory && p.open) {
          const h = await scanMoved(kit.hook, liveId, block);
          if (live) setHistory(h);
        }
      })
      .catch((e) => live && setError(shortError(e)));
    return () => {
      live = false;
    };
  }, [block, withHistory]);

  return { pool, history, error, facts };
}
