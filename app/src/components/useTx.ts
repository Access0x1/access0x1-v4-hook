"use client";

import { useState } from "react";
import type { Hex } from "viem";
import { client, shortError } from "@/lib/chain";

export type TxState =
  | { kind: "idle" }
  | { kind: "wallet"; what: string }
  | { kind: "pending"; what: string; hash: Hex }
  | { kind: "done"; what: string; hash: Hex; block: bigint; ok: boolean }
  | { kind: "error"; what: string; message: string };

/** One transaction at a time: ask the wallet, then wait for the receipt and report its block and status. */
export function useTx(onDone?: () => void) {
  const [state, setState] = useState<TxState>({ kind: "idle" });
  async function run(what: string, send: () => Promise<Hex>) {
    setState({ kind: "wallet", what });
    try {
      const hash = await send();
      setState({ kind: "pending", what, hash });
      const r = await client.waitForTransactionReceipt({ hash });
      setState({ kind: "done", what, hash, block: r.blockNumber, ok: r.status === "success" });
      onDone?.();
    } catch (e) {
      setState({ kind: "error", what, message: shortError(e) });
    }
  }
  return { state, run, busy: state.kind === "wallet" || state.kind === "pending" };
}
