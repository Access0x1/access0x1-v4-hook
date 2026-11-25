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
import { readable, type DrawRecord, type MandateRecord } from "./deployment";
import { connectTo, connectToDraw, injected, walletOrError, type Eip1193 } from "./wallet";

/** The account a wallet already lets this page see, on the record's network; null otherwise. It asks nothing. */
export async function autoAccount(provider: Eip1193, rec: { chainId: number }): Promise<Address | null> {
  const accounts = (await provider.request({ method: "eth_accounts" })) as string[] | null;
  if (!accounts?.[0]) return null;
  if ((await chainOf(provider)) !== rec.chainId) return null;
  return getAddress(accounts[0]);
}

/** The hook's refusals a wallet may echo back (selector, then the words), from the agent file's error list. */
const HOOK_REFUSALS: readonly [string, string][] = [
  ["324591dc", "The hook refused it: the pool's price is too far from Chainlink's for new money right now. Nothing was sent."],
  ["7dd37f70", "The hook refused it: your shares would cost more than the most shown, because the pool moved since it was read. Nothing was sent: press again for a fresh price."],
  ["c149905d", "The hook refused it: Chainlink's price is not live right now, and new money needs it. Nothing was sent. Leaving is always open."],
  ["4c25af3e", "The hook refused it: that is more than the pool can take. Nothing was sent: type a smaller amount."],
  ["3d693ada", "The hook refused it: this pool lets in only the accounts its curator allows. Nothing was sent."],
  ["bf0ebc1d", "The hook refused it: this pool takes no new money now (its curator is no longer listed). Nothing was sent. Leaving is always open."],
  ["203d82d8", "The hook refused it: the request's time ran out. Nothing was sent: press again."],
];

/** One sentence for anything thrown: a wallet's plain-object error included. A wallet that could not work out the network fee (the
 *  network said the gas limit is too high, or the call would revert) sent nothing: the live easy-sign try of 2026-11-21 showed MetaMask's
 *  raw "RPC 0x515 Custom eth_sendRawTransaction: gas limit too high" when the hook would have refused the join. */
export const problemOf = (e: unknown): string => {
  const raw = (() => {
    try {
      return typeof e === "string" ? e : `${(e as { message?: unknown } | null)?.message ?? ""} ${JSON.stringify(e) ?? ""}`;
    } catch {
      return String(e);
    }
  })();
  for (const [selector, words] of HOOK_REFUSALS) if (raw.toLowerCase().includes(selector)) return words;
  if (/gas limit too high|exceeds block gas limit|gas required exceeds|cannot estimate gas/i.test(raw) && !/user (rejected|denied)/i.test(raw)) {
    return "Your wallet could not work out the network fee, which means the network would refuse this as it stands. Nothing was sent.";
  }
  return describeError(e);
};

/** What the one button says while a request is open. */
export type Phase = "reading" | "ready" | "wallet" | "network" | null;
export function busyLabel(phase: Phase): string | null {
  // the wallet is got ready (its network, a read through it) and not asked to send yet: never "Confirm" (thirteenth review of G-D4)
  if (phase === "ready") return "Getting your wallet ready…";
  if (phase === "wallet") return "Confirm in your wallet…";
  if (phase === "network") return "Waiting for the network…";
  if (phase === "reading") return "Reading your wallet…";
  return null;
}

type Events = { on?(event: string, f: (x: unknown) => void): void; removeListener?(event: string, f: (x: unknown) => void): void };

/** Ethereum's draw record (it names no hook), told apart from a Mandate record. */
const isDraw = (rec: MandateRecord | DrawRecord): rec is DrawRecord => !("deployed" in rec);

/** The account on the record's network: Unichain Sepolia for a Mandate record, Ethereum for the draw record (connecting there only switches). */
export function useAccount(rec: MandateRecord | DrawRecord) {
  const [account, setAccount] = useState<Address | null>(null);
  const [problem, setProblem] = useState<string | null>(null);

  useEffect(() => {
    const w = injected();
    if (!w || !(isDraw(rec) ? rec.tipJar !== null : readable(rec))) return;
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
    (isDraw(rec) ? connectToDraw(w, rec) : connectTo(w, rec)).then(setAccount, (e: unknown) => setProblem(problemOf(e)));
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
