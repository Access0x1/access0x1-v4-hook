"use client";

// The connected account of a page, and the runner of what a page does with it. A page never says "connected" before the wallet answered.
// Found by the live wallet test of 2026-11-21 (extend/tests/after-wallet-test.test.ts):
// - a wallet that already lets this page see an account is found again on load (eth_accounts, which never opens a prompt), on the record's
//   network only: elsewhere Connect stays, because Connect is what switches the network;
// - a wallet's rejection is a plain object, not an Error: String() of it printed "[object Object]". Every problem goes through the template's
//   describeError (lib/errors.ts), which says it in words;
// - while a request is open (a read, the wallet's prompt, the wait for the network) the runner starts nothing else, so nothing is asked twice.

import { useCallback, useEffect, useRef, useState } from "react";
import { getAddress, type Address } from "viem";
import { describeError } from "../lib/errors";
import { chainOf } from "../lib/kit/wallet";
import { readable, type MandateRecord } from "./deployment";
import { connectTo, injected, walletOrError, type Eip1193 } from "./wallet";

/** The account a wallet already lets this page see, on the record's network; null otherwise. It asks nothing. */
export async function autoAccount(provider: Eip1193, rec: MandateRecord): Promise<Address | null> {
  const accounts = (await provider.request({ method: "eth_accounts" })) as string[] | null;
  if (!accounts?.[0]) return null;
  if ((await chainOf(provider)) !== rec.chainId) return null;
  return getAddress(accounts[0]);
}

/** One sentence for anything thrown: a wallet's plain-object error included. */
export const problemOf = (e: unknown): string => describeError(e);

/** What the one button says while a request is open. */
export type Phase = "reading" | "wallet" | "network" | null;
export function busyLabel(phase: Phase): string | null {
  if (phase === "wallet") return "Confirm in your wallet…";
  if (phase === "network") return "Waiting for the network…";
  if (phase === "reading") return "Reading your wallet…";
  return null;
}

type Events = { on?(event: string, f: (x: unknown) => void): void; removeListener?(event: string, f: (x: unknown) => void): void };

export function useAccount(rec: MandateRecord) {
  const [account, setAccount] = useState<Address | null>(null);
  const [problem, setProblem] = useState<string | null>(null);

  useEffect(() => {
    const w = injected();
    if (!w || !readable(rec)) return;
    let gone = false;
    // A failed look is not a problem to show: the Connect button is still there, and it asks properly.
    const look = () => autoAccount(w, rec).then((a) => !gone && setAccount(a), () => undefined);
    void look();
    const ev = w as Eip1193 & Events;
    ev.on?.("accountsChanged", look);
    ev.on?.("chainChanged", look);
    return () => {
      gone = true;
      ev.removeListener?.("accountsChanged", look);
      ev.removeListener?.("chainChanged", look);
    };
  }, [rec]);

  const connect = useCallback(() => {
    setProblem(null);
    let w: Eip1193;
    try {
      w = walletOrError();
    } catch (e) {
      setProblem(problemOf(e));
      return;
    }
    connectTo(w, rec).then(setAccount, (e: unknown) => setProblem(problemOf(e)));
  }, [rec]);

  return { account, connect, problem };
}

export function useRunner() {
  const [problem, setProblem] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const open = useRef(false);
  const run = (f: () => Promise<void>) => () => {
    if (open.current) return;
    open.current = true;
    setBusy(true);
    setProblem(null);
    f()
      .catch((e: unknown) => setProblem(problemOf(e)))
      .finally(() => {
        open.current = false;
        setBusy(false);
      });
  };
  return { problem, busy, run };
}
