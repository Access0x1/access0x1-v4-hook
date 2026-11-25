// THE LEDGER OF PENDING SENDS (extend/sends.ts, seventh review of G-D4, 2026-11-24): every write by entry id, a list per wallet and network,
// mirrored into localStorage one text per entry, a late hash never forgotten, resolved entries pruned once shown or after 24 hours. No network.

import { type Hex } from "viem";
import { describe, expect, it } from "vitest";
import { SENDS_KEY, entryOf, sendLedger, type Voucher } from "../sends";
import { readOurs, stripComments } from "./helpers";

const A = "0x00000000000000000000000000000000000000E1";
const B = "0x00000000000000000000000000000000000000E3";
const H1: Hex = `0x${"44".repeat(32)}`;
const H2: Hex = `0x${"66".repeat(32)}`;
const call = { name: "tip", to: A, data: "0x1234", value: 10n ** 16n, suffix: null, words: "w" } as never;
const voucher = { ok: true, again: true, step: { to: A, data: "0xabcd" } } as Voucher;

/** A localStorage of one tab (or every tab: the same map). */
const storageOf = (box = new Map<string, string>()) => ({ box, s: { getItem: (k: string) => box.get(k) ?? null, setItem: (k: string, x: string) => void box.set(k, x) } });

describe("every write goes by entry id", () => {
  it("two sends of one wallet are two entries: resolving one by its own id never touches the other, and the wallet stays locked while either is pending", () => {
    const l = sendLedger();
    const one = l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    l.hashed(one, H1);
    l.resolve(one.id, "unlocked");
    l.shown(one.id);
    const two = l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    l.hashed(two, H2);
    // the first send's own watch ends after all: its entry only
    l.resolve(one.id, "landed", { status: "success", block: 9n });
    expect(l.pending(1, A).map((e) => e.hash)).toEqual([H2]);
    expect(l.locked(1, A)).toBe(true);
    expect(l.locked(1, B)).toBe(false);
    expect(l.locked(1301, A)).toBe(false);
    expect(l.locked(1, A.toLowerCase())).toBe(true);
  });

  it("a hash that arrives for an entry already unlocked opens it again as pending, marked reopened; one already pruned comes back too", () => {
    const l = sendLedger();
    const e = l.open({ chainId: 1, account: A, kind: "claim", voucher, asked: true });
    l.resolve(e.id, "unlocked");
    expect(l.locked(1, A)).toBe(false);
    expect(l.hashed(e, H1)).toMatchObject({ status: "pending", hash: H1, reopened: true });
    expect(l.locked(1, A)).toBe(true);
    const gone = l.open({ chainId: 1, account: B, kind: "jar", call, asked: true });
    l.resolve(gone.id, "unlocked");
    l.shown(gone.id);
    expect(l.list(1, B)).toEqual([]);
    l.hashed(gone, H2);
    expect(l.pending(1, B)).toMatchObject([{ hash: H2, reopened: true }]);
  });

  it("a final receipt stays the entry's end: a hash written again after it does not reopen it", () => {
    const l = sendLedger();
    const e = l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    l.hashed(e, H1);
    l.resolve(e.id, "landed", { status: "success", block: 9n });
    l.hashed(e, H1);
    expect(l.get(e.id)).toMatchObject({ status: "landed", end: { status: "success", block: 9n } });
  });
});

describe("mirrored into localStorage, so a reload, a new tab and every other tab see it", () => {
  it("a new tab (a fresh ledger over the same storage) is locked by a send another tab has not seen resolve; a claim whose voucher is still read is not mirrored", () => {
    const { s } = storageOf();
    const one = sendLedger(() => s);
    const e = one.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    one.hashed(e, H1);
    one.open({ chainId: 1, account: B, kind: "claim", voucher, asked: false });
    const tab = sendLedger(() => s);
    expect(tab.locked(1, A)).toBe(true);
    expect(tab.pending(1, A)).toMatchObject([{ id: e.id, hash: H1, kind: "jar", call }]);
    expect(tab.isLive(e.id)).toBe(false);
    expect(one.isLive(e.id)).toBe(true);
    expect(tab.locked(1, B)).toBe(false);
  });

  it("another tab's change comes in through the 'storage' event, and two tabs writing keep both their sends", () => {
    const { s } = storageOf();
    let changed: () => void = () => {};
    const here = sendLedger(() => s, (f) => (changed = f));
    let told = 0;
    here.subscribe(() => void told++);
    expect(here.locked(1, A)).toBe(false);
    const there = sendLedger(() => s);
    there.hashed(there.open({ chainId: 1, account: A, kind: "jar", call, asked: true }), H1);
    changed();
    expect(told).toBe(1);
    expect(here.locked(1, A)).toBe(true);
    // the other tab sends again before this tab hears of it, then this tab writes its own send: both tabs' sends are kept in the mirror
    const H3: Hex = `0x${"77".repeat(32)}`;
    there.hashed(there.open({ chainId: 1, account: A, kind: "jar", call, asked: true }), H3);
    here.hashed(here.open({ chainId: 1, account: B, kind: "jar", call, asked: true }), H2);
    const third = sendLedger(() => s);
    expect(third.pending(1, A).map((e) => e.hash)).toEqual([H1, H3]);
    expect(third.pending(1, B).map((e) => e.hash)).toEqual([H2]);
  });

  it("one bad entry in storage drops only itself, and a save writes its raw text back as it was", () => {
    const { box, s } = storageOf();
    const one = sendLedger(() => s);
    one.hashed(one.open({ chainId: 1, account: A, kind: "jar", call, asked: true }), H1);
    one.hashed(one.open({ chainId: 1, account: B, kind: "jar", call, asked: true }), H2);
    const all = JSON.parse(box.get(SENDS_KEY)!) as Record<string, string>;
    const [first, second] = Object.keys(all);
    // the first entry's text is spoiled (a value that is not an integer), and a stranger's text sits beside them
    all[first!] = all[first!]!.replace('"value":"10000000000000000"', '"value":"1.5"');
    all.stranger = "{not json";
    box.set(SENDS_KEY, JSON.stringify(all));
    const tab = sendLedger(() => s);
    expect(tab.locked(1, A)).toBe(false);
    expect(tab.pending(1, B).map((e) => e.hash)).toEqual([H2]);
    tab.open({ chainId: 1, account: B, kind: "claim", voucher, asked: true });
    const after = JSON.parse(box.get(SENDS_KEY)!) as Record<string, string>;
    expect(after[first!]).toBe(all[first!]);
    expect(after.stranger).toBe("{not json");
    expect(entryOf(after[second!]!)).toMatchObject({ hash: H2 });
    expect(Object.keys(after)).toHaveLength(4);
  });

  it("a mirror that is not JSON at all is kept as it was, beside what this tab writes", () => {
    const { box, s } = storageOf(new Map([[SENDS_KEY, "{broken"]]));
    const l = sendLedger(() => s);
    expect(l.locked(1, A)).toBe(false);
    l.hashed(l.open({ chainId: 1, account: A, kind: "jar", call, asked: true }), H1);
    const after = JSON.parse(box.get(SENDS_KEY)!) as Record<string, string>;
    expect(Object.values(after)).toContain("{broken");
    expect(sendLedger(() => s).locked(1, A)).toBe(true);
  });

  it("a storage that is missing, throws or holds junk: the ledger works in memory", () => {
    for (const bad of [
      () => {
        throw new Error("SecurityError");
      },
      () => ({
        getItem: () => {
          throw new Error("blocked");
        },
        setItem: () => {
          throw new Error("QuotaExceededError");
        },
      }),
      () => ({ getItem: () => "{not json", setItem: () => {} }),
      () => null,
    ]) {
      const l = sendLedger(bad as never);
      const e = l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
      l.hashed(e, H1);
      expect(l.locked(1, A)).toBe(true);
      l.resolve(e.id, "landed", { status: "success", block: 3n });
      expect(l.locked(1, A)).toBe(false);
    }
  });
});

describe("resolved entries are pruned once shown, or after 24 hours; a pending one never", () => {
  it("shown: gone with every other resolved entry of its wallet and kind; pending ones stay", () => {
    const l = sendLedger();
    const a = l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    const b = l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    const c = l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    const claim = l.open({ chainId: 1, account: A, kind: "claim", voucher, asked: true });
    l.resolve(a.id, "refused");
    l.resolve(b.id, "landed", { status: "success", block: 1n });
    l.resolve(claim.id, "unlocked");
    l.shown(b.id);
    expect(l.list(1, A).map((e) => e.id)).toEqual([c.id, claim.id]);
  });

  it("after 24 hours a resolved entry is gone; a pending one is kept however old", () => {
    let t = 1_000_000;
    const { s } = storageOf();
    const l = sendLedger(() => s, undefined, () => t);
    const done = l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    l.resolve(done.id, "landed", { status: "success", block: 1n });
    const open = l.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    t += 2 * 86_400_000;
    expect(l.list(1, A).map((e) => e.id)).toEqual([open.id]);
    expect(sendLedger(() => s, undefined, () => t).list(1, A).map((e) => e.id)).toEqual([open.id]);
  });
});

describe("the pages use the one ledger, over localStorage", () => {
  it("SENDS is made over localStorage with a 'storage' listener; the old per-wallet stores are gone", () => {
    const sends = stripComments(readOurs("sends.ts"));
    expect(sends).toMatch(/export const SENDS: Ledger = sendLedger\(\s*\(\) => \(typeof localStorage === "undefined" \? null : localStorage\)/);
    expect(sends).toMatch(/"storage"/);
    expect(sends).not.toMatch(/sessionStorage/);
    const page = stripComments(readOurs("screens/draw.tsx"));
    const panel = stripComments(readOurs("components/world-verify.tsx"));
    for (const src of [page, panel]) {
      expect(src).not.toMatch(/DRAW_SENDS|HELD_CLAIMS|sendStore|claimStore|sessionStorage/);
      expect(src).toMatch(/from "\.\.\/sends"/);
    }
  });
});
