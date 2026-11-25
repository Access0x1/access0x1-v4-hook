// THE LEDGER OF PENDING SENDS (extend/sends.ts, eighth review of G-D4, 2026-11-24): one localStorage key per entry, each entry a set of
// facts merged by its own rule (a merge that only ever adds facts), its status derived from them, a heartbeat for which tab still holds a
// wallet's promise, "shown" kept in each tab's own memory. Two or three tabs are modelled as Chrome runs them: each tab reads its own copy
// of localStorage, brought up to date only when that tab's 'storage' event arrives, and events can come late, out of order, or never
// (a final sync then brings every tab up to date). No network.

import { type Hex } from "viem";
import { describe, expect, it } from "vitest";
import { BEAT_MS, LEGACY_KEY, LIVE_MS, SENDS_PREFIX, entryOf, keyOf, merge, sendLedger, statusOf, textOf, type Ledger, type SendFacts, type Voucher } from "../sends";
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
  const tab = (name: string): Tab => {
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
    me.l = sendLedger(() => s, (f) => (on = f), () => t, { tab: name, timer });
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

  it("live: a tab's cleared heartbeat (until 0) is final for that tab; otherwise the later 'until' is kept", () => {
    expect(merge(facts({ live: { tab: "a", until: 50 } }), facts({ live: { tab: "a", until: 0 } })).live).toEqual({ tab: "a", until: 0 });
    expect(merge(facts({ live: { tab: "a", until: 0 } }), facts({ live: { tab: "a", until: 50 } })).live).toEqual({ tab: "a", until: 0 });
    expect(merge(facts({ live: { tab: "a", until: 50 } }), facts({ live: { tab: "a", until: 70 } })).live).toEqual({ tab: "a", until: 70 });
    expect(merge(facts({ live: { tab: "a", until: 70 } }), facts({ live: { tab: "a", until: 50 } })).live).toEqual({ tab: "a", until: 70 });
    expect(merge(facts(), facts({ live: { tab: "a", until: 70 } })).live).toEqual({ tab: "a", until: 70 });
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
        ...(rnd() < 0.6 ? { live: { tab: "a", until: pick([0, 10, 20]) } } : {}),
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
    l.forget(`${SENDS_PREFIX}other`);
    expect(box.has(`${SENDS_PREFIX}spoiled`)).toBe(true);
    l.forget(`${SENDS_PREFIX}spoiled`);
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

  it("the seventh review's one blob (key hook.sends) is a record this page cannot read: a lock, kept, removed only by its own unlock", () => {
    const { box, s } = storageOf(new Map([[LEGACY_KEY, '{"x":"{}"}']]));
    const l = sendLedger(() => s);
    expect(l.unreadable()).toEqual([LEGACY_KEY]);
    expect(l.locked(1, A)).toBe(true);
    l.open({ chainId: 1, account: B, kind: "jar", call, asked: true });
    expect(box.get(LEGACY_KEY)).toBe('{"x":"{}"}');
    l.forget(LEGACY_KEY);
    expect(box.has(LEGACY_KEY)).toBe(false);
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
    a.l.unlock(x.id, null);
    a.l.leave();
    w.settle();
    w.advance(25 * 3_600_000);
    b.l.fresh();
    w.settle();
    a.l.fresh();
    w.settle();
    expect(w.disk.has(keyOf(x.id))).toBe(false);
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
    expect(w.disk.has(keyOf(x.id))).toBe(false);
    w.syncAll();
    expect(w.disk.has(keyOf(x.id))).toBe(false);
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
    d.l.unlock(y.id, null);
    c.q.length = 0;
    w.advance(25 * 3_600_000);
    d.l.fresh();
    expect(w.disk.has(keyOf(y.id))).toBe(false);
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

  it("after 24 hours a resolved entry leaves memory and storage; a pending one is kept however old", () => {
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
    expect(box.has(keyOf(done.id))).toBe(false);
    expect(box.has(keyOf(open.id))).toBe(true);
  });
});

describe("property: two or three tabs, every interleaving, events late, out of order or lost, then a final sync (seeded)", () => {
  const RUNS = 3000;
  it(`${RUNS} runs: a hash is never lost; a hashed send without a receipt is pending everywhere unless its unlock saw that hash; a pending entry is never removed; an unreadable key is never erased; every tab agrees after a sync`, () => {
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
      const tabs = Array.from({ length: rnd() < 0.5 ? 2 : 3 }, (_, i) => w.tab(`t${i}`));
      type Sent = { id: string; holder: Tab; answered: boolean; hash?: Hex; unlocks: Set<string>; landed?: true };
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
          }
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
          sends.push({ id: e.id, holder: t, answered: false, unlocks: new Set() });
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
            const after = t.l.unlock(x.id, v.hash);
            if (after?.status === "unlocked" && after.hash) x.unlocks.add(after.hash);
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
        } else if (r < 0.9) {
          const ms = rnd() < 0.04 ? 25 * 3_600_000 : Math.floor(rnd() * 7000);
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
  });
});

describe("the pages use the one ledger, over localStorage", () => {
  it("SENDS is made over localStorage with a 'storage' listener for its own keys and a 'pagehide' that clears its heartbeats; the old per-wallet stores are gone", () => {
    const sends = stripComments(readOurs("sends.ts"));
    expect(sends).toMatch(/export const SENDS: Ledger = sendLedger\(\s*\(\) => \(typeof localStorage === "undefined" \? null : localStorage\)/);
    expect(sends).toMatch(/"storage"/);
    expect(sends).toMatch(/"pagehide", \(\) => SENDS\.leave\(\)/);
    expect(sends).not.toMatch(/sessionStorage/);
    const page = stripComments(readOurs("screens/draw.tsx"));
    const panel = stripComments(readOurs("components/world-verify.tsx"));
    for (const src of [page, panel]) {
      expect(src).not.toMatch(/DRAW_SENDS|HELD_CLAIMS|sendStore|claimStore|sessionStorage/);
      expect(src).toMatch(/from "\.\.\/sends"/);
    }
  });
});
