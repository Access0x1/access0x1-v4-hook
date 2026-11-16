"use client";

// The pages' way to a pool: the sample while nothing is deployed, else one read of the chain when the page opens, and again on Refresh.
// "Reading" and "could not read" are said in words; a page never shows a number as read when the read did not return.

import { useCallback, useEffect, useState } from "react";
import { readable, type MandateRecord } from "./deployment";
import { loadPoolView, sampleView, type PoolView } from "./pool-view";

export type PoolState = { view: PoolView | null; status: "sample" | "reading" | "read" | "failed"; problem: string | null; refresh(): void };

export function usePool(rec: MandateRecord, index: number): PoolState {
  const live = readable(rec) && rec.pools.length > 0;
  const deployedNoPools = readable(rec) && rec.pools.length === 0;
  const [view, setView] = useState<PoolView | null>(live || deployedNoPools ? null : sampleView());
  const [status, setStatus] = useState<PoolState["status"]>(live ? "reading" : deployedNoPools ? "failed" : "sample");
  const [problem, setProblem] = useState<string | null>(deployedNoPools ? "The record lists no pools yet." : null);

  const refresh = useCallback(() => {
    if (!live) return;
    setStatus("reading");
    loadPoolView(rec, index).then(
      (v) => {
        setView(v);
        setStatus("read");
        setProblem(null);
      },
      (e: unknown) => {
        setStatus("failed");
        setProblem(e instanceof Error ? e.message : String(e));
      },
    );
  }, [live, rec, index]);

  useEffect(() => {
    refresh();
  }, [refresh]);

  return { view, status, problem, refresh };
}
