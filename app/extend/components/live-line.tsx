"use client";

// THE LIVE LINE: under a pool's numbers, from which block they are, how long ago they were read, and how old Chainlink's price was at that
// block against the pool's limit (owner, 2026-11-21: "we cannot have a lazy app that never has fresh prices"). The page reads again on its
// own (use-pool.ts); this line only counts the seconds since the last reading.

import { useEffect, useState } from "react";
import { liveLine } from "../live";
import type { PoolView } from "../pool-view";

export function LiveLine({ view, readAt }: { view: PoolView | null; readAt: number | null }) {
  const [now, setNow] = useState<number | null>(null);
  useEffect(() => {
    setNow(Date.now());
    const t = setInterval(() => setNow(Date.now()), 1000);
    return () => clearInterval(t);
  }, []);
  const words = liveLine(view, readAt, now);
  if (words === null) return null;
  return (
    <p className="muted reading" data-live="true">
      {words}
    </p>
  );
}
