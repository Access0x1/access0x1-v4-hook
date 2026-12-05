// HOW THE PAGES READ: direct by default (owner, 2026-12-05: a page that waits for Tor looks empty), and PRIVATE READS one press away: then
// every chain READ these pages make goes through Anon-RPC (https://ethereum.github.io/anon-rpc/), so the RPC provider sees a Tor exit, not
// the visitor. Writes are not here: they go through the visitor's own wallet.
// lens.ts makes the one read client and hands its transport this file's fetch; extend/tests/gates.test.ts holds both files to that.
//
// Rules this file keeps (each is a test in extend/tests/anon.test.ts):
//  1. FAIL CLOSED. Once the visitor chose private reads, a read with no anonymizing worker FAILS; it never quietly falls back to a direct
//     request. The only way back to direct reads is the visitor's own press (chooseDirect). While reads are direct the page says they are
//     not private (components/reads-badge.tsx).
//  2. One long-lived worker, made on the first read, never on the server (there is no visitor to protect there, and the harness is
//     browser-only): lens.ts reads plainly while the pages are built and when a fork's address is set.
//  3. What is NOT anonymized is named, not hidden: the one bootstrap read of the specifier contract on Ethereum (it tells that provider only
//     that a browser read an anon-rpc specifier), and the Tor client's bundle, which the harness fetches from cdn.jsdelivr.net and checks
//     against the specifier's hash before running a byte.

import type { AnonRpcWorker } from "@anon-rpc/browser-harness";

export type ReadStatus = "idle" | "starting" | "private" | "failed" | "direct";
export type Worker = Pick<AnonRpcWorker, "fetch" | "ready" | "close">;
type Provider = { request: (args: { method: string; params?: unknown }) => Promise<unknown> };

/** The Tor (WebAssembly) anon-client: its specifier contract on Ethereum, and the Ethereum Foundation's demonstration gateway. */
export const TOR: { address: string; config: { gateways: string[] } } = {
  address: "0x700dA3193D35fA54Cd3fBf29B66f2a2A0385659e",
  config: { gateways: ["152.236.3.22:12298:uEiCH0VdbhryzJcMtCfB0vLA4sOvHdQ4hq5w7CopcwU59bQ"] },
};
/** The one NON-anonymized read: the specifier contract on Ethereum. It reveals only that a browser read an anon-rpc specifier. */
export const BOOTSTRAP_RPC = "https://ethereum-rpc.publicnode.com";
/** Where the specifier says the Tor client's bundle lives; the harness checks the bundle's hash before running a byte. */
export const TOR_BUNDLE_ORIGIN = "https://cdn.jsdelivr.net";
/** Where the harness's sandbox page is served, from this origin, with its own narrow policy (script/copy-anon-iframe.mjs writes it). */
export const IFRAME_PATH = "/anon-rpc-iframe.html";
/** How long the worker may take to come up (Tor bootstraps slowly) before reads fail. */
export const READY_TIMEOUT_MS = 90_000;
/** How long one read may take once the worker is up; a slower one is a failed read (a slow Tor exit), never a direct one. */
export const REQUEST_TIMEOUT_MS = 20_000;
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
  /** Makes the worker (dynamic import of the harness, so the build never loads it). */
  makeWorker: () => Promise<Worker>;
  /** The ordinary fetch, used only while reads are direct. */
  direct: typeof fetch;
  timeoutMs?: number;
  requestTimeoutMs?: number;
  /** Told whenever the status changes (the page shows it). */
  onStatus?: (s: ReadStatus) => void;
  /** Starts direct (the pages do, unless the visitor chose private reads: startsDirect). */
  startDirect?: boolean;
};

function within<T>(p: Promise<T>, ms: number): Promise<T> {
  let t: ReturnType<typeof setTimeout> | undefined;
  return Promise.race([p, new Promise<never>((_, reject) => (t = setTimeout(() => reject(new Error("timed out")), ms)))]).finally(() => clearTimeout(t));
}

/** A fetch for viem's http transport. It is the only door the pages' reads have. */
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
      worker = within(
        deps.makeWorker().then(async (w) => {
          await w.ready;
          return w;
        }),
        deps.timeoutMs ?? READY_TIMEOUT_MS,
      ).then(
        (w) => {
          if (!direct) set("private");
          return w;
        },
        (e: unknown) => {
          if (!direct) set("failed");
          worker = null; // the next read tries again; it still never goes direct
          throw new AnonUnavailable(e instanceof Error ? e.message : "the worker did not start");
        },
      );
    }
    return worker;
  };

  const readFetch = (async (input: Parameters<typeof fetch>[0], init?: Parameters<typeof fetch>[1]) => {
    if (direct) return deps.direct(input, init);
    if (!deps.isBrowser) throw new AnonUnavailable("reads happen in the browser");
    const w = await up();
    try {
      const res = await within(w.fetch(input, init), deps.requestTimeoutMs ?? REQUEST_TIMEOUT_MS);
      strikes = 0;
      return res;
    } catch (e) {
      // One request failing (a Tor exit that timed out) does not mean the worker is gone: keep it, fail THIS read, and let the caller retry.
      // Three in a row means it probably is (the harness fails every call of a dead worker): drop it so the next read starts a fresh one.
      // Either way the read is a failed read and never a direct one.
      if (++strikes >= MAX_STRIKES) {
        strikes = 0;
        worker = null;
        if (!direct) set("failed");
        w.close();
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

// ── the pages' instance ─────────────────────────────────────────────────────────────────────────────

const CHOICE_KEY = "mandate.reads.direct";
const listeners = new Set<(s: ReadStatus) => void>();
let current: ReadStatus = "direct";

/** The pages read directly unless this tab's visitor chose private reads (saved as "0"). */
export const startsDirect = (saved: string | null): boolean => saved !== "0";

function savedChoice(): string | null {
  try {
    return typeof window !== "undefined" ? window.sessionStorage.getItem(CHOICE_KEY) : null;
  } catch {
    return null;
  }
}

/** Starts the Tor worker. `bootstrap` is lens.ts's plain client of Ethereum, for the one read of the specifier contract. */
export async function startTorWorker(bootstrap: Provider, iframeUrl: string): Promise<Worker> {
  const { AnonRpcWorker } = await import("@anon-rpc/browser-harness");
  return new AnonRpcWorker({ address: TOR.address, config: TOR.config, iframeUrl, preExisting: { rpcProvider: bootstrap } });
}

export const reads = createReadFetch({
  isBrowser: typeof window !== "undefined",
  // lens.ts is imported when the first read starts, not before: it imports this file for `reads`.
  // The folder as components/site.ts `at` adds it (BASE_PATH, next.config.ts); not imported from there, because site.ts imports this file.
  makeWorker: async () => startTorWorker((await import("./lens")).bootstrapProvider(), `${process.env.BASE_PATH ?? ""}${IFRAME_PATH}`),
  direct: (input, init) => window.fetch(input, init),
  startDirect: startsDirect(savedChoice()),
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
    window.sessionStorage.setItem(CHOICE_KEY, on ? "1" : "0");
  } catch {
    // The choice still holds while this page stays open.
  }
  reads.setDirect(on);
}
