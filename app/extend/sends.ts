// THE LEDGER OF PENDING SENDS (seventh review of G-D4, 2026-11-24): one store, shared by the draw page's jar sends and the badge panel's
// claims, replacing the two stores before it (DRAW_SENDS and HELD_CLAIMS). Those were keyed by WALLET and written by whichever flow finished
// last, so an orphaned watch or a late wallet answer could delete or overwrite the lock of a newer send, and they lived in per-tab storage.
//
// The owner's rule stands: nothing is inferred. A send is released only by its OWN final receipt (read twice, a few seconds apart) or the
// person's explicit unlock of THAT send (for a claim, also the facts about that claim: the check counting the wallet, or the voucher's own
// number used).
//
//  - Entries are kept per (chainId, account), a LIST per key. Each has a unique id, made when its flow starts. It holds its kind ('jar' with
//    its call, or 'claim' with its voucher), its hash or null, askedAt (null while a claim's voucher is still read, before the wallet is
//    asked), its block and final receipt when known, and its status: pending, landed, refused or unlocked.
//  - A page is locked for a key while ANY entry of its kind is pending.
//  - Every write goes by ENTRY ID, never by key: a flow (a send, a watch, Check again, an unlock) only ever changes its own entry.
//  - A hash that arrives for an entry already unlocked (or already pruned) opens it again as pending with that hash, marked `reopened`: a real
//    send is never forgotten.
//  - Resolved entries are pruned once a page has shown them (gone from every list at once; kept in the mirror, marked shown, so another
//    tab still learns how it ended), and after 24 hours from the mirror too. A pending entry is never pruned.
//  - Mirrored into localStorage (every tab, and a tab opened later, sees the same lock), one JSON text per entry: an entry that cannot be read
//    drops only itself and its raw text is written back as it was, never erased. A storage that is missing, blocked or broken changes nothing
//    but that. The 'storage' event brings another tab's sends in live.
//  - Which entries this page life asked the wallet for and is still waiting on (`isLive`) is kept in memory only: after a reload, or in
//    another tab, nothing can follow that wallet request any more, and the pages say so.

import type { Address, Hex } from "viem";
import type { Built } from "./calls";

/** A badge voucher as the host site answers it (the claim it signed, and what it is for). */
export type Voucher = { ok: true; again: boolean; step: { to: Address; data: Hex }; chainId?: number; badges?: string };
export type SendStatus = "pending" | "landed" | "refused" | "unlocked";
/** A final receipt: its status and block. */
export type SendEnd = { status: "success" | "reverted"; block: bigint };
type Common = {
  id: string;
  chainId: number;
  /** lower case */
  account: string;
  hash: Hex | null;
  /** when the wallet was asked (ms); null while a claim's voucher is still read before the wallet is asked */
  askedAt: number | null;
  block?: bigint;
  end?: SendEnd;
  status: SendStatus;
  /** a hash arrived for this entry after it was unlocked: the wallet sent it after all */
  reopened?: true;
  /** resolved and shown by a page: in no list any more */
  shown?: true;
  /** the last change (ms), for merging two tabs' copies and for the 24-hour prune */
  at: number;
};
export type JarEntry = Common & { kind: "jar"; call: Built };
export type ClaimEntry = Common & { kind: "claim"; voucher: Voucher };
export type SendEntry = JarEntry | ClaimEntry;
export type SendKind = SendEntry["kind"];
type Opening = { chainId: number; account: string; asked: boolean } & ({ kind: "jar"; call: Built } | { kind: "claim"; voucher: Voucher });

export type Ledger = {
  /** every entry of one wallet on one network, oldest first; of one kind when given */
  list(chainId: number, account: string, kind?: SendKind): SendEntry[];
  /** the pending ones of those */
  pending(chainId: number, account: string, kind?: SendKind): SendEntry[];
  locked(chainId: number, account: string, kind?: SendKind): boolean;
  get(id: string | null | undefined): SendEntry | undefined;
  /** a new entry, pending, with an id of its own; `asked`: the wallet is asked now (else a claim's voucher is read first) */
  open(o: Opening): SendEntry;
  /** this entry's wallet is asked now: its time, and live in this page life */
  asked(id: string): void;
  /** this entry's wallet request ended (an answer or a refusal): no longer live */
  answered(id: string): void;
  /** this page life holds the wallet's promise for this entry (never after a reload, never in another tab) */
  isLive(id: string | null | undefined): boolean;
  /** this entry's hash: kept, and an entry the person unlocked (or one already pruned) opened again as pending, marked reopened */
  hashed(e: SendEntry, hash: Hex): SendEntry;
  /** this entry's end, by its own receipt (or for a claim the facts about it), a refusal, or the person's unlock */
  resolve(id: string | null | undefined, status: Exclude<SendStatus, "pending">, end?: SendEnd): void;
  /** an entry whose wallet was never asked: gone */
  drop(id: string | null | undefined): void;
  /** a page showed this resolved entry: pruned from every list, with every other resolved entry of its key and kind (the mirror keeps it,
   *  marked shown, for 24 hours, so another tab learns how it ended) */
  shown(id: string | null | undefined): void;
  /** told after every change, this tab's or another's */
  subscribe(fn: () => void): () => void;
};

type KeyValue = { getItem(key: string): string | null; setItem(key: string, value: string): void };
export const SENDS_KEY = "hook.sends";
const DAY_MS = 86_400_000;
const HASH_RE = /^0x[0-9a-fA-F]{64}$/;
const UINT_RE = /^\d+$/;
const STATUSES: readonly SendStatus[] = ["pending", "landed", "refused", "unlocked"];
/** The raw text of a whole mirror that could not be read, kept under this name so a save never erases it. */
const UNREAD = "~unread";

let made = 0;
/** An id no other entry has: the time, a count of this page life, and a random part (another tab's count starts at 0 too). */
const newId = (): string => `${Date.now().toString(36)}-${(made++).toString(36)}-${Math.random().toString(36).slice(2, 12)}`;

/** One entry as the mirror keeps it: every bigint as a string. */
function out(e: SendEntry): string {
  const big = (x: bigint | undefined) => (x === undefined ? undefined : x.toString());
  const base = { ...e, block: big(e.block), end: e.end ? { status: e.end.status, block: e.end.block.toString() } : undefined };
  return JSON.stringify(e.kind === "jar" ? { ...base, call: { ...e.call, value: e.call.value.toString() } } : base);
}

/** One entry read back from its text, or null when it is not a whole entry (then it is kept as text, never erased). */
export function entryOf(text: string): SendEntry | null {
  let x: Record<string, unknown>;
  try {
    x = JSON.parse(text) as Record<string, unknown>;
  } catch {
    return null;
  }
  if (!x || typeof x !== "object") return null;
  const { id, chainId, account, hash, askedAt, status, at, kind } = x;
  if (typeof id !== "string" || typeof chainId !== "number" || typeof account !== "string" || typeof at !== "number") return null;
  if (!(hash === null || (typeof hash === "string" && HASH_RE.test(hash)))) return null;
  if (typeof askedAt !== "number" || !STATUSES.includes(status as SendStatus)) return null;
  const block = x.block === undefined ? undefined : typeof x.block === "string" && UINT_RE.test(x.block) ? BigInt(x.block) : null;
  if (block === null) return null;
  const e0 = x.end as { status?: unknown; block?: unknown } | undefined;
  let end: SendEnd | undefined;
  if (e0 !== undefined) {
    if (!e0 || (e0.status !== "success" && e0.status !== "reverted") || typeof e0.block !== "string" || !UINT_RE.test(e0.block)) return null;
    end = { status: e0.status, block: BigInt(e0.block) };
  }
  const common: Common = {
    id,
    chainId,
    account: account.toLowerCase(),
    hash: hash as Hex | null,
    askedAt,
    status: status as SendStatus,
    at,
    ...(block === undefined ? {} : { block }),
    ...(end ? { end } : {}),
    ...(x.reopened === true ? { reopened: true as const } : {}),
    ...(x.shown === true ? { shown: true as const } : {}),
  };
  if (kind === "jar") {
    const c = x.call as Record<string, unknown> | undefined;
    if (!c || typeof c.name !== "string" || typeof c.to !== "string" || typeof c.data !== "string" || typeof c.value !== "string" || !UINT_RE.test(c.value)) return null;
    const call = { name: c.name, to: c.to, data: c.data, value: BigInt(c.value), suffix: typeof c.suffix === "string" ? c.suffix : null, words: typeof c.words === "string" ? c.words : "" } as Built;
    return { ...common, kind: "jar", call };
  }
  if (kind === "claim") {
    const v = x.voucher as { step?: { to?: unknown; data?: unknown } } | undefined;
    if (!v || typeof v !== "object" || !v.step || typeof v.step.to !== "string" || typeof v.step.data !== "string") return null;
    return { ...common, kind: "claim", voucher: v as Voucher };
  }
  return null;
}

/**
 * A ledger in memory, mirrored into `storage` (localStorage in the page). `listen` is handed a function to call when another tab changed the
 * mirror (the page's 'storage' event). `now` is the clock (ms).
 */
export function sendLedger(storage: () => KeyValue | null | undefined = () => null, listen?: (changed: () => void) => void, now: () => number = Date.now): Ledger {
  const mem = new Map<string, SendEntry>();
  /** entries of the mirror this tab could not read, by id: written back as they were */
  const junk = new Map<string, string>();
  /** ids this tab pruned: another tab's older copy never brings them back here */
  const gone = new Set<string>();
  const live = new Set<string>();
  const fns = new Set<() => void>();
  let loaded = false;

  // every use is inside a try: a storage that is missing, blocked or broken is only that
  const box = (): KeyValue | null => storage() ?? null;
  const stale = (e: SendEntry) => e.status !== "pending" && e.at < now() - DAY_MS;
  // the mirror into memory, entry by entry: a newer copy (another tab's change) wins; one that cannot be read is kept as text
  const pull = () => {
    let raw: string | null | undefined;
    try {
      raw = box()?.getItem(SENDS_KEY);
    } catch {
      return;
    }
    if (!raw) return;
    let all: Record<string, unknown>;
    try {
      all = JSON.parse(raw) as Record<string, unknown>;
      if (!all || typeof all !== "object" || Array.isArray(all)) throw new Error("not a record");
    } catch {
      junk.set(UNREAD, raw);
      return;
    }
    for (const [id, text] of Object.entries(all)) {
      if (typeof text !== "string") {
        junk.set(id, JSON.stringify(text));
        continue;
      }
      const e = entryOf(text);
      if (!e || e.id !== id) {
        junk.set(id, text);
        continue;
      }
      junk.delete(id);
      if (stale(e)) continue;
      // pruned here once it ended, but pending again in another tab (a hash after its unlock): it comes back, never forgotten
      if (gone.has(id)) {
        if (e.status !== "pending") continue;
        gone.delete(id);
      }
      const mine = mem.get(id);
      if (!mine || e.at > mine.at) mem.set(id, e);
    }
  };
  const load = () => {
    if (loaded) return;
    loaded = true;
    pull();
  };
  // memory into the mirror: what another tab wrote since is read first, so neither tab's sends are lost
  const save = () => {
    pull();
    for (const [id, e] of mem) {
      if (stale(e)) {
        mem.delete(id);
        gone.add(id);
      }
    }
    try {
      const kept: Record<string, string> = Object.fromEntries(junk);
      for (const [id, e] of mem) if (e.askedAt !== null) kept[id] = out(e);
      box()?.setItem(SENDS_KEY, JSON.stringify(kept));
    } catch {
      // a convenience only
    }
  };
  const tell = () => {
    for (const f of [...fns]) {
      try {
        f();
      } catch {
        // one listener's failure is its own
      }
    }
  };
  const write = (e: SendEntry) => {
    mem.set(e.id, { ...e, at: Math.max(now(), (mem.get(e.id)?.at ?? 0) + 1) });
    save();
    tell();
  };
  try {
    listen?.(() => {
      loaded = true;
      pull();
      tell();
    });
  } catch {
    // no live news from other tabs: a reload still reads them
  }

  const list = (chainId: number, account: string, kind?: SendKind) => {
    load();
    const who = account.toLowerCase();
    return [...mem.values()].filter((e) => e.chainId === chainId && e.account === who && (!kind || e.kind === kind) && !e.shown && !stale(e)).sort((a, b) => (a.askedAt ?? a.at) - (b.askedAt ?? b.at));
  };
  const ledger: Ledger = {
    list,
    pending: (chainId, account, kind) => list(chainId, account, kind).filter((e) => e.status === "pending"),
    locked: (chainId, account, kind) => list(chainId, account, kind).some((e) => e.status === "pending"),
    get(id) {
      load();
      return id ? mem.get(id) : undefined;
    },
    open(o) {
      load();
      const t = now();
      const common = { id: newId(), chainId: o.chainId, account: o.account.toLowerCase(), hash: null, askedAt: o.asked ? t : null, status: "pending" as const, at: t };
      const e: SendEntry = o.kind === "jar" ? { ...common, kind: "jar", call: o.call } : { ...common, kind: "claim", voucher: o.voucher };
      if (o.asked) live.add(e.id);
      write(e);
      return mem.get(e.id)!;
    },
    asked(id) {
      const e = ledger.get(id);
      if (!e) return;
      live.add(id);
      write({ ...e, askedAt: now() });
    },
    answered(id) {
      live.delete(id);
    },
    isLive: (id) => !!id && live.has(id),
    hashed(e, hash) {
      load();
      const cur = mem.get(e.id) ?? (gone.delete(e.id), { ...e, status: "unlocked" as const });
      const reopen = cur.status === "unlocked";
      // a final receipt already read for this entry stays its end
      if (cur.status === "landed" || cur.status === "refused") return cur;
      const { shown: _, ...open } = cur;
      write({ ...open, hash, status: "pending", askedAt: cur.askedAt ?? now(), ...(reopen ? { reopened: true as const } : {}) } as SendEntry);
      return mem.get(e.id)!;
    },
    resolve(id, status, end) {
      const e = ledger.get(id);
      if (!e) return;
      write({ ...e, status, ...(end ? { end, block: end.block } : {}) } as SendEntry);
    },
    drop(id) {
      const e = ledger.get(id);
      if (!e) return;
      mem.delete(e.id);
      live.delete(e.id);
      gone.add(e.id);
      save();
      tell();
    },
    shown(id) {
      const e = ledger.get(id);
      if (!e || e.status === "pending") return;
      const t = now();
      for (const x of list(e.chainId, e.account, e.kind)) {
        if (x.status === "pending") continue;
        mem.set(x.id, { ...x, shown: true, at: Math.max(t, x.at + 1) });
      }
      if (e.askedAt === null) {
        mem.delete(e.id);
        gone.add(e.id);
      }
      save();
      tell();
    },
    subscribe(fn) {
      fns.add(fn);
      return () => void fns.delete(fn);
    },
  };
  return ledger;
}

/** The page's one ledger: it outlives every page and panel, and through localStorage a reload, the tab and every other tab. */
export const SENDS: Ledger = sendLedger(
  () => (typeof localStorage === "undefined" ? null : localStorage),
  (changed) => {
    const on = (globalThis as { addEventListener?: (type: string, fn: (e: { key?: string | null }) => void) => void }).addEventListener;
    if (typeof on !== "function") return;
    on.call(globalThis, "storage", (e) => {
      if (!e || e.key === null || e.key === undefined || e.key === SENDS_KEY) changed();
    });
  },
);
