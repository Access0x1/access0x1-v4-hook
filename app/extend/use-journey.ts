"use client";

// THE READS BEHIND THE PATH on a page that does not read the wallet itself (home, exit): the wallet's balances of the pool's two coins and
// its shares, read at one block once a wallet is seen. The money page reads the same things for its join and passes them in directly.

import { useEffect, useState } from "react";
import type { Address, Hex } from "viem";
import { balanceOf, head, holdingOf } from "./lens";
import type { JourneyReads } from "./journey";

export function useJourney(hook: Address | null, account: Address | null, coins: [Address, Address] | null, poolId: Hex | null, again = 0): JourneyReads {
  const [read, setRead] = useState<{ bal0: bigint; bal1: bigint; shares: bigint } | null>(null);
  const c0 = coins?.[0] ?? null;
  const c1 = coins?.[1] ?? null;
  useEffect(() => {
    setRead(null);
    if (!hook || !account || !c0 || !c1 || !poolId) return;
    let gone = false;
    void (async () => {
      const block = (await head()).value.number;
      const [b0, b1, h] = await Promise.all([balanceOf(c0, account, block), balanceOf(c1, account, block), holdingOf(hook, account, poolId, block)]);
      if (!gone) setRead({ bal0: b0.value, bal1: b1.value, shares: h.shares.value });
    })().catch(() => undefined); // a failed read leaves the steps it would decide as not done, never as done
    return () => {
      gone = true;
    };
  }, [hook, account, c0, c1, poolId, again]);
  return { account, bal0: read?.bal0 ?? null, bal1: read?.bal1 ?? null, shares: read?.shares ?? null };
}
