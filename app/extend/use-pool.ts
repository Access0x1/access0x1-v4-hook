"use client";

// The pages' way to a pool: the sample while nothing is deployed, else the chain, read when the page opens, again every LIVE_EVERY_MS while
// the tab is visible, at once when it comes back, and at once on a press (extend/live.ts). "Reading" and "could not read" are said in words;
// a page never shows a number as read when the read did not return, and when a re-read fails over an older reading it says which block that
// older reading is from.

import { useCallback, useEffect, useRef, useState } from "react";
import { readable, type MandateRecord } from "./deployment";
import { LIVE_EVERY_MS, poller, readFailedWords, type Poller } from "./live";
import { loadPoolView, sampleView, type PoolView } from "./pool-view";

export type PoolState = {
  view: PoolView | null;
  status: "sample" | "reading" | "read" | "failed";
  problem: string | null;
  /** When the shown reading returned (ms since 1970, the browser's clock), null for the sample or before the first reading. */
  readAt: number | null;
  /** Whether the page reads again on its own (a deployed pool). */
  live: boolean;
  refresh(): void;
};

export function usePool(rec: MandateRecord, index: number): PoolState {
  const live = readable(rec) && rec.pools.length > 0;
  const deployedNoPools = readable(rec) && rec.pools.length === 0;
  const [view, setView] = useState<PoolView | null>(live || deployedNoPools ? null : sampleView());
  const [status, setStatus] = useState<PoolState["status"]>(live ? "reading" : deployedNoPools ? "failed" : "sample");
  const [problem, setProblem] = useState<string | null>(deployedNoPools ? "The record lists no pools yet." : null);
  const [readAt, setReadAt] = useState<number | null>(null);
  const reader = useRef<Poller | null>(null);
  const shown = useRef<bigint | null>(null);

  useEffect(() => {
    if (!live) return;
    shown.current = null;
    setView(null);
    setStatus("reading");
    setReadAt(null);
    const p = poller({
      load: () => loadPoolView(rec, index),
      every: LIVE_EVERY_MS,
      visible: () => typeof document === "undefined" || document.visibilityState !== "hidden",
      onValue: (v, at) => {
        shown.current = v.block;
        setView(v);
        setStatus("read");
        setProblem(null);
        setReadAt(at);
      },
      onError: (e) => {
        const message = e instanceof Error ? e.message : String(e);
        setProblem(readFailedWords(message, shown.current));
        if (shown.current === null) setStatus("failed");
      },
    });
    reader.current = p;
    p.start();
    const wake = () => p.now();
    const onVisible = () => {
      if (document.visibilityState === "visible") p.now();
    };
    document.addEventListener("visibilitychange", onVisible);
    window.addEventListener("focus", wake);
    window.addEventListener("online", wake);
    return () => {
      p.stop();
      reader.current = null;
      document.removeEventListener("visibilitychange", onVisible);
      window.removeEventListener("focus", wake);
      window.removeEventListener("online", wake);
    };
  }, [live, rec, index]);

  const refresh = useCallback(() => reader.current?.now(), []);

  return { view, status, problem, readAt, live, refresh };
}
