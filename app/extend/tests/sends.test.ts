// THE LEDGER OF PENDING SENDS (extend/sends.ts, eighth review of G-D4, 2026-11-24): one localStorage key per entry, each entry a set of
// facts merged by its own rule (a merge that only ever adds facts), its status derived from them, a heartbeat for which tab still holds a
// wallet's promise, "shown" kept in each tab's own memory. Two or three tabs are modelled as Chrome runs them: each tab reads its own copy
// of localStorage, brought up to date only when that tab's 'storage' event arrives, and events can come late, out of order, or never
// (a final sync then brings every tab up to date). No network.

import { type Hex } from "viem";
import { describe, expect, it } from "vitest";
import { ASK_UNLOCK_MS, BEAT_MS, CHANNEL_NAME, LEGACY_KEY, LIVE_MS, PROBE_KEY, SENDS_PREFIX, SETTLE_MS, entryOf, graveOf, graveText, isRefusal, keyOf, merge, sendLedger, statusOf, textOf, type Ledger, type SendFacts, type Voucher } from "../sends";
import { tracked } from "../wallet";
import { readOurs, stripComments } from "./helpers";

const A = "0x00000000000000000000000000000000000000E1";
const B = "0x00000000000000000000000000000000000000E3";
const H1: Hex = `0x${"44".repeat(32)}`;
const H2: Hex = `0x${"66".repeat(32)}`;
const call = { name: "tip", to: A, data: "0x1234", value: 10n ** 16n, suffix: null, words: "w" } as never;
const voucher = { ok: true, again: true, step: { to: A, data: "0xabcd" } } as Voucher;
const T0 = 1_700_000_000_000;

/** A plain localStorage of one tab (or of every tab, the same map): keys, length, getItem, setItem, removeItem. */
const storageOf = (box = new Map<string, string>()) => ({
  box,
  s: {
    get length() {
      return box.size;
    },
    key: (i: number) => [...box.keys()][i] ?? null,
    getItem: (k: string) => box.get(k) ?? null,
    setItem: (k: string, x: string) => void box.set(k, x),
    removeItem: (k: string) => void box.delete(k),
  },
});

type Tab = {
  name: string;
  l: Ledger;
  q: { key: string; value: string | null }[];
  /** the next event (or the one at `i`: out of order) reaches this tab */
  deliver(i?: number): void;
  deliverAll(): void;
  /** an event this tab never gets */
  lose(i?: number): void;
  /** this tab's copy of localStorage is brought up to date, and it hears of it */
  sync(): void;
  told: number;
};

/** Tabs over one disk, as Chrome runs them: each tab its own cache, updated only by its delivered events; one clock and fake timers. */
function world(start = T0) {
  const disk = new Map<string, string>();
  let t = start;
  let writes = 0;
  const timers: { at: number; fn: () => void; dead: boolean }[] = [];
  const timer = (fn: () => void, ms: number) => {
    const x = { at: t + ms, fn, dead: false };
    timers.push(x);
    return () => void (x.dead = true);
  };
  const tabs: Tab[] = [];
  // a tab's own timers: `every` (a throttled tab: its timers run only on that boundary, as Chrome runs a tab hidden for 5 minutes once a
  // minute), `late` (each timer runs that much late)
  const timerOf =
    (o: { every?: number; late?: () => number }) =>
    (fn: () => void, ms: number) => {
      let at = t + ms + (o.late?.() ?? 0);
      if (o.every) at = Math.ceil(at / o.every) * o.every;
      const x = { at, fn, dead: false };
      timers.push(x);
      return () => void (x.dead = true);
    };
  const tab = (name: string, o: { every?: number; late?: () => number } = {}): Tab => {
    let cache = new Map(disk);
    let on: (key?: string | null) => void = () => {};
    const me = { name, q: [] as Tab["q"], told: 0 } as Tab;
    const tell = (key: string, value: string | null) => {
      writes++;
      for (const o of tabs) if (o !== me) o.q.push({ key, value });
    };
    const s = {
      get length() {
        return cache.size;
      },
      key: (i: number) => [...cache.keys()][i] ?? null,
      getItem: (k: string) => cache.get(k) ?? null,
      setItem(k: string, v: string) {
        disk.set(k, v);
        cache.set(k, v);
        tell(k, v);
      },
      removeItem(k: string) {
        disk.delete(k);
        cache.delete(k);
        tell(k, null);
      },
    };
    me.l = sendLedger(() => s, (f) => (on = f), () => t, { tab: name, timer: o.every || o.late ? timerOf(o) : timer });
    me.l.subscribe(() => void me.told++);
    me.deliver = (i = 0) => {
      const [e] = me.q.splice(i, 1);
      if (!e) return;
      if (e.value === null) cache.delete(e.key);
      else cache.set(e.key, e.value);
      on(e.key);
    };
    me.deliverAll = () => {
      while (me.q.length) me.deliver(0);
    };
    me.lose = (i = 0) => void me.q.splice(i, 1);
    me.sync = () => {
      me.q.length = 0;
      cache = new Map(disk);
      on(null);
    };
    tabs.push(me);
    return me;
  };
  // every event delivered; tabs that never agree (each event answered by another write) fail here, never run on
  const settle = () => {
    let n = 0;
    while (tabs.some((x) => x.q.length)) {
      for (const x of tabs) {
        while (x.q.length) {
          if (++n > 5000) throw new Error("the tabs never stopped writing");
          x.deliver(0);
        }
      }
    }
  };
  /** every tab up to date and every write-back delivered, until a round writes nothing */
  const syncAll = () => {
    for (let r = 0; r < 20; r++) {
      const before = writes;
      for (const x of tabs) x.sync();
      settle();
      if (writes === before) return;
    }
    throw new Error("the tabs never stopped writing");
  };
  // a long jump fires an overdue timer once, late (as a browser throttles a tab in the background), not once per beat of the whole day
  const advance = (ms: number) => {
    const end = t + ms;
    for (;;) {
      const due = timers.filter((x) => !x.dead && x.at <= end).sort((a, b) => a.at - b.at)[0];
      if (!due) break;
      t = Math.max(t, due.at, end - 4 * BEAT_MS);
      due.dead = true;
      due.fn();
    }
    t = end;
  };
  return { disk, tab, tabs, settle, syncAll, advance, now: () => t, kill: (x: Tab) => void tabs.splice(tabs.indexOf(x), 1), stopTimers: () => timers.forEach((x) => (x.dead = true)) };
}

const facts = (over: Partial<SendFacts> = {}): SendFacts => ({ id: "x", kind: "jar", chainId: 1, account: A.toLowerCase(), hash: null, askedAt: T0, at: T0, call, ...over }) as SendFacts;

describe("the merge laws: each fact by its own rule, so the order of writes cannot matter", () => {
  it("a hash, once there, is never null again, from either side; two different hashes cannot happen, and the stored one (the first) is kept", () => {
    expect(merge(facts(), facts({ hash: H1 })).hash).toBe(H1);
    expect(merge(facts({ hash: H1 }), facts()).hash).toBe(H1);
    expect(merge(facts({ hash: H1 }), facts({ hash: H2 })).hash).toBe(H1);
  });

  it("the final receipt, once set, is kept from either side", () => {
    const end = { status: "success" as const, block: 9n };
    expect(merge(facts(), facts({ end })).end).toEqual(end);
    expect(merge(facts({ end }), facts()).end).toEqual(end);
  });

  it("refused (the wallet refused, with no hash) is kept from either side", () => {
    expect(merge(facts(), facts({ refused: true })).refused).toBe(true);
    expect(merge(facts({ refused: true }), facts()).refused).toBe(true);
  });

  it("the unlock: the latest press is kept, whichever side holds it", () => {
    const early = { at: T0 + 1, sawHash: null };
    const late = { at: T0 + 2, sawHash: H1 };
    expect(merge(facts({ unlock: early }), facts({ unlock: late })).unlock).toEqual(late);
    expect(merge(facts({ unlock: late }), facts({ unlock: early })).unlock).toEqual(late);
    expect(merge(facts(), facts({ unlock: early })).unlock).toEqual(early);
    // two presses in one millisecond: the one that saw no hash, whichever side holds it
    const tie = { at: T0 + 2, sawHash: null };
    expect(merge(facts({ unlock: late }), facts({ unlock: tie })).unlock).toEqual(tie);
    expect(merge(facts({ unlock: tie }), facts({ unlock: late })).unlock).toEqual(tie);
  });

  it("askedAt is set once: a null never replaces it, from either side", () => {
    expect(merge(facts({ askedAt: null }), facts({ askedAt: 5 })).askedAt).toBe(5);
    expect(merge(facts({ askedAt: 5 }), facts({ askedAt: null })).askedAt).toBe(5);
  });

  it("live, per tab: a tab's cleared heartbeat (until 0) is final for that tab; otherwise the later 'until' is kept; two tabs' beats are both kept", () => {
    expect(merge(facts({ live: { a: 50 } }), facts({ live: { a: 0 } })).live).toEqual({ a: 0 });
    expect(merge(facts({ live: { a: 0 } }), facts({ live: { a: 50 } })).live).toEqual({ a: 0 });
    expect(merge(facts({ live: { a: 50 } }), facts({ live: { a: 70 } })).live).toEqual({ a: 70 });
    expect(merge(facts({ live: { a: 70 } }), facts({ live: { a: 50 } })).live).toEqual({ a: 70 });
    expect(merge(facts(), facts({ live: { a: 70 } })).live).toEqual({ a: 70 });
    expect(merge(facts({ live: { a: 70 } }), facts({ live: { b: 0 } })).live).toEqual({ a: 70, b: 0 });
    // the eighth build's one heartbeat {tab, until} is read as that tab's
    expect(entryOf(textOf(facts()).replace(/}$/, ',"live":{"tab":"a","until":9}}'))?.live).toEqual({ a: 9 });
  });

  it("the last change's time is the later one, for the 24-hour prune", () => {
    expect(merge(facts({ at: 1 }), facts({ at: 9 })).at).toBe(9);
    expect(merge(facts({ at: 9 }), facts({ at: 1 })).at).toBe(9);
  });

  it("the merge is a join: the same in any order, any grouping, and twice the same as once (seeded, 2000 cases)", () => {
    let seed = 7;
    const rnd = () => ((seed = (seed * 1_103_515_245 + 12_345) % 2 ** 31) / 2 ** 31);
    const pick = <T>(xs: T[]): T => xs[Math.floor(rnd() * xs.length)]!;
    const one = (): SendFacts =>
      facts({
        hash: pick([null, H1]),
        askedAt: pick([null, 5]),
        at: pick([1, 2, 3]),
        ...(rnd() < 0.5 ? { end: { status: "success" as const, block: 9n } } : {}),
        ...(rnd() < 0.5 ? { refused: true as const } : {}),
        ...(rnd() < 0.5 ? { unlock: { at: pick([1, 2, 3, 4]), sawHash: pick([null, H1]) } } : {}),
        // two tabs' heartbeats (the words-tests counterexample needs a second tab name)
        ...(rnd() < 0.6 ? { live: Object.fromEntries([["a", pick([0, 10, 20])], ...(rnd() < 0.5 ? [["b", pick([0, 3, 20])]] : [])]) } : {}),
      });
    // two presses in one millisecond included: the tie goes to the press that saw no hash, in any order
    for (let i = 0; i < 2000; i++) {
      const [a, b, c] = [one(), one(), one()];
      expect(textOf(merge(a, b))).toBe(textOf(merge(b, a)));
      expect(textOf(merge(merge(a, b), c))).toBe(textOf(merge(a, merge(b, c))));
      expect(textOf(merge(a, a))).toBe(textOf(a));
    }
  });
});

describe("the status is derived from the facts, never stored", () => {
  it("a final receipt decides: landed or refused by its own status", () => {
    expect(statusOf(facts({ hash: H1, end: { status: "success", block: 1n } }))).toBe("landed");
    expect(statusOf(facts({ hash: H1, end: { status: "reverted", block: 1n } }))).toBe("refused");
    expect(statusOf(facts({ hash: H1, unlock: { at: 1, sawHash: H1 }, end: { status: "success", block: 1n } }))).toBe("landed");
  });
  it("refused with no hash is refused; a hash beside it keeps the send pending", () => {
    expect(statusOf(facts({ refused: true }))).toBe("refused");
    expect(statusOf(facts({ refused: true, hash: H1 }))).toBe("pending");
  });
  it("unlocked only when the unlock saw the hash the entry has (none and none included); an unlock that saw no hash never unlocks a hashed send", () => {
    expect(statusOf(facts({ unlock: { at: 1, sawHash: null } }))).toBe("unlocked");
    expect(statusOf(facts({ hash: H1, unlock: { at: 1, sawHash: H1 } }))).toBe("unlocked");
    expect(statusOf(facts({ hash: H1, unlock: { at: 1, sawHash: null } }))).toBe("pending");
    expect(statusOf(facts())).toBe("pending");
    expect(statusOf(facts({ hash: H1 }))).toBe("pending");
  });
  it("the stored text holds facts only: no status, no 'shown'", () => {
    const l = sendLedger();
    const e = l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    const text = textOf(l.get(e.id)!);
    expect(text).not.toMatch(/"status"|"shown"|"reopened"/);
    expect(entryOf(text)).toMatchObject({ id: e.id, hash: null });
  });
});

describe("one key per entry: a save writes only the entries that changed", () => {
  it("each entry is its own key hook.sends.<id>; a write touches only its own key", () => {
    const { box, s } = storageOf();
    const set: string[] = [];
    const spy = { ...s, get length() {
      return box.size;
    }, setItem: (k: string, x: string) => {
      set.push(k);
      s.setItem(k, x);
    } };
    const l = sendLedger(() => spy);
    const one = l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    const two = l.open({ chainId: 1, account: B, kind: "jar", call, asked: true });
    expect([...box.keys()].sort()).toEqual([keyOf(one.id), keyOf(two.id)].sort());
    expect(keyOf(one.id)).toBe(`${SENDS_PREFIX}${one.id}`);
    set.length = 0;
    l.hashed(two.id, H2);
    expect(new Set(set)).toEqual(new Set([keyOf(two.id)]));
  });

  it("a save of one tab never erases another tab's send, though that tab's copy of storage was out of date (the ledger review's lost.ts)", () => {
    const w = world();
    const a = w.tab("A");
    const b = w.tab("B");
    const x = b.l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    b.l.hashed(x.id, H1);
    // tab A, before B's change reaches it, presses Claim
    a.l.open({ chainId: 1, account: B, kind: "claim", voucher, asked: false });
    w.settle();
    expect(entryOf(w.disk.get(keyOf(x.id))!)).toMatchObject({ hash: H1 });
    const reload = w.tab("B2");
    expect(reload.l.locked(1, A)).toBe(true);
    expect(reload.l.get(x.id)).toMatchObject({ status: "pending", hash: H1 });
  });

  it("a key under hook.sends. that cannot be read counts as a lock, is never rewritten or erased, and only its own unlock removes it", () => {
    const { box, s } = storageOf(new Map([[`${SENDS_PREFIX}spoiled`, "{not json"]]));
    const l = sendLedger(() => s);
    expect(l.unreadable()).toEqual([`${SENDS_PREFIX}spoiled`]);
    expect(l.locked(1, A)).toBe(true);
    expect(l.locked(1301, B, "claim")).toBe(true);
    const e = l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    l.hashed(e.id, H1);
    l.resolve(e.id, "landed", { status: "success", block: 3n });
    expect(box.get(`${SENDS_PREFIX}spoiled`)).toBe("{not json");
    l.forget(`${SENDS_PREFIX}other`, "{not json");
    expect(box.has(`${SENDS_PREFIX}spoiled`)).toBe(true);
    l.forget(`${SENDS_PREFIX}spoiled`, "{not json");
    expect(box.has(`${SENDS_PREFIX}spoiled`)).toBe(false);
    expect(box.has(keyOf(e.id))).toBe(true);
    expect(l.locked(1, A)).toBe(false);
  });

  it("an entry whose text is spoiled (a value that is not an integer) is unreadable, beside readable ones that still lock their own wallet", () => {
    const { box, s } = storageOf();
    const one = sendLedger(() => s);
    const e = one.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    const f = one.open({ chainId: 1, account: B, kind: "jar", call, asked: true });
    one.hashed(f.id, H2);
    box.set(keyOf(e.id), box.get(keyOf(e.id))!.replace('"value":"10000000000000000"', '"value":"1.5"'));
    const tab = sendLedger(() => s);
    expect(tab.get(e.id)).toBeUndefined();
    expect(tab.unreadable()).toEqual([keyOf(e.id)]);
    expect(tab.pending(1, B).map((x) => x.hash)).toEqual([H2]);
    expect(tab.locked(1, A)).toBe(true);
  });

  it("a storage that is missing, throws or holds junk: the ledger works in memory", () => {
    for (const bad of [
      () => {
        throw new Error("SecurityError");
      },
      () => ({
        length: 1,
        key: () => `${SENDS_PREFIX}x`,
        getItem: () => {
          throw new Error("blocked");
        },
        setItem: () => {},
      }),
      () => ({
        length: 1,
        key: () => {
          throw new Error("blocked");
        },
        getItem: () => {
          throw new Error("blocked");
        },
        setItem: () => {
          throw new Error("QuotaExceededError");
        },
      }),
      () => null,
    ]) {
      const l = sendLedger(bad as never);
      const e = l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
      l.hashed(e.id, H1);
      expect(l.locked(1, A)).toBe(true);
      l.resolve(e.id, "landed", { status: "success", block: 3n });
      expect(l.locked(1, A)).toBe(false);
    }
  });
});

describe("the reviewers' races, each now held", () => {
  it("money-network two-tabs: B's unlock from memory that has not heard of A's hash leaves the send pending, with its hash, in every tab", () => {
    const w = world();
    const a = w.tab("A");
    const b = w.tab("B");
    const x = a.l.open({ chainId: 1, account: B, kind: "claim", voucher, asked: false });
    a.l.asked(x.id);
    w.settle();
    // A's page is frozen (the back/forward cache) past its heartbeat and B's minute: B may offer the unlock
    a.l.leave(true);
    w.advance(LIVE_MS + 1);
    w.settle();
    a.l.hashed(x.id, H1);
    // B has not heard of the hash: its unlock and shown, from that memory
    b.l.unlock(x.id, null);
    b.l.shown(x.id);
    w.settle();
    for (const t of [a, b, w.tab("fresh")]) {
      expect(t.l.get(x.id)).toMatchObject({ status: "pending", hash: H1, reopened: true });
      expect(t.l.locked(1, B, "claim")).toBe(true);
    }
  });

  it("ledger r2tick R1: an unlock made before the other tab's hash event arrives never erases the hash, and the send is marked reopened", () => {
    const w = world();
    const a = w.tab("A");
    const b = w.tab("B");
    const x = a.l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    w.advance(5);
    b.deliverAll();
    a.l.leave(true);
    w.advance(LIVE_MS + 1);
    w.settle();
    a.l.hashed(x.id, H1);
    w.advance(5);
    b.l.unlock(x.id, null);
    b.l.shown(x.id);
    w.settle();
    for (const t of [a, b, w.tab("reload")]) expect(t.l.get(x.id)).toMatchObject({ status: "pending", hash: H1, reopened: true });
    expect(a.l.locked(1, A)).toBe(true);
  });

  it("ledger races R3: the same millisecond everywhere (a clock that does not move) changes nothing: the tabs agree, pending with the hash", () => {
    const w = world();
    const a = w.tab("A");
    const b = w.tab("B");
    const x = a.l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    b.deliverAll();
    a.l.hashed(x.id, H1);
    b.l.unlock(x.id, null);
    w.settle();
    expect(textOf(a.l.get(x.id)!)).toBe(textOf(b.l.get(x.id)!));
    expect(a.l.get(x.id)).toMatchObject({ status: "pending", hash: H1 });
    expect(b.l.get(x.id)).toMatchObject({ status: "pending", hash: H1 });
  });

  it("words-tests samems: with a clock that never moves, a tab that heard of the open hears of the hash too", () => {
    const w = world();
    const a = w.tab("A");
    const b = w.tab("B");
    const x = a.l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    b.deliverAll();
    a.l.hashed(x.id, H1);
    b.deliverAll();
    expect(b.l.get(x.id)?.hash).toBe(H1);
  });

  it("words-tests tabs-end: another tab learns how a send ended, though the tab that saw it end marked it shown", () => {
    const w = world();
    const a = w.tab("A");
    const b = w.tab("B");
    const x = a.l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    a.l.hashed(x.id, H1);
    w.settle();
    expect(b.l.list(1, A, "jar").map((e) => e.status)).toEqual(["pending"]);
    a.l.resolve(x.id, "landed", { status: "success", block: 91n });
    a.l.shown(x.id);
    w.settle();
    expect(a.l.list(1, A, "jar")).toEqual([]);
    expect(b.l.list(1, A, "jar").find((e) => e.id === x.id)).toMatchObject({ status: "landed", block: 91n });
    expect(b.l.locked(1, A, "jar")).toBe(false);
  });

  it("words-tests lost-race: an unlock pressed from the render before the hash came does not unlock: the re-read finds the hash and keeps it pending, also after a reload", () => {
    const w = world();
    const a = w.tab("A");
    const b = w.tab("B");
    const x = a.l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    w.settle();
    a.l.hashed(x.id, H1);
    w.settle();
    // B's LostLine was drawn with no hash: its press says so
    expect(b.l.unlock(x.id, null)).toMatchObject({ status: "pending", hash: H1 });
    w.settle();
    expect(b.l.locked(1, A, "jar")).toBe(true);
    expect(a.l.get(x.id)).toMatchObject({ status: "pending", hash: H1 });
    expect(a.l.get(x.id)?.unlock).toBeUndefined();
    expect(w.tab("reload").l.locked(1, A, "jar")).toBe(true);
  });

  it("money-network two-asks: a tab that reads storage before it asks sees the other tab's send, though its event has not run yet", () => {
    // one storage both tabs read at once; B's 'storage' listener has not run yet (it is never called here)
    const { s } = storageOf();
    const a = sendLedger(() => s);
    const b = sendLedger(() => s, () => {});
    b.list(1, A);
    const e = a.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    expect(b.locked(1, A, "jar")).toBe(false);
    // ask() reads storage again first
    b.fresh();
    expect(b.locked(1, A, "jar")).toBe(true);
    expect(b.get(e.id)?.status).toBe("pending");
  });

  it("every write reads its key first: a tab whose 'storage' event has not run writes the merge, never its memory alone, and its unlock sees the hash", () => {
    const { box, s } = storageOf();
    const a = sendLedger(() => s);
    const b = sendLedger(() => s, () => {});
    const e = a.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    b.fresh();
    a.hashed(e.id, H1);
    // B has not heard of the hash: its own write of another fact keeps it
    b.resolve(e.id, "refused");
    expect(entryOf(box.get(keyOf(e.id))!)).toMatchObject({ hash: H1 });
    expect(entryOf(box.get(keyOf(e.id))!)?.refused).toBeUndefined();
    // and its unlock pressed where no hash was shown writes nothing
    const f = a.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    b.fresh();
    a.hashed(f.id, H2);
    expect(b.unlock(f.id, null)).toMatchObject({ status: "pending", hash: H2 });
    expect(entryOf(box.get(keyOf(f.id))!)?.unlock).toBeUndefined();
  });

  it("words-tests M8: an unlocked send whose wallet promise is still held: its hash after 25 hours makes it pending and reopened in every tab, though a tab whose copy of storage was a day old pruned it meanwhile", () => {
    const w = world();
    const a = w.tab("A");
    const x = a.l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    const b = w.tab("B");
    // A's page frozen past its heartbeat and B's minute (from when B first saw it): B's unlock is offered
    b.l.fresh();
    a.l.leave(true);
    w.settle();
    w.advance(LIVE_MS + 1);
    w.settle();
    b.l.unlock(x.id, null);
    w.settle();
    expect(b.l.get(x.id)?.status).toBe("unlocked");
    w.advance(25 * 3_600_000);
    // B reads its own copy of storage, a day old (the holder's heartbeats have not reached it): it prunes the unlocked send
    b.l.fresh();
    w.settle();
    a.l.hashed(x.id, H1);
    w.syncAll();
    for (const t of [a, b, w.tab("reload")]) expect(t.l.get(x.id)).toMatchObject({ status: "pending", hash: H1, reopened: true });
    expect(b.l.locked(1, A)).toBe(true);
  });

  it("a send this tab still holds with no heartbeat (its page hidden for a day, then shown again), unlocked and pruned by another tab: never written back over the prune, and its hash after all still comes back", () => {
    const w = world();
    const a = w.tab("A");
    const b = w.tab("B");
    const x = a.l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    // its own unlock waits a minute after the ask (tenth review)
    w.advance(ASK_UNLOCK_MS);
    expect(a.l.unlock(x.id, null)?.status).toBe("unlocked");
    a.l.leave();
    w.settle();
    w.advance(25 * 3_600_000);
    b.l.fresh();
    w.settle();
    a.l.fresh();
    w.settle();
    expect(graveOf(w.disk.get(keyOf(x.id)) ?? "")).toMatchObject({ id: x.id, hash: null });
    a.l.hashed(x.id, H1);
    w.settle();
    for (const t of [a, b]) expect(t.l.get(x.id)).toMatchObject({ status: "pending", hash: H1, reopened: true });
  });

  it("a send pruned a day after it resolved is not brought back by a tab that missed its news, and a hash another tab still holds is", () => {
    const w = world();
    const a = w.tab("A");
    const b = w.tab("B");
    const x = a.l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    w.settle();
    a.l.hashed(x.id, H1);
    a.l.answered(x.id);
    a.l.unlock(x.id, H1);
    // B never hears of the hash or the unlock
    b.q.length = 0;
    w.advance(25 * 3_600_000);
    a.l.fresh();
    expect(graveOf(w.disk.get(keyOf(x.id)) ?? "")).toMatchObject({ id: x.id, hash: H1 });
    w.syncAll();
    expect(graveOf(w.disk.get(keyOf(x.id)) ?? "")).toMatchObject({ id: x.id, hash: H1 });
    expect(b.l.get(x.id)).toBeUndefined();
    expect(b.l.locked(1, A)).toBe(false);
    // the other way: the tab that removes it never heard of the hash, the tab that holds the hash brings it back
    const c = w.tab("C");
    const d = w.tab("D");
    const y = c.l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    w.settle();
    c.l.hashed(y.id, H2);
    c.l.answered(y.id);
    d.q.length = 0;
    // D last heard of C's ask before the hash; a minute and a half later its unlock is offered
    w.advance(LIVE_MS + 1);
    expect(d.l.unlock(y.id, null)?.status).toBe("unlocked");
    c.q.length = 0;
    w.advance(25 * 3_600_000);
    d.l.fresh();
    expect(graveOf(w.disk.get(keyOf(y.id)) ?? "")).toMatchObject({ id: y.id, hash: null });
    w.syncAll();
    // the unlock went with the removed copy: the send is held again by its hash
    for (const t of [c, d]) expect(t.l.get(y.id)).toMatchObject({ status: "pending", hash: H2 });
    expect(d.l.locked(1, A)).toBe(true);
  });
});

describe("live: a heartbeat from the tab that holds the wallet's promise", () => {
  it("another tab sees it live while the holder beats every 5 s; the holder's own tab knows it holds it", () => {
    const w = world();
    const a = w.tab("A");
    const b = w.tab("B");
    const x = a.l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    w.settle();
    expect(a.l.isLive(x.id)).toBe(true);
    expect(a.l.liveElsewhere(x.id)).toBe(false);
    expect(b.l.isLive(x.id)).toBe(false);
    expect(b.l.liveElsewhere(x.id)).toBe(true);
    for (let i = 0; i < 12; i++) {
      w.advance(BEAT_MS);
      w.settle();
    }
    expect(b.l.liveElsewhere(x.id)).toBe(true);
    a.l.answered(x.id);
    w.settle();
    expect(a.l.isLive(x.id)).toBe(false);
    expect(b.l.liveElsewhere(x.id)).toBe(false);
  });

  it("a holder that stops beating (its tab closed with the request open) is not live after 15 s, and the other tab is told when it ends", () => {
    const w = world();
    const a = w.tab("A");
    const b = w.tab("B");
    const x = a.l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    w.settle();
    w.kill(a);
    w.stopTimers();
    b.l.fresh();
    expect(b.l.liveElsewhere(x.id)).toBe(true);
    const told = b.told;
    w.advance(LIVE_MS + 1);
    expect(b.l.liveElsewhere(x.id)).toBe(false);
    expect(b.told).toBeGreaterThan(told);
  });

  it("the page going away (pagehide) clears its heartbeats at once; the send stays pending", () => {
    const w = world();
    const a = w.tab("A");
    const b = w.tab("B");
    const x = a.l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    a.l.leave();
    w.settle();
    expect(b.l.liveElsewhere(x.id)).toBe(false);
    expect(b.l.get(x.id)?.status).toBe("pending");
    w.advance(BEAT_MS * 3);
    w.settle();
    expect(b.l.liveElsewhere(x.id)).toBe(false);
  });

  it("a claim's entry is mirrored, live, from the moment its voucher read starts: a second tab sees it pending and live there", () => {
    const w = world();
    const a = w.tab("A");
    const b = w.tab("B");
    const x = a.l.open({ chainId: 1, account: A, kind: "claim", voucher, asked: false });
    w.settle();
    expect(b.l.pending(1, A, "claim").map((e) => e.id)).toEqual([x.id]);
    expect(b.l.liveElsewhere(x.id)).toBe(true);
    a.l.drop(x.id);
    w.settle();
    expect(b.l.pending(1, A, "claim")).toEqual([]);
    expect(b.l.liveElsewhere(x.id)).toBe(false);
  });
});

describe("'shown' is this tab's own memory; resolved entries leave storage after 24 hours only", () => {
  it("shown hides resolved entries of its wallet and kind in this tab only; a pending one never; one pending again comes back", () => {
    const l = sendLedger();
    const a = l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    const b = l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    const c = l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    const claim = l.open({ chainId: 1, account: A, kind: "claim", voucher, asked: true });
    l.resolve(a.id, "refused");
    l.hashed(b.id, H1);
    l.resolve(b.id, "landed", { status: "success", block: 1n });
    l.unlock(claim.id, null);
    l.shown(b.id);
    expect(l.list(1, A).map((e) => e.id)).toEqual([c.id, claim.id]);
    l.shown(claim.id);
    l.hashed(claim.id, H2);
    expect(l.list(1, A).map((e) => e.id)).toEqual([c.id, claim.id]);
  });

  it("after 24 hours a resolved entry leaves memory, and storage keeps only its tombstone; a pending one is kept however old", () => {
    let t = 1_000_000;
    const { box, s } = storageOf();
    const l = sendLedger(() => s, undefined, () => t);
    const done = l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    l.hashed(done.id, H1);
    l.resolve(done.id, "landed", { status: "success", block: 1n });
    l.answered(done.id);
    const open = l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    l.answered(open.id);
    t += 2 * 86_400_000;
    const later = sendLedger(() => s, undefined, () => t);
    expect(later.list(1, A).map((e) => e.id)).toEqual([open.id]);
    expect(graveOf(box.get(keyOf(done.id)) ?? "")).toMatchObject({ id: done.id, hash: H1, end: { status: "success", block: 1n } });
    expect(entryOf(box.get(keyOf(open.id)) ?? "")).toMatchObject({ id: open.id });
  });
});

describe("property: two or three tabs, every interleaving, events late, out of order or lost, timers late, pages frozen and restored, tombstones, then a final sync (seeded)", () => {
  const RUNS = 3000;
  it(`${RUNS} runs: a hash is never lost; a hashed send without a receipt is pending everywhere unless its unlock saw that hash; an open wallet request is pending in its own tab unless unlocked there; no unlock of another tab's ask within 60 s of the last fact this tab saw; a pending entry is never removed; an unreadable key is never erased; every tab agrees after a sync`, () => {
    const JUNK = `${SENDS_PREFIX}junk`;
    for (let run = 0; run < RUNS; run++) {
      let seed = run * 2_654_435_761 + 1;
      const rnd = () => {
        seed = (seed + 0x6d2b79f5) | 0;
        let x = Math.imul(seed ^ (seed >>> 15), 1 | seed);
        x = (x + Math.imul(x ^ (x >>> 7), 61 | x)) ^ x;
        return ((x ^ (x >>> 14)) >>> 0) / 4_294_967_296;
      };
      const pick = <T>(xs: T[]): T => xs[Math.floor(rnd() * xs.length)]!;
      const w = world();
      w.disk.set(JUNK, "{not json");
      // timers that run late (a throttled or busy tab: gaps between beats up to 70 s) in half the runs
      const late = rnd() < 0.5;
      const tabs = Array.from({ length: rnd() < 0.5 ? 2 : 3 }, (_, i) => w.tab(`t${i}`, late ? { late: () => Math.floor(rnd() * 65_000) } : {}));
      type Sent = { id: string; holder: Tab; answered: boolean; hash?: Hex; unlocks: Set<string>; unlockedBy: Set<string>; landed?: true };
      // ended for good: its receipt read, or an unlock that saw its hash (a day later it may be pruned, and a tab that missed every event
      // for that day may write an older copy of it again: never a lock lost, as that copy is pending or unlocked with no hash)
      const ended = (x: Sent) => !!x.landed || (!!x.hash && x.unlocks.has(x.hash));
      const sends: Sent[] = [];
      const steps: string[] = [];
      const fail: (why: string) => never = (why) => {
        throw new Error(`run ${run}: ${why}\n  ${steps.join(" ; ")}`);
      };
      // every fact ever held anywhere (disk or a tab), gathered at each step: what the send is, whatever was pruned since
      const ever = new Map<string, SendFacts>();
      const gather = (id: string) => {
        let f = ever.get(id);
        const raw = w.disk.get(keyOf(id));
        const copies = [raw ? entryOf(raw) : null, ...w.tabs.map((t) => t.l.get(id) ?? null)];
        for (const g of copies) if (g) f = f ? merge(f, g) : g;
        if (f) ever.set(id, f);
        return f;
      };
      const check = () => {
        if (w.disk.get(JUNK) !== "{not json") fail("an unreadable key was rewritten or erased");
        for (const x of sends) {
          for (const t of w.tabs) {
            const v = t.l.get(x.id);
            if (!v) continue;
            if (x.hash && v.hash && v.hash !== x.hash) fail("two hashes for one send");
            if (v.status === "unlocked" && v.hash && !x.unlocks.has(v.hash)) fail(`${t.name} says unlocked for a hash no unlock saw`);
            // an ask's unlock is never offered within 60 s of its ask (in the tab that holds it too), nor, in another tab, of its last stored
            // fact (tenth review: stored facts only, never a clock of the page life)
            if (t.l.unlockable(x.id) && w.now() < (v.askedAt ?? 0) + ASK_UNLOCK_MS) fail(`${t.name} offers the unlock within 60 s of the ask`);
            if (t !== x.holder && t.l.unlockable(x.id) && w.now() < Math.max(v.askedAt ?? 0, v.at) + ASK_UNLOCK_MS) fail(`${t.name} offers the unlock of another tab's ask too soon`);
          }
          // the tab that holds the wallet's promise shows it pending until it is answered, unless the person unlocked it there
          const hv = x.holder.l.get(x.id);
          if (!x.answered && hv && hv.status !== "pending" && !x.unlockedBy.has(x.holder.name) && !x.landed) fail(`${x.holder.name} shows its own open request as ${hv.status}`);
          const f = gather(x.id);
          // (an unlock that saw the hash may end it, and a day later it is pruned: then no tab need keep it)
          if (x.hash && !ended(x) && !w.tabs.some((t) => t.l.get(x.id)?.hash === x.hash) && f && statusOf(f) === "pending")
            fail(`a hash was lost from every tab (#${sends.indexOf(x)}: ${w.tabs.map((t) => (t.l.get(x.id) ? textOf(t.l.get(x.id)!) : "absent")).join(" | ")} | disk ${w.disk.get(keyOf(x.id)) ?? "absent"})`);
        }
      };
      for (let step = 0; step < 40; step++) {
        const t = pick(w.tabs);
        const r = rnd();
        if (r < 0.12 && sends.length < 4) {
          const e = t.l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
          sends.push({ id: e.id, holder: t, answered: false, unlocks: new Set(), unlockedBy: new Set() });
          steps.push(`${t.name}.open#${sends.length - 1}`);
        } else if (r < 0.24 && sends.some((x) => !x.answered)) {
          const x = pick(sends.filter((y) => !y.answered));
          if (rnd() < 0.75) {
            x.hash = `0x${(sends.indexOf(x) + 1).toString(16).padStart(2, "0").repeat(32)}` as Hex;
            x.holder.l.hashed(x.id, x.hash);
            steps.push(`${x.holder.name}.hash#${sends.indexOf(x)}`);
          } else {
            x.holder.l.resolve(x.id, "refused");
            steps.push(`${x.holder.name}.refused#${sends.indexOf(x)}`);
          }
          x.holder.l.answered(x.id);
          x.answered = true;
        } else if (r < 0.36 && sends.length) {
          const x = pick(sends);
          const v = t.l.get(x.id);
          if (v) {
            x.unlocks.add(v.hash ?? "none");
            const could = t.l.unlockable(x.id);
            const after = t.l.unlock(x.id, v.hash);
            if (after?.status === "unlocked" && after.hash) x.unlocks.add(after.hash);
            if (after?.status === "unlocked") x.unlockedBy.add(t.name);
            // a "no request" unlock is taken only when it could be offered, in the tab that holds the request too (tenth review)
            if (!v.hash && v.status === "pending" && after?.status === "unlocked" && !could) fail(`${t.name} unlocked an ask before it could be offered`);
            steps.push(`${t.name}.unlock#${sends.indexOf(x)}(${v.hash ? "hash" : "none"})`);
          }
        } else if (r < 0.42 && sends.length) {
          const x = pick(sends);
          const v = t.l.get(x.id);
          if (v?.hash) {
            t.l.resolve(x.id, "landed", { status: "success", block: 9n });
            x.landed = true;
            steps.push(`${t.name}.landed#${sends.indexOf(x)}`);
          }
        } else if (r < 0.5 && sends.length) {
          const x = pick(sends);
          t.l.shown(x.id);
          steps.push(`${t.name}.shown#${sends.indexOf(x)}`);
        } else if (r < 0.75) {
          const u = pick(w.tabs.filter((y) => y.q.length).concat([t]));
          if (u.q.length) {
            const i = Math.floor(rnd() * u.q.length);
            u.deliver(i);
            steps.push(`${u.name}.event[${i}]`);
          }
        } else if (r < 0.8) {
          const u = pick(w.tabs);
          if (u.q.length) {
            u.lose(Math.floor(rnd() * u.q.length));
            steps.push(`${u.name}.lost`);
          }
        } else if (r < 0.83) {
          // the page into the back/forward cache, or shown again
          if (rnd() < 0.5) {
            t.l.leave(true);
            steps.push(`${t.name}.frozen`);
          } else {
            t.l.resume();
            steps.push(`${t.name}.shown`);
          }
        } else if (r < 0.9) {
          const ms = rnd() < 0.04 ? 25 * 3_600_000 : rnd() < 0.2 ? Math.floor(rnd() * 120_000) : Math.floor(rnd() * 7000);
          w.advance(ms);
          steps.push(`+${ms}ms`);
        } else {
          t.l.fresh();
          steps.push(`${t.name}.fresh`);
        }
        check();
      }
      w.syncAll();
      check();
      for (const x of sends) {
        const texts = w.tabs.map((t) => t.l.get(x.id));
        const disk = w.disk.get(keyOf(x.id));
        if (!disk) {
          if (texts.some(Boolean)) fail("a tab keeps an entry storage no longer has");
          continue;
        }
        const grave = graveOf(disk);
        if (grave) {
          if (texts.some(Boolean)) fail(`a tab keeps an entry its tombstone resolved: ${disk}`);
          if (x.hash && !ended(x)) fail(`a hash was lost into a tombstone (#${sends.indexOf(x)}: ${disk})`);
          continue;
        }
        for (const v of texts) {
          if (!v || textOf(v) !== disk) fail(`the tabs disagree after a sync: ${v ? textOf(v) : "absent"} vs ${disk}`);
          if (x.hash && !ended(x) && v.hash !== x.hash) fail(`a hash was lost after the sync (#${sends.indexOf(x)}: ${disk})`);
          if (x.hash && !v.end && v.status !== "pending" && !x.unlocks.has(x.hash)) fail("a hashed send with no receipt is not pending, and no unlock saw its hash");
        }
      }
      // a pending entry is never removed: every send whose facts say pending is in storage
      for (const x of sends) {
        const f = gather(x.id);
        if (f && statusOf(f) === "pending" && !ended(x) && !w.disk.has(keyOf(x.id))) fail("a pending entry was removed from storage");
      }
    }
    // a few seconds alone; more beside the other files' tests
  }, 60_000);
});

describe("the ninth review of G-D4 (2026-11-24): another tab's heartbeat is a hint for words, never a reason to unlock sooner", () => {
  const jar = { chainId: 1, account: A, kind: "jar" as const, call, asked: true };

  it("money-network harness: a throttled holder (its timers run once a minute) is said to be asked in another open tab the whole time; no unlock is offered, and one pressed anyway unlocks nothing", () => {
    const w = world();
    const a = w.tab("A", { every: 60_000 });
    const b = w.tab("B");
    const x = a.l.open(jar);
    w.settle();
    for (let s = 5; s <= 300; s += 5) {
      w.advance(5000);
      w.settle();
      expect(b.l.liveElsewhere(x.id), `${s} s`).toBe(true);
      expect(b.l.unlockable(x.id), `${s} s`).toBe(false);
    }
    expect(b.l.unlock(x.id, null)).toMatchObject({ status: "pending" });
    w.settle();
    b.l.fresh();
    expect(b.l.locked(1, A, "jar")).toBe(true);
    expect(a.l.isLive(x.id)).toBe(true);
    expect(a.l.get(x.id)?.status).toBe("pending");
  });

  it("bfcache leave and restore: a page that goes into the back/forward cache (pagehide persisted) writes no final heartbeat, beats again when restored, and a wallet ask after the restore beats too", () => {
    const w = world();
    const a = w.tab("A");
    const b = w.tab("B");
    const x = a.l.open(jar);
    w.settle();
    a.l.leave(true);
    w.settle();
    expect(b.l.liveElsewhere(x.id)).toBe(true);
    w.advance(30_000);
    w.settle();
    expect(b.l.liveElsewhere(x.id)).toBe(true);
    expect(b.l.unlockable(x.id)).toBe(false);
    a.l.resume();
    w.settle();
    for (let i = 0; i < 40; i++) {
      w.advance(5000);
      w.settle();
      expect(b.l.liveElsewhere(x.id), `${i}`).toBe(true);
      expect(b.l.unlockable(x.id), `${i}`).toBe(false);
    }
    // a claim whose voucher was being read when the page went into the cache: restored, then the wallet asked: it beats on
    const y = a.l.open({ chainId: 1, account: A, kind: "claim", voucher, asked: false });
    a.l.leave(true);
    a.l.resume();
    a.l.asked(y.id);
    w.settle();
    for (let i = 0; i < 40; i++) {
      w.advance(5000);
      w.settle();
      expect(b.l.liveElsewhere(y.id), `${i}`).toBe(true);
    }
    // a page that really goes away (pagehide, not persisted): its heartbeats end for good
    a.l.leave(false);
    w.settle();
    expect(b.l.liveElsewhere(x.id)).toBe(false);
    expect(b.l.liveElsewhere(y.id)).toBe(false);
  });

  it("money-network bfcache: a page frozen in the cache past its heartbeat: the other tab offers the unlock only once the beat is stale and 60 s after the last it saw; the restored page still holds its own request and never shows it released", () => {
    const w = world();
    const a = w.tab("A");
    const b = w.tab("B");
    const x = a.l.open(jar);
    w.settle();
    a.l.leave(true);
    w.settle();
    w.advance(LIVE_MS - 1000);
    w.settle();
    expect(b.l.unlockable(x.id)).toBe(false);
    expect(b.l.unlock(x.id, null)).toMatchObject({ status: "pending" });
    w.advance(2000);
    w.settle();
    expect(b.l.liveElsewhere(x.id)).toBe(false);
    expect(b.l.unlockable(x.id)).toBe(true);
    expect(b.l.unlock(x.id, null)).toMatchObject({ status: "unlocked" });
    w.settle();
    expect(b.l.locked(1, A, "jar")).toBe(false);
    a.l.resume();
    w.settle();
    // the tab that holds the promise decides from its own promise, never from storage
    expect(a.l.get(x.id)?.status).toBe("pending");
    expect(a.l.locked(1, A, "jar")).toBe(true);
    a.l.hashed(x.id, H1);
    w.settle();
    expect(b.l.get(x.id)).toMatchObject({ status: "pending", hash: H1, reopened: true });
    expect(b.l.locked(1, A, "jar")).toBe(true);
  });

  it("another tab's ask whose heartbeat ended (its page closed): never at once: the unlock is offered 60 s after the last fact this tab saw, and the tab is told then", () => {
    const w = world();
    const a = w.tab("A");
    const b = w.tab("B");
    const x = a.l.open(jar);
    w.settle();
    w.advance(30_000);
    w.settle();
    a.l.leave();
    w.settle();
    expect(b.l.liveElsewhere(x.id)).toBe(false);
    expect(b.l.unlockable(x.id)).toBe(false);
    expect(b.l.unlock(x.id, null)).toMatchObject({ status: "pending" });
    w.settle();
    w.advance(ASK_UNLOCK_MS - 1000);
    w.settle();
    expect(b.l.unlockable(x.id)).toBe(false);
    const told = b.told;
    w.advance(2000);
    expect(b.told).toBeGreaterThan(told);
    expect(b.l.unlockable(x.id)).toBe(true);
    expect(b.l.unlock(x.id, null)).toMatchObject({ status: "unlocked" });
  });

  it("tenth review: the minute is counted from stored facts only (the ask, the last fact, the last heartbeat): a page loaded long after another page life's ask ended offers the unlock at once, and pages reloaded every 50 s never restart it", () => {
    const w = world();
    const a = w.tab("A");
    const x = a.l.open(jar);
    a.l.leave();
    const left = w.now();
    w.advance(10 * 60_000);
    const c = w.tab("C");
    expect(c.l.pending(1, A, "jar").map((e) => e.id)).toEqual([x.id]);
    expect(c.l.unlockAt(x.id)).toBe(left + ASK_UNLOCK_MS);
    expect(c.l.unlockable(x.id)).toBe(true);
    // the reviewer's h2: a page life that reloads every 50 s, from the moment the asking page went away
    const v = new Map<string, string>();
    const { s } = storageOf(v);
    let t = T0;
    const asker = sendLedger(() => s, undefined, () => t, { tab: "asker", timer: () => () => {} });
    const y = asker.open(jar);
    t += 1000;
    asker.leave();
    const gone = t;
    for (const at of [50_000, 59_000, 61_000, 100_000]) {
      t = gone + at;
      const life = sendLedger(() => s, undefined, () => t, { tab: `life${at}`, timer: () => () => {} });
      expect(life.unlockAt(y.id), `${at}`).toBe(gone + ASK_UNLOCK_MS);
      expect(life.unlockable(y.id), `${at}`).toBe(at >= ASK_UNLOCK_MS);
      expect(life.unlock(y.id, null)?.status, `${at}`).toBe(at >= ASK_UNLOCK_MS ? "unlocked" : "pending");
      if (at >= ASK_UNLOCK_MS) break;
    }
  });

  it("an orphaned voucher read (its tab went away before the wallet was asked) is a lost ask: pending, its unlock 60 s after its last fact; it is pruned 24 h after its last fact, into a tombstone, never sooner", () => {
    const w = world();
    const a = w.tab("A");
    const b = w.tab("B");
    const x = a.l.open({ chainId: 1, account: A, kind: "claim", voucher, asked: false });
    w.settle();
    a.l.leave();
    w.settle();
    expect(b.l.pending(1, A, "claim").map((e) => e.id)).toEqual([x.id]);
    expect(b.l.unlockable(x.id)).toBe(false);
    w.advance(ASK_UNLOCK_MS + 1000);
    w.settle();
    expect(b.l.unlockable(x.id)).toBe(true);
    w.advance(23 * 3_600_000);
    b.l.fresh();
    w.settle();
    expect(b.l.pending(1, A, "claim").map((e) => e.id)).toEqual([x.id]);
    w.advance(2 * 3_600_000);
    b.l.fresh();
    w.settle();
    expect(b.l.pending(1, A, "claim")).toEqual([]);
    expect(b.l.locked(1, A, "claim")).toBe(false);
    expect(graveOf(w.disk.get(keyOf(x.id)) ?? "")).toMatchObject({ id: x.id, hash: null });
  });

  it("ledger R1 and R1b, prune then late write-back: a send that landed, or that the person unlocked on its hash, stays resolved when a tab with an older copy in memory reads storage after the prune; the tombstone goes after 30 days", () => {
    for (const how of ["landed", "unlocked"] as const) {
      let t = T0;
      const { box, s } = storageOf();
      const a = sendLedger(() => s, undefined, () => t, { tab: "A", timer: () => () => {} });
      const b = sendLedger(() => s, () => {}, () => t, { tab: "B", timer: () => () => {} });
      const x = a.open(jar);
      a.hashed(x.id, H1);
      a.answered(x.id);
      // B knows the hash, then hears nothing more (a suspended tab)
      b.fresh();
      if (how === "landed") a.resolve(x.id, "landed", { status: "success", block: 9n });
      else expect(a.unlock(x.id, H1)?.status).toBe("unlocked");
      t += 25 * 3_600_000;
      a.fresh();
      expect(graveOf(box.get(keyOf(x.id)) ?? ""), how).toMatchObject({ id: x.id, hash: H1 });
      // B wakes: its older copy (pending, with the hash) merges into the tombstone and is never written back as pending
      b.fresh();
      expect(graveOf(box.get(keyOf(x.id)) ?? ""), how).toMatchObject({ id: x.id, hash: H1 });
      expect(b.get(x.id), how).toBeUndefined();
      expect(b.locked(1, A, "jar"), how).toBe(false);
      a.fresh();
      expect(a.locked(1, A, "jar"), how).toBe(false);
      t += 31 * 86_400_000;
      a.fresh();
      expect(box.has(keyOf(x.id)), how).toBe(false);
    }
  });

  it("a key lost outright (site data cleared, or its tombstone gone after 30 days): a pending hash, however old, is written back; a resolved entry this tab still holds is not", () => {
    const w = world();
    const a = w.tab("A");
    const x = a.l.open(jar);
    a.l.hashed(x.id, H1);
    a.l.answered(x.id);
    w.advance(2 * 86_400_000);
    w.disk.delete(keyOf(x.id));
    a.sync();
    expect(entryOf(w.disk.get(keyOf(x.id)) ?? "")).toMatchObject({ id: x.id, hash: H1 });
    // a request this tab still holds (its timers stopped), unlocked here a day ago, whose key is gone: never written back
    let t = T0;
    const { box, s } = storageOf();
    const l = sendLedger(() => s, undefined, () => t, { tab: "H", timer: () => () => {} });
    const y = l.open(jar);
    t += ASK_UNLOCK_MS;
    expect(l.unlock(y.id, null)?.status).toBe("unlocked");
    t += 2 * 86_400_000;
    box.delete(keyOf(y.id));
    l.fresh();
    expect(box.has(keyOf(y.id))).toBe(false);
  });

  it("an unlock that names another hash than the entry holds writes nothing, in another tab or in the tab that holds the request", () => {
    const w = world();
    const a = w.tab("A");
    const b = w.tab("B");
    const x = a.l.open(jar);
    a.l.hashed(x.id, H1);
    w.settle();
    expect(b.l.unlock(x.id, H2)).toMatchObject({ status: "pending", hash: H1 });
    expect(a.l.unlock(x.id, null)).toMatchObject({ status: "pending", hash: H1 });
    w.settle();
    for (const t of [a, b]) expect(t.l.get(x.id)?.unlock).toBeUndefined();
  });

  it("a hash for a send already pruned into a tombstone (unlocked with no hash, a day ago) still comes back: pending, with that hash, in every tab", () => {
    const w = world();
    const a = w.tab("A");
    const b = w.tab("B");
    const x = a.l.open(jar);
    a.l.leave(true);
    w.settle();
    w.advance(LIVE_MS + ASK_UNLOCK_MS);
    w.settle();
    expect(b.l.unlock(x.id, null)?.status).toBe("unlocked");
    w.settle();
    w.advance(25 * 3_600_000);
    b.l.fresh();
    w.settle();
    expect(graveOf(w.disk.get(keyOf(x.id)) ?? "")).toMatchObject({ id: x.id });
    a.l.resume();
    a.l.hashed(x.id, H1);
    w.syncAll();
    for (const t of [a, b, w.tab("reload")]) expect(t.l.get(x.id)).toMatchObject({ status: "pending", hash: H1, reopened: true });
  });

  it("the seventh build's one blob (hook.sends): '{}' or nothing pending is removed silently and locks nothing; an unreadable one is removed; a pending entry with a hash is brought in as its own entry, locking only its own wallet", () => {
    for (const blob of ["{}", '{"x":"{}"}', "{not json", "[]", "null", JSON.stringify({ a: JSON.stringify({ id: "a", chainId: 1, account: A, hash: H1, askedAt: T0, status: "landed", at: T0, kind: "jar", call: { name: "tip", to: A, data: "0x1234", value: "1", suffix: null, words: "w" }, end: { status: "success", block: "5" } }) })]) {
      const { box, s } = storageOf(new Map([[LEGACY_KEY, blob]]));
      const l = sendLedger(() => s);
      expect(l.unreadable(), blob).toEqual([]);
      expect(l.locked(1301, B, "claim"), blob).toBe(false);
      expect(l.locked(1, A, "jar"), blob).toBe(false);
      expect(box.has(LEGACY_KEY), blob).toBe(false);
    }
    const old = (id: string, over: Record<string, unknown>) =>
      JSON.stringify({ id, chainId: 1, account: A, hash: H1, askedAt: T0 - 5000, status: "pending", at: T0 - 5000, kind: "jar", call: { name: "tip", to: A, data: "0x1234", value: "10000000000000000", suffix: null, words: "w" }, ...over });
    const blob = JSON.stringify({ p: old("p", {}), d: old("d", { hash: H2, status: "landed", end: { status: "success", block: "7" } }), n: old("n", { hash: null, status: "refused" }) });
    const { box, s } = storageOf(new Map([[LEGACY_KEY, blob]]));
    const l = sendLedger(() => s, undefined, () => T0);
    expect(l.unreadable()).toEqual([]);
    // a send with its final receipt is done; a refusal with no hash comes in as that refusal (tenth review: nothing dropped silently)
    expect(box.has(keyOf("d"))).toBe(false);
    expect(l.get("n")).toMatchObject({ status: "refused", refused: true, hash: null });
    expect(l.pending(1, A, "jar")).toMatchObject([{ id: "p", hash: H1, askedAt: T0 - 5000, status: "pending" }]);
    expect(l.list(1, A).map((e) => e.id).sort()).toEqual(["n", "p"]);
    expect(l.locked(1, A, "jar")).toBe(true);
    expect(l.locked(1, B, "jar")).toBe(false);
    expect(l.locked(1301, A, "claim")).toBe(false);
    expect(box.has(LEGACY_KEY)).toBe(false);
    expect(entryOf(box.get(keyOf("p"))!)).toMatchObject({ id: "p", hash: H1, askedAt: T0 - 5000 });
  });

  it("tenth review, the seventh build's blob keeps each entry's unlock and drops nothing silently: an entry unlocked on its hash stays unlocked (never locks again); an asked entry with no hash comes in pending with its askedAt, its unlock a minute after its stored facts", () => {
    const old = (id: string, over: Record<string, unknown>) =>
      JSON.stringify({ id, chainId: 1, account: A, hash: H1, askedAt: T0 - 5000, status: "pending", at: T0 - 5000, kind: "jar", call: { name: "tip", to: A, data: "0x1234", value: "10000000000000000", suffix: null, words: "w" }, ...over });
    const blob = JSON.stringify({ u: old("u", { status: "unlocked" }), q: old("q", { hash: null, askedAt: T0 - 4000, at: T0 - 4000 }) });
    const { box, s } = storageOf(new Map([[LEGACY_KEY, blob]]));
    let t = T0;
    const l = sendLedger(() => s, undefined, () => t, { timer: () => () => {} });
    expect(l.get("u")).toMatchObject({ status: "unlocked", hash: H1, unlock: { sawHash: H1 } });
    expect(l.get("q")).toMatchObject({ status: "pending", hash: null, askedAt: T0 - 4000 });
    expect(l.pending(1, A, "jar").map((e) => e.id)).toEqual(["q"]);
    expect(entryOf(box.get(keyOf("q"))!)).toMatchObject({ id: "q", hash: null, askedAt: T0 - 4000 });
    expect(entryOf(box.get(keyOf("u"))!)).toMatchObject({ id: "u", unlock: { sawHash: H1 } });
    expect(l.unlockAt("q")).toBe(T0 - 4000 + ASK_UNLOCK_MS);
    expect(l.unlockable("q")).toBe(false);
    t = T0 - 4000 + ASK_UNLOCK_MS;
    expect(l.unlock("q", null)?.status).toBe("unlocked");
    expect(box.has(LEGACY_KEY)).toBe(false);
  });

  it("only a person's refusal in the wallet is a refusal: 4001, CAIP's 5000, viem's UserRejectedRequestError, also as a cause; -32603 and any other error is not", () => {
    expect(isRefusal(Object.assign(new Error("User rejected the request."), { code: 4001 }))).toBe(true);
    expect(isRefusal({ code: 5000, message: "User rejected." })).toBe(true);
    expect(isRefusal(Object.assign(new Error("x"), { name: "UserRejectedRequestError" }))).toBe(true);
    expect(isRefusal(Object.assign(new Error("wrapped"), { cause: { code: 4001 } }))).toBe(true);
    expect(isRefusal({ code: -32603, message: "Internal JSON-RPC error." })).toBe(false);
    expect(isRefusal(new Error("relay timed out"))).toBe(false);
    expect(isRefusal(null)).toBe(false);
  });

  it("a wallet error that is not a refusal leaves the send pending (erred, its heartbeat ended), unlockable 60 s after the error; a refusal is refused at once", () => {
    const w = world();
    const a = w.tab("A");
    const x = a.l.open(jar);
    a.l.errored(x.id);
    expect(a.l.isLive(x.id)).toBe(false);
    expect(a.l.get(x.id)).toMatchObject({ status: "pending", hash: null, erred: true });
    expect(a.l.locked(1, A, "jar")).toBe(true);
    expect(a.l.unlockable(x.id)).toBe(false);
    // this tab is told when it may be offered (the page draws the unlock then)
    const told = a.told;
    w.advance(ASK_UNLOCK_MS + 1);
    expect(a.told).toBeGreaterThan(told);
    expect(a.l.unlockable(x.id)).toBe(true);
    const b = w.tab("B");
    expect(b.l.get(x.id)).toMatchObject({ status: "pending", erred: true });
    const y = a.l.open(jar);
    a.l.resolve(y.id, "refused");
    a.l.answered(y.id);
    expect(a.l.get(y.id)?.status).toBe("refused");
  });

  it("a wallet asked through tracked(): whether eth_sendTransaction was ever requested is known, so an error before it is nothing sent", async () => {
    const asked: string[] = [];
    const raw = { request: async (r: { method: string; params?: unknown }) => void asked.push(r.method) };
    const t = tracked(raw);
    expect(t.asked()).toBe(false);
    await t.provider.request({ method: "eth_chainId" });
    expect(t.asked()).toBe(false);
    await t.provider.request({ method: "eth_sendTransaction", params: [] });
    expect(t.asked()).toBe(true);
    expect(asked).toEqual(["eth_chainId", "eth_sendTransaction"]);
  });

  it("a held entry whose key turns unreadable: its heartbeat never rewrites that text; the key stays a lock until its own unlock", () => {
    const w = world();
    const a = w.tab("A");
    const x = a.l.open(jar);
    w.disk.set(keyOf(x.id), "{spoiled");
    a.sync();
    // the holder offers no Forget for it (thirteenth review), yet it is a record this page cannot read
    expect(a.l.unreadable()).toEqual([]);
    expect(a.l.unreadText(keyOf(x.id))).toBe("{spoiled");
    for (let i = 0; i < 6; i++) {
      w.advance(BEAT_MS);
      w.settle();
    }
    a.l.hashed(x.id, H1);
    expect(w.disk.get(keyOf(x.id))).toBe("{spoiled");
    // its own send: it locks its own wallet, network and kind, and no other (fourteenth review: this tab knows what it is)
    expect(a.l.locked(x.chainId, x.account, x.kind)).toBe(true);
    expect(a.l.locked(1301, B, "claim")).toBe(false);
    expect(a.l.unsaved(x.id)).toBe(true);
  });

  it("the live heartbeat is a join across tabs: a holder's final 0 is never lost, whatever the grouping (the words-tests counterexample)", () => {
    const fa = facts({ live: { A: 5 } });
    const fb = facts({ live: { B: 3 } });
    const fc = facts({ live: { A: 0 } });
    expect(textOf(merge(merge(fa, fb), fc))).toBe(textOf(merge(fa, merge(fb, fc))));
    expect(merge(merge(fa, fb), fc).live).toEqual({ A: 0, B: 3 });
  });
});

describe("the tenth review of G-D4 (2026-11-25): stored facts only, junk never overwritten, the holder's own minute, a held read never pruned by its own beat", () => {
  const jar = { chainId: 1, account: A, kind: "jar" as const, call, asked: true };
  const DAY = 86_400_000;

  it("ledger F1: a tab's tombstone (or any write of a held entry) never writes over a key this page cannot read; only 'forget' removes it", () => {
    const w = world();
    const a = w.tab("A");
    const x = a.l.open(jar);
    w.advance(ASK_UNLOCK_MS + 1);
    expect(a.l.unlock(x.id, null)?.status).toBe("unlocked");
    // the holder's laptop slept a day (no timer ran): another tab prunes the unlocked entry into a tombstone, and A hears of it
    w.stopTimers();
    w.advance(DAY + 60_000);
    const b = w.tab("B");
    b.l.fresh();
    w.settle();
    expect(graveOf(w.disk.get(keyOf(x.id)) ?? "")).toMatchObject({ id: x.id });
    const junk = `{"id":"${x.id}","kind":"jar","v":10}`;
    w.disk.set(keyOf(x.id), junk);
    a.sync();
    b.sync();
    expect(b.l.unreadable()).toEqual([keyOf(x.id)]);
    expect(b.l.locked(1, A, "jar")).toBe(true);
    // A's late heartbeat (shown again), its pagehide, a hash or an end: none of them writes over that text
    a.l.resume();
    expect(w.disk.get(keyOf(x.id))).toBe(junk);
    a.l.leave();
    expect(w.disk.get(keyOf(x.id))).toBe(junk);
    a.l.hashed(x.id, H1);
    a.l.resolve(x.id, "landed", { status: "success", block: 9n });
    w.settle();
    a.l.fresh();
    b.l.fresh();
    expect(w.disk.get(keyOf(x.id))).toBe(junk);
    expect(b.l.unreadable()).toEqual([keyOf(x.id)]);
    expect(b.l.locked(1, A, "jar")).toBe(true);
    b.l.forget(keyOf(x.id), junk);
    expect(w.disk.has(keyOf(x.id))).toBe(false);
  });

  it("ledger F2: a voucher read held through a gap of more than 24 h is never pruned by its own late heartbeat; the ask after it is recorded and locks every tab", () => {
    const w = world();
    const a = w.tab("A");
    const b = w.tab("B");
    const x = a.l.open({ chainId: 1, account: A, kind: "claim", voucher, asked: false });
    w.settle();
    b.l.fresh();
    expect(b.l.locked(1, A, "claim")).toBe(true);
    // A's timers stop for a day (a laptop asleep), then its first beat after waking
    w.stopTimers();
    w.advance(DAY + 60_000);
    a.l.resume();
    expect(graveOf(w.disk.get(keyOf(x.id)) ?? "")).toBeNull();
    a.l.asked(x.id);
    w.settle();
    expect(a.l.get(x.id)).toMatchObject({ status: "pending", hash: null });
    expect(a.l.locked(1, A, "claim")).toBe(true);
    b.l.fresh();
    expect(b.l.get(x.id)).toMatchObject({ status: "pending" });
    expect(b.l.locked(1, A, "claim")).toBe(true);
  });

  it("the tab that holds the request: its own 'no request' unlock waits ASK_UNLOCK_MS after the ask (a press before unlocks nothing), and a voucher read it holds is never unlocked that way", () => {
    let t = T0;
    const { s } = storageOf();
    const l = sendLedger(() => s, undefined, () => t, { tab: "H", timer: () => () => {} });
    const x = l.open(jar);
    expect(l.unlockAt(x.id)).toBe(T0 + ASK_UNLOCK_MS);
    t += ASK_UNLOCK_MS - 1;
    expect(l.unlockable(x.id)).toBe(false);
    expect(l.unlock(x.id, null)).toMatchObject({ status: "pending" });
    expect(l.get(x.id)?.unlock).toBeUndefined();
    t += 1;
    expect(l.unlock(x.id, null)?.status).toBe("unlocked");
    const y = l.open({ chainId: 1, account: A, kind: "claim", voucher, asked: false });
    t += 10 * ASK_UNLOCK_MS;
    expect(l.unlockAt(y.id)).toBeNull();
    expect(l.unlock(y.id, null)).toMatchObject({ status: "pending" });
  });

  it("sendable: a send is still sent only while its own entry is pending by its own facts, read from storage first: another tab's unlock, a refusal or an end stops it", () => {
    const w = world();
    const a = w.tab("A");
    const b = w.tab("B");
    const x = a.l.open(jar);
    w.settle();
    expect(a.l.sendable(x.id)).toBe(true);
    // frozen past its heartbeat, unlocked in tab B: the holder's own view still says pending, but it may not send
    a.l.leave(true);
    w.advance(LIVE_MS + ASK_UNLOCK_MS);
    w.settle();
    expect(b.l.unlock(x.id, null)?.status).toBe("unlocked");
    w.settle();
    a.l.resume();
    expect(a.l.get(x.id)?.status).toBe("pending");
    expect(a.l.sendable(x.id)).toBe(false);
    const y = a.l.open(jar);
    a.l.resolve(y.id, "refused");
    expect(a.l.sendable(y.id)).toBe(false);
    expect(a.l.sendable("nothing")).toBe(false);
  });
});

describe("the eleventh review of G-D4 (2026-11-25): a storage that cannot hold the ledger is said, forget re-reads, old copies stay here", () => {
  const jar = { chainId: 1, account: A, kind: "jar" as const, call, asked: true };
  const DAY = 86_400_000;

  it("ledger D3: durable() says whether the storage holds the ledger: false when setItem throws, when the localStorage getter throws, when a write does not read back, or with none; true over a working storage", () => {
    expect(sendLedger(() => storageOf().s).durable()).toBe(true);
    const quota = { ...storageOf().s, setItem: () => void (() => { throw new Error("QuotaExceededError"); })() };
    expect(sendLedger(() => quota).durable()).toBe(false);
    expect(
      sendLedger(() => {
        throw new Error("SecurityError");
      }).durable(),
    ).toBe(false);
    const forgetful = { ...storageOf().s, setItem: () => {} };
    expect(sendLedger(() => forgetful).durable()).toBe(false);
    expect(sendLedger().durable()).toBe(false);
    expect(sendLedger(() => null).durable()).toBe(false);
  });

  it("ledger D3 (rule changed by the twentieth review: measured): open()'s own entry that does not read back is unsaved, and the cause says the record was not held; a later put (hashed, asked) that fails is measured so too; the send stays locked in this page's memory", () => {
    // the probe key holds, an entry silently does not (a storage that drops what it is given): open's own entry does not read back
    const { box, s } = storageOf();
    const tight = { ...s, setItem: (k: string, x: string) => void (k.startsWith(SENDS_PREFIX) ? undefined : box.set(k, x)) };
    const l = sendLedger(() => tight);
    expect(l.durable()).toBe(true);
    const e = l.open(jar);
    // the probe still holds; the entry does not: no page asks a wallet for it
    expect(l.unsaved(e.id)).toBe(true);
    expect(l.fault()).toBe("unwritten");
    expect(l.locked(1, A, "jar")).toBe(true);
    // the open fits, the hash does not
    const two = storageOf();
    let full = false;
    const later = { ...two.s, setItem: (k: string, x: string) => (full ? (() => { throw new Error("QuotaExceededError"); })() : void two.box.set(k, x)) };
    const m = sendLedger(() => later);
    const x = m.open(jar);
    expect(m.durable()).toBe(true);
    full = true;
    m.hashed(x.id, H1);
    expect(m.durable()).toBe(false);
    expect(m.unsaved(x.id)).toBe(true);
    expect(m.get(x.id)).toMatchObject({ status: "pending", hash: H1 });
    expect(m.locked(1, A, "jar")).toBe(true);
    expect(e.id).not.toBe(x.id);
  });

  it("ledger d1b: forget re-reads the key at the press: tab B's stale button, after tab A wrote a readable pending send with its hash back under that key, removes nothing, and a new page stays locked", () => {
    // the reviewers' d1b: one storage every tab reads at once, each tab's 'storage' events queued until delivered
    const disk = new Map<string, string>();
    const t = T0;
    const tabs: { q: string[]; on: (k?: string | null) => void; l: Ledger }[] = [];
    const mk = (name: string) => {
      const me = { q: [] as string[], on: (_k?: string | null) => {} } as (typeof tabs)[number];
      const s = {
        get length() {
          return disk.size;
        },
        key: (i: number) => [...disk.keys()][i] ?? null,
        getItem: (k: string) => disk.get(k) ?? null,
        setItem(k: string, v: string) {
          disk.set(k, v);
          for (const x of tabs) if (x !== me) x.q.push(k);
        },
        removeItem(k: string) {
          disk.delete(k);
          for (const x of tabs) if (x !== me) x.q.push(k);
        },
      };
      me.l = sendLedger(() => s, (f) => (me.on = f), () => t, { tab: name, timer: () => () => {} });
      tabs.push(me);
      return me;
    };
    const a = mk("A");
    const b = mk("B");
    const x = a.l.open(jar);
    b.on(keyOf(x.id));
    const junk = "{garbled";
    disk.set(keyOf(x.id), junk);
    a.on(keyOf(x.id));
    b.on(keyOf(x.id));
    // B only read x before it spoiled, with its ask: it keeps that copy's facts (fifteenth review), so it locks only A's sends, offers
    // no Forget, and holds x pending
    expect(b.l.unreadable()).toEqual([]);
    expect(b.l.kept(x.id)).toBe(true);
    expect(b.l.unreadText(keyOf(x.id))).toBe(junk);
    expect(b.l.locked(1, A, "jar")).toBe(true);
    expect(b.l.locked(1, B, "jar")).toBe(false);
    a.l.hashed(x.id, H1);
    a.l.answered(x.id);
    // A holds x's facts, so it offers no Forget for that key (thirteenth review): a tab that never read x forgets it, and A puts x back
    const d = mk("D");
    d.l.fresh();
    d.l.forget(keyOf(x.id), junk);
    a.l.fresh();
    expect(entryOf(disk.get(keyOf(x.id)) ?? "")).toMatchObject({ id: x.id, hash: H1 });
    // B's 'storage' event never ran: its button still shows the old text
    b.q.length = 0;
    b.l.forget(keyOf(x.id), junk);
    expect(entryOf(disk.get(keyOf(x.id)) ?? "")).toMatchObject({ id: x.id, hash: H1 });
    a.l.leave();
    const c = mk("C");
    c.l.fresh();
    expect(c.l.locked(1, A, "jar")).toBe(true);
    expect(c.l.pending(1, A, "jar").map((e) => e.hash)).toEqual([H1]);
  });

  it("forget removes a key only while it still holds the exact text the page showed: another unreadable text in its place stays, and a press with that text removes it", () => {
    const { box, s } = storageOf(new Map([[`${SENDS_PREFIX}spoiled`, "{one"]]));
    const l = sendLedger(() => s);
    expect(l.unreadText(`${SENDS_PREFIX}spoiled`)).toBe("{one");
    box.set(`${SENDS_PREFIX}spoiled`, "{two");
    l.forget(`${SENDS_PREFIX}spoiled`, "{one");
    expect(box.get(`${SENDS_PREFIX}spoiled`)).toBe("{two");
    expect(l.locked(1, A)).toBe(true);
    l.fresh();
    expect(l.unreadText(`${SENDS_PREFIX}spoiled`)).toBe("{two");
    l.forget(`${SENDS_PREFIX}spoiled`, "{two");
    expect(box.has(`${SENDS_PREFIX}spoiled`)).toBe(false);
    expect(l.locked(1, A)).toBe(false);
  });

  it("human-step nit: isRefusal walks error.cause, data.originalError and data.cause (5 deep) for 4001, 5000 or UserRejectedRequestError; never a message", () => {
    expect(isRefusal({ code: -32603, message: "x", data: { originalError: { code: 4001, message: "User rejected" } } })).toBe(true);
    expect(isRefusal({ code: -32603, data: { cause: { code: 5000 } } })).toBe(true);
    expect(isRefusal({ cause: { data: { originalError: { name: "UserRejectedRequestError" } } } })).toBe(true);
    expect(isRefusal({ cause: { cause: { cause: { cause: { cause: { code: 4001 } } } } } })).toBe(true);
    expect(isRefusal({ cause: { cause: { cause: { cause: { cause: { cause: { code: 4001 } } } } } } })).toBe(false);
    expect(isRefusal({ code: -32603, data: { originalError: { message: "User rejected the request." } } })).toBe(false);
    expect(isRefusal({ data: null, cause: undefined })).toBe(false);
  });

  it("ledger/words-tests F2b: a held voucher read pruned by another tab after a frozen day: it may not be sent, and no unlock fact exists, so nobody says it was unlocked", () => {
    const w = world();
    const a = w.tab("A");
    const b = w.tab("B");
    const x = a.l.open({ chainId: 1, account: A, kind: "claim", voucher, asked: false });
    w.settle();
    w.stopTimers();
    w.advance(DAY + 60_000);
    b.l.fresh();
    w.settle();
    expect(graveOf(w.disk.get(keyOf(x.id)) ?? "")).toMatchObject({ id: x.id });
    expect(a.l.sendable(x.id)).toBe(false);
    expect(a.l.everUnlocked(x.id)).toBe(false);
    // an unlock fact makes it true
    const y = a.l.open(jar);
    w.advance(ASK_UNLOCK_MS + 1);
    expect(a.l.unlock(y.id, null)?.status).toBe("unlocked");
    expect(a.l.sendable(y.id)).toBe(false);
    expect(a.l.everUnlocked(y.id)).toBe(true);
  });

  // twenty-second review: NO RELEASE BY AGE IN THE WRITE-BACK EITHER: the copy older than the horizon is written back too (it was kept in
  // that page's memory only, so a new tab's send of that wallet passed the last gate)
  it("ledger e: a page frozen with a copy older than the tombstone horizon (30 days) writes it back when its key is gone (twenty-second review: whatever its age); so is one under the horizon, and a copy it still holds the promise of", () => {
    let t = T0;
    const { box, s } = storageOf();
    const l = sendLedger(() => s, undefined, () => t, { tab: "A", timer: () => () => {} });
    const x = l.open(jar);
    l.hashed(x.id, H1);
    l.answered(x.id);
    t += 31 * DAY;
    box.delete(keyOf(x.id));
    l.fresh();
    expect(entryOf(box.get(keyOf(x.id)) ?? "")).toMatchObject({ id: x.id, hash: H1 });
    expect(l.get(x.id)).toMatchObject({ status: "pending", hash: H1 });
    expect(l.locked(1, A, "jar")).toBe(true);
    // under the horizon it is written back (a key lost outright), and so is one this page still holds
    const y = l.open(jar);
    l.hashed(y.id, H2);
    l.answered(y.id);
    t += 29 * DAY;
    box.delete(keyOf(y.id));
    l.fresh();
    expect(entryOf(box.get(keyOf(y.id)) ?? "")).toMatchObject({ hash: H2 });
    // a promise this page still holds (its hash in, its watch not ended; its timers stopped a month)
    const z = l.open(jar);
    l.hashed(z.id, H1);
    t += 31 * DAY;
    box.delete(keyOf(z.id));
    l.fresh();
    expect(entryOf(box.get(keyOf(z.id)) ?? "")).toMatchObject({ id: z.id });
  });

  it("money-network nit: switching(id) is this page's own memory of a wallet asked to SWITCH (no send asked yet): said by isSwitching, told to the page", () => {
    const w = world();
    const a = w.tab("A");
    const x = a.l.open({ ...jar, asked: false });
    const told = a.told;
    a.l.switching(x.id, true);
    expect(a.l.isSwitching(x.id)).toBe(true);
    expect(a.told).toBeGreaterThan(told);
    expect(a.l.get(x.id)?.askedAt).toBeNull();
    expect(a.l.unlockAt(x.id)).toBeNull();
    w.advance(10 * ASK_UNLOCK_MS);
    expect(a.l.unlockable(x.id)).toBe(false);
    a.l.switching(x.id, false);
    expect(a.l.isSwitching(x.id)).toBe(false);
    a.l.asked(x.id);
    expect(a.l.unlockAt(x.id)).toBe(w.now() + ASK_UNLOCK_MS);
  });
});

describe("the twelfth review of G-D4 (2026-11-25): one last gate before every send, tombstones never swallow a fact, the switch prompt mirrored", () => {
  const jar = { chainId: 1, account: A, kind: "jar" as const, call, asked: false };
  const DAY = 86_400_000;
  /** One storage every tab reads at once (the reviewers' model), with a switch to make every write throw. */
  const shared = () => {
    const box = new Map<string, string>();
    const o = { full: false, box };
    const s = {
      get length() {
        return box.size;
      },
      key: (i: number) => [...box.keys()][i] ?? null,
      getItem: (k: string) => box.get(k) ?? null,
      setItem: (k: string, x: string) => {
        if (o.full) throw new Error("QuotaExceededError");
        box.set(k, x);
      },
      removeItem: (k: string) => void box.delete(k),
    };
    return { ...o, o, s };
  };

  it("ledger/money-network must-fix (double.ts): tip X unlocked on 'no request', tip Y opened, X's hash comes during Y's switch: the last gate sends nothing for Y, drops Y, and X stays pending with its hash", () => {
    let t = T0;
    const st = shared();
    const l = sendLedger(() => st.s, undefined, () => t, { tab: "A", timer: () => () => {} });
    const x = l.open(jar).id;
    expect(l.lastGate(x, { durable: true })).toBe("ok");
    t += ASK_UNLOCK_MS + 1000;
    expect(l.unlock(x, null)?.status).toBe("unlocked");
    expect(l.locked(1, A, "jar")).toBe(false);
    const y = l.open(jar).id;
    // tip 1's hidden popup is confirmed during tip 2's switch prompt: its hash reopens it
    l.hashed(x, H1);
    expect(l.get(x)).toMatchObject({ status: "pending", reopened: true, hash: H1 });
    expect(l.sendable(y)).toBe(true);
    expect(l.lastGate(y, { durable: true })).toBe("other");
    expect(l.get(y)?.status).toBe("refused");
    expect(l.get(y)?.askedAt).toBeNull();
    expect(l.pending(1, A, "jar").map((e) => e.id)).toEqual([x]);
  });

  it("ledger (a): the last gate reads every key again: another tab's send whose 'storage' event never came here stops this one", () => {
    let t = T0;
    const st = shared();
    const a = sendLedger(() => st.s, undefined, () => t, { tab: "A", timer: () => () => {} });
    const b = sendLedger(() => st.s, undefined, () => t, { tab: "B", timer: () => () => {} });
    const y = a.open(jar).id;
    b.open({ ...jar, asked: true });
    // A heard nothing of B's send (no listener): only the gate's own read of every key sees it
    expect(a.lastGate(y, { durable: true })).toBe("other");
    expect(a.get(y)?.status).toBe("refused");
  });

  it("money-network D-a: the storage fills between open() and the send (during the switch prompt): the last gate writes the ask, cannot read it back, sends nothing, drops the entry and says why", () => {
    let t = T0;
    const st = shared();
    const l = sendLedger(() => st.s, undefined, () => t, { tab: "A", timer: () => () => {} });
    const y = l.open(jar).id;
    expect(l.durable()).toBe(true);
    st.o.full = true;
    t += 5000;
    expect(l.sendable(y)).toBe(true);
    expect(l.lastGate(y, { durable: true })).toBe("unsaved");
    expect(l.durable()).toBe(false);
    expect(l.get(y)?.status).toBe("refused");
    // a storage that stops holding silently (the write does not throw, it is not kept): the read-back finds no ask
    let t2 = T0;
    const quiet = shared();
    const m = sendLedger(() => quiet.s, undefined, () => t2, { tab: "A", timer: () => () => {} });
    const z = m.open(jar).id;
    const keep = quiet.s.setItem;
    quiet.s.setItem = (k: string, x: string) => (k === keyOf(z) ? undefined : keep(k, x));
    t2 += 1000;
    expect(m.lastGate(z, { durable: true })).toBe("unsaved");
    // twentieth review: the probe still holds; the cause is the record that was not held
    expect(m.fault()).toBe("unwritten");
    // a write that failed earlier (a heartbeat during the switch prompt), then the storage holds again (eighteenth review: the rule changed):
    // the gate's own write of that entry lands again with every fact this tab holds, and a fresh probe passes, so the storage holds the
    // ledger again; the ask is written and read back
    let t3 = T0;
    const gap = shared();
    const g = sendLedger(() => gap.s, undefined, () => t3, { tab: "A", timer: () => () => {} });
    const q = g.open(jar).id;
    gap.o.full = true;
    g.switching(q, true);
    expect(g.durable()).toBe(false);
    gap.o.full = false;
    t3 += 1000;
    expect(g.lastGate(q, { durable: true })).toBe("ok");
    expect(g.durable()).toBe(true);
    expect(entryOf(gap.box.get(keyOf(q))!)?.askedAt).not.toBeNull();
    // on the test network (durable not asked) the same storage still lets it go, in memory
    const free = shared();
    const n = sendLedger(() => free.s, undefined, () => t2, { tab: "A", timer: () => () => {} });
    const w2 = n.open(jar).id;
    const keep2 = free.s.setItem;
    free.s.setItem = (k: string, x: string) => (k === keyOf(w2) ? undefined : keep2(k, x));
    expect(n.lastGate(w2, { durable: false })).toBe("ok");
  });

  it("the last gate's answers for its own entry: gone (pruned into a tombstone, or no longer here), stopped (dropped, cancelled, a key turned unreadable)", () => {
    let t = T0;
    const st = shared();
    const l = sendLedger(() => st.s, undefined, () => t, { tab: "A", timer: () => () => {} });
    const b = sendLedger(() => st.s, undefined, () => t, { tab: "B", timer: () => () => {} });
    // stopped: cancelled
    const c1 = l.open(jar).id;
    l.drop(c1);
    expect(l.lastGate(c1, { durable: true })).toBe("stopped");
    // stopped: its key spoiled
    const c2 = l.open(jar).id;
    st.box.set(keyOf(c2), "{garbled");
    expect(l.lastGate(c2, { durable: true })).toBe("stopped");
    l.forget(keyOf(c2), "{garbled");
    // gone: a day frozen, another tab prunes the read that never asked
    const c3 = l.open(jar).id;
    l.leave(true);
    t += DAY + 60_000;
    b.fresh();
    expect(graveOf(st.box.get(keyOf(c3))!)).not.toBeNull();
    expect(l.lastGate(c3, { durable: true })).toBe("gone");
    expect(l.locked(1, A, "jar")).toBe(false);
  });

  it("ledger D-b (directed2.ts): an unasked open's tombstone kept in another tab's memory never swallows that entry's later ask: the entry comes back, and its wallet error then locks every page", () => {
    let t = T0;
    const disk = new Map<string, string>();
    const mk = (n: string) => {
      const s = {
        get length() {
          return disk.size;
        },
        key: (i: number) => [...disk.keys()][i] ?? null,
        getItem: (k: string) => disk.get(k) ?? null,
        setItem: (k: string, v: string) => void disk.set(k, v),
        removeItem: (k: string) => void disk.delete(k),
      };
      return sendLedger(() => s, undefined, () => t, { tab: n, timer: () => () => {} });
    };
    const a = mk("A");
    const b = mk("B");
    const x = a.open(jar).id;
    a.leave(true);
    t += DAY + 1;
    b.fresh();
    expect(graveOf(disk.get(keyOf(x))!)).not.toBeNull();
    disk.set(keyOf(x), "{garbled");
    a.resume();
    a.fresh();
    // A holds x's promise, so it offers no Forget for that key (thirteenth review): another tab forgets it
    const f = mk("F");
    f.fresh();
    f.forget(keyOf(x), f.unreadText(keyOf(x))!);
    expect(a.sendable(x)).toBe(true);
    a.asked(x);
    expect(entryOf(disk.get(keyOf(x))!)?.askedAt).not.toBeNull();
    // B's pull meets the ask it lacks: the entry comes back, merged, never rewritten as a tombstone
    b.fresh();
    expect(graveOf(disk.get(keyOf(x))!)).toBeNull();
    expect(entryOf(disk.get(keyOf(x))!)?.askedAt).not.toBeNull();
    a.errored(x);
    b.fresh();
    expect(mk("C").locked(1, A, "jar")).toBe(true);
    expect(a.locked(1, A, "jar")).toBe(true);
    expect(b.locked(1, A, "jar")).toBe(true);
  });

  it("a tombstone takes back a copy with a wallet error or a final receipt it lacks (merged), and keeps its ask, so an old copy with the same ask stays buried", () => {
    let t = T0;
    const st = shared();
    const l = sendLedger(() => st.s, undefined, () => t, { tab: "A", timer: () => () => {} });
    const b = sendLedger(() => st.s, undefined, () => t, { tab: "B", timer: () => () => {} });
    // an unasked open pruned a day later: a copy with an error (no ask in it, as an older build wrote) comes back pending
    const x = l.open(jar).id;
    const copy = st.box.get(keyOf(x))!;
    l.leave(false);
    t += DAY + 1;
    b.fresh();
    expect(graveOf(st.box.get(keyOf(x))!)).not.toBeNull();
    st.box.set(keyOf(x), copy.replace(/}$/, ',"erred":true}'));
    b.fresh();
    expect(b.get(x)).toMatchObject({ status: "pending", erred: true });
    // a landed send pruned a day later: its tombstone keeps the ask; a stale copy with that same ask stays buried
    const y = l.open({ ...jar, asked: true }).id;
    l.hashed(y, H2);
    l.resolve(y, "landed", { status: "success", block: 9n });
    const old = st.box.get(keyOf(y))!;
    t += DAY + 1;
    b.fresh();
    const g = graveOf(st.box.get(keyOf(y))!);
    expect(g?.askedAt).toBe(entryOf(old)?.askedAt);
    st.box.set(keyOf(y), old);
    b.fresh();
    expect(graveOf(st.box.get(keyOf(y))!)).not.toBeNull();
    // an orphan's tombstone and a copy carrying an end it lacks: back, merged (resolved, so it locks nothing)
    const z = l.open(jar).id;
    const zc = entryOf(st.box.get(keyOf(z))!)!;
    t += DAY + 1;
    b.fresh();
    expect(graveOf(st.box.get(keyOf(z))!)).not.toBeNull();
    st.box.set(keyOf(z), textOf({ ...zc, end: { status: "success", block: 3n } }));
    b.fresh();
    expect(b.get(z)).toMatchObject({ status: "landed", hash: null });
    expect(b.locked(1, A, "jar")).toBe(false);
  });

  it("unsaved(id): a hash whose write did not reach the storage lives in this page's memory only, and is said so until a later write of it lands", () => {
    let t = T0;
    const st = shared();
    const l = sendLedger(() => st.s, undefined, () => t, { tab: "A", timer: () => () => {} });
    const x = l.open(jar).id;
    expect(l.lastGate(x, { durable: true })).toBe("ok");
    expect(l.unsaved(x)).toBe(false);
    st.o.full = true;
    l.hashed(x, H1);
    expect(l.unsaved(x)).toBe(true);
    expect(l.get(x)?.hash).toBe(H1);
    expect(entryOf(st.box.get(keyOf(x))!)?.hash).toBeNull();
    st.o.full = false;
    t += 1000;
    l.fresh();
    expect(entryOf(st.box.get(keyOf(x))!)?.hash).toBe(H1);
    expect(l.unsaved(x)).toBe(false);
  });

  it("the switch prompt is mirrored: another tab with a current heartbeat reads it (switchingElsewhere), and no longer once the prompt ended", () => {
    let t = T0;
    const st = shared();
    const a = sendLedger(() => st.s, undefined, () => t, { tab: "A", timer: () => () => {} });
    const b = sendLedger(() => st.s, undefined, () => t, { tab: "B", timer: () => () => {} });
    const x = a.open(jar).id;
    b.fresh();
    expect(b.switchingElsewhere(x)).toBe(false);
    a.switching(x, true);
    b.fresh();
    expect(b.switchingElsewhere(x)).toBe(true);
    expect(a.switchingElsewhere(x)).toBe(false);
    a.switching(x, false);
    b.fresh();
    expect(b.switchingElsewhere(x)).toBe(false);
    // a tab that went away with its prompt open (its heartbeat ended): no longer said as switching there
    const y = a.open(jar).id;
    a.switching(y, true);
    b.fresh();
    expect(b.switchingElsewhere(y)).toBe(true);
    a.leave();
    b.fresh();
    expect(b.switchingElsewhere(y)).toBe(false);
    // per tab, a 0 is final: the merge is a join over it too
    const on = facts({ switching: { a: 1 } });
    const off = facts({ switching: { a: 0 } });
    expect(merge(on, off).switching).toEqual({ a: 0 });
    expect(merge(off, on).switching).toEqual({ a: 0 });
    expect(entryOf(textOf(on))?.switching).toEqual({ a: 1 });
  });
});

describe("the pages use the one ledger, over localStorage", () => {
  it("SENDS is made over localStorage with a 'storage' listener for its own keys, a 'pagehide' that ends its heartbeats unless the page is kept in the back/forward cache, and a beat at once when the page is shown again; the old per-wallet stores are gone", () => {
    const sends = stripComments(readOurs("sends.ts"));
    expect(sends).toMatch(/export const SENDS: Ledger = sendLedger\(\s*\(\) => \(typeof localStorage === "undefined" \? null : localStorage\)/);
    expect(sends).toMatch(/"storage"/);
    expect(sends).toMatch(/"pagehide", \(e\) => SENDS\.leave\(e\?\.persisted === true\)\)/);
    expect(sends).toMatch(/"pageshow", \(\) => SENDS\.resume\(\)\)/);
    expect(sends).toMatch(/"visibilitychange", \(\) => void \(doc\.visibilityState === "visible" && SENDS\.resume\(\)\)/);
    expect(sends).not.toMatch(/sessionStorage/);
    const page = stripComments(readOurs("screens/draw.tsx"));
    const panel = stripComments(readOurs("components/world-verify.tsx"));
    for (const src of [page, panel]) {
      expect(src).not.toMatch(/DRAW_SENDS|HELD_CLAIMS|sendStore|claimStore|sessionStorage/);
      expect(src).toMatch(/from "\.\.\/sends"/);
    }
  });
});

describe("the thirteenth review of G-D4 (2026-11-25): facts only in memory are page-wide, vanished records unlock, a spoiled own key keeps its facts, the gate's unreadable-record rule", () => {
  const jar = { chainId: 1, account: A, kind: "jar" as const, call, asked: false };
  /** One storage every tab reads at once, with a switch to make every write throw. */
  const shared = () => {
    const box = new Map<string, string>();
    const o = { full: false };
    const s = {
      get length() {
        return box.size;
      },
      key: (i: number) => [...box.keys()][i] ?? null,
      getItem: (k: string) => box.get(k) ?? null,
      setItem: (k: string, x: string) => {
        if (o.full) throw new Error("QuotaExceededError");
        box.set(k, x);
      },
      removeItem: (k: string) => void box.delete(k),
    };
    return { box, o, s };
  };
  const tab = (st: ReturnType<typeof shared>, name: string, now: () => number) => sendLedger(() => st.s, undefined, now, { tab: name, timer: () => () => {} });

  it("human-step (wallet switch after an unsaved claim hash): every entry this page holds whose facts could not be saved is listed page-wide (unsavedSends), whatever wallet the page shows, until a write of it lands", () => {
    let t = T0;
    const st = shared();
    const l = tab(st, "A", () => t);
    const x = l.open({ chainId: 1, account: A, kind: "claim", voucher, asked: false }).id;
    expect(l.lastGate(x, { durable: true })).toBe("ok");
    st.o.full = true;
    l.answered(x);
    l.hashed(x, H1);
    expect(l.unsaved(x)).toBe(true);
    // not scoped to a wallet: the page reads it the same whichever wallet it shows now
    expect(l.unsavedSends(1).map((e) => [e.id, e.account, e.hash, e.kind])).toEqual([[x, A.toLowerCase(), H1, "claim"]]);
    expect(l.unsavedSends(1301)).toEqual([]);
    st.o.full = false;
    t += 1000;
    l.fresh();
    expect(l.unsavedSends(1)).toEqual([]);
  });

  it("ledger (vanished junk key): a full scan drops every unreadable key that no longer exists in storage, and forget() of a key that already vanished clears it (no dead button)", () => {
    const t = T0;
    const st = shared();
    const a = tab(st, "A", () => t);
    const b = tab(st, "B", () => t);
    st.box.set("hook.sends.x", "{spoiled");
    a.fresh();
    b.fresh();
    expect(b.locked(1, A, "jar")).toBe(true);
    a.forget("hook.sends.x", a.unreadText("hook.sends.x")!);
    expect(a.locked(1, A, "jar")).toBe(false);
    // B never heard the removal: its next full scan finds the key gone
    b.fresh();
    expect(b.unreadable()).toEqual([]);
    expect(b.locked(1, A, "jar")).toBe(false);
    // the same, pressed in B before any scan: its own Forget of a vanished key clears it
    const c = tab(st, "C", () => t);
    st.box.set("hook.sends.y", "{spoiled");
    c.fresh();
    a.fresh();
    a.forget("hook.sends.y", "{spoiled");
    expect(c.unreadable()).toEqual(["hook.sends.y"]);
    c.forget("hook.sends.y", "{spoiled");
    expect(c.unreadable()).toEqual([]);
    expect(c.locked(1, A, "jar")).toBe(false);
  });

  it("ledger (spoiled own key after ask): the hash is kept unsaved (said so), this tab offers no Forget for that key, and when another tab forgets it this tab's next write puts its facts back; its lock and gate hold the send pending throughout", () => {
    let t = T0;
    const st = shared();
    const a = tab(st, "A", () => t);
    const x = a.open(jar).id;
    expect(a.lastGate(x, { durable: true })).toBe("ok");
    st.box.set(keyOf(x), "{spoiled");
    a.hashed(x, H1);
    a.answered(x);
    expect(a.unsaved(x)).toBe(true);
    expect(a.unsavedSends(1).map((e) => e.hash)).toEqual([H1]);
    a.fresh();
    // no Forget here for a record whose facts this tab holds, and a press anyway removes nothing
    expect(a.unreadable()).toEqual([]);
    a.forget(keyOf(x), "{spoiled");
    expect(st.box.get(keyOf(x))).toBe("{spoiled");
    expect(a.locked(1, A, "jar")).toBe(true);
    const y = a.open(jar).id;
    expect(a.lastGate(y, { durable: true })).toBe("other");
    // another tab, which never read x, may forget it; this tab's next write puts x back, with its hash
    const c = tab(st, "C", () => t);
    c.fresh();
    expect(c.unreadable()).toEqual([keyOf(x)]);
    c.forget(keyOf(x), "{spoiled");
    t += 1000;
    a.fresh();
    expect(entryOf(st.box.get(keyOf(x))!)).toMatchObject({ id: x, hash: H1 });
    expect(a.unsaved(x)).toBe(false);
    c.fresh();
    expect(c.locked(1, A, "jar")).toBe(true);
    const z = c.open(jar).id;
    expect(c.lastGate(z, { durable: true })).toBe("other");
  });

  it("words-tests (gate junk check): an unreadable key of ANOTHER entry appearing between open() and the gate stops the send, said as 'unread' (its Forget), never as another pending send; its own spoiled key is 'stopped'", () => {
    const t = T0;
    const st = shared();
    const l = tab(st, "A", () => t);
    const y = l.open({ ...jar }).id;
    st.box.set("hook.sends.1-0-tabB", "{garbled");
    expect(l.lastGate(y, { durable: true })).toBe("unread");
    expect(l.get(y)?.status).toBe("refused");
    expect(l.get(y)?.askedAt).toBeNull();
    // another wallet's or network's record counts too: the gate cannot read whose it is
    l.forget("hook.sends.1-0-tabB", "{garbled");
    const z = l.open({ ...jar, account: B }).id;
    st.box.set("hook.sends.other", "[1]");
    expect(l.lastGate(z, { durable: true })).toBe("unread");
    // its own key spoiled between open() and the gate: that send is stopped (never 'other'), and its record is then offered for Forget
    l.forget("hook.sends.other", "[1]");
    const o = l.open({ ...jar }).id;
    st.box.set(keyOf(o), "{garbled");
    expect(l.lastGate(o, { durable: true })).toBe("stopped");
    expect(l.unreadable()).toEqual([keyOf(o)]);
  });

  it("money-network nit: a gate stop for 'unsaved' drops the never-asked entry from storage too, so a reload finds nothing pending", () => {
    const t = T0;
    const st = shared();
    const l = tab(st, "A", () => t);
    const z = l.open(jar).id;
    // a storage that silently stops keeping this entry's writes: the open's copy (pending, never asked) is all it holds
    const keep = st.s.setItem;
    st.s.setItem = (k: string, x: string) => (k === keyOf(z) ? undefined : keep(k, x));
    expect(l.lastGate(z, { durable: true })).toBe("unsaved");
    const left = st.box.get(keyOf(z));
    expect(left === undefined || statusOf(entryOf(left)!) !== "pending").toBe(true);
    expect(tab(st, "R", () => t).locked(1, A, "jar")).toBe(false);
  });

  it("money-network nit (rule changed by the twentieth review: measured, not remembered): the storage is measured at the moment of asking, so room again is trusted at once; what this tab knows that storage lacks is measured per entry, and saved once a write of it lands", () => {
    const t = T0;
    const st = shared();
    const l = tab(st, "A", () => t);
    const x = l.open(jar).id;
    expect(l.durable()).toBe(true);
    st.o.full = true;
    l.switching(x, true);
    expect(l.durable()).toBe(false);
    expect(l.unsaved(x)).toBe(true);
    const y = l.open(jar).id;
    expect(l.durable()).toBe(false);
    expect(l.unsaved(y)).toBe(true);
    st.o.full = false;
    expect(l.durable()).toBe(true);
    expect(l.unsaved(x)).toBe(true);
    l.drop(x);
    expect(l.unsaved(x)).toBe(false);
    // y's facts go back with the next full read (a pending entry storage lacks is written back)
    l.fresh();
    expect(l.unsaved(y)).toBe(false);
    const z = l.open(jar).id;
    expect(l.unsaved(z)).toBe(false);
    expect([l.durable(), l.fault()]).toEqual([true, null]);
  });
});

describe("the fourteenth review of G-D4 (2026-11-25): a copy only read from another tab is not this tab's, an own spoiled key locks only its own send", () => {
  const X = A;
  const Y = B;
  const DAY = 86_400_000;
  const jarOf = (account: string) => ({ chainId: 1, account, kind: "jar" as const, call, asked: false });
  /** One storage every tab reads at once. */
  const shared = () => {
    const box = new Map<string, string>();
    const s = {
      get length() {
        return box.size;
      },
      key: (i: number) => [...box.keys()][i] ?? null,
      getItem: (k: string) => box.get(k) ?? null,
      setItem: (k: string, x: string) => void box.set(k, x),
      removeItem: (k: string) => void box.delete(k),
    };
    return { box, s };
  };
  const tab = (st: ReturnType<typeof shared>, name: string, now: () => number) => sendLedger(() => st.s, undefined, now, { tab: name, timer: () => () => {} });

  it("words-tests (spoiled key of a mirrored hashed send → kept): a tab that only READ another tab's pending hashed tip keeps that hash when its key spoils (fifteenth review): pending, locking only its own wallet, said as unsaved; another wallet's claim passes the gate", () => {
    const t = T0;
    const st = shared();
    const S = tab(st, "S", () => t);
    const T = tab(st, "T", () => t);
    const x = S.open(jarOf(X)).id;
    expect(S.lastGate(x, { durable: true })).toBe("ok");
    S.hashed(x, H1);
    T.fresh();
    expect(T.pending(1, X, "jar").map((e) => e.hash)).toEqual([H1]);
    st.box.set(keyOf(x), "{spoiled");
    T.fresh();
    expect(T.unreadable()).toEqual([]);
    expect(T.kept(x)).toBe(true);
    expect(T.pending(1, X, "jar").map((e) => e.hash)).toEqual([H1]);
    expect(T.unsavedSends(1).map((e) => [e.id, e.hash])).toEqual([[x, H1]]);
    expect(T.locked(1, X, "jar")).toBe(true);
    expect(T.locked(1, Y, "jar")).toBe(false);
    expect(T.locked(1, Y, "claim")).toBe(false);
    const y = T.open({ chainId: 1, account: Y, kind: "claim", voucher, asked: false }).id;
    expect(T.lastGate(y, { durable: true })).toBe("ok");
    const z = T.open(jarOf(X)).id;
    expect(T.lastGate(z, { durable: true })).toBe("other");
  });

  it("ledger J1 (a never-asked copy read from another tab, its holder gone, then spoiled): the reading tab offers Forget, and once forgotten nothing locks it, a day or a month later", () => {
    let t = T0;
    const st = shared();
    const A1 = tab(st, "A", () => t);
    const B1 = tab(st, "B", () => t);
    const x = A1.open(jarOf(X)).id;
    B1.fresh();
    A1.leave(false);
    st.box.set(keyOf(x), "{spoiled");
    B1.fresh();
    expect(B1.unreadable()).toEqual([keyOf(x)]);
    B1.forget(keyOf(x), "{spoiled");
    expect(st.box.has(keyOf(x))).toBe(false);
    for (const later of [DAY, 31 * DAY]) {
      t = T0 + later;
      B1.fresh();
      expect(B1.locked(1, X, "jar")).toBe(false);
      expect(B1.locked(1, Y, "jar")).toBe(false);
      expect(B1.locked(1301, Y, "claim")).toBe(false);
    }
  });

  it("words-tests (own spoiled key): a send this tab opened whose key spoiled locks only its own wallet and kind, said as unsaved page-wide; another wallet's claim passes the gate, never 'other'", () => {
    const t = T0;
    const st = shared();
    const l = tab(st, "A", () => t);
    const x = l.open(jarOf(X)).id;
    expect(l.lastGate(x, { durable: true })).toBe("ok");
    st.box.set(keyOf(x), "{spoiled");
    l.fresh();
    expect(l.unreadable()).toEqual([]);
    expect(l.locked(1, X, "jar")).toBe(true);
    expect(l.locked(1, Y, "jar")).toBe(false);
    expect(l.locked(1, Y, "claim")).toBe(false);
    expect(l.locked(1, X, "claim")).toBe(false);
    // its facts are in this page's memory only: said page-wide
    expect(l.unsaved(x)).toBe(true);
    expect(l.unsavedSends(1).map((e) => e.id)).toEqual([x]);
    const y = l.open({ chainId: 1, account: Y, kind: "claim", voucher, asked: false }).id;
    expect(l.lastGate(y, { durable: true })).toBe("ok");
    const z = l.open(jarOf(X)).id;
    expect(l.lastGate(z, { durable: true })).toBe("other");
  });
});

describe("the fifteenth review of G-D4 (2026-11-25): a mirrored copy's known facts are kept when its key spoils; a page frozen a day asks nothing", () => {
  const X = A;
  const Y = B;
  const DAY = 86_400_000;
  const jarOf = (account: string) => ({ chainId: 1, account, kind: "jar" as const, call, asked: false });
  const shared = () => {
    const box = new Map<string, string>();
    const s = {
      get length() {
        return box.size;
      },
      key: (i: number) => [...box.keys()][i] ?? null,
      getItem: (k: string) => box.get(k) ?? null,
      setItem: (k: string, x: string) => void box.set(k, x),
      removeItem: (k: string) => void box.delete(k),
    };
    return { box, s };
  };
  const tab = (st: ReturnType<typeof shared>, name: string, now: () => number) => sendLedger(() => st.s, undefined, now, { tab: name, timer: () => () => {} });
  /** S sends X's tip with hash H1 and is then frozen (it hears nothing); T only read it; then the key spoils and T reads it again */
  const spoiledMirror = () => {
    let t = T0;
    const st = shared();
    const S = tab(st, "S", () => t);
    const T = tab(st, "T", () => t);
    const x = S.open(jarOf(X)).id;
    expect(S.lastGate(x, { durable: true })).toBe("ok");
    S.hashed(x, H1);
    T.fresh();
    st.box.set(keyOf(x), "{spoiled");
    T.fresh();
    return { st, S, T, x, at: (ms: number) => void (t = T0 + ms) };
  };

  it("words-tests/money-network (spoiled key of a mirrored hashed send → hash still shown, same wallet still locked, Forget does not free it): another tab's Forget (or a stale button) removes the key, and T writes the send's facts back at once", () => {
    const { st, T, x } = spoiledMirror();
    expect(T.get(x)).toMatchObject({ hash: H1, status: "pending" });
    T.forget(keyOf(x), "{spoiled");
    expect(entryOf(st.box.get(keyOf(x)) ?? "")).toMatchObject({ id: x, hash: H1 });
    expect(T.locked(1, X, "jar")).toBe(true);
    expect(T.pending(1, X, "jar").map((e) => e.hash)).toEqual([H1]);
    // a tab that never read it, after a reload, still finds it pending: nothing forgot the hash
    const C = tab(st, "C", () => T0);
    C.fresh();
    expect(C.pending(1, X, "jar").map((e) => e.hash)).toEqual([H1]);
  });

  it("words-tests (spoiled key of a mirrored hashed send → its receipt read frees it): the final receipt ends it here, and the key locks nothing here; its end, in this page's memory only, is said page-wide with its Repair (twentieth review)", () => {
    const { T, x } = spoiledMirror();
    T.resolve(x, "landed", { status: "success", block: 9n });
    expect(T.get(x)?.status).toBe("landed");
    expect(T.locked(1, X, "jar")).toBe(false);
    expect(T.unreadable()).toEqual([]);
    expect(T.kept(x)).toBe(true);
    expect(T.unsavedSends(1).map((e) => [e.id, e.status])).toEqual([[x, "landed"]]);
  });

  it("words-tests (spoiled key of a mirrored hashed send → no unlock while its key is spoiled, sixteenth review): never unlockable, a press unlocks nothing, however long; Repair writes its facts back, then its own unlock (the hash it shows) frees it", () => {
    const { st, T, x, at } = spoiledMirror();
    for (const ms of [0, LIVE_MS + 1, 10 * LIVE_MS]) {
      at(ms);
      expect(T.unlockable(x)).toBe(false);
      expect(T.unlockAt(x)).toBeNull();
      expect(T.unlock(x, H1)?.status).toBe("pending");
    }
    // a press that saw another hash unlocks nothing either
    expect(T.unlock(x, H2)?.status).toBe("pending");
    expect(T.locked(1, X, "jar")).toBe(true);
    T.repair(x, "{spoiled");
    expect(T.kept(x)).toBe(false);
    expect(entryOf(st.box.get(keyOf(x)) ?? "")).toMatchObject({ id: x, hash: H1 });
    expect(T.unlock(x, H2)?.status).toBe("pending");
    expect(T.unlock(x, H1)?.status).toBe("unlocked");
    expect(T.locked(1, X, "jar")).toBe(false);
    expect(T.unreadable()).toEqual([]);
  });

  it("ledger (a mirrored ask with no hash, its key spoiled): kept, pending, its no-request unlock on the 60 s rule; a mirrored copy with neither a hash nor an ask is dropped as before", () => {
    let t = T0;
    const st = shared();
    const S = tab(st, "S", () => t);
    const T = tab(st, "T", () => t);
    const x = S.open(jarOf(X)).id;
    expect(S.lastGate(x, { durable: true })).toBe("ok");
    const n = S.open(jarOf(Y)).id;
    S.leave(false);
    T.fresh();
    st.box.set(keyOf(x), "{spoiled-x");
    st.box.set(keyOf(n), "{spoiled-n");
    T.fresh();
    expect(T.kept(x)).toBe(true);
    expect(T.unreadable()).toEqual([keyOf(n)]);
    expect(T.locked(1, X, "jar")).toBe(true);
    expect(T.unsavedSends(1).map((e) => [e.id, e.hash, e.askedAt])).toEqual([[x, null, T0]]);
    // sixteenth review: never unlockable while its key is spoiled; repaired, the 60 s rule runs from the repair
    expect(T.unlockable(x)).toBe(false);
    t = T0 + ASK_UNLOCK_MS;
    expect(T.unlockable(x)).toBe(false);
    expect(T.unlock(x, null)?.status).toBe("pending");
    T.repair(x, "{spoiled-x");
    expect(T.kept(x)).toBe(false);
    expect(T.unsavedSends(1)).toEqual([]);
    expect(T.unlockAt(x)).toBe(T0 + 2 * ASK_UNLOCK_MS);
    expect(T.unlockable(x)).toBe(false);
    t = T0 + 2 * ASK_UNLOCK_MS;
    expect(T.unlockable(x)).toBe(true);
    expect(T.unlock(x, null)?.status).toBe("unlocked");
    expect(T.unreadable()).toEqual([keyOf(n)]);
  });

  it("ledger nit (a page frozen for days asks nothing): the last gate refuses an entry this page life opened more than a day ago ('waited'), and drops it", () => {
    let t = T0;
    const st = shared();
    const l = tab(st, "A", () => t);
    const x = l.open(jarOf(X)).id;
    t = T0 + DAY + 1;
    expect(l.lastGate(x, { durable: true })).toBe("waited");
    expect(l.pending(1, X, "jar")).toEqual([]);
    const y = l.open(jarOf(X)).id;
    t += DAY + 1;
    expect(l.lastGate(y, { durable: true })).toBe("waited");
    const z = l.open(jarOf(X)).id;
    t += DAY - 1;
    expect(l.lastGate(z, { durable: true })).toBe("ok");
  });
});

describe("the sixteenth review of G-D4 (2026-11-25): a kept copy never offers an unlock while its key is spoiled; Repair writes its facts back", () => {
  const X = A;
  const Y = B;
  const jarOf = (account: string) => ({ chainId: 1, account, kind: "jar" as const, call, asked: false });
  /** One storage every tab reads at once, one clock, and timers that run as the clock moves (S beats every 5 s while it holds a request). */
  const live = () => {
    const box = new Map<string, string>();
    const s = {
      get length() {
        return box.size;
      },
      key: (i: number) => [...box.keys()][i] ?? null,
      getItem: (k: string) => box.get(k) ?? null,
      setItem: (k: string, x: string) => void box.set(k, x),
      removeItem: (k: string) => void box.delete(k),
    };
    let t = T0;
    const timers: { at: number; fn: () => void; dead: boolean }[] = [];
    const timer = (fn: () => void, ms: number) => {
      const x = { at: t + ms, fn, dead: false };
      timers.push(x);
      return () => void (x.dead = true);
    };
    const advance = (ms: number) => {
      const end = t + ms;
      for (;;) {
        const due = timers.filter((x) => !x.dead && x.at <= end).sort((a, b) => a.at - b.at)[0];
        if (!due) break;
        t = due.at;
        due.dead = true;
        due.fn();
      }
      t = end;
    };
    const tab = (name: string) => sendLedger(() => s, undefined, () => t, { tab: name, timer });
    return { box, tab, advance, now: () => t };
  };

  it("ledger (kept-unlock.ts: S live, T kept, 95 s): T offers no unlock and its gate for X does not pass while S's send is pending; after Repair, S's beat and hash reach storage and T sees them", () => {
    const w = live();
    const S = w.tab("S");
    const T = w.tab("T");
    const x = S.open(jarOf(X)).id;
    expect(S.lastGate(x, { durable: true })).toBe("ok");
    w.advance(3000);
    T.fresh();
    w.box.set(keyOf(x), "{spoiled");
    w.advance(1000);
    T.fresh();
    expect(T.kept(x)).toBe(true);
    expect(T.unreadable()).toEqual([]);
    // 95 s: S still holds the wallet's promise; its beats are refused on the spoiled key, so T's stored facts are frozen
    w.advance(95_000);
    T.fresh();
    expect(S.isLive(x)).toBe(true);
    expect(w.box.get(keyOf(x))).toBe("{spoiled");
    expect(T.unlockable(x)).toBe(false);
    expect(T.unlockAt(x)).toBeNull();
    expect(T.unlock(x, null)?.status).toBe("pending");
    // the person approves in S's wallet prompt: real ETH goes out, its hash refused on the spoiled key
    S.hashed(x, H1);
    S.answered(x);
    expect(S.unsaved(x)).toBe(true);
    const y = T.open(jarOf(X)).id;
    expect(T.lastGate(y, { durable: true })).toBe("other");
    // another wallet is not locked by it
    const z = T.open(jarOf(Y)).id;
    expect(T.lastGate(z, { durable: true })).toBe("ok");
    // Repair: T's kept facts written back at once; S's next read lands its hash; T sees it
    T.repair(x, "{spoiled");
    expect(T.kept(x)).toBe(false);
    S.fresh();
    expect(entryOf(w.box.get(keyOf(x)) ?? "")).toMatchObject({ id: x, hash: H1 });
    expect(S.unsaved(x)).toBe(false);
    T.fresh();
    expect(T.get(x)).toMatchObject({ hash: H1, status: "pending" });
    expect(T.unlockable(x)).toBe(false);
  });

  it("ledger (after Repair, a live writer's heartbeat lands again): S still holds its request; its next beat reaches storage and T reads it as live, so no unlock is offered while it beats", () => {
    const w = live();
    const S = w.tab("S");
    const T = w.tab("T");
    const x = S.open(jarOf(X)).id;
    expect(S.lastGate(x, { durable: true })).toBe("ok");
    T.fresh();
    w.box.set(keyOf(x), "{spoiled");
    w.advance(95_000);
    T.fresh();
    expect(T.kept(x)).toBe(true);
    T.repair(x, "{spoiled");
    w.advance(BEAT_MS + 1);
    T.fresh();
    expect(T.liveElsewhere(x)).toBe(true);
    w.advance(ASK_UNLOCK_MS + LIVE_MS);
    T.fresh();
    expect(S.isLive(x)).toBe(true);
    expect(T.unlockable(x)).toBe(false);
  });

  it("ledger (Repair re-reads the key): a key whose text changed since the line was drawn is left as it is; a key no longer kept is not touched", () => {
    const w = live();
    const S = w.tab("S");
    const T = w.tab("T");
    const x = S.open(jarOf(X)).id;
    expect(S.lastGate(x, { durable: true })).toBe("ok");
    T.fresh();
    w.box.set(keyOf(x), "{spoiled");
    T.fresh();
    w.box.set(keyOf(x), "{spoiled-again");
    T.repair(x, "{spoiled");
    expect(w.box.get(keyOf(x))).toBe("{spoiled-again");
    expect(T.kept(x)).toBe(true);
    T.fresh();
    T.repair(x, "{spoiled-again");
    expect(entryOf(w.box.get(keyOf(x)) ?? "")).toMatchObject({ id: x });
    const before = w.box.get(keyOf(x));
    w.advance(1000);
    T.repair(x, before!);
    expect(w.box.get(keyOf(x))).toBe(before);
  });

  it("ledger (a read copy unlocked elsewhere is not final): its key spoils; this tab does not keep it (its writer may hold a hash it cannot hear of): the record is listed unreadable, with its Forget, and locks", () => {
    const w = live();
    const S = w.tab("S");
    const T = w.tab("T");
    const x = S.open(jarOf(X)).id;
    expect(S.lastGate(x, { durable: true })).toBe("ok");
    w.advance(ASK_UNLOCK_MS);
    expect(S.unlock(x, null)?.status).toBe("unlocked");
    T.fresh();
    expect(T.get(x)?.status).toBe("unlocked");
    w.box.set(keyOf(x), "{spoiled");
    T.fresh();
    expect(T.kept(x)).toBe(false);
    expect(T.unreadable()).toEqual([keyOf(x)]);
    expect(T.locked(1, Y, "jar")).toBe(true);
    // a copy ended by its final receipt is final: kept, it locks nothing
    const S2 = w.tab("S2");
    const T2 = w.tab("T2");
    w.box.clear();
    const z = S2.open(jarOf(Y)).id;
    expect(S2.lastGate(z, { durable: true })).toBe("ok");
    S2.hashed(z, H2);
    S2.resolve(z, "landed", { status: "success", block: 9n });
    T2.fresh();
    w.box.set(keyOf(z), "{spoiled-z");
    T2.fresh();
    expect(T2.kept(z)).toBe(true);
    expect(T2.unreadable()).toEqual([]);
    expect(T2.locked(1, Y, "jar")).toBe(false);
  });
});

describe("the seventeenth review of G-D4 (2026-11-25): Repair never erases, a stale Repair reads again, the old blob stays until its entries landed, only a real hash is stored", () => {
  const X = A;
  const Y = B;
  const jarOf = (account: string) => ({ chainId: 1, account, kind: "jar" as const, call, asked: false });
  /** One storage every tab reads at once, that can be full (setItem throws) and records every remove; one clock. */
  const disk = () => {
    const box = new Map<string, string>();
    const o = { full: false, removed: [] as string[] };
    const s = {
      get length() {
        return box.size;
      },
      key: (i: number) => [...box.keys()][i] ?? null,
      getItem: (k: string) => box.get(k) ?? null,
      setItem: (k: string, x: string) => {
        if (o.full) throw new Error("QuotaExceededError");
        box.set(k, x);
      },
      removeItem: (k: string) => {
        o.removed.push(k);
        box.delete(k);
      },
    };
    let t = T0;
    const tab = (name: string) => sendLedger(() => s, undefined, () => t, { tab: name, timer: () => () => {} });
    return { box, o, tab, at: (ms: number) => void (t = T0 + ms) };
  };
  /** S sends a real-ETH tip of X with hash H1 and closes before its receipt; T read it; then its key spoils and T keeps it. */
  const keptHashed = () => {
    const d = disk();
    const S = d.tab("S");
    const T = d.tab("T");
    const x = S.open(jarOf(X)).id;
    expect(S.lastGate(x, { durable: true })).toBe("ok");
    S.hashed(x, H1);
    S.answered(x);
    S.leave(false);
    T.fresh();
    expect(T.get(x)).toMatchObject({ hash: H1, status: "pending" });
    d.box.set(keyOf(x), "{spoiled");
    T.fresh();
    expect(T.kept(x)).toBe(true);
    return { ...d, T, x };
  };

  it("ledger (repair-full.ts: Repair while site data is full): the spoiled text stays in storage untouched, the key stays unreadable here, the copy stays kept and pending and says it could not be repaired; another tab U then still sees the record as unreadable and its gate does not pass", () => {
    const { box, o, tab, T, x } = keptHashed();
    o.full = true;
    expect(T.repair(x, "{spoiled")).toBe("full");
    expect(box.get(keyOf(x))).toBe("{spoiled");
    expect(o.removed.filter((k) => k === keyOf(x))).toEqual([]);
    expect(T.kept(x)).toBe(true);
    expect(T.repairFailed(x)).toBe("full");
    expect(T.get(x)).toMatchObject({ hash: H1, status: "pending" });
    expect(T.unsaved(x)).toBe(true);
    expect(T.unlockable(x)).toBe(false);
    expect(T.locked(1, X, "jar")).toBe(true);
    // room again: a new tab (or T reloaded) sees the record as one it cannot read, so no second real-ETH tip passes the gate beside H1
    o.full = false;
    const U = tab("U");
    const y = U.open(jarOf(X)).id;
    expect(U.unreadable()).toEqual([keyOf(x)]);
    expect(U.lastGate(y, { durable: true })).toBe("unread");
    // the Repair pressed again with room: written over the spoiled text, read back, and U sees H1 pending
    expect(T.repair(x, "{spoiled")).toBe("repaired");
    expect(T.kept(x)).toBe(false);
    expect(T.repairFailed(x)).toBeNull();
    expect(T.unsaved(x)).toBe(false);
    expect(entryOf(box.get(keyOf(x)) ?? "")).toMatchObject({ id: x, hash: H1 });
    expect(o.removed.filter((k) => k === keyOf(x))).toEqual([]);
    U.fresh();
    expect(U.get(x)).toMatchObject({ hash: H1, status: "pending" });
    const y2 = U.open(jarOf(X)).id;
    expect(U.lastGate(y2, { durable: true })).toBe("other");
  });

  it("ledger (Repair writes over, never removes first): the spoiled key is replaced by setItem with the kept facts; no removeItem of it at any point", () => {
    const { o, T, x } = keptHashed();
    expect(T.repair(x, "{spoiled")).toBe("repaired");
    expect(o.removed.filter((k) => k === keyOf(x))).toEqual([]);
  });

  it("ledger (a write that does not read back): the key stays unreadable here and the copy kept, as with a full disk; said by its own cause (eighteenth review)", () => {
    const d = keptHashed();
    const { T, x } = d;
    // a storage whose write lands as something else (it does not read back equal)
    const real = d.box.set.bind(d.box);
    d.box.set = ((k: string, v: string) => real(k, k === keyOf(x) && v.startsWith("{") && v !== "{spoiled" ? `${v} ` : v)) as typeof d.box.set;
    expect(T.repair(x, "{spoiled")).toBe("unwritten");
    expect(T.kept(x)).toBe(true);
    expect(T.repairFailed(x)).toBe("unwritten");
  });

  it("ledger (repair-stale.ts: Repair with a stale shown text, another tab repaired it and this tab missed the event): the key is read again at the press, so the copy is no longer kept and its line is drawn again from what storage holds; never a silent no-op", () => {
    const d = disk();
    const S = d.tab("S");
    const T1 = d.tab("T1");
    const T2 = d.tab("T2");
    const x = S.open(jarOf(X)).id;
    expect(S.lastGate(x, { durable: true })).toBe("ok");
    T1.fresh();
    T2.fresh();
    d.box.set(keyOf(x), "{spoiled");
    T1.fresh();
    T2.fresh();
    expect(T1.kept(x)).toBe(true);
    expect(T2.repair(x, T2.unreadText(keyOf(x))!)).toBe("repaired");
    // T1 never heard of it: its line still shows "{spoiled"
    expect(T1.unreadText(keyOf(x))).toBe("{spoiled");
    let told = 0;
    T1.subscribe(() => void told++);
    expect(T1.repair(x, "{spoiled")).toBe("changed");
    expect(told).toBeGreaterThan(0);
    expect(T1.kept(x)).toBe(false);
    expect(T1.unreadText(keyOf(x))).toBeNull();
    expect(T1.unlockAt(x)).not.toBeNull();
    // a key that spoiled again with another text: the stale press reads the new text, so the next press repairs it
    d.box.set(keyOf(x), "{spoiled-again");
    T1.fresh();
    expect(T1.kept(x)).toBe(true);
    T2.fresh();
    expect(T1.repair(x, "{spoiled")).toBe("changed");
    expect(T1.unreadText(keyOf(x))).toBe("{spoiled-again");
    expect(T1.repair(x, T1.unreadText(keyOf(x))!)).toBe("repaired");
    expect(T1.kept(x)).toBe(false);
  });

  it("ledger (legacy-full.ts: the seventh build's blob while site data is full): the blob stays until every entry it carried was written and read back; another tab still finds the send then", () => {
    const d = disk();
    const H = `0x${"bb".repeat(32)}`;
    const e = { id: "old1", kind: "jar", chainId: 1, account: X.toLowerCase(), hash: H, askedAt: T0 - 5000, at: T0 - 5000, call: { name: "tip", to: X, data: "0x12", value: "1", suffix: null, words: "w" }, status: "pending" };
    d.box.set(LEGACY_KEY, JSON.stringify({ old1: JSON.stringify(e) }));
    d.o.full = true;
    const L = d.tab("L");
    L.fresh();
    expect(L.get("old1")).toMatchObject({ hash: H, status: "pending" });
    expect(d.box.has(LEGACY_KEY)).toBe(true);
    expect(d.box.has(keyOf("old1"))).toBe(false);
    d.o.full = false;
    const M = d.tab("M");
    expect(M.pending(1, X, "jar").map((x) => x.hash)).toEqual([H]);
    expect(d.box.has(LEGACY_KEY)).toBe(false);
    expect(entryOf(d.box.get(keyOf("old1")) ?? "")).toMatchObject({ id: "old1", hash: H });
  });

  it("ledger (badhash.ts: a wallet answer that is not a 0x-prefixed 32-byte hash): never stored as a hash; the entry stays pending, erred, readable in storage, so no other wallet's send is stopped as 'unread'", () => {
    for (const bad of [undefined, "0x1234", `0x${"zz".repeat(32)}`, `${"44".repeat(32)}`, 12345]) {
      const d = disk();
      const S = d.tab("S");
      const T = d.tab("T");
      const x = S.open(jarOf(X)).id;
      expect(S.lastGate(x, { durable: true })).toBe("ok");
      S.hashed(x, bad as unknown as Hex);
      S.answered(x);
      expect(S.unsaved(x), String(bad)).toBe(false);
      expect(S.get(x)).toMatchObject({ hash: null, erred: true, status: "pending" });
      expect(entryOf(d.box.get(keyOf(x)) ?? "")).toMatchObject({ id: x, hash: null, erred: true });
      T.fresh();
      expect(T.unreadable()).toEqual([]);
      expect(T.get(x)).toMatchObject({ hash: null, status: "pending" });
      const y = T.open(jarOf(Y)).id;
      expect(T.lastGate(y, { durable: true })).toBe("ok");
      const z = T.open(jarOf(X)).id;
      expect(T.lastGate(z, { durable: true })).toBe("other");
    }
  });

  it("ledger nit (the last gate is scoped by kind, kept as it is): a jar send of a wallet passes while that wallet's badge claim is pending, and a second jar send does not", () => {
    const d = disk();
    const S = d.tab("S");
    const c = S.open({ chainId: 1, account: X, kind: "claim", voucher, asked: false }).id;
    expect(S.lastGate(c, { durable: true })).toBe("ok");
    const x = S.open(jarOf(X)).id;
    expect(S.lastGate(x, { durable: true })).toBe("ok");
    const y = S.open(jarOf(X)).id;
    expect(S.lastGate(y, { durable: true })).toBe("other");
  });
});

describe("the eighteenth review of G-D4 (2026-11-25): the old blob never writes over what it does not own, a failed Repair is said by its cause, the storage is trusted again only after a fresh probe", () => {
  const X = A;
  const Y = B;
  const DAY = 86_400_000;
  const jarOf = (account: string) => ({ chainId: 1, account, kind: "jar" as const, call, asked: false });
  /** One storage every tab reads at once, one clock. `mode`: every write lands ("ok"), throws a quota error ("full"), throws a security
   *  error ("blocked"), or is dropped without a word for the ledger's keys ("forgetful"); `refuse`: keys whose write throws a quota error;
   *  `probeDrops`: the probe key's write is dropped without a word; `reads`: every getItem, by key. */
  const disk = () => {
    const box = new Map<string, string>();
    const o = { mode: "ok" as "ok" | "full" | "blocked" | "forgetful", refuse: new Set<string>(), probeDrops: false, reads: new Map<string, number>() };
    const s = {
      get length() {
        return box.size;
      },
      key: (i: number) => [...box.keys()][i] ?? null,
      getItem: (k: string) => {
        o.reads.set(k, (o.reads.get(k) ?? 0) + 1);
        return box.get(k) ?? null;
      },
      setItem: (k: string, x: string) => {
        if (o.mode === "full" || o.refuse.has(k)) throw new Error("QuotaExceededError");
        if (o.mode === "blocked") throw new Error("SecurityError");
        if (k === PROBE_KEY && o.probeDrops) return;
        if (o.mode === "forgetful" && k.startsWith(SENDS_PREFIX)) return;
        box.set(k, x);
      },
      removeItem: (k: string) => void box.delete(k),
    };
    let t = T0;
    const tab = (name: string) => sendLedger(() => s, undefined, () => t, { tab: name, timer: () => () => {} });
    return { box, o, tab, at: (ms: number) => void (t = T0 + ms), adv: (ms: number) => void (t += ms) };
  };
  /** The seventh build's blob entry, in its old shape. */
  const old = (id: string, hash: Hex | null, account: string) =>
    JSON.stringify({ id, kind: "jar", chainId: 1, account: account.toLowerCase(), hash, askedAt: T0 - 5000, at: T0 - 5000, call: { name: "tip", to: X, data: "0x12", value: "1", suffix: null, words: "w" }, status: "pending" });

  it("ledger (legacy2.ts, money-network): the blob kept because another entry's write failed is never written over a landed send's tombstone: a new tab sees the tombstone, the wallet is not locked", () => {
    const d = disk();
    d.box.set(LEGACY_KEY, JSON.stringify({ a: old("a", H1, X), b: old("b", H2, Y) }));
    // b's write fails (a quota): the blob stays
    d.o.refuse.add(keyOf("b"));
    const T = d.tab("T");
    T.fresh();
    expect(T.get("a")).toMatchObject({ status: "pending", hash: H1 });
    expect(d.box.has(LEGACY_KEY)).toBe(true);
    T.resolve("a", "landed", { status: "success", block: 5n });
    T.shown("a");
    expect(T.locked(1, X, "jar")).toBe(false);
    for (const ms of [3600e3, DAY, 2 * DAY, 10 * DAY]) {
      d.adv(ms);
      T.fresh();
    }
    expect(graveOf(d.box.get(keyOf("a")) ?? "")).toMatchObject({ id: "a", hash: H1, end: { status: "success" } });
    // a new tab U: the tombstone's law decides, the hash it resolved stays resolved
    const U = d.tab("U");
    U.fresh();
    U.fresh();
    expect(graveOf(d.box.get(keyOf("a")) ?? "")).toMatchObject({ id: "a", hash: H1 });
    expect(U.get("a")).toBeUndefined();
    expect(U.pending(1, X, "jar")).toEqual([]);
    expect(U.locked(1, X, "jar")).toBe(false);
    // and an hour later still
    d.adv(3600e3);
    const V = d.tab("V");
    V.fresh();
    expect(V.locked(1, X, "jar")).toBe(false);
    expect(graveOf(d.box.get(keyOf("a")) ?? "")).toMatchObject({ id: "a", hash: H1 });
  });

  for (const order of ["the spoiled key first", "the blob first"] as const) {
    it(`ledger (legacy-grave2.ts, words-tests, ${order}): a spoiled key is never written over by the import, its copy is kept (it locks only its own wallet); a landed, pruned send stays a tombstone in a new tab and its wallet's next tip passes`, () => {
      const d = disk();
      const blob = JSON.stringify({ old1: old("old1", H1, Y), old2: old("old2", H2, X) });
      if (order === "the spoiled key first") {
        d.box.set(keyOf("old1"), "{spoiled");
        d.box.set(LEGACY_KEY, blob);
      } else {
        d.box.set(LEGACY_KEY, blob);
        d.box.set(keyOf("old1"), "{spoiled");
      }
      // a page's first read (one pull): the spoiled key's copy is kept at once, never a record that locks every wallet
      const K = d.tab("K");
      expect(K.unreadable()).toEqual([]);
      expect(K.locked(1, Y, "jar")).toBe(true);
      const L = d.tab("L");
      L.fresh();
      expect(d.box.get(keyOf("old1"))).toBe("{spoiled");
      expect(d.box.has(LEGACY_KEY)).toBe(true);
      expect(entryOf(d.box.get(keyOf("old2")) ?? "")?.hash).toBe(H2);
      expect(L.kept("old1")).toBe(true);
      expect(L.get("old1")).toMatchObject({ hash: H1, status: "pending" });
      expect(L.locked(1, Y, "jar")).toBe(true);
      expect(L.unreadable()).toEqual([]);
      L.resolve("old2", "landed", { status: "success", block: 9n });
      expect(L.get("old2")?.status).toBe("landed");
      d.at(2 * DAY);
      L.fresh();
      L.fresh();
      expect(graveOf(d.box.get(keyOf("old2")) ?? "")).toMatchObject({ id: "old2", hash: H2 });
      expect(d.box.get(keyOf("old1"))).toBe("{spoiled");
      const M = d.tab("M");
      M.fresh();
      expect(graveOf(d.box.get(keyOf("old2")) ?? "")).toMatchObject({ id: "old2", hash: H2 });
      expect(M.get("old2")).toBeUndefined();
      expect(M.pending(1, X, "jar")).toEqual([]);
      const g = M.open(jarOf(X)).id;
      expect(M.lastGate(g, { durable: true })).toBe("ok");
      expect(d.box.get(keyOf("old1"))).toBe("{spoiled");
      expect(M.kept("old1")).toBe(true);
      expect(M.locked(1, Y, "jar")).toBe(true);
      expect(M.unreadable()).toEqual([]);
    });
  }

  it("ledger (the tombstone's law on the import): a blob copy whose hash its tombstone resolved stays resolved; one carrying a hash the tombstone did not resolve brings the entry back, pending", () => {
    const d = disk();
    const unlockedNoHash = { id: "old3", chainId: 1, account: X.toLowerCase(), hash: null, askedAt: T0 - 5000, unlock: { at: T0 - 4000, sawHash: null }, gone: T0 };
    const landed = { id: "old4", chainId: 1, account: Y.toLowerCase(), hash: H2, askedAt: T0 - 5000, end: { status: "success" as const, block: 4n }, gone: T0 };
    d.box.set(keyOf("old3"), graveText(unlockedNoHash));
    d.box.set(keyOf("old4"), graveText(landed));
    d.box.set(LEGACY_KEY, JSON.stringify({ old3: old("old3", H1, X), old4: old("old4", H2, Y) }));
    const N = d.tab("N");
    N.fresh();
    expect(N.get("old3")).toMatchObject({ hash: H1, status: "pending" });
    expect(entryOf(d.box.get(keyOf("old3")) ?? "")).toMatchObject({ id: "old3", hash: H1 });
    expect(N.locked(1, X, "jar")).toBe(true);
    expect(N.get("old4")).toBeUndefined();
    expect(graveOf(d.box.get(keyOf("old4")) ?? "")).toMatchObject({ id: "old4", hash: H2, end: { status: "success" } });
    expect(N.locked(1, Y, "jar")).toBe(false);
  });

  it("ledger (the blob is read at most once per page life): a blob kept for an entry that cannot be written is not read again by every pull of that page", () => {
    const d = disk();
    d.box.set(LEGACY_KEY, JSON.stringify({ a: old("a", H1, X), b: old("b", H2, Y) }));
    d.o.refuse.add(keyOf("b"));
    const T = d.tab("T");
    T.fresh();
    T.fresh();
    T.get("a");
    T.fresh();
    expect(d.box.has(LEGACY_KEY)).toBe(true);
    expect(d.o.reads.get(LEGACY_KEY)).toBe(1);
    // a new page life reads it once more
    d.tab("U").fresh();
    expect(d.o.reads.get(LEGACY_KEY)).toBe(2);
  });

  it("ledger (afterrepair.ts, words-tests): a failed Repair marks the storage as not holding the ledger (its cause: site data full); a later Repair that lands, with a fresh probe that passes, makes it hold again, so an unrelated wallet's tip passes the gate", () => {
    const d = disk();
    const S = d.tab("S");
    const T = d.tab("T");
    const x = S.open(jarOf(X)).id;
    expect(S.lastGate(x, { durable: true })).toBe("ok");
    S.hashed(x, H1);
    S.answered(x);
    S.leave(false);
    T.fresh();
    d.box.set(keyOf(x), "{spoiled");
    T.fresh();
    expect(T.kept(x)).toBe(true);
    expect(T.durable()).toBe(true);
    d.o.mode = "full";
    expect(T.repair(x, "{spoiled")).toBe("full");
    expect(T.repairFailed(x)).toBe("full");
    expect(T.durable()).toBe(false);
    expect(T.fault()).toBe("full");
    d.o.mode = "ok";
    expect(T.repair(x, "{spoiled")).toBe("repaired");
    expect(T.repairFailed(x)).toBeNull();
    expect(T.kept(x)).toBe(false);
    expect(T.unsavedSends(1)).toEqual([]);
    expect(T.durable()).toBe(true);
    expect(T.fault()).toBeNull();
    const y = T.open(jarOf(Y)).id;
    expect(T.lastGate(y, { durable: true })).toBe("ok");
  });

  it("ledger (never trusted without the probe): a Repair that lands while the probe key still does not hold leaves the storage measured as not holding, by the cause measured now (twentieth review)", () => {
    const d = disk();
    const S = d.tab("S");
    const T = d.tab("T");
    const x = S.open(jarOf(X)).id;
    expect(S.lastGate(x, { durable: true })).toBe("ok");
    S.hashed(x, H1);
    S.answered(x);
    S.leave(false);
    T.fresh();
    d.box.set(keyOf(x), "{spoiled");
    T.fresh();
    d.o.mode = "full";
    expect(T.repair(x, "{spoiled")).toBe("full");
    d.o.mode = "ok";
    d.o.probeDrops = true;
    expect(T.repair(x, "{spoiled")).toBe("repaired");
    expect(T.durable()).toBe(false);
    expect(T.fault()).toBe("unwritten");
    // the last gate measures the storage at the moment of asking: its own ask reads back, but the probe does not hold, so nothing is sent
    const q = T.open(jarOf(Y)).id;
    expect(T.lastGate(q, { durable: true })).toBe("unsaved");
    // the probe holds again: measured at once
    d.o.probeDrops = false;
    expect([T.durable(), T.fault()]).toEqual([true, null]);
    T.resolve(x, "landed", { status: "success", block: 3n });
    expect(T.durable()).toBe(true);
  });

  it("ledger (by cause): a failed Repair and the storage's state name what failed: a quota (full), a refusal of any other kind (blocked), or a write that did not read back (unwritten)", () => {
    for (const [mode, why] of [
      ["full", "full"],
      ["blocked", "blocked"],
      ["forgetful", "unwritten"],
    ] as const) {
      const d = disk();
      const S = d.tab("S");
      const T = d.tab("T");
      const x = S.open(jarOf(X)).id;
      expect(S.lastGate(x, { durable: true })).toBe("ok");
      S.hashed(x, H1);
      S.answered(x);
      S.leave(false);
      T.fresh();
      d.box.set(keyOf(x), "{spoiled");
      T.fresh();
      d.o.mode = mode;
      expect(T.repair(x, "{spoiled"), mode).toBe(why);
      expect(T.repairFailed(x), mode).toBe(why);
      expect(T.fault(), mode).toBe(why);
      expect(d.box.get(keyOf(x))).toBe("{spoiled");
    }
    // the probe at the start of a page life, by cause too
    const full = disk();
    full.o.mode = "full";
    expect(full.tab("F").fault()).toBe("full");
    const blocked = disk();
    blocked.o.mode = "blocked";
    expect(blocked.tab("B").fault()).toBe("blocked");
    expect(sendLedger(() => null).fault()).toBe("blocked");
    const dropped = disk();
    dropped.o.probeDrops = true;
    expect(dropped.tab("D").fault()).toBe("unwritten");
    expect(disk().tab("K").fault()).toBeNull();
  });

  it("ledger (any later write; rule changed by the twentieth review: another entry's unsaved state never locks a wallet but its own): a hash whose write failed is measured unsaved and said page-wide while the storage holds what else it is given; another wallet's send passes the gate; once a write of it lands it is saved", () => {
    const d = disk();
    const T = d.tab("T");
    const x = T.open(jarOf(X)).id;
    expect(T.lastGate(x, { durable: true })).toBe("ok");
    const z = T.open(jarOf(Y)).id;
    expect(T.lastGate(z, { durable: true })).toBe("ok");
    d.o.refuse.add(keyOf(x));
    T.hashed(x, H1);
    expect(T.fault()).toBe("full");
    expect(T.unsaved(x)).toBe(true);
    // another entry's write lands, but x's hash is still in this page's memory only: said page-wide, it locks only its own wallet
    T.hashed(z, H2);
    expect(T.durable()).toBe(true);
    expect(T.unsaved(z)).toBe(false);
    expect(T.unsavedSends(1).map((e) => [e.id, e.hash])).toEqual([[x, H1]]);
    expect(T.locked(1, X, "jar")).toBe(true);
    // a third wallet's send: its own ask lands and reads back, so it passes
    const q = T.open(jarOf("0x00000000000000000000000000000000000000E5")).id;
    expect(T.lastGate(q, { durable: true })).toBe("ok");
    d.o.refuse.clear();
    T.answered(x);
    expect(T.unsaved(x)).toBe(false);
    expect(entryOf(d.box.get(keyOf(x)) ?? "")).toMatchObject({ id: x, hash: H1 });
    expect(T.durable()).toBe(true);
  });
});

describe("the nineteenth review of G-D4 (2026-11-25): a kept copy never blocks the storage's trust, a wallet's answer that is not a hash is a stored fact, the old blob past the tombstone horizon", () => {
  const X = A;
  const Y = B;
  const Z = "0x00000000000000000000000000000000000000E5";
  const DAY = 86_400_000;
  const jarOf = (account: string) => ({ chainId: 1, account, kind: "jar" as const, call, asked: false });
  /** One storage every tab reads at once, one clock. `mode`: every write lands ("ok"), throws a quota error ("full"), or is dropped without
   *  a word for the ledger's keys ("forgetful"; the probe key still holds). */
  const disk = () => {
    const box = new Map<string, string>();
    const o = { mode: "ok" as "ok" | "full" | "forgetful" };
    const s = {
      get length() {
        return box.size;
      },
      key: (i: number) => [...box.keys()][i] ?? null,
      getItem: (k: string) => box.get(k) ?? null,
      setItem: (k: string, x: string) => {
        if (o.mode === "full") throw Object.assign(new Error("The quota has been exceeded."), { name: "QuotaExceededError", code: 22 });
        if (o.mode === "forgetful" && k.startsWith(SENDS_PREFIX)) return;
        box.set(k, x);
      },
      removeItem: (k: string) => void box.delete(k),
    };
    let t = T0;
    const tab = (name: string) => sendLedger(() => s, undefined, () => t, { tab: name, timer: () => () => {} });
    return { box, o, tab, adv: (ms: number) => void (t += ms), now: () => t };
  };
  /** The seventh build's blob entry, in its old shape, its last fact at `at`. */
  const old = (id: string, hash: Hex | null, account: string, at = T0 - 5000) =>
    JSON.stringify({ id, kind: "jar", chainId: 1, account: account.toLowerCase(), hash, askedAt: at, at, call: { name: "tip", to: X, data: "0x12", value: "1", suffix: null, words: "w" }, status: "pending" });
  /** The draw page's ask(): storage read again, the lock, open, durable(), or the entry dropped with the wallet asked nothing. */
  const ask = (l: Ledger, who: string): { id: string; durable: boolean; fault: string | null } => {
    l.fresh();
    if (l.locked(1, who, "jar")) throw new Error("held");
    const id = l.open(jarOf(who)).id;
    const durable = l.durable();
    if (!durable) {
      l.drop(id);
      l.shown(id);
    }
    return { id, durable, fault: l.fault() };
  };
  /** Wallet Y's tip, kept here: from the old blob over a spoiled key, or another tab's hashed send whose key spoiled after this tab read it. */
  const keptY = (d: ReturnType<typeof disk>, from: "blob" | "tab") => {
    if (from === "blob") {
      d.box.set(keyOf("b"), "{spoiled");
      d.box.set(LEGACY_KEY, JSON.stringify({ b: old("b", H2, Y) }));
      const T = d.tab("T");
      T.fresh();
      return { T, k: "b" };
    }
    const S = d.tab("S");
    const k = S.open(jarOf(Y)).id;
    expect(S.lastGate(k, { durable: true })).toBe("ok");
    S.hashed(k, H2);
    S.answered(k);
    S.leave(false);
    const T = d.tab("T");
    T.fresh();
    d.box.set(keyOf(k), "{spoiled");
    T.fresh();
    return { T, k };
  };

  for (const from of ["blob", "tab"] as const) {
    it(`money-network (kept-block.ts, Y's copy kept from ${from === "blob" ? "the old blob" : "another tab"}): after one quota error and room again, X's next ask lands and the storage is trusted again; X and an unrelated wallet Z pass the last gate; Y stays locked and kept, with its Repair`, () => {
      const d = disk();
      const { T, k } = keptY(d, from);
      expect(T.kept(k)).toBe(true);
      expect(T.durable()).toBe(true);
      expect(T.locked(1, Y, "jar")).toBe(true);
      expect(T.locked(1, X, "jar")).toBe(false);
      d.o.mode = "full";
      expect(ask(T, X)).toMatchObject({ durable: false, fault: "full" });
      d.o.mode = "ok";
      d.adv(1000);
      const x = ask(T, X);
      expect(x).toMatchObject({ durable: true, fault: null });
      expect(entryOf(d.box.get(keyOf(x.id)) ?? "")?.id).toBe(x.id);
      expect(T.lastGate(x.id, { durable: true })).toBe("ok");
      const z = ask(T, Z);
      expect(z.durable).toBe(true);
      expect(T.lastGate(z.id, { durable: true })).toBe("ok");
      // the kept copy still locks only its own wallet, said page-wide with its Repair (never an unlock)
      expect(T.kept(k)).toBe(true);
      expect(T.locked(1, Y, "jar")).toBe(true);
      expect(T.unsavedSends(1).map((e) => e.id)).toEqual([k]);
      expect(T.unlockable(k)).toBe(false);
      expect(() => ask(T, Y)).toThrow("held");
      expect(d.box.get(keyOf(k))).toBe("{spoiled");
    });
  }

  it("human-step (recover3.ts, the draw page's ask() each try): with Y's blob copy kept, the first ask with room is trusted again, [true, null], and every later one; Y stays locked; repairing it is not needed for that", () => {
    const d = disk();
    const { T, k } = keptY(d, "blob");
    d.o.mode = "full";
    expect(ask(T, X)).toMatchObject({ durable: false, fault: "full" });
    d.o.mode = "ok";
    for (let i = 0; i < 4; i++) {
      d.adv(60_000);
      const x = ask(T, X);
      expect([x.durable, x.fault], `try ${i}`).toEqual([true, null]);
      T.drop(x.id);
      T.shown(x.id);
    }
    expect(T.locked(1, X, "jar")).toBe(false);
    expect(T.locked(1, Y, "jar")).toBe(true);
    expect(T.kept(k)).toBe(true);
    const z = ask(T, Z);
    expect(T.lastGate(z.id, { durable: true })).toBe("ok");
  });

  it("ledger (kept-full.ts): B keeps A's hashed tip for X (its key spoiled); B's own tip for Y meets one heartbeat while site data is full; room again and every write of B lands: durable() true, fault() null, Z's tip passes the gate; X stays locked; with two kept copies (repair2.ts) no Repair is needed either", () => {
    const d = disk();
    const A1 = d.tab("A");
    const a1 = A1.open(jarOf(X)).id;
    expect(A1.lastGate(a1, { durable: true })).toBe("ok");
    A1.hashed(a1, H1);
    A1.answered(a1);
    const a2 = A1.open(jarOf(Z)).id;
    expect(A1.lastGate(a2, { durable: true })).toBe("ok");
    A1.hashed(a2, H2);
    A1.answered(a2);
    A1.leave(false);
    const Bt = d.tab("B");
    Bt.fresh();
    d.box.set(keyOf(a1), "{bad1");
    d.box.set(keyOf(a2), "{bad2");
    Bt.fresh();
    expect(Bt.kept(a1)).toBe(true);
    expect(Bt.kept(a2)).toBe(true);
    const b1 = Bt.open(jarOf(Y)).id;
    expect(Bt.lastGate(b1, { durable: true })).toBe("ok");
    d.o.mode = "full";
    Bt.hashed(b1, `0x${"22".repeat(32)}`);
    expect(Bt.durable()).toBe(false);
    expect(Bt.fault()).toBe("full");
    d.o.mode = "ok";
    Bt.answered(b1);
    Bt.resolve(b1, "landed", { status: "success", block: 3n });
    expect(Bt.unsaved(b1)).toBe(false);
    expect(Bt.durable()).toBe(true);
    expect(Bt.fault()).toBeNull();
    // the first Repair leaves the second kept copy kept, and the storage stays trusted
    expect(Bt.repair(a1, "{bad1")).toBe("repaired");
    expect(Bt.durable()).toBe(true);
    expect(Bt.kept(a2)).toBe(true);
    expect(Bt.locked(1, Z, "jar")).toBe(true);
    const y = Bt.open(jarOf(Y)).id;
    expect(Bt.lastGate(y, { durable: true })).toBe("ok");
  });

  it("words-tests (keptblocks.ts): tab T keeps Y's copy; a single quota error on X's hash write; X's next writes land and X is no longer unsaved: durable() true, fault() null; an unrelated wallet Z's gate answers 'ok'; unsavedSends lists only Y's copy", () => {
    const d = disk();
    const { T, k } = keptY(d, "tab");
    const z0 = T.open(jarOf(Z)).id;
    expect(T.lastGate(z0, { durable: true })).toBe("ok");
    T.drop(z0);
    const x = T.open(jarOf(X)).id;
    expect(T.lastGate(x, { durable: true })).toBe("ok");
    d.o.mode = "full";
    T.hashed(x, H1);
    expect(T.durable()).toBe(false);
    expect(T.fault()).toBe("full");
    d.o.mode = "ok";
    T.answered(x);
    expect(T.unsaved(x)).toBe(false);
    expect(entryOf(d.box.get(keyOf(x)) ?? "")?.hash).toBe(H1);
    expect(T.durable()).toBe(true);
    expect(T.fault()).toBeNull();
    expect(T.unsavedSends(1).map((e) => e.id)).toEqual([k]);
    expect(T.locked(1, Z, "jar")).toBe(false);
    const z = T.open(jarOf(Z)).id;
    expect(T.lastGate(z, { durable: true })).toBe("ok");
  });

  it("ledger (the refuted finding; corrected by the twentieth review): a write that does not throw but is not held (the ledger's keys dropped without a word, the probe key still holding) leaves the hash in this page's memory only: unsaved, listed page-wide, fault 'unwritten'; once a write holds, it is saved", () => {
    const d = disk();
    const T = d.tab("T");
    const x = T.open(jarOf(X)).id;
    expect(T.lastGate(x, { durable: true })).toBe("ok");
    d.o.mode = "full";
    T.hashed(x, H1);
    expect(T.durable()).toBe(false);
    d.o.mode = "forgetful";
    T.answered(x);
    expect(T.unsaved(x)).toBe(true);
    expect(T.unsavedSends(1).map((e) => e.hash)).toEqual([H1]);
    expect(entryOf(d.box.get(keyOf(x)) ?? "")?.hash).toBeNull();
    expect(T.fault()).toBe("unwritten");
    d.o.mode = "ok";
    T.resolve(x, "landed", { status: "success", block: 2n });
    expect(entryOf(d.box.get(keyOf(x)) ?? "")?.hash).toBe(H1);
    expect(T.unsaved(x)).toBe(false);
    expect(T.durable()).toBe(true);
  });

  it("words-tests (the non-hash answer is a stored fact): errored(id, answer) stores the wallet's answer once, as plain text of at most 200 characters; another tab and a new page life read it; a later answer never replaces it; an ordinary error stores none", async () => {
    const { answerText, ANSWER_MAX } = await import("../sends");
    const d = disk();
    const T = d.tab("T");
    const x = T.open(jarOf(X)).id;
    expect(T.lastGate(x, { durable: true })).toBe("ok");
    T.errored(x, answerText("0x1234"));
    expect(T.get(x)).toMatchObject({ erred: true, badAnswer: '"0x1234"', status: "pending", hash: null });
    expect(entryOf(d.box.get(keyOf(x)) ?? "")).toMatchObject({ erred: true, badAnswer: '"0x1234"' });
    T.errored(x, answerText("0xffff"));
    expect(T.get(x)?.badAnswer).toBe('"0x1234"');
    const U = d.tab("U");
    U.fresh();
    expect(U.get(x)).toMatchObject({ erred: true, badAnswer: '"0x1234"' });
    expect(U.unreadable()).toEqual([]);
    // the ledger's own guard: a hashed() answer that is not a hash is stored as that answer too
    const y = T.open(jarOf(Y)).id;
    expect(T.lastGate(y, { durable: true })).toBe("ok");
    T.hashed(y, "0xabc" as Hex);
    expect(entryOf(d.box.get(keyOf(y)) ?? "")).toMatchObject({ erred: true, hash: null, badAnswer: '"0xabc"' });
    // bounded, plain text: a long answer, or one with control characters
    const long = answerText({ result: "x".repeat(500), nl: "a\u0000b\u2028c" });
    expect(long.length).toBe(ANSWER_MAX);
    expect(ANSWER_MAX).toBe(200);
    expect(long).not.toMatch(/[\u0000-\u001f\u007f\u2028\u2029]/);
    expect(answerText("a\nb\u2029c")).toBe('"a\\nb c"');
    // an ordinary wallet error stores no answer
    const z = T.open(jarOf(Z)).id;
    expect(T.lastGate(z, { durable: true })).toBe("ok");
    T.errored(z);
    expect(entryOf(d.box.get(keyOf(z)) ?? "")?.badAnswer).toBeUndefined();
    // merged as a fact, set once: the first answer stays in any order
    const f = entryOf(d.box.get(keyOf(x)) ?? "")!;
    expect(merge({ ...f, badAnswer: undefined }, f).badAnswer).toBe('"0x1234"');
    expect(merge(f, { ...f, badAnswer: '"0xffff"' }).badAnswer).toBe('"0x1234"');
    // a stored answer that is not plain bounded text makes the record unreadable here (it is never shown)
    expect(entryOf(textOf({ ...f, badAnswer: "y".repeat(201) }))).toBeNull();
  });

  it("money-network/ledger/words-tests nit (the old blob, day 32; rule changed by the twentieth review: no release by age): a landed send's entry leaves the blob when it is first written, so once its tombstone expired a new tab never brings it back; the blob keeps only the entry it could not write (b, over a spoiled key), and is removed once that one is gone", () => {
    const d = disk();
    d.box.set(keyOf("b"), "{spoiled");
    d.box.set(LEGACY_KEY, JSON.stringify({ a: old("a", H1, X), b: old("b", H2, Y) }));
    const T = d.tab("T");
    T.fresh();
    expect(T.get("a")).toMatchObject({ status: "pending", hash: H1 });
    // a was written and read back: the blob is rewritten without it; b is kept (its key spoiled) and stays in the blob
    expect(Object.keys(JSON.parse(d.box.get(LEGACY_KEY) ?? "{}"))).toEqual(["b"]);
    T.resolve("a", "landed", { status: "success", block: 5n });
    T.shown("a");
    d.adv(DAY + 1000);
    T.fresh();
    expect(graveOf(d.box.get(keyOf("a")) ?? "")).toMatchObject({ id: "a", hash: H1 });
    // day 32: the tombstone is past its 30 days and removed
    d.adv(31 * DAY);
    T.fresh();
    expect(d.box.has(keyOf("a"))).toBe(false);
    const U = d.tab("U");
    U.fresh();
    U.fresh();
    expect(U.get("a")).toBeUndefined();
    expect(U.pending(1, X, "jar")).toEqual([]);
    expect(d.box.has(keyOf("a"))).toBe(false);
    // b is as old, and still imported (no release by age): kept over its spoiled key, locking only Y, with its Repair
    expect(U.kept("b")).toBe(true);
    expect(U.locked(1, Y, "jar")).toBe(true);
    expect(U.locked(1, X, "jar")).toBe(false);
    const g = U.open(jarOf(X)).id;
    expect(U.lastGate(g, { durable: true })).toBe("ok");
    expect(U.repair("b", "{spoiled")).toBe("repaired");
    expect(d.box.has(LEGACY_KEY)).toBe(true);
    // the next page life finds b's record stands: b leaves the blob, and the empty blob is removed
    const V = d.tab("V");
    V.fresh();
    expect(V.get("b")).toMatchObject({ status: "pending", hash: H2 });
    expect(d.box.has(LEGACY_KEY)).toBe(false);
  });
});

describe("the twentieth review of G-D4 (2026-11-25): saved is measured, not remembered; no release by age", () => {
  const X = A;
  const Y = B;
  const Z = "0x00000000000000000000000000000000000000E5";
  const DAY = 86_400_000;
  const jarOf = (account: string) => ({ chainId: 1, account, kind: "jar" as const, call, asked: false });
  /** One storage every tab reads at once, one clock. `mode`: every write lands ("ok"), throws a quota error ("full"), the storage itself is
   *  refused ("blocked": the localStorage getter throws), or a write of the ledger's keys is dropped without a word ("forgetful"; the probe
   *  key still holds). */
  const disk = () => {
    const box = new Map<string, string>();
    const o = { mode: "ok" as "ok" | "full" | "blocked" | "forgetful" };
    const s = {
      get length() {
        return box.size;
      },
      key: (i: number) => [...box.keys()][i] ?? null,
      getItem: (k: string) => box.get(k) ?? null,
      setItem: (k: string, x: string) => {
        if (o.mode === "full") throw Object.assign(new Error("The quota has been exceeded."), { name: "QuotaExceededError", code: 22 });
        if (o.mode === "forgetful" && k.startsWith(SENDS_PREFIX)) return;
        box.set(k, x);
      },
      removeItem: (k: string) => void box.delete(k),
    };
    const storage = () => {
      if (o.mode === "blocked") throw Object.assign(new Error("The operation is insecure."), { name: "SecurityError" });
      return s;
    };
    let t = T0;
    const tab = (name: string) => sendLedger(storage, undefined, () => t, { tab: name, timer: () => () => {} });
    return { box, o, tab, adv: (ms: number) => void (t += ms), now: () => t };
  };
  /** The seventh build's blob entry, in its old shape, its last fact at `at`. */
  const old = (id: string, hash: Hex | null, account: string, at = T0 - 5000) =>
    JSON.stringify({ id, kind: "jar", chainId: 1, account: account.toLowerCase(), hash, askedAt: at, at, call: { name: "tip", to: X, data: "0x12", value: "1", suffix: null, words: "w" }, status: "pending" });
  /** The draw page's ask() (twentieth review): storage read again, the lock, open, then the wallet is asked only while the storage holds
   *  what it is given NOW (durable(), a fresh probe) AND the entry's own open() read back (not unsaved); else it is dropped, asked nothing. */
  const ask = (l: Ledger, who: string): { id: string; sent: boolean; durable: boolean; fault: string | null } => {
    l.fresh();
    if (l.locked(1, who, "jar")) throw new Error("held");
    const id = l.open(jarOf(who)).id;
    const durable = l.durable();
    const sent = durable && !l.unsaved(id);
    if (!sent) {
      l.drop(id);
      l.shown(id);
    }
    return { id, sent, durable, fault: l.fault() };
  };
  /** Wallet Y's hashed tip, kept here: from the old blob over a spoiled key, or another tab's hashed send whose key spoiled after this tab
   *  read it. */
  const keptY = (d: ReturnType<typeof disk>, from: "blob" | "tab") => {
    if (from === "blob") {
      d.box.set(keyOf("b"), "{spoiled");
      d.box.set(LEGACY_KEY, JSON.stringify({ b: old("b", H2, Y) }));
      const T = d.tab("T");
      T.fresh();
      return { T, k: "b" };
    }
    const S = d.tab("S");
    const k = S.open(jarOf(Y)).id;
    expect(S.lastGate(k, { durable: true })).toBe("ok");
    S.hashed(k, H2);
    S.answered(k);
    S.leave(false);
    const T = d.tab("T");
    T.fresh();
    d.box.set(keyOf(k), "{spoiled");
    T.fresh();
    return { T, k };
  };

  for (const from of ["blob", "tab"] as const) {
    it(`money-network/human-step/ledger/words-tests (kept-resolved.ts, keptend.ts, kept-landed.ts, checked.ts; Y's copy kept from ${from === "blob" ? "the old blob" : "another tab"}): Check again ends the kept copy by its receipt; one quota error; with room again the FIRST ask of X is trusted and passes the gate, so does Z's, and two days later; the ended copy is listed page-wide with its Repair`, () => {
      const d = disk();
      const { T, k } = keptY(d, from);
      expect(T.kept(k)).toBe(true);
      // the page-wide line's Check again found its final receipt (recheckById then resolve)
      T.resolve(k, "landed", { status: "success", block: 5n });
      T.shown(k);
      expect(T.get(k)?.status).toBe("landed");
      expect(T.kept(k)).toBe(true);
      expect(T.locked(1, Y, "jar")).toBe(false);
      // its end is in this page's memory only (its key is spoiled): measured so, and listed page-wide with its Repair
      expect(T.unsaved(k)).toBe(true);
      expect(T.unsavedSends(1).map((e) => [e.id, e.status, e.hash])).toEqual([[k, "landed", H2]]);
      d.o.mode = "full";
      expect(ask(T, X)).toMatchObject({ sent: false, durable: false, fault: "full" });
      d.o.mode = "ok";
      d.adv(60_000);
      const x = ask(T, X);
      expect([x.sent, x.durable, x.fault]).toEqual([true, true, null]);
      expect(T.lastGate(x.id, { durable: true })).toBe("ok");
      const z = ask(T, Z);
      expect(z.sent).toBe(true);
      expect(T.lastGate(z.id, { durable: true })).toBe("ok");
      T.resolve(z.id, "refused");
      d.adv(2 * DAY);
      const z2 = ask(T, Z);
      expect([z2.sent, z2.fault]).toEqual([true, null]);
      expect(T.lastGate(z2.id, { durable: true })).toBe("ok");
      // the copy still says it could not be saved, with its Repair; the Repair writes it back and the line goes
      expect(T.unsavedSends(1).map((e) => e.id)).toEqual([k]);
      expect(T.repair(k, "{spoiled")).toBe("repaired");
      expect(T.unsaved(k)).toBe(false);
      expect(T.unsavedSends(1)).toEqual([]);
      expect(entryOf(d.box.get(keyOf(k)) ?? "")?.end?.block).toBe(5n);
    });
  }

  it("ledger (same-facts.ts): T's write of S's receipt meets a quota error; S's own watch then stores the SAME receipt; T measures its facts as saved, and its first ask of X with room is trusted and passes the gate", () => {
    const d = disk();
    const S = d.tab("S");
    const k = S.open(jarOf(Y)).id;
    expect(S.lastGate(k, { durable: true })).toBe("ok");
    S.hashed(k, H2);
    const T = d.tab("T");
    T.fresh();
    d.o.mode = "full";
    T.resolve(k, "landed", { status: "success", block: 9n });
    expect(T.unsaved(k)).toBe(true);
    expect(T.durable()).toBe(false);
    expect(T.fault()).toBe("full");
    d.o.mode = "ok";
    d.adv(2000);
    S.resolve(k, "landed", { status: "success", block: 9n });
    S.answered(k);
    d.adv(1000);
    // what storage holds for k now holds every fact T knows: saved, whatever T's own write did
    expect(T.unsaved(k)).toBe(false);
    d.adv(60_000);
    const x = ask(T, X);
    expect([x.sent, x.durable, x.fault]).toEqual([true, true, null]);
    expect(T.lastGate(x.id, { durable: true })).toBe("ok");
    expect(T.unsavedSends(1)).toEqual([]);
  });

  it("words-tests (refused.ts, the nineteenth review's documented limit is gone): a Tip refused while site data is full holds no fact anyone needs, so it is not unsaved; with room again, without any other write, the next ask of X is trusted and passes the gate, and the day after", () => {
    const d = disk();
    const T = d.tab("T");
    T.fresh();
    const y = T.open(jarOf(Y)).id;
    expect(T.lastGate(y, { durable: true })).toBe("ok");
    T.hashed(y, H2);
    T.answered(y);
    d.o.mode = "full";
    const x = ask(T, X);
    expect(x).toMatchObject({ sent: false, durable: false, fault: "full" });
    expect(T.get(x.id)?.status).toBe("refused");
    expect(T.unsaved(x.id)).toBe(false);
    expect(T.unsavedSends(1)).toEqual([]);
    d.o.mode = "ok";
    d.adv(5000);
    expect(T.durable()).toBe(true);
    const x2 = ask(T, X);
    expect([x2.sent, x2.fault]).toEqual([true, null]);
    expect(T.lastGate(x2.id, { durable: true })).toBe("ok");
    T.resolve(x2.id, "refused");
    T.resolve(y, "landed", { status: "success", block: 7n });
    d.adv(25 * 3600_000);
    T.fresh();
    expect(ask(T, X).sent).toBe(true);
  });

  it("words-tests (forgetful.ts; the nineteenth review's 'refuted finding' test was wrong): a hash whose write is not held lives in this page's memory only, so it IS unsaved and listed page-wide (its line says do not reload, never reload); fault() says the record was not held; no new send is asked over it; with room again the first read writes it back and an unrelated wallet's first ask passes the gate", () => {
    const d = disk();
    const T = d.tab("T");
    const x = T.open(jarOf(X)).id;
    expect(T.lastGate(x, { durable: true })).toBe("ok");
    d.o.mode = "full";
    T.hashed(x, H1);
    expect(T.durable()).toBe(false);
    d.o.mode = "forgetful";
    T.answered(x);
    expect(entryOf(d.box.get(keyOf(x)) ?? "")?.hash).toBeNull();
    expect(T.unsaved(x)).toBe(true);
    expect(T.unsavedSends(1).map((e) => [e.id, e.hash])).toEqual([[x, H1]]);
    expect(T.fault()).toBe("unwritten");
    // an unrelated wallet's ask: its own open() does not read back, so the wallet is asked nothing
    const z = ask(T, Z);
    expect(z).toMatchObject({ sent: false, fault: "unwritten" });
    d.o.mode = "ok";
    d.adv(1000);
    const z2 = ask(T, Z);
    expect([z2.sent, z2.durable, z2.fault]).toEqual([true, true, null]);
    expect(T.lastGate(z2.id, { durable: true })).toBe("ok");
    expect(entryOf(d.box.get(keyOf(x)) ?? "")?.hash).toBe(H1);
    expect(T.unsaved(x)).toBe(false);
    expect(T.unsavedSends(1)).toEqual([]);
    const N = d.tab("N");
    N.fresh();
    expect(N.get(x)).toMatchObject({ status: "pending", hash: H1 });
  });

  it("ledger (durable() is measured at the moment of asking): full, blocked or forgetful site data says so at once, with its cause; room again is trusted at once, with no write of this tab needed; another wallet's unsaved send never locks a wallet but its own", () => {
    const d = disk();
    const T = d.tab("T");
    expect([T.durable(), T.fault()]).toEqual([true, null]);
    d.o.mode = "full";
    expect([T.durable(), T.fault()]).toEqual([false, "full"]);
    d.o.mode = "blocked";
    expect([T.durable(), T.fault()]).toEqual([false, "blocked"]);
    d.o.mode = "ok";
    expect([T.durable(), T.fault()]).toEqual([true, null]);
    // Y's hash is not saved (its key spoiled under this tab's own send): Y is locked, X is not
    const y = T.open(jarOf(Y)).id;
    expect(T.lastGate(y, { durable: true })).toBe("ok");
    d.box.set(keyOf(y), "{spoiled");
    T.fresh();
    T.hashed(y, H2);
    expect(T.unsaved(y)).toBe(true);
    expect(T.durable()).toBe(true);
    expect(T.locked(1, Y, "jar")).toBe(true);
    const x = ask(T, X);
    expect(x.sent).toBe(true);
    expect(T.lastGate(x.id, { durable: true })).toBe("ok");
  });

  it("ledger (measured against a tombstone): T's request, unlocked elsewhere on 'no request' and pruned there into a tombstone, gets its hash while site data is full; the tombstone lacks that hash, so T's facts are unsaved and said page-wide; with room again the next read brings the send back, pending, for every tab", () => {
    const d = disk();
    const T = d.tab("T");
    const x = T.open(jarOf(X)).id;
    expect(T.lastGate(x, { durable: true })).toBe("ok");
    const S = d.tab("S");
    S.fresh();
    d.adv(100_000);
    S.fresh();
    expect(S.unlock(x, null)?.status).toBe("unlocked");
    d.adv(DAY + 1000);
    S.fresh();
    expect(graveOf(d.box.get(keyOf(x)) ?? "")).toMatchObject({ id: x, hash: null });
    d.o.mode = "full";
    T.hashed(x, H1);
    expect(graveOf(d.box.get(keyOf(x)) ?? "")?.hash).toBeNull();
    expect(T.unsaved(x)).toBe(true);
    expect(T.unsavedSends(1).map((e) => [e.id, e.hash])).toEqual([[x, H1]]);
    d.o.mode = "ok";
    T.fresh();
    expect(T.unsaved(x)).toBe(false);
    expect(entryOf(d.box.get(keyOf(x)) ?? "")?.hash).toBe(H1);
    const N = d.tab("N");
    N.fresh();
    expect(N.get(x)).toMatchObject({ status: "pending", hash: H1 });
  });

  it("the law (the old blob, no release by age): a 31-day-old pending hashed blob entry is imported and locks its wallet; a new Tip of that wallet does not pass the gate; only its own final receipt or the person's unlock of that hash releases it", () => {
    for (const how of ["receipt", "unlock"] as const) {
      const d = disk();
      d.adv(32 * DAY);
      d.box.set(LEGACY_KEY, JSON.stringify({ e: old("e", H2, Y, d.now() - 31 * DAY) }));
      const T = d.tab("T");
      T.fresh();
      expect(T.get("e"), how).toMatchObject({ status: "pending", hash: H2 });
      expect(entryOf(d.box.get(keyOf("e")) ?? "")?.hash).toBe(H2);
      expect(d.box.has(LEGACY_KEY)).toBe(false);
      expect(T.locked(1, Y, "jar")).toBe(true);
      const g = T.open(jarOf(Y)).id;
      expect(T.lastGate(g, { durable: true })).toBe("other");
      // a day later, and in a new page life: still held
      d.adv(DAY + 1000);
      const U = d.tab("U");
      U.fresh();
      expect(U.locked(1, Y, "jar")).toBe(true);
      if (how === "receipt") U.resolve("e", "landed", { status: "success", block: 4n });
      else expect(U.unlock("e", H2)?.status).toBe("unlocked");
      expect(U.locked(1, Y, "jar")).toBe(false);
      const h = U.open(jarOf(Y)).id;
      expect(U.lastGate(h, { durable: true })).toBe("ok");
    }
  });
});

describe("the twenty-first review of G-D4 (2026-11-26): no release by age in keep() itself; a tab's own spoiled key can be repaired", () => {
  const X = A;
  const DAY = 86_400_000;
  const jarOf = (account: string) => ({ chainId: 1, account, kind: "jar" as const, call, asked: false });
  /** One storage every tab reads at once, one clock; `mode` "full" throws a quota error on every write; `removed` lists every key a
   *  removeItem took away; `tell(tab, key)` brings that tab the 'storage' event of `key`. */
  const disk = () => {
    const box = new Map<string, string>();
    const o = { mode: "ok" as "ok" | "full" };
    const removed: string[] = [];
    const s = {
      get length() {
        return box.size;
      },
      key: (i: number) => [...box.keys()][i] ?? null,
      getItem: (k: string) => box.get(k) ?? null,
      setItem: (k: string, x: string) => {
        if (o.mode === "full") throw Object.assign(new Error("The quota has been exceeded."), { name: "QuotaExceededError", code: 22 });
        box.set(k, x);
      },
      removeItem: (k: string) => {
        removed.push(k);
        box.delete(k);
      },
    };
    let t = T0;
    const ons = new Map<Ledger, (k?: string | null) => void>();
    const tab = (name: string) => {
      let on: (k?: string | null) => void = () => {};
      const l = sendLedger(() => s, (f) => void (on = f), () => t, { tab: name, timer: () => () => {} });
      ons.set(l, (k) => on(k));
      return l;
    };
    return { box, o, removed, tab, adv: (ms: number) => void (t += ms), now: () => t, tell: (l: Ledger, k: string) => ons.get(l)!(k) };
  };
  /** The seventh build's blob entry of wallet `who`, in its old shape: asked, the wallet erred, no hash, its last fact `at`. */
  const erredBlob = (id: string, who: string, at: number) =>
    JSON.stringify({ id, kind: "jar", chainId: 1, account: who.toLowerCase(), hash: null, askedAt: at, at, erred: true, status: "pending", call: { name: "tip", to: X, data: "0x12", value: "1", suffix: null, words: "w" } });

  it("ledger (s1.ts): an asked, erred, hashless blob entry imported while site data is full is still pending and locks its wallet once room is back, two days later too; a new Tip of that wallet does not pass the last gate; only the person's unlock frees it", () => {
    const d = disk();
    d.box.set(LEGACY_KEY, JSON.stringify({ q: erredBlob("q", X, T0 - 2 * DAY) }));
    d.o.mode = "full";
    const T = d.tab("T");
    T.fresh();
    expect(T.get("q")).toMatchObject({ status: "pending", hash: null, erred: true });
    expect(T.locked(1, X, "jar")).toBe(true);
    d.o.mode = "ok";
    d.adv(1000);
    // the blob is read once per page life: the next full read finds no key for q, and keep() keeps an asked send whatever its age
    T.fresh();
    expect(T.get("q")).toMatchObject({ status: "pending", hash: null });
    expect(T.locked(1, X, "jar")).toBe(true);
    expect(entryOf(d.box.get(keyOf("q")) ?? "")?.askedAt).toBe(T0 - 2 * DAY);
    d.adv(2 * DAY);
    T.fresh();
    expect(T.get("q")?.status).toBe("pending");
    expect(T.locked(1, X, "jar")).toBe(true);
    const g = T.open(jarOf(X)).id;
    expect(T.lastGate(g, { durable: true })).not.toBe("ok");
    // a new page life reads it the same
    const U = d.tab("U");
    U.fresh();
    expect(U.locked(1, X, "jar")).toBe(true);
    // the person's unlock (the erred send's "no request" unlock, on the 60 s rule of stored facts) is what frees it
    expect(T.unlockable("q")).toBe(true);
    expect(T.unlock("q", null)?.status).toBe("unlocked");
    expect(T.locked(1, X, "jar")).toBe(false);
    const h = T.open(jarOf(X)).id;
    expect(T.lastGate(h, { durable: true })).toBe("ok");
  });

  it("ledger (s2.ts): another tab's Tip, asked, the wallet erred, no hash; a day later its key is gone (site data cleared for it): this tab keeps it pending and writes it back, two days later it still locks the wallet; a new Tip does not pass the gate until the person's unlock", () => {
    const d = disk();
    const S = d.tab("S");
    const T = d.tab("T");
    const id = S.open(jarOf(X)).id;
    expect(S.lastGate(id, { durable: true })).toBe("ok");
    S.errored(id);
    T.fresh();
    expect(T.get(id)).toMatchObject({ status: "pending", erred: true, hash: null });
    d.adv(DAY + 5000);
    d.box.delete(keyOf(id));
    d.tell(T, keyOf(id));
    expect(T.get(id)?.status).toBe("pending");
    expect(T.locked(1, X, "jar")).toBe(true);
    expect(entryOf(d.box.get(keyOf(id)) ?? "")?.erred).toBe(true);
    // the same with a full read and the key gone again
    d.box.delete(keyOf(id));
    T.fresh();
    expect(T.get(id)?.status).toBe("pending");
    d.adv(2 * DAY);
    T.fresh();
    expect(T.locked(1, X, "jar")).toBe(true);
    const g = T.open(jarOf(X)).id;
    expect(T.lastGate(g, { durable: true })).toBe("other");
    expect(T.unlock(id, null)?.status).toBe("unlocked");
    const h = T.open(jarOf(X)).id;
    expect(T.lastGate(h, { durable: true })).toBe("ok");
  });

  it("ledger (only a never-asked entry may age out): another tab's claim whose voucher read never asked the wallet, a day past its last fact with its key gone, is dropped here and locks nothing", () => {
    const d = disk();
    const S = d.tab("S");
    const T = d.tab("T");
    const id = S.open({ chainId: 1, account: X, kind: "claim", voucher, asked: false }).id;
    T.fresh();
    expect(T.get(id)?.askedAt).toBeNull();
    S.leave(false);
    d.adv(DAY + 5000);
    d.box.delete(keyOf(id));
    T.fresh();
    expect(T.get(id)).toBeUndefined();
    expect(T.locked(1, X, "claim")).toBe(false);
  });

  it("ledger (the reviewer's G break, seed 1775: a tab's own send whose key spoiled): the sender holds the hash its key cannot take; its Repair writes this tab's facts with setItem over the spoiled text (nothing removed first; site data full leaves the text and says why); then a new tab reads the hash and keeps the wallet locked, the other tab's hashless Repair writes nothing over it, and no 'no request' unlock is offered", () => {
    const d = disk();
    const T0tab = d.tab("T0");
    const T1 = d.tab("T1");
    const id = T0tab.open(jarOf(X)).id;
    expect(T0tab.lastGate(id, { durable: true })).toBe("ok");
    T1.fresh();
    expect(T1.get(id)).toMatchObject({ status: "pending", hash: null });
    d.box.set(keyOf(id), "{spoiled");
    T0tab.fresh();
    T1.fresh();
    expect(T1.kept(id)).toBe(true);
    T0tab.hashed(id, H1);
    T0tab.answered(id);
    expect(d.box.get(keyOf(id))).toBe("{spoiled");
    expect(T0tab.unsaved(id)).toBe(true);
    expect(T0tab.unsavedSends(1).map((e) => [e.id, e.hash])).toEqual([[id, H1]]);
    expect(T0tab.repairable(id)).toBe(true);
    // site data full: nothing written, nothing removed, the spoiled text and the facts stay, the cause said
    d.o.mode = "full";
    expect(T0tab.repair(id, "{spoiled")).toBe("full");
    expect(T0tab.repairFailed(id)).toBe("full");
    expect(d.box.get(keyOf(id))).toBe("{spoiled");
    expect(T0tab.unsaved(id)).toBe(true);
    d.o.mode = "ok";
    expect(T0tab.repair(id, "{spoiled")).toBe("repaired");
    expect(d.removed).not.toContain(keyOf(id));
    expect(entryOf(d.box.get(keyOf(id)) ?? "")).toMatchObject({ id, hash: H1 });
    expect(T0tab.unsaved(id)).toBe(false);
    expect(T0tab.repairable(id)).toBe(false);
    expect(T0tab.unsavedSends(1)).toEqual([]);
    // T1's kept copy has no hash: its stale Repair reads the key again and writes nothing over the hash
    expect(T1.repair(id, "{spoiled")).toBe("changed");
    expect(entryOf(d.box.get(keyOf(id)) ?? "")?.hash).toBe(H1);
    expect(T1.get(id)).toMatchObject({ status: "pending", hash: H1 });
    // the sender goes away; a new tab reads the hash, the wallet stays locked, and no "no request" unlock is ever offered
    T0tab.leave(false);
    d.adv(61_000);
    const N = d.tab("N");
    N.fresh();
    expect(N.get(id)).toMatchObject({ status: "pending", hash: H1 });
    expect(N.locked(1, X, "jar")).toBe(true);
    expect(N.unlockable(id)).toBe(false);
    const g = N.open(jarOf(X)).id;
    expect(N.lastGate(g, { durable: true })).toBe("other");
  });

  it("ledger (ownended.ts): this tab's own hashed send whose key spoiled, ended here by its receipt: listed ended (not kept, no Repair), the key offered for its Forget; the Forget writes the landed facts back and frees the wallet", () => {
    const d = disk();
    const T = d.tab("T");
    const x = T.open(jarOf(X)).id;
    expect(T.lastGate(x, { durable: true })).toBe("ok");
    T.hashed(x, H1);
    T.answered(x);
    d.box.set(keyOf(x), "{spoiled");
    T.fresh();
    expect(T.repairable(x)).toBe(true);
    T.resolve(x, "landed", { status: "success", block: 3n });
    expect(T.kept(x)).toBe(false);
    expect(T.repairable(x)).toBe(false);
    expect(T.unreadable()).toEqual([keyOf(x)]);
    expect(T.unsavedSends(1).map((e) => [e.id, e.status])).toEqual([[x, "landed"]]);
    expect(T.locked(1, X, "jar")).toBe(true);
    // a full read keeps this tab's own end (the line beside the Forget still says it ended)
    T.fresh();
    expect(T.unsavedSends(1).map((e) => [e.id, e.status])).toEqual([[x, "landed"]]);
    T.forget(keyOf(x), "{spoiled");
    expect(entryOf(d.box.get(keyOf(x)) ?? "")?.end?.block).toBe(3n);
    expect(T.unsavedSends(1)).toEqual([]);
    expect(T.locked(1, X, "jar")).toBe(false);
  });
});

describe("the twenty-second review of G-D4 (2026-11-26): no release by age in the write-back either; the Repair line's lock words name what the gate holds", () => {
  const X = A;
  const DAY = 86_400_000;
  const jarOf = (account: string, name = "tip") => ({ chainId: 1, account, kind: "jar" as const, call: { ...(call as object), name } as never, asked: false });
  /** One storage every tab reads at once, one clock; `tell(tab, key)` brings that tab the 'storage' event of `key`. */
  const disk = () => {
    const box = new Map<string, string>();
    const s = {
      get length() {
        return box.size;
      },
      key: (i: number) => [...box.keys()][i] ?? null,
      getItem: (k: string) => box.get(k) ?? null,
      setItem: (k: string, x: string) => void box.set(k, x),
      removeItem: (k: string) => void box.delete(k),
    };
    let t = T0;
    const ons = new Map<Ledger, (k?: string | null) => void>();
    const tab = (name: string) => {
      let on: (k?: string | null) => void = () => {};
      const l = sendLedger(() => s, (f) => void (on = f), () => t, { tab: name, timer: () => () => {} });
      ons.set(l, (k) => on(k));
      return l;
    };
    return { box, tab, adv: (ms: number) => void (t += ms), tell: (l: Ledger, k: string) => ons.get(l)!(k) };
  };
  /** p31.ts: tab S asks its wallet for a Tip of X (the gate answers ok); the wallet errs with no hash, or gives a hash; S leaves. Tab T reads
   *  it and stays open. `days` later every key of the site is cleared while T is open (T hears it), then a new tab U opens a Tip of X. */
  const p31 = (days: number, hashed: boolean) => {
    const d = disk();
    const S = d.tab("S");
    const T = d.tab("T");
    const id = S.open(jarOf(X)).id;
    expect(S.lastGate(id, { durable: true })).toBe("ok");
    if (hashed) S.hashed(id, H1);
    else S.errored(id);
    S.leave(false);
    T.fresh();
    d.adv(days * DAY);
    T.fresh();
    d.box.clear();
    d.tell(T, keyOf(id));
    T.fresh();
    const U = d.tab("U");
    U.fresh();
    const g = U.open(jarOf(X)).id;
    return { d, T, U, id, gate: U.lastGate(g, { durable: true }) };
  };

  for (const days of [29, 31, 400])
    for (const hashed of [false, true])
      it(`money-network (p31.ts, day ${days}, ${hashed ? "hashed" : "erred, no hash"}): site data cleared while another tab holds the asked send: that tab writes its key back, so a new tab's Tip of that wallet does not pass the last gate`, () => {
        const { d, T, U, id, gate } = p31(days, hashed);
        expect(T.get(id)?.status).toBe("pending");
        expect(d.box.has(keyOf(id))).toBe(true);
        expect(entryOf(d.box.get(keyOf(id)) ?? "")).toMatchObject({ id, hash: hashed ? H1 : null });
        expect(T.unsaved(id)).toBe(false);
        expect(U.get(id)?.status).toBe("pending");
        expect(U.locked(1, X, "jar")).toBe(true);
        expect(gate).not.toBe("ok");
      });

  it("money-network (the write-back is the full read's too): an asked send whose key is gone 400 days after its last fact is written back by a plain full read, with nothing told", () => {
    const d = disk();
    const S = d.tab("S");
    const T = d.tab("T");
    const id = S.open(jarOf(X)).id;
    expect(S.lastGate(id, { durable: true })).toBe("ok");
    S.errored(id);
    S.leave(false);
    T.fresh();
    d.adv(400 * DAY);
    d.box.delete(keyOf(id));
    T.fresh();
    expect(entryOf(d.box.get(keyOf(id)) ?? "")).toMatchObject({ id, erred: true });
    const U = d.tab("U");
    U.fresh();
    expect(U.locked(1, X, "jar")).toBe(true);
  });

  it("words-tests (locks.ts, twenty-third review: the spoiled record exercised): the lock a Repair line names is the gate's: with wallet X's own Tip record spoiled (still spoiled at every gate, its hash measured not saved), every draw send of X (tip, entry, close, expire, prize claim, approval) is refused for that pending send ('other', keyed by kind), none of another wallet; a new tab, which cannot read the record, sends nothing at all ('unread')", () => {
    for (const name of ["tip", "enter", "close", "expire", "claimPrize", "approve"]) {
      const d = disk();
      const T = d.tab("T");
      const id = T.open(jarOf(X)).id;
      expect(T.lastGate(id, { durable: true })).toBe("ok");
      d.box.set(keyOf(id), "{spoiled");
      T.hashed(id, H1);
      expect(T.repairable(id)).toBe(true);
      expect(T.unsaved(id)).toBe(true);
      const g = T.open(jarOf(X, name)).id;
      expect(T.lastGate(g, { durable: true }), name).toBe("other");
      // the record is still the spoiled one: the refusal came from this tab's own spoiled send, not from a readable copy
      expect(d.box.get(keyOf(id)), name).toBe("{spoiled");
      const U = d.tab("U");
      U.fresh();
      for (const who of [X, B]) {
        const u = U.open(jarOf(who, name)).id;
        expect(U.lastGate(u, { durable: true }), `${name} ${who}`).toBe("unread");
      }
      const y = T.open(jarOf(B, name)).id;
      expect(T.lastGate(y, { durable: true }), name).toBe("ok");
    }
  });
});

describe("the twenty-third review of G-D4 (2026-11-26): an unlock settles before it releases (per-tab cached storage)", () => {
  const X = A;
  const jarOf = (account: string) => ({ chainId: 1, account, kind: "jar" as const, call, asked: false });
  /** The reviewer's cache.ts: one truth, each tab its own cached copy of it (a write goes to the truth and the writer's cache; another tab's
   *  cache takes it only on sync(tab)), and the page's BroadcastChannel between the tabs that are awake (a frozen or closed tab hears
   *  nothing). `settle`: what the wait of an unlock press does in that tab (by default, the time goes by and that tab's cache catches up:
   *  another tab's write reaches it within the settle). */
  const caches = () => {
    const truth = new Map<string, string>();
    let t = T0;
    type CacheTab = { name: string; l: Ledger; sync: (key?: string | null) => void; quiet: () => void; asleep: boolean; waited: number[] };
    const all: CacheTab[] = [];
    const channels: { owner: CacheTab; fn: ((e: { data?: unknown }) => void) | null }[] = [];
    const mk = (name: string, o: { settle?: (me: CacheTab, ms: number) => Promise<void> } = {}): CacheTab => {
      const cache = new Map(truth);
      const view = {
        get length() {
          return cache.size;
        },
        key: (i: number) => [...cache.keys()][i] ?? null,
        getItem: (k: string) => cache.get(k) ?? null,
        setItem: (k: string, v: string) => {
          cache.set(k, v);
          truth.set(k, v);
        },
        removeItem: (k: string) => {
          cache.delete(k);
          truth.delete(k);
        },
      };
      let on: (k?: string | null) => void = () => {};
      const me = { name, asleep: false, waited: [] } as unknown as CacheTab;
      const slot = { owner: me, fn: null as ((e: { data?: unknown }) => void) | null };
      channels.push(slot);
      const channel = {
        postMessage: (m: unknown) => {
          for (const c of channels) if (c !== slot && !c.owner.asleep && c.fn) c.fn({ data: JSON.parse(JSON.stringify(m)) });
        },
        addEventListener: (_: "message", fn: (e: { data?: unknown }) => void) => void (slot.fn = fn),
      };
      const settle = async (ms: number) => {
        me.waited.push(ms);
        if (o.settle) return o.settle(me, ms);
        t += ms;
        me.sync();
      };
      me.l = sendLedger(() => view, (f) => (on = f), () => t, { tab: name, timer: () => () => {}, channel, settle });
      me.sync = (k = null) => {
        cache.clear();
        for (const [a, b] of truth) cache.set(a, b);
        on(k);
      };
      // the cache takes every value, its 'storage' event not run yet
      me.quiet = () => {
        cache.clear();
        for (const [a, b] of truth) cache.set(a, b);
      };
      all.push(me);
      return me;
    };
    return { truth, mk, go: (ms: number) => void (t += ms), hashOf: (id: string) => entryOf(truth.get(keyOf(id)) ?? "")?.hash ?? null, statusIn: (id: string) => statusOf(entryOf(truth.get(keyOf(id)) ?? "")!) };
  };
  /** S opens a Tip of X and its gate passes; S is frozen and thawed, so its heartbeat is stale in T and T offers the "no request" unlock;
   *  then S's wallet answers: S writes the hash and its final heartbeat, and is frozen again before T's cache holds that write. */
  const reviewerRace = (c: ReturnType<typeof caches>) => {
    const S = c.mk("S");
    const T = c.mk("T");
    const id = S.l.open(jarOf(X)).id;
    expect(S.l.lastGate(id, { durable: true })).toBe("ok");
    T.sync(keyOf(id));
    S.l.leave(true);
    S.asleep = true;
    c.go(200_000);
    S.asleep = false;
    S.l.resume();
    T.sync(keyOf(id));
    c.go(100_000);
    S.l.leave(true);
    S.asleep = true;
    expect(T.l.unlockable(id)).toBe(true);
    S.asleep = false;
    S.l.resume();
    S.l.hashed(id, H1);
    S.l.answered(id);
    S.l.leave(true);
    S.asleep = true;
    expect(c.hashOf(id)).toBe(H1);
    // T's cache does not hold S's write yet
    expect(T.l.get(id)?.hash).toBeNull();
    return { S, T, id };
  };

  it("ledger (the reviewer's cache.ts: each tab its own cache, synced later): T's 'no request' unlock pressed inside the window is refused once the press settles; S's hash survives in storage, and a new tab U's Tip of that wallet does not pass the gate", async () => {
    const c = caches();
    const { S, T, id } = reviewerRace(c);
    const a = await T.l.unlockSettled(id, null);
    expect(T.waited).toEqual([SETTLE_MS]);
    expect(a.why).toBe("changed");
    expect(a.entry).toMatchObject({ status: "pending", hash: H1 });
    expect(c.hashOf(id)).toBe(H1);
    expect(c.statusIn(id)).toBe("pending");
    expect(entryOf(c.truth.get(keyOf(id))!)?.unlock).toBeUndefined();
    // S closes before T's write (there is none) could reach it
    S.asleep = false;
    S.l.leave(false);
    const U = c.mk("U");
    U.l.fresh();
    expect(U.l.locked(1, X, "jar")).toBe(true);
    const g = U.l.open(jarOf(X)).id;
    expect(U.l.lastGate(g, { durable: true })).not.toBe("ok");
  });

  it("ledger (cache.ts, the press itself): without the settle (the bare unlock, as the pages pressed it before) the same press erases the hash in storage; the settled press is what the pages run", async () => {
    const c = caches();
    const { T, id } = reviewerRace(c);
    expect(T.l.unlock(id, null)?.status).toBe("unlocked");
    expect(c.statusIn(id)).toBe("unlocked");
  });

  it("ledger (a live holder answers over the channel): another tab that holds the send's wallet request answers the press with its facts, and the unlock is refused ('held'), nothing written; once that tab is gone the same press unlocks", async () => {
    const c = caches();
    const S = c.mk("S");
    const T = c.mk("T");
    const id = S.l.open(jarOf(X)).id;
    expect(S.l.lastGate(id, { durable: true })).toBe("ok");
    // S's heartbeat lapses (its timers never run: a throttled tab), but S is alive and holds the wallet's promise
    T.sync(keyOf(id));
    c.go(LIVE_MS + ASK_UNLOCK_MS + 1);
    expect(T.l.unlockable(id)).toBe(true);
    const held = await T.l.unlockSettled(id, null);
    expect(held.why).toBe("held");
    expect(held.entry?.status).toBe("pending");
    expect(entryOf(c.truth.get(keyOf(id))!)?.unlock).toBeUndefined();
    // S goes away (its pagehide): it answers no more, and its final heartbeat is written
    S.l.leave(false);
    T.sync(keyOf(id));
    c.go(ASK_UNLOCK_MS + 1);
    expect(T.l.unlockable(id)).toBe(true);
    const freed = await T.l.unlockSettled(id, null);
    expect(freed.why).toBe("unlocked");
    expect(c.statusIn(id)).toBe("unlocked");
  });

  it("ledger (a reading tab answers with a fact the press lacks): R's cache took S's hash, T's did not and the settle does not bring it either; R's answer brings the hash, merged and written back, and nothing is unlocked", async () => {
    const c = caches();
    const S = c.mk("S");
    const R = c.mk("R");
    // T's wait passes with its cache never catching up: only the channel can bring the fact
    const T = c.mk("T", { settle: async () => void c.go(SETTLE_MS) });
    const id = S.l.open(jarOf(X)).id;
    expect(S.l.lastGate(id, { durable: true })).toBe("ok");
    S.l.leave(false);
    S.asleep = true;
    T.sync(keyOf(id));
    R.sync(keyOf(id));
    c.go(LIVE_MS + ASK_UNLOCK_MS + 1);
    expect(T.l.unlockable(id)).toBe(true);
    // a hash comes to storage (S's wallet answered as it went away) and reaches R, not T
    const f = entryOf(c.truth.get(keyOf(id))!)!;
    c.truth.set(keyOf(id), textOf({ ...f, hash: H1 }));
    R.sync(keyOf(id));
    expect(R.l.get(id)?.hash).toBe(H1);
    expect(T.l.get(id)?.hash).toBeNull();
    const a = await T.l.unlockSettled(id, null);
    expect(a.why).toBe("changed");
    expect(a.entry).toMatchObject({ status: "pending", hash: H1 });
    expect(T.l.get(id)?.hash).toBe(H1);
    expect(c.statusIn(id)).toBe("pending");
  });

  it("ledger (nothing anywhere): no other tab, no fact on the way: the unlock still releases, after the settle (SETTLE_MS, 750 ms)", async () => {
    expect(SETTLE_MS).toBe(750);
    const c = caches();
    const S = c.mk("S");
    const id = S.l.open(jarOf(X)).id;
    expect(S.l.lastGate(id, { durable: true })).toBe("ok");
    S.l.leave(false);
    S.asleep = true;
    const T = c.mk("T");
    T.l.fresh();
    c.go(ASK_UNLOCK_MS + 1);
    expect(T.l.unlockable(id)).toBe(true);
    const a = await T.l.unlockSettled(id, null);
    expect(T.waited).toEqual([SETTLE_MS]);
    expect(a.why).toBe("unlocked");
    expect(a.entry?.status).toBe("unlocked");
    expect(c.statusIn(id)).toBe("unlocked");
  });

  it("ledger (a checked unlock of a hashed send): the press settles too; with nothing new it unlocks the hash it saw; with an end that arrived meanwhile it is refused", async () => {
    for (const ended of [false, true]) {
      const c = caches();
      const S = c.mk("S");
      const id = S.l.open(jarOf(X)).id;
      expect(S.l.lastGate(id, { durable: true })).toBe("ok");
      S.l.hashed(id, H1);
      S.l.answered(id);
      S.l.leave(false);
      S.asleep = true;
      const T = c.mk("T", ended ? { settle: async (me) => {
        const f = entryOf(c.truth.get(keyOf(id))!)!;
        c.truth.set(keyOf(id), textOf({ ...f, end: { status: "success", block: 9n } }));
        me.sync();
      } } : {});
      T.l.fresh();
      const a = await T.l.unlockSettled(id, H1);
      expect(a.why, String(ended)).toBe(ended ? "changed" : "unlocked");
      expect(c.statusIn(id), String(ended)).toBe(ended ? "landed" : "unlocked");
    }
  });

  it("ledger (a fact the bare unlock would not refuse on appears while the press settles, read by the press's second read: its 'storage' event has not run yet): the wallet's error and its answer arrive for a 'no request' unlock; the press is refused ('changed') and the page shows them, nothing unlocked", async () => {
    const c = caches();
    const S = c.mk("S");
    const id = S.l.open(jarOf(X)).id;
    expect(S.l.lastGate(id, { durable: true })).toBe("ok");
    S.l.leave(false);
    S.asleep = true;
    const T = c.mk("T", {
      settle: async (me) => {
        const f = entryOf(c.truth.get(keyOf(id))!)!;
        c.truth.set(keyOf(id), textOf({ ...f, erred: true, badAnswer: '"0xbad"' }));
        me.quiet();
      },
    });
    T.l.fresh();
    c.go(ASK_UNLOCK_MS + 1);
    expect(T.l.unlockable(id)).toBe(true);
    const a = await T.l.unlockSettled(id, null);
    expect(a.why).toBe("changed");
    expect(a.entry).toMatchObject({ status: "pending", erred: true });
    expect(c.statusIn(id)).toBe("pending");
    expect(entryOf(c.truth.get(keyOf(id))!)?.unlock).toBeUndefined();
  });

  it("the page's ledger (SENDS) has the channel: a BroadcastChannel named 'hook.sends' where the page has one", () => {
    expect(CHANNEL_NAME).toBe("hook.sends");
    const src = stripComments(readOurs("sends.ts"));
    expect(src).toMatch(/new Channel\(CHANNEL_NAME\)/);
  });
});

describe("the twenty-fourth review of G-D4 (2026-11-26): held means every pending send; the last gate settles across tabs (Web Locks)", () => {
  type Locked = { anyPending(): boolean; sendLock(id: string): Promise<"taken" | "busy" | "none"> };
  const jarOf = (account: string) => ({ chainId: 1, account, kind: "jar" as const, call, asked: false });
  /** localStorage with a quota (keys and values, as a browser counts them): over it a write throws a quota error */
  const quota = () => {
    const m = new Map<string, string>();
    const ctl = { cap: Infinity };
    const used = () => [...m].reduce((n, [k, v]) => n + k.length + v.length, 0);
    const s = {
      get length() {
        return m.size;
      },
      key: (i: number) => [...m.keys()][i] ?? null,
      getItem: (k: string) => m.get(k) ?? null,
      setItem: (k: string, v: string) => {
        const old = m.get(k);
        if (used() - (old === undefined ? 0 : k.length + old.length) + k.length + v.length > ctl.cap) throw Object.assign(new Error("QuotaExceededError"), { name: "QuotaExceededError" });
        m.set(k, v);
      },
      removeItem: (k: string) => void m.delete(k),
    };
    return { m, ctl, used, s };
  };

  it("money-network (full2.ts, the ledger): A's Tip is pending with its hash SAVED (not unsaved), then site data fills: the ledger says a send is held (anyPending), though unsavedSends lists nothing; freeing site data and reloading would erase its record (the next Tip passes the gate), which is why no line may say to", () => {
    const q = quota();
    let t = T0;
    const L = sendLedger(() => q.s, undefined, () => t, { tab: "T", timer: () => () => {} }) as Ledger & Locked;
    const X = L.open({ ...jarOf(A), asked: true }).id;
    L.hashed(X, H1);
    L.answered(X);
    expect(q.m.has(keyOf(X))).toBe(true);
    q.ctl.cap = q.used() + 10;
    expect(L.durable()).toBe(false);
    expect(L.fault()).toBe("full");
    expect(L.unsavedSends(1)).toEqual([]);
    expect(L.anyPending()).toBe(true);
    // the hazard the words must never invite: site data cleared and the page reloaded
    q.m.clear();
    q.ctl.cap = Infinity;
    const N = sendLedger(() => q.s, undefined, () => t, { tab: "N", timer: () => () => {} }) as Ledger & Locked;
    expect(N.anyPending()).toBe(false);
    expect(N.lastGate(N.open(jarOf(A)).id, { durable: true })).toBe("ok");
  });

  it("money-network (full.ts, the ledger): wallet B's Tip pending and saved, wallet A's press refused for its own record: held is true for every wallet, kind and network, saved or not; false once that send ended; a record this page cannot read is held too", () => {
    const q = quota();
    const t = T0;
    const L = sendLedger(() => q.s, undefined, () => t, { tab: "T", timer: () => () => {} }) as Ledger & Locked;
    expect(L.anyPending()).toBe(false);
    const X = L.open({ ...jarOf(B), asked: true }).id;
    L.hashed(X, H1);
    L.answered(X);
    expect(L.locked(1, A, "jar")).toBe(false);
    expect(L.anyPending()).toBe(true);
    // a claim on another network, pending, counts too
    const C = L.open({ chainId: 1301, account: A, kind: "claim", voucher, asked: true }).id;
    L.resolve(X, "landed", { status: "success", block: 9n });
    expect(L.anyPending()).toBe(true);
    L.resolve(C, "refused");
    expect(L.anyPending()).toBe(false);
    // a dropped (never asked) entry holds nothing
    const D = L.open(jarOf(A)).id;
    L.drop(D);
    expect(L.anyPending()).toBe(false);
    // a key under hook.sends. this page cannot read: it may be a pending send
    q.m.set(`${SENDS_PREFIX}spoiled`, "{spoiled");
    L.fresh();
    expect(L.unreadable().length).toBe(1);
    expect(L.anyPending()).toBe(true);
  });

  /** Tabs over one truth, each its own cached copy (synced only on sync()), with timers run by go(ms), and a model of the browser's Web
   *  Locks (navigator.locks): an exclusive lock by name, held while its callback's promise is open; `ifAvailable` answers null when another
   *  holder has it; a closed tab's locks are released (the browser does this). */
  const world = () => {
    const truth = new Map<string, string>();
    let t = T0;
    const timers: { at: number; fn: () => void; dead: boolean }[] = [];
    const held = new Map<string, string>();
    const asked: string[] = [];
    const locksFor = (tab: string) => ({
      request(name: string, opts: { mode: string; ifAvailable: boolean }, cb: (lock: unknown) => unknown): Promise<unknown> {
        asked.push(`${tab}:${name}:${opts.mode}:${opts.ifAvailable}`);
        if (held.has(name)) return Promise.resolve(cb(null));
        held.set(name, tab);
        return Promise.resolve(cb({ name, mode: opts.mode })).finally(() => {
          if (held.get(name) === tab) held.delete(name);
        });
      },
    });
    const mk = (name: string, o: { locks?: boolean } = {}) => {
      const cache = new Map(truth);
      const view = {
        get length() {
          return cache.size;
        },
        key: (i: number) => [...cache.keys()][i] ?? null,
        getItem: (k: string) => cache.get(k) ?? null,
        setItem: (k: string, v: string) => {
          cache.set(k, v);
          truth.set(k, v);
        },
        removeItem: (k: string) => {
          cache.delete(k);
          truth.delete(k);
        },
      };
      let on: (k?: string | null) => void = () => {};
      const timer = (fn: () => void, ms: number) => {
        const x = { at: t + ms, fn, dead: false };
        timers.push(x);
        return () => void (x.dead = true);
      };
      const l = sendLedger(() => view, (f) => (on = f), () => t, { tab: name, timer, ...(o.locks === false ? {} : { locks: locksFor(name) }) } as never) as Ledger & Locked;
      const sync = () => {
        cache.clear();
        for (const [a, b] of truth) cache.set(a, b);
        on(null);
      };
      const close = () => {
        for (const [n, tb] of [...held]) if (tb === name) held.delete(n);
      };
      return { l, sync, close };
    };
    const go = async (ms: number) => {
      const end = t + ms;
      for (;;) {
        const due = timers.filter((x) => !x.dead && x.at <= end).sort((a, b) => a.at - b.at)[0];
        if (!due) break;
        t = Math.max(t, due.at);
        due.dead = true;
        due.fn();
        await new Promise((r) => setImmediate(r));
      }
      t = end;
      await new Promise((r) => setImmediate(r));
    };
    return { truth, held, asked, mk, go };
  };
  const nameOf = (account: string, kind = "jar") => `hook.send.1.${account.toLowerCase()}.${kind}`;
  const X1 = A;
  const X2 = B;

  it("ledger (two tabs, the second within the cache-sync window, both with locks): T takes the send lock and passes the gate; U, whose cache has not taken T's entry yet, cannot take the lock, so its gate answers 'busy' and the entry is dropped (its wallet asked to send nothing); the lock asked is exclusive and only-if-available", async () => {
    const w = world();
    const T = w.mk("T");
    const U = w.mk("U");
    const x = T.l.open(jarOf(X1)).id;
    expect(await T.l.sendLock(x)).toBe("taken");
    expect(T.l.lastGate(x, { durable: true })).toBe("ok");
    expect(w.held.get(nameOf(X1))).toBe("T");
    // U's cache does not hold T's entry yet: without the lock its gate would pass (below)
    const y = U.l.open(jarOf(X1)).id;
    expect(U.l.pending(1, X1, "jar").map((e) => e.id)).toEqual([y]);
    expect(await U.l.sendLock(y)).toBe("busy");
    expect(U.l.lastGate(y, { durable: true })).toBe("busy");
    expect(U.l.get(y)?.status).not.toBe("pending");
    expect(w.asked).toEqual([`T:${nameOf(X1)}:exclusive:true`, `U:${nameOf(X1)}:exclusive:true`]);
    // another wallet, or another kind, is another lock
    const z = U.l.open(jarOf(X2)).id;
    expect(await U.l.sendLock(z)).toBe("taken");
  });

  it("ledger (the lock's life): held from the gate until this send's hash is SAVED, then SETTLE_MS more; a hash that could not be saved keeps it until it is; a refusal or a drop frees it after SETTLE_MS; a closed tab's lock frees at once (the browser releases it)", async () => {
    const w = world();
    const T = w.mk("T");
    const x = T.l.open(jarOf(X1)).id;
    expect(await T.l.sendLock(x)).toBe("taken");
    expect(T.l.lastGate(x, { durable: true })).toBe("ok");
    await w.go(SETTLE_MS * 4);
    expect(w.held.has(nameOf(X1))).toBe(true);
    T.l.hashed(x, H1);
    T.l.answered(x);
    await w.go(SETTLE_MS - 1);
    expect(w.held.has(nameOf(X1))).toBe(true);
    await w.go(2);
    expect(w.held.has(nameOf(X1))).toBe(false);
    // a refused press: freed after SETTLE_MS
    const r = T.l.open(jarOf(X2)).id;
    expect(await T.l.sendLock(r)).toBe("taken");
    expect(T.l.lastGate(r, { durable: true })).toBe("ok");
    T.l.resolve(r, "refused");
    T.l.answered(r);
    await w.go(SETTLE_MS + 1);
    expect(w.held.has(nameOf(X2))).toBe(false);
    // a gate that stops (another send of that wallet and kind pending): freed too
    const s = T.l.open(jarOf(X1)).id;
    expect(await T.l.sendLock(s)).toBe("taken");
    expect(T.l.lastGate(s, { durable: true })).toBe("other");
    await w.go(SETTLE_MS + 1);
    expect(w.held.has(nameOf(X1))).toBe(false);
    // a closed tab: its lock is released, and another tab takes it
    const U = w.mk("U");
    const V = w.mk("V");
    const c = U.l.open(jarOf(X2)).id;
    expect(await U.l.sendLock(c)).toBe("taken");
    U.close();
    expect(await V.l.sendLock(V.l.open(jarOf(X2)).id)).toBe("taken");
  });

  it("ledger (a hash that could not be saved keeps the lock): site data full when the wallet answers; the lock stays past SETTLE_MS until the hash is saved, then SETTLE_MS more", async () => {
    const w = world();
    const box = new Map<string, string>();
    let full = false;
    let t = T0;
    const timers: { at: number; fn: () => void; dead: boolean }[] = [];
    const s = {
      get length() {
        return box.size;
      },
      key: (i: number) => [...box.keys()][i] ?? null,
      getItem: (k: string) => box.get(k) ?? null,
      setItem: (k: string, v: string) => {
        if (full) throw Object.assign(new Error("QuotaExceededError"), { name: "QuotaExceededError" });
        box.set(k, v);
      },
      removeItem: (k: string) => void box.delete(k),
    };
    const held = new Map<string, string>();
    const locks = {
      request(name: string, _o: unknown, cb: (lock: unknown) => unknown) {
        if (held.has(name)) return Promise.resolve(cb(null));
        held.set(name, "T");
        return Promise.resolve(cb({ name })).finally(() => held.delete(name));
      },
    };
    const timer = (fn: () => void, ms: number) => {
      const x = { at: t + ms, fn, dead: false };
      timers.push(x);
      return () => void (x.dead = true);
    };
    const go = async (ms: number) => {
      const end = t + ms;
      for (;;) {
        const due = timers.filter((x) => !x.dead && x.at <= end).sort((a, b) => a.at - b.at)[0];
        if (!due) break;
        t = Math.max(t, due.at);
        due.dead = true;
        due.fn();
        await new Promise((r) => setImmediate(r));
      }
      t = end;
      await new Promise((r) => setImmediate(r));
    };
    void w;
    const L = sendLedger(() => s, undefined, () => t, { tab: "T", timer, locks } as never) as Ledger & Locked;
    const x = L.open(jarOf(X1)).id;
    expect(await L.sendLock(x)).toBe("taken");
    expect(L.lastGate(x, { durable: true })).toBe("ok");
    full = true;
    L.hashed(x, H1);
    L.answered(x);
    expect(L.unsaved(x)).toBe(true);
    await go(SETTLE_MS * 10);
    expect(held.size).toBe(1);
    full = false;
    // the next write of that entry lands (another tab's event, a heartbeat, Check again): saved
    L.fresh();
    L.hashed(x, H1);
    expect(L.unsaved(x)).toBe(false);
    await go(SETTLE_MS + 1);
    expect(held.size).toBe(0);
  });

  it("ledger (a lock-less browser keeps today's behaviour, the documented limit): with no navigator.locks the gate does not ask for a lock, and U inside the window passes the gate beside T's send; with locks it is refused", async () => {
    const w = world();
    const T = w.mk("T", { locks: false });
    const U = w.mk("U", { locks: false });
    const x = T.l.open(jarOf(X1)).id;
    expect(await T.l.sendLock(x)).toBe("none");
    expect(T.l.lastGate(x, { durable: true })).toBe("ok");
    const y = U.l.open(jarOf(X1)).id;
    expect(await U.l.sendLock(y)).toBe("none");
    expect(U.l.lastGate(y, { durable: true })).toBe("ok");
    expect(w.asked).toEqual([]);
    // the same with locks: refused
    const w2 = world();
    const T2 = w2.mk("T");
    const U2 = w2.mk("U");
    const a = T2.l.open(jarOf(X1)).id;
    expect(await T2.l.sendLock(a)).toBe("taken");
    expect(T2.l.lastGate(a, { durable: true })).toBe("ok");
    const b = U2.l.open(jarOf(X1)).id;
    expect(await U2.l.sendLock(b)).toBe("busy");
    expect(U2.l.lastGate(b, { durable: true })).toBe("busy");
  });

  it("ledger (the gate holds the lock on Ethereum): with locks, a chain-1 gate asked without the lock taken answers 'busy'; a send off Ethereum is not locked (sendLock 'none', its gate as before)", async () => {
    const w = world();
    const T = w.mk("T");
    const x = T.l.open(jarOf(X1)).id;
    expect(T.l.lastGate(x, { durable: true })).toBe("busy");
    const c = T.l.open({ chainId: 1301, account: X1, kind: "claim", voucher, asked: false }).id;
    expect(await T.l.sendLock(c)).toBe("none");
    expect(T.l.lastGate(c, { durable: false })).toBe("ok");
    expect(w.asked).toEqual([]);
  });

  it("the sends.ts header names the remaining limits: a browser without navigator.locks, and a frozen holder whose wallet request is still open", () => {
    const head = readOurs("sends.ts").split("import type")[0]!;
    expect(head).toMatch(/navigator\.locks/);
    expect(head).toMatch(/without (navigator\.locks|the Web Locks API)/i);
    expect(head).toMatch(/back\/forward cache|frozen/);
    expect(head).toMatch(/late hash reopens it|a late hash reopens/i);
  });
});

describe("the twenty-fifth review of G-D4 (2026-11-26): held is a send a wallet may have seen, read fresh; a same-tab press waits out its own settle", () => {
  type Held = { anyPending(): boolean; heldSends(): { id: string; kind: string; chainId: number; account: string }[]; sendLock(id: string): Promise<"taken" | "busy" | "none"> };
  /** Tabs over one truth, each its own cached copy: `sync(event)` copies the truth into the cache, with or without its 'storage' event
   *  (a lost event: a page restored from the back/forward cache); a model of Web Locks (exclusive by name, `ifAvailable` answered null
   *  while held, released when the holder's promise settles); timers run by go(ms). */
  const world = () => {
    const truth = new Map<string, string>();
    let t = T0;
    const timers: { at: number; fn: () => void; dead: boolean }[] = [];
    const held = new Map<string, string>();
    const locksFor = (tab: string) => ({
      request(name: string, _o: unknown, cb: (lock: unknown) => unknown): Promise<unknown> {
        if (held.has(name)) return Promise.resolve(cb(null));
        held.set(name, tab);
        return Promise.resolve(cb({ name })).finally(() => {
          if (held.get(name) === tab) held.delete(name);
        });
      },
    });
    const mk = (name: string) => {
      const cache = new Map(truth);
      const view = {
        get length() {
          return cache.size;
        },
        key: (i: number) => [...cache.keys()][i] ?? null,
        getItem: (k: string) => cache.get(k) ?? null,
        setItem: (k: string, v: string) => {
          cache.set(k, v);
          truth.set(k, v);
        },
        removeItem: (k: string) => {
          cache.delete(k);
          truth.delete(k);
        },
      };
      let on: (k?: string | null) => void = () => {};
      const timer = (fn: () => void, ms: number) => {
        const x = { at: t + ms, fn, dead: false };
        timers.push(x);
        return () => void (x.dead = true);
      };
      const l = sendLedger(() => view, (f) => (on = f), () => t, { tab: name, timer, locks: locksFor(name) } as never) as Ledger & Held;
      const sync = (event = true) => {
        cache.clear();
        for (const [a, b] of truth) cache.set(a, b);
        if (event) on(null);
      };
      return { l, sync };
    };
    const go = async (ms: number) => {
      const end = t + ms;
      for (;;) {
        const due = timers.filter((x) => !x.dead && x.at <= end).sort((a, b) => a.at - b.at)[0];
        if (!due) break;
        t = Math.max(t, due.at);
        due.dead = true;
        due.fn();
        await new Promise((r) => setImmediate(r));
      }
      t = end;
      await new Promise((r) => setImmediate(r));
    };
    const kill = () => {
      for (const x of timers) x.dead = true;
    };
    return { truth, held, mk, go, kill };
  };
  const jarOf = (account: string) => ({ chainId: 1, account, kind: "jar" as const, call, asked: false });

  for (const net of [1, 1301]) {
    it(`ledger (orphan.ts, net ${net}): a claim's voucher read of wallet B (never asked) from a tab that was then killed never makes anyPending true in a new page (wallet A), nor in the tab that holds it; a claim whose wallet WAS asked stays held after 25 h`, async () => {
      const w = world();
      const T = w.mk("T");
      const x = T.l.open({ chainId: net, account: B, kind: "claim", voucher, asked: false }).id;
      expect(T.l.anyPending()).toBe(false);
      expect(T.l.heldSends()).toEqual([]);
      w.kill();
      await w.go(5 * 60_000);
      const U = w.mk("U");
      expect(U.l.get(x)?.status).toBe("pending");
      expect(U.l.anyPending()).toBe(false);
      expect(U.l.heldSends()).toEqual([]);
      // the same claim once its wallet was asked: held whatever its age
      const V = w.mk("V");
      const y = V.l.open({ chainId: net, account: B, kind: "claim", voucher, asked: true }).id;
      w.kill();
      await w.go(25 * 3_600_000);
      const N = w.mk("N");
      expect(N.l.anyPending()).toBe(true);
      expect(N.l.heldSends().map((e) => e.id)).toEqual([y]);
    });
  }

  it("ledger (s2.ts S3): a page loaded before another tab's Tip, whose 'storage' event never came (the value is in its cache): anyPending is true without a manual fresh(), and resume() (pageshow, visibilitychange) reads storage again and tells the page", async () => {
    const w = world();
    const T = w.mk("T");
    const U = w.mk("U");
    expect(U.l.anyPending()).toBe(false);
    let told = 0;
    U.l.subscribe(() => void told++);
    const x = T.l.open(jarOf(A)).id;
    expect(await T.l.sendLock(x)).toBe("taken");
    expect(T.l.lastGate(x, { durable: true })).toBe("ok");
    T.l.hashed(x, H1);
    T.l.answered(x);
    U.sync(false);
    expect(U.l.anyPending()).toBe(true);
    expect(U.l.heldSends().map((e) => e.id)).toEqual([x]);
    // a second page restored from the back/forward cache: its pageshow re-reads storage, so its lists hold that send and it is told
    const R = w.mk("R");
    R.l.list(1, A, "jar");
    let toldR = 0;
    R.l.subscribe(() => void toldR++);
    const y = T.l.open(jarOf(B)).id;
    expect(await T.l.sendLock(y)).toBe("taken");
    expect(T.l.lastGate(y, { durable: true })).toBe("ok");
    T.l.hashed(y, H2);
    R.sync(false);
    expect(R.l.list(1, B, "jar").map((e) => e.id)).toEqual([]);
    R.l.resume();
    expect(R.l.list(1, B, "jar").map((e) => e.id)).toEqual([y]);
    expect(toldR).toBeGreaterThan(0);
    void told;
  });

  it("ledger (heldSends, other.ts B and C): wallet B's saved Tip on Ethereum and wallet A's badge claim on 1301 (asked, never answered) are both listed, with what, wallet and network; a dropped or refused send, and a never-asked read, are not", () => {
    const { s } = storageOf();
    const L = sendLedger(() => s, undefined, () => T0, { tab: "T", timer: () => () => {} }) as Ledger & Held;
    const tip = L.open({ chainId: 1, account: B, kind: "jar", call, asked: true }).id;
    L.hashed(tip, H1);
    L.answered(tip);
    const claim = L.open({ chainId: 1301, account: A, kind: "claim", voucher, asked: true }).id;
    const read = L.open({ chainId: 1, account: A, kind: "claim", voucher, asked: false }).id;
    const gone = L.open(jarOf(A)).id;
    L.drop(gone);
    const no = L.open({ chainId: 1, account: A, kind: "jar", call, asked: true }).id;
    L.resolve(no, "refused");
    const got = L.heldSends().map((e) => [e.id, e.kind, e.chainId, e.account]);
    expect(got).toEqual([
      [tip, "jar", 1, B.toLowerCase()],
      [claim, "claim", 1301, A.toLowerCase()],
    ]);
    // TWENTY-SIXTH REVIEW: by network: the pages ask for Ethereum's only, so the valueless test-network claim never holds the remedy back
    expect(L.heldSends(1).map((e) => e.id)).toEqual([tip]);
    expect(L.heldSends(1301).map((e) => e.id)).toEqual([claim]);
    expect(L.anyPending(1)).toBe(true);
    expect(got.some(([id]) => id === read)).toBe(false);
  });

  it("ledger (5a, one tab): a press within SETTLE_MS of this tab's own ended send (the wallet refused) waits out the settle and takes the lock, never 'busy'; another tab's held lock is still 'busy'", async () => {
    const w = world();
    const T = w.mk("T");
    const x = T.l.open(jarOf(A)).id;
    expect(await T.l.sendLock(x)).toBe("taken");
    expect(T.l.lastGate(x, { durable: true })).toBe("ok");
    T.l.resolve(x, "refused");
    T.l.answered(x);
    await w.go(300);
    const y = T.l.open(jarOf(A)).id;
    const asked = T.l.sendLock(y);
    await w.go(SETTLE_MS);
    expect(await asked).toBe("taken");
    expect(w.held.get(`hook.send.1.${A.toLowerCase()}.jar`)).toBe("T");
    expect(T.l.lastGate(y, { durable: true })).toBe("ok");
    // another tab: busy, at once
    const U = w.mk("U");
    expect(await U.l.sendLock(U.l.open(jarOf(A)).id)).toBe("busy");
  });

  it("the sends.ts header names the two lock limits: the release SETTLE_MS after the save (a cache that takes the write later lets a second tab pass; the model's bound), and a frozen tab that keeps its lock after an unlock elsewhere", () => {
    // the header as one text (its comment lines joined)
    const head = readOurs("sends.ts").split("import type")[0]!.replace(/\n\/\/\s*/g, " ");
    expect(head).toMatch(/takes (that|the) write later than SETTLE_MS/i);
    expect(head).toMatch(/700 ms/);
    expect(head).toMatch(/frozen tab keeps its (send )?lock/i);
    expect(head).toMatch(/next press (of that wallet )?may wait for that tab/i);
  });
});
