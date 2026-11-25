// THE LEDGER OF PENDING SENDS (seventh review of G-D4, 2026-11-24; rebuilt as a merge of facts in the eighth): one store, shared by the
// draw page's jar sends and the badge panel's claims.
//
// The owner's rule stands: nothing is inferred. A send is released only by its OWN final receipt (read twice, a few seconds apart) or the
// person's explicit unlock of THAT send (for a claim, also the facts about that claim: the check counting the wallet, or the voucher's own
// number used).
//
// WHY A MERGE OF FACTS (eighth review): the seventh review's ledger kept every entry in ONE localStorage key, rewritten whole by every tab,
// and merged whole entries by a timestamp ("newest wins"). Browsers give no lock across tabs, and each tab reads its own cached copy of
// localStorage until the other tab's change reaches it, so a write from a tab's stale memory could erase another tab's hash or entry. Now:
//  - ONE KEY PER ENTRY, `hook.sends.<id>`. A save writes only the entry that changed: it reads that key's current value, merges it with
//    this tab's memory, and writes the merge back. Every 'storage' event is merged in, and when this tab knows a fact the stored copy lacks,
//    it writes the merge back: that is what makes the tabs agree.
//  - AN ENTRY IS A SET OF FACTS, each merged by its own rule (`merge`), so the order of writes and of storage events cannot matter:
//      hash      once non-null, never null again (two different hashes for one entry cannot happen: the stored one, the first, is kept);
//      end       the final receipt, once set, kept;
//      refused   the wallet refused, with no hash, set only by the flow that holds the wallet's promise;
//      unlock    {at, sawHash}: the hash (or null) the page showed when the person pressed; the latest press is kept;
//      askedAt, voucher, call: set once;
//      live      {tab, until}: a heartbeat (below);
//      at        the last change, for the 24-hour prune.
//    The STATUS IS DERIVED (`statusOf`), never stored: an end decides (landed or refused); else refused with no hash is refused; else an
//    unlock that saw the hash the entry has is unlocked; else pending. So an unlock pressed before a hash arrived can never unlock a hashed
//    send: it opens again, marked reopened by derivation, and the page says the wallet sent it after all; and no stale write can erase a
//    hash or a receipt.
//  - LIVE ACROSS TABS IS A HEARTBEAT: the tab holding a wallet promise for an entry (or, for a claim, its voucher read) writes
//    live = {tab, until: now + LIVE_MS} and again every BEAT_MS until the promise settles; then until: 0 for its tab (final). Another tab
//    treats the entry as live while `until` is ahead, and is told when it runs out. The page going away (pagehide) clears its heartbeats.
//  - "SHOWN" IS THIS TAB'S OWN MEMORY, never mirrored, so another tab always learns how a send ended. Resolved entries leave storage after
//    24 hours only; a pending entry, or one this tab holds, never.
//  - A KEY UNDER hook.sends. THAT CANNOT BE READ (and the seventh review's one blob, `hook.sends`) COUNTS AS A LOCK: its text is never
//    rewritten or erased, except by its own unlock (`forget`), which removes that key only.
//  - A storage that is missing, blocked or broken changes nothing but that: the ledger works in memory.

import type { Hex } from "viem";
import type { Built } from "./calls";

/** A badge voucher as the host site answers it (the claim it signed, and what it is for). */
export type Voucher = { ok: true; again: boolean; step: { to: `0x${string}`; data: Hex }; chainId?: number; badges?: string };
export type SendStatus = "pending" | "landed" | "refused" | "unlocked";
/** A final receipt: its status and block. */
export type SendEnd = { status: "success" | "reverted"; block: bigint };
/** The person's unlock: when, and the hash (or none) the page showed at the press. */
export type Unlock = { at: number; sawHash: Hex | null };
/** The heartbeat of the tab that holds this entry's wallet promise: live while `until` (ms) is ahead; 0 is final for that tab. */
export type Live = { tab: string; until: number };
type Common = {
  id: string;
  chainId: number;
  /** lower case */
  account: string;
  hash: Hex | null;
  /** when the wallet was asked (ms); null while a claim's voucher is still read before the wallet is asked */
  askedAt: number | null;
  end?: SendEnd;
  refused?: true;
  unlock?: Unlock;
  live?: Live;
  /** the last change (ms), for the 24-hour prune */
  at: number;
};
export type JarFacts = Common & { kind: "jar"; call: Built };
export type ClaimFacts = Common & { kind: "claim"; voucher: Voucher };
/** An entry as it is stored: facts only. */
export type SendFacts = JarFacts | ClaimFacts;
/** What a page reads besides the facts: derived, never stored. */
type Derived = {
  status: SendStatus;
  /** a hash arrived after an unlock that did not see it: the wallet sent it after all */
  reopened?: true;
  /** the final receipt's block */
  block?: bigint;
};
export type JarEntry = JarFacts & Derived;
export type ClaimEntry = ClaimFacts & Derived;
export type SendEntry = JarEntry | ClaimEntry;
export type SendKind = SendEntry["kind"];
type Opening = { chainId: number; account: string; asked: boolean } & ({ kind: "jar"; call: Built } | { kind: "claim"; voucher: Voucher });

export type Ledger = {
  /** every entry of one wallet on one network not yet shown in this tab once resolved, oldest first; of one kind when given */
  list(chainId: number, account: string, kind?: SendKind): SendEntry[];
  /** the pending ones of those */
  pending(chainId: number, account: string, kind?: SendKind): SendEntry[];
  /** a pending entry of these, or a record this page cannot read */
  locked(chainId: number, account: string, kind?: SendKind): boolean;
  get(id: string | null | undefined): SendEntry | undefined;
  /** every key read from storage again now (before a lock is asked: another tab's write whose event has not run yet) */
  fresh(): void;
  /** a new entry, pending, with an id of its own and this tab's heartbeat; `asked`: the wallet is asked now (else a claim's voucher is read
   *  first) */
  open(o: Opening): SendEntry;
  /** this entry's wallet is asked now: its time */
  asked(id: string): void;
  /** this entry's wallet request ended (an answer or a refusal): its heartbeat ends, final for this tab */
  answered(id: string): void;
  /** this tab holds the wallet's promise (or the voucher read) for this entry */
  isLive(id: string | null | undefined): boolean;
  /** another tab's heartbeat for this entry is still ahead */
  liveElsewhere(id: string | null | undefined): boolean;
  /** this entry's hash, from the flow that holds its promise */
  hashed(e: string | { id: string }, hash: Hex): SendEntry | undefined;
  /** this entry's end by its own receipt (or, for a claim, the facts about it); "refused" with no end: the wallet refused, no hash */
  resolve(id: string | null | undefined, status: "landed" | "refused", end?: SendEnd): void;
  /** the person's unlock, pressed where the page showed `saw` (a hash, or none): the entry is read from storage first, and nothing is
   *  written when it holds another hash by then. Answers the entry as it stands after. */
  unlock(id: string | null | undefined, saw: Hex | null): SendEntry | undefined;
  /** a claim whose wallet was never asked (its voucher read stopped it): ended, nothing went out */
  drop(id: string | null | undefined): void;
  /** this tab showed this resolved entry: every resolved entry of its key and kind leaves this tab's lists (never another tab's) */
  shown(id: string | null | undefined): void;
  /** the keys under hook.sends. this page cannot read */
  unreadable(): string[];
  /** the person's unlock of a record this page cannot read: that key only is removed */
  forget(key: string): void;
  /** the page goes away (pagehide): every heartbeat of this tab ends */
  leave(): void;
  /** told after every change, this tab's or another's, and when another tab's heartbeat runs out */
  subscribe(fn: () => void): () => void;
};

type KeyValue = { getItem(key: string): string | null; setItem(key: string, value: string): void; removeItem?(key: string): void; key?(i: number): string | null; readonly length?: number };
type Timer = (fn: () => void, ms: number) => () => void;
export const SENDS_PREFIX = "hook.sends.";
/** The seventh review's ledger, one blob under one key: never read as entries, kept as a record this page cannot read. */
export const LEGACY_KEY = "hook.sends";
export const keyOf = (id: string): string => `${SENDS_PREFIX}${id}`;
/** How long a heartbeat holds, and how often the tab holding a promise writes it again. */
export const LIVE_MS = 15_000;
export const BEAT_MS = 5000;
const DAY_MS = 86_400_000;
const HASH_RE = /^0x[0-9a-fA-F]{64}$/;
const UINT_RE = /^\d+$/;
const ours = (key: string) => key === LEGACY_KEY || key.startsWith(SENDS_PREFIX);

let made = 0;
/** An id no other entry has: the time, a count of this page life, and a random part (another tab's count starts at 0 too). */
const newId = (): string => `${Date.now().toString(36)}-${(made++).toString(36)}-${Math.random().toString(36).slice(2, 12)}`;

/** The status, from the facts: an end decides; else refused with no hash; else an unlock that saw the hash the entry has; else pending. */
export function statusOf(f: SendFacts): SendStatus {
  if (f.end) return f.end.status === "success" ? "landed" : "refused";
  if (f.refused && !f.hash) return "refused";
  if (f.unlock && f.unlock.sawHash === f.hash) return "unlocked";
  return "pending";
}

const mergeLive = (a: Live | undefined, b: Live | undefined): Live | undefined => {
  if (!a) return b;
  if (!b) return a;
  if (a.tab === b.tab && (a.until === 0 || b.until === 0)) return { tab: a.tab, until: 0 };
  return b.until > a.until ? b : a;
};

const laterUnlock = (a: Unlock, b: Unlock): Unlock => {
  if (a.at !== b.at) return b.at > a.at ? b : a;
  return (b.sawHash ?? "") < (a.sawHash ?? "") ? b : a;
};

/** Two copies of one entry as one: `base` (the stored copy) first, each fact by its own rule; only ever adds facts. */
export function merge<T extends SendFacts>(base: T, other: SendFacts): T {
  const askedAt = base.askedAt === null ? other.askedAt : other.askedAt === null ? base.askedAt : Math.min(base.askedAt, other.askedAt);
  const end = base.end ?? other.end;
  const refused = base.refused || other.refused;
  // the latest press; two in one millisecond: the one that saw no hash (or the smaller hash), so the pick is the same in every order
  const unlock = !base.unlock ? other.unlock : !other.unlock ? base.unlock : laterUnlock(base.unlock, other.unlock);
  const live = mergeLive(base.live, other.live);
  const { end: _e, refused: _r, unlock: _u, live: _l, ...rest } = base;
  return {
    ...rest,
    hash: base.hash ?? other.hash,
    askedAt,
    at: Math.max(base.at, other.at),
    ...(end ? { end } : {}),
    ...(refused ? { refused: true as const } : {}),
    ...(unlock ? { unlock } : {}),
    ...(live ? { live } : {}),
  } as T;
}

/** An entry's facts as the mirror keeps them, in one fixed order (every bigint as a string): two copies with the same facts are the same text. */
export function textOf(f: SendFacts): string {
  const x: Record<string, unknown> = { id: f.id, kind: f.kind, chainId: f.chainId, account: f.account, hash: f.hash, askedAt: f.askedAt, at: f.at };
  if (f.end) x.end = { status: f.end.status, block: f.end.block.toString() };
  if (f.refused) x.refused = true;
  if (f.unlock) x.unlock = { at: f.unlock.at, sawHash: f.unlock.sawHash };
  if (f.live) x.live = { tab: f.live.tab, until: f.live.until };
  if (f.kind === "jar") x.call = { name: f.call.name, to: f.call.to, data: f.call.data, value: f.call.value.toString(), suffix: f.call.suffix, words: f.call.words };
  else x.voucher = f.voucher;
  return JSON.stringify(x);
}

/** One entry's facts read back from its text, or null when it is not a whole entry (then it is kept as text, never erased). */
export function entryOf(text: string): SendFacts | null {
  let x: Record<string, unknown>;
  try {
    x = JSON.parse(text) as Record<string, unknown>;
  } catch {
    return null;
  }
  if (!x || typeof x !== "object" || Array.isArray(x)) return null;
  const { id, chainId, account, hash, askedAt, at, kind } = x;
  if (typeof id !== "string" || typeof chainId !== "number" || typeof account !== "string" || typeof at !== "number") return null;
  const isHash = (h: unknown) => h === null || (typeof h === "string" && HASH_RE.test(h));
  if (!isHash(hash) || !(askedAt === null || typeof askedAt === "number")) return null;
  const e0 = x.end as { status?: unknown; block?: unknown } | undefined;
  let end: SendEnd | undefined;
  if (e0 !== undefined) {
    if (!e0 || (e0.status !== "success" && e0.status !== "reverted") || typeof e0.block !== "string" || !UINT_RE.test(e0.block)) return null;
    end = { status: e0.status, block: BigInt(e0.block) };
  }
  if (x.refused !== undefined && x.refused !== true) return null;
  const u0 = x.unlock as { at?: unknown; sawHash?: unknown } | undefined;
  if (u0 !== undefined && (!u0 || typeof u0.at !== "number" || !isHash(u0.sawHash))) return null;
  const l0 = x.live as { tab?: unknown; until?: unknown } | undefined;
  if (l0 !== undefined && (!l0 || typeof l0.tab !== "string" || typeof l0.until !== "number")) return null;
  const common: Common = {
    id,
    chainId,
    account: account.toLowerCase(),
    hash: hash as Hex | null,
    askedAt: askedAt as number | null,
    at,
    ...(end ? { end } : {}),
    ...(x.refused === true ? { refused: true as const } : {}),
    ...(u0 ? { unlock: { at: u0.at as number, sawHash: u0.sawHash as Hex | null } } : {}),
    ...(l0 ? { live: { tab: l0.tab as string, until: l0.until as number } } : {}),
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

/** An entry as a page reads it: its facts and what is derived from them. */
function viewOf(f: SendFacts): SendEntry {
  const status = statusOf(f);
  return { ...f, status, ...(!f.end && f.hash && f.unlock && f.unlock.sawHash !== f.hash ? { reopened: true as const } : {}), ...(f.end ? { block: f.end.block } : {}) } as SendEntry;
}
/** The facts of an entry a page holds (a view): what is derived is left out. */
function factsOf(e: SendEntry | SendFacts): SendFacts {
  const { status: _s, reopened: _r, block: _b, ...f } = e as SendEntry;
  return f as SendFacts;
}

/**
 * A ledger in memory, mirrored into `storage` (localStorage in the page). `listen` is handed a function to call when another tab changed
 * the mirror (the page's 'storage' event, with its key, or null for all). `now` is the clock (ms); `o.tab` this page life's name in the
 * heartbeats; `o.timer` the timer for heartbeats and for another tab's heartbeat running out.
 */
export function sendLedger(
  storage: () => KeyValue | null | undefined = () => null,
  listen?: (changed: (key?: string | null) => void) => void,
  now: () => number = Date.now,
  o: { tab?: string; timer?: Timer } = {},
): Ledger {
  const tab = o.tab ?? newId();
  const timer: Timer =
    o.timer ??
    ((fn, ms) => {
      const h = setTimeout(fn, ms);
      return () => clearTimeout(h);
    });
  const mem = new Map<string, SendFacts>();
  /** keys of the mirror this tab could not read, with their raw text: never rewritten, removed only by their own unlock */
  const junk = new Map<string, string>();
  /** entries whose wallet promise (or voucher read) this tab holds, each with its heartbeat's stop */
  const holding = new Map<string, () => void>();
  /** the last facts of every entry this tab holds: what its hash is written onto, should the entry be pruned meanwhile */
  const held = new Map<string, SendFacts>();
  /** resolved entries this tab showed: in no list of this tab any more */
  const shownHere = new Set<string>();
  const fns = new Set<() => void>();
  let loaded = false;
  let expiry: (() => void) | null = null;

  // every use is inside a try: a storage that is missing, blocked or broken is only that
  const box = (): KeyValue | null => {
    try {
      return storage() ?? null;
    } catch {
      return null;
    }
  };
  // Resolved and a day old: gone from memory and storage. Every tab decides it from the facts alone, never from what it holds itself, so two
  // tabs never disagree about a prune (a holder that wrote back what another tab removed would be answered by another removal, for good).
  // A tab holding a promise keeps its entry fresh with every heartbeat, and keeps its facts aside (`held`) for the hash that may still come.
  const stale = (f: SendFacts) => statusOf(f) !== "pending" && f.at < now() - DAY_MS;
  // An entry storage lacks: written back when it is pending and either has a hash or changed within the day. A copy that is older than a
  // day and has no hash is one this tab missed news of (the tab that removed it saw it resolved a day before): it is dropped here too, never
  // brought back with fewer facts than the one removed. A hash is always brought back.
  const keep = (f: SendFacts) => statusOf(f) === "pending" && (f.hash !== null || f.at >= now() - DAY_MS);
  const put = (s: KeyValue, f: SendFacts) => {
    try {
      s.setItem(keyOf(f.id), textOf(f));
    } catch {
      // a convenience only
    }
  };
  const remove = (s: KeyValue, key: string) => {
    try {
      s.removeItem?.(key);
    } catch {
      // a convenience only
    }
  };
  /** the mirror's keys that are ours; with no way to list them, the ones this tab knows */
  const keys = (s: KeyValue): string[] => {
    if (typeof s.key !== "function" || typeof s.length !== "number") return [...[...mem.keys()].map(keyOf), ...junk.keys()];
    const out: string[] = [];
    for (let i = 0; i < s.length; i++) {
      const k = s.key(i);
      if (k && ours(k)) out.push(k);
    }
    return out;
  };

  // The mirror into memory, key by key (all of them, or one): each stored copy merged with this tab's (the stored copy first), written back
  // when this tab knows a fact it lacks; an entry storage lacks is written back unless it is resolved and a day old (then it is gone from
  // both); a key that cannot be read is kept as text. Says whether anything changed here.
  const pull = (only?: string | null): boolean => {
    const s = box();
    if (!s) return false;
    let list: string[];
    try {
      list = only ? [only] : keys(s);
    } catch {
      return false;
    }
    let changed = false;
    const seen = new Set<string>();
    for (const key of list) {
      let raw: string | null;
      try {
        raw = s.getItem(key);
      } catch {
        seen.add(key);
        continue;
      }
      if (raw === null) continue;
      seen.add(key);
      const e = key === LEGACY_KEY ? null : entryOf(raw);
      if (!e || keyOf(e.id) !== key) {
        if (junk.get(key) !== raw) changed = true;
        junk.set(key, raw);
        continue;
      }
      if (junk.delete(key)) changed = true;
      const mine = mem.get(e.id);
      const m = mine ? merge(e, mine) : e;
      if (holding.has(e.id)) held.set(e.id, m);
      if (stale(m)) {
        if (mine) changed = true;
        mem.delete(e.id);
        remove(s, key);
        continue;
      }
      const text = textOf(m);
      if (!mine || textOf(mine) !== text) changed = true;
      mem.set(e.id, m);
      if (text !== textOf(e)) put(s, m);
    }
    const inList = new Set(list);
    for (const key of [...junk.keys()]) {
      if (inList.has(key) && !seen.has(key)) {
        junk.delete(key);
        changed = true;
      }
    }
    for (const [id, f] of [...mem]) {
      const key = keyOf(id);
      if ((only && key !== only) || seen.has(key)) continue;
      if (keep(f)) put(s, f);
      else {
        mem.delete(id);
        changed = true;
      }
    }
    return changed;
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
  // another tab's heartbeat that runs out with no write: this tab is told then
  const watchExpiry = () => {
    expiry?.();
    expiry = null;
    const t = now();
    let next = Infinity;
    for (const f of mem.values()) if (f.live && f.live.tab !== tab && f.live.until > t && statusOf(f) === "pending") next = Math.min(next, f.live.until);
    if (next === Infinity) return;
    try {
      expiry = timer(() => {
        expiry = null;
        tell();
        watchExpiry();
      }, next - t + 1);
    } catch {
      // no timer: the next change tells
    }
  };
  const load = () => {
    if (loaded) return;
    loaded = true;
    pull();
    watchExpiry();
  };
  // one entry's change: its key read first and merged with memory, the change added (facts only), written back alone
  const write = (id: string, change: (f: SendFacts) => SendFacts, o2: { base?: SendFacts; quiet?: boolean } = {}): SendEntry | undefined => {
    load();
    pull(keyOf(id));
    const cur = mem.get(id) ?? o2.base ?? held.get(id);
    if (!cur) return undefined;
    const next = merge({ ...change(cur), at: Math.max(now(), cur.at) }, cur);
    mem.set(id, next);
    if (holding.has(id)) held.set(id, next);
    const s = box();
    if (s) put(s, next);
    watchExpiry();
    if (!o2.quiet) tell();
    return viewOf(next);
  };
  const setLive = (id: string, until: number) => void write(id, (f) => ({ ...f, live: { tab, until } }), { quiet: true });
  // this tab holds the entry's promise: its heartbeat now and every BEAT_MS (only with a storage another tab could read)
  const hold = (id: string) => {
    if (holding.has(id)) return;
    let stop = () => {};
    holding.set(id, () => stop());
    const f = mem.get(id);
    if (f) held.set(id, f);
    const beat = () => {
      if (!holding.has(id)) return;
      setLive(id, now() + LIVE_MS);
      if (!box()) return;
      try {
        stop = timer(beat, BEAT_MS);
      } catch {
        // no timer: the heartbeat runs out, and the entry reads as not live anywhere
      }
    };
    beat();
  };
  const release = (id: string) => {
    const stop = holding.get(id);
    if (!stop) return;
    stop();
    setLive(id, 0);
    holding.delete(id);
    held.delete(id);
  };
  try {
    listen?.((key) => {
      if (key !== null && key !== undefined && !ours(key)) return;
      if (!loaded) {
        load();
        return tell();
      }
      const changed = pull(key ?? null);
      watchExpiry();
      if (changed) tell();
    });
  } catch {
    // no live news from other tabs: a reload still reads them
  }

  const list = (chainId: number, account: string, kind?: SendKind): SendEntry[] => {
    load();
    const who = account.toLowerCase();
    return [...mem.values()]
      .filter((f) => f.chainId === chainId && f.account === who && (!kind || f.kind === kind) && !stale(f))
      .map(viewOf)
      .filter((e) => !(shownHere.has(e.id) && e.status !== "pending"))
      .sort((a, b) => (a.askedAt ?? a.at) - (b.askedAt ?? b.at));
  };
  const ledger: Ledger = {
    list,
    pending: (chainId, account, kind) => list(chainId, account, kind).filter((e) => e.status === "pending"),
    locked: (chainId, account, kind) => list(chainId, account, kind).some((e) => e.status === "pending") || junk.size > 0,
    get(id) {
      load();
      const f = id ? mem.get(id) : undefined;
      return f ? viewOf(f) : undefined;
    },
    fresh() {
      load();
      if (pull()) tell();
      watchExpiry();
    },
    open(op) {
      load();
      const t = now();
      const common = { id: newId(), chainId: op.chainId, account: op.account.toLowerCase(), hash: null, askedAt: op.asked ? t : null, at: t };
      const f: SendFacts = op.kind === "jar" ? { ...common, kind: "jar", call: op.call } : { ...common, kind: "claim", voucher: op.voucher };
      mem.set(f.id, f);
      const s = box();
      if (s) put(s, f);
      hold(f.id);
      tell();
      return viewOf(mem.get(f.id)!);
    },
    asked(id) {
      write(id, (f) => (f.askedAt === null ? { ...f, askedAt: now() } : f));
      hold(id);
    },
    answered: (id) => release(id),
    isLive: (id) => !!id && holding.has(id),
    liveElsewhere(id) {
      const f = id ? mem.get(id) : undefined;
      return !!f?.live && f.live.tab !== tab && f.live.until > now();
    },
    hashed(e, hash) {
      const id = typeof e === "string" ? e : e.id;
      const base = typeof e === "object" && "kind" in e ? factsOf(e as SendEntry) : undefined;
      return write(id, (f) => (f.hash ? f : { ...f, hash, askedAt: f.askedAt ?? now() }), { base });
    },
    resolve(id, status, end) {
      if (!id) return;
      if (end) write(id, (f) => (f.end ? f : { ...f, end }));
      else if (status === "refused") write(id, (f) => (f.hash ? f : { ...f, refused: true }));
    },
    unlock(id, saw) {
      if (!id) return undefined;
      load();
      pull(keyOf(id));
      const f = mem.get(id);
      if (!f) return undefined;
      // the press saw another hash than the entry holds now (a hash that came after the page drew it): nothing is unlocked
      if (f.hash !== saw || statusOf(f) !== "pending") {
        tell();
        return viewOf(f);
      }
      return write(id, (x) => ({ ...x, unlock: { at: Math.max(now(), (x.unlock?.at ?? 0) + 1), sawHash: saw } }));
    },
    drop(id) {
      if (!id) return;
      release(id);
      ledger.resolve(id, "refused");
    },
    shown(id) {
      const e = ledger.get(id);
      if (!e || e.status === "pending") return;
      for (const x of list(e.chainId, e.account, e.kind)) if (x.status !== "pending") shownHere.add(x.id);
      shownHere.add(e.id);
      tell();
    },
    unreadable() {
      load();
      return [...junk.keys()];
    },
    forget(key) {
      load();
      if (!junk.has(key)) return;
      const s = box();
      if (s) remove(s, key);
      junk.delete(key);
      tell();
    },
    leave() {
      for (const [id, stop] of [...holding]) {
        stop();
        holding.set(id, () => {});
        setLive(id, 0);
      }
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
    on.call(globalThis, "storage", (e) => changed(e?.key ?? null));
  },
);
{
  // the page going away: its heartbeats end at once, so another tab (or this page loaded again) need not wait for them to run out
  const on = (globalThis as { addEventListener?: (type: string, fn: () => void) => void }).addEventListener;
  if (typeof on === "function") on.call(globalThis, "pagehide", () => SENDS.leave());
}
