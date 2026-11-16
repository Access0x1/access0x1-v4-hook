"use client";

// The connected account of a page: null until the wallet answered eth_requestAccounts and is on the record's network. A page never says
// "connected" before that answer.

import { useCallback, useState } from "react";
import type { Address } from "viem";
import type { MandateRecord } from "./deployment";
import { connectTo, walletOrError } from "./wallet";

export function useAccount(rec: MandateRecord) {
  const [account, setAccount] = useState<Address | null>(null);
  const [problem, setProblem] = useState<string | null>(null);
  const connect = useCallback(() => {
    setProblem(null);
    connectTo(walletOrError(), rec).then(setAccount, (e: unknown) => setProblem(e instanceof Error ? e.message : String(e)));
  }, [rec]);
  return { account, connect, problem };
}

/** A small runner for a page's buttons: one problem line, in words. */
export function useRunner() {
  const [problem, setProblem] = useState<string | null>(null);
  const run = (f: () => Promise<void>) => () => {
    setProblem(null);
    f().catch((e: unknown) => setProblem(e instanceof Error ? e.message : String(e)));
  };
  return { problem, run };
}
