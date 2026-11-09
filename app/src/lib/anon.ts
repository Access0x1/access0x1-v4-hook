// Private reads: every chain READ the page makes goes through Anon-RPC (https://ethereum.github.io/anon-rpc/), so the RPC provider sees a
// Tor exit, not the visitor. Writes are not here: they go through the visitor's own wallet.
//
// Rules this file keeps (each is a test in anon.test.ts):
//  1. FAIL CLOSED. If the anonymizing worker is not up, a read FAILS; it never quietly falls back to a direct request. The only way to a
//     direct read is the visitor's own explicit choice (setDirect), and the page says so while it is on.
//  2. One long-lived worker, made on the first read, never on the server (there is no visitor to protect there, and the harness is browser-only).
//  3. What is NOT anonymized is named, not hidden: the one bootstrap read of the specifier contract (it tells the bootstrap provider that
//     a browser read an anon-rpc specifier) and, inside the worker, the signed transactions the wallet sends are the wallet's own business.

import type { AnonRpcWorker } from "@anon-rpc/browser-harness";

export type ReadStatus = "idle" | "starting" | "private" | "failed" | "direct";
export type Worker = Pick<AnonRpcWorker, "fetch" | "ready" | "close">;

/** The Tor (WebAssembly) anon-client: a specifier contract on Ethereum mainnet, and the EF's demonstration gateway (limited capacity, may disappear: run our own for anything real). */
export const TOR: { address: string; config: { gateways: string[] } } = {
  address: "0x700dA3193D35fA54Cd3fBf29B66f2a2A0385659e",
  config: { gateways: ["152.236.3.22:12298:uEiCH0VdbhryzJcMtCfB0vLA4sOvHdQ4hq5w7CopcwU59bQ"] },
};
/** The one NON-anonymized read: the specifier contract on mainnet. It reveals only that a browser read an anon-rpc specifier. */
export const BOOTSTRAP_RPC = "https://ethereum-rpc.publicnode.com";
/** How long the worker may take to come up (Tor bootstraps slowly) before reads fail. */
export const READY_TIMEOUT_MS = 90_000;
/** Failed requests in a row after which the worker is replaced. */
export const MAX_STRIKES = 3;

export class AnonUnavailable extends Error {
  constructor(reason: string) {
    super(`Private reads are not available (${reason}). Nothing was read. You can choose to read directly, which is not private.`);
    this.name = "AnonUnavailable";
  }
}

type Deps = {
  /** Where this runs: a browser has a window; the server does not. */
  isBrowser: boolean;
  /** Makes the worker (dynamic import of the harness, so the server bundle never loads it). */
  makeWorker: () => Promise<Worker>;
  /** The ordinary fetch, used only after the visitor chose direct reads. */
  direct: typeof fetch;
  timeoutMs?: number;
  /** Told whenever the status changes (the page shows it). */
  onStatus?: (s: ReadStatus) => void;
  /** Starts as the visitor's saved choice. */
  startDirect?: boolean;
};

/** A fetch for viem's http transport. It is the only door reads have. */
export function createReadFetch(deps: Deps) {
  let direct = deps.startDirect === true;
  let worker: Promise<Worker> | null = null;
  let status: ReadStatus = direct ? "direct" : "idle";
  /** Requests that failed one after another. A dead worker fails every call, a slow Tor exit fails one now and then. */
  let strikes = 0;
  const set = (s: ReadStatus) => {
    if (s !== status) {
      status = s;
      deps.onStatus?.(s);
    }
  };
  if (direct) deps.onStatus?.("direct");

  const up = (): Promise<Worker> => {
    if (!worker) {
      set("starting");
      const timeout = new Promise<never>((_, reject) => setTimeout(() => reject(new Error("timed out")), deps.timeoutMs ?? READY_TIMEOUT_MS));
      worker = Promise.race([
        deps.makeWorker().then(async (w) => {
          await w.ready;
          set("private");
          return w;
        }),
        timeout,
      ]).catch((e: unknown) => {
        set("failed");
        worker = null; // the next read tries again; it still never goes direct
        throw new AnonUnavailable(e instanceof Error ? e.message : "the worker did not start");
      });
    }
    return worker;
  };

  const readFetch = (async (input: Parameters<typeof fetch>[0], init?: Parameters<typeof fetch>[1]) => {
    if (direct) return deps.direct(input, init);
    if (!deps.isBrowser) throw new AnonUnavailable("reads happen in the browser");
    const w = await up();
    try {
      const res = await w.fetch(input, init);
      strikes = 0;
      return res;
    } catch (e) {
      // One request failing (a Tor exit that timed out) does not mean the worker is gone: keep it, fail THIS read, and let the caller retry.
      // Three in a row means it probably is (the harness fails every call of a dead worker): drop it so the next read starts a fresh one.
      // Either way the read is a failed read and never a direct one.
      if (++strikes >= MAX_STRIKES) {
        strikes = 0;
        worker = null;
        set("failed");
        void Promise.resolve(w).then((x) => x.close(), () => undefined);
      }
      throw new AnonUnavailable(e instanceof Error ? e.message : "the request failed");
    }
  }) as typeof fetch;

  return {
    fetch: readFetch,
    status: () => status,
    /** The visitor's explicit choice to read directly (not private), or to go back. */
    setDirect(on: boolean) {
      direct = on;
      set(on ? "direct" : worker ? "private" : "idle");
    },
    close() {
      void worker?.then((w) => w.close(), () => undefined);
      worker = null;
    },
  };
}

// ── the app's instance ──────────────────────────────────────────────────────────────────────────────

const CHOICE_KEY = "a0x1.reads.direct";
const listeners = new Set<(s: ReadStatus) => void>();
let current: ReadStatus = "idle";

function savedDirect(): boolean {
  try {
    return typeof window !== "undefined" && window.sessionStorage.getItem(CHOICE_KEY) === "1";
  } catch {
    return false;
  }
}

async function makeWorker(): Promise<Worker> {
  const [{ AnonRpcWorker }, { createPublicClient, http }, { mainnet }] = await Promise.all([import("@anon-rpc/browser-harness"), import("viem"), import("viem/chains")]);
  const bootstrap = createPublicClient({ chain: mainnet, transport: http(BOOTSTRAP_RPC) });
  return new AnonRpcWorker({ address: TOR.address, config: TOR.config, iframeUrl: "/anon-rpc-iframe.html", preExisting: { rpcProvider: { request: (a) => bootstrap.request(a as never) } } });
}

export const reads = createReadFetch({
  isBrowser: typeof window !== "undefined",
  makeWorker,
  direct: (...a) => fetch(...a),
  startDirect: savedDirect(),
  onStatus: (s) => {
    current = s;
    listeners.forEach((l) => l(s));
  },
});

export const readStatus = (): ReadStatus => current;
export function onReadStatus(l: (s: ReadStatus) => void): () => void {
  listeners.add(l);
  return () => void listeners.delete(l);
}
export function chooseDirect(on: boolean): void {
  try {
    if (on) window.sessionStorage.setItem(CHOICE_KEY, "1");
    else window.sessionStorage.removeItem(CHOICE_KEY);
  } catch {
    // The choice still holds while this page stays open.
  }
  reads.setDirect(on);
}
