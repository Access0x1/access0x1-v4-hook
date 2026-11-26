// THE LEDGER'S PROPERTY CHECK (sixteenth review of G-D4, 2026-11-25): the reviewer's prop.ts, run as a test over the real sendLedger. Tabs
// are ledgers over one shared synchronous localStorage; storage events per tab are queued, delivered late, out of order, or lost; timers
// per tab (a frozen tab fires none); 24 h jumps; spoiled keys; Forget and Repair pressed. Invariants: a send truly pending (its gate
// passed, not refused, not ended, not unlocked on the hash it has) is pending (or an unreadable record) in every awake tab (I1/I3, I4);
// no gate passes beside a send of the same wallet and kind truly pending (G); a write carries its own id only (I2); a spoiled key keeps
// its text until its own Forget or Repair (I5); every pending send with no hash that no tab here holds has a way out (I6: its unlock time,
// or, for a kept copy, its Repair). Eighteenth review: a fourth run with reloads and tab crashes (a page that dies with no pagehide, then
// opened again), whose only excuse is the same documented limit: a hash that lived solely in its sender's memory, that sender alive, or
// dead with it (no readable stored copy and no other live tab held it when the sender went away). The person's Forget of a record is that
// send's unlock on their word, and a later unlock elsewhere never takes it back (the harness kept only the last press before). No network.
/* eslint-disable */
import { describe, expect, it } from "vitest";
import { SENDS_PREFIX, entryOf, graveOf, keyOf, sendLedger } from "../sends";

const ACCTS = ["0x00000000000000000000000000000000000000e1", "0x00000000000000000000000000000000000000e3"];
const call = { name: "tip", to: ACCTS[0], data: "0x1234", value: 10n ** 16n, suffix: null, words: "w" };
const voucher = { ok: true, again: true, step: { to: ACCTS[0], data: "0xabcd" } };
const DAY = 86_400_000;
function rng(seed: number) { return () => { seed |= 0; seed = (seed + 0x6d2b79f5) | 0; let t = Math.imul(seed ^ (seed >>> 15), 1 | seed); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; }; }
type Truth = { lostUnsaved?: boolean; id: string; acct: string; kind: string; holder: any; gated: boolean; open: boolean; hash: string | null; end: boolean; refused: boolean; erred: boolean; unlock: { saw: string | null } | null; lost: boolean };
type Found = Map<string, { len: number; trace: string[]; seed: number }>;
/** The harness: `runs` seeded runs of `steps` steps each; `allow`: corrupt and freeze (reload and a full disk left out); `repair`: the person also presses Repair on a kept copy; `excuse` (seventeenth review): a break whose send's hash lives SOLELY in its sender's memory (no readable stored copy holds it, no other tab's memory holds it) is the documented limit: recorded apart, and the run goes on, so a later break in it is not hidden. Answers each invariant broken (not excused), with its shortest trace, and the excused ones apart. */
function property(o: { runs: number; steps: number; allow: string[]; repair: boolean; excuse?: boolean; cached?: boolean; bare?: boolean; stale?: boolean; locks?: boolean }): { found: Found; excused: Found } {
// (twenty-fourth review) `stale`: the sixth mode: a gate runs from its tab's cache AS IT IS (it may not hold another tab's write of the same
// few ms yet: two tabs opening a send of one wallet inside the sync window); `locks`: each tab has the browser's Web Locks (navigator.locks,
// modelled: one exclusive lock per name across the tabs, answered at once, released when its holder lets go or its page goes away), and
// every gate takes the send lock first, as the pages do. Bounds chosen (2026-11-26): a page that goes away (reload, crash) does so after its
// writes reached the other caches (a write reaches a cache within ms; a crash inside those ms is past the lock as it is past the settle);
// a cache takes another tab's writes IN THE ORDER THEY WERE MADE (as the browser sends them to each tab), so a cache that lags holds an
// earlier state of the storage, never a mix no tab ever wrote.
// (twenty-third review) `cached`: the fifth mode, DELAYED SYNC: each tab reads its own cached copy of the storage (as Chrome runs tabs); a
// write goes to the disk and the writer's cache, and reaches another tab's cache only when its storage event is delivered (or lost: the
// value still reaches the cache, the event does not). The page's BroadcastChannel joins the awake tabs. Every unlock press is the pages'
// settled press (`unlockPress`, then its finish), and the settle brings the pressing tab's cache up to date (a write reaches a cache within
// a few ms, the settle is 750 ms); a gate runs after the wallet was read, so its tab's cache is up to date too; once time moves on (a tick,
// a day) every cache holds every value. Between those, every step happens in the same few ms, from caches that may lag. `bare` (the control): the
// press is the bare unlock, as the pages pressed it before the twenty-third review.
// (eighteenth review) `allow` may also hold "reload" and "crash": a page that goes away (with its pagehide, or a crash with none) and is
// opened again
const ALLOW = o.allow;
const STEPS = o.steps;
const found: Found = new Map();
const excused: Found = new Map();
function runOne(seed: number) {
  const r = rng(seed); const pick = <T,>(a: T[]): T => a[Math.floor(r() * a.length)];
  // (twentieth review) the storage's mode, toggled over time: every write lands ("ok"), a quota error ("full"), the storage itself refused
  // ("blocked": the localStorage getter throws), or a write of the ledger's keys dropped without a word ("forgetful": the probe key holds)
  let t = 1_700_000_000_000; let mode: "ok" | "full" | "blocked" | "forgetful" = "ok"; let hashN = 0; let tabN = 0;
  const disk = new Map<string, string>(); const corrupt = new Map<string, string>();
  const trace: string[] = []; const truths: Truth[] = [];
  type Tab = { name: string; l: any; alive: boolean; frozen: boolean; q: string[]; on: (k?: string | null) => void; timers: { at: number; fn: () => void; dead: boolean }[]; cache: Map<string, string> };
  const tabs: Tab[] = [];
  let curWriter: Tab | null = null;
  const fail = (inv: string, why: string, excuse = false) => { const into = excuse ? excused : found; const tr = [...trace, `!! ${inv}: ${why}`]; const prev = into.get(inv); if (!prev || tr.length < prev.len) into.set(inv, { len: tr.length, trace: tr, seed }); if (!excuse) throw new Error("stop"); };
  const mkTab = (): Tab => {
    const me: Tab = { name: `T${tabN++}`, l: null, alive: true, frozen: false, q: [], on: () => {}, timers: [], cache: new Map(disk) };
    // what this tab reads: the disk itself, or (cached) its own copy of it
    const seen = () => (o.cached ? me.cache : disk);
    const s = {
      get length() { return seen().size; }, key: (i: number) => [...seen().keys()][i] ?? null, getItem: (k: string) => seen().get(k) ?? null,
      setItem(k: string, v: string) {
        if (mode === "full") throw new Error("QuotaExceeded");
        if (k.startsWith(SENDS_PREFIX)) { // I2: a write carries its own id only
          const id = k.slice(SENDS_PREFIX.length); const e = entryOf(v) ?? graveOf(v);
          if (!e || e.id !== id) fail("I2-foreign-write", `${me.name} wrote ${k} with ${v.slice(0, 60)}`);
          if (corrupt.has(k) && !forgetting) fail("I5-unreadable-overwritten", `${me.name} wrote over unreadable ${k} :: ${String(new Error().stack).split("\n").slice(2, 9).map((x) => x.trim().replace(/\(.*\//, "(")).join(" < ")}`);
        }
        if (mode === "forgetful" && k.startsWith(SENDS_PREFIX)) return;
        disk.set(k, v); me.cache.set(k, v); for (const o of tabs) if (o !== me && o.alive) o.q.push(k);
      },
      removeItem(k: string) { if (corrupt.has(k) && !forgetting) fail("I5-unreadable-erased", `${me.name} removed unreadable ${k}`); disk.delete(k); me.cache.delete(k); for (const o of tabs) if (o !== me && o.alive) o.q.push(k); },
    };
    const timer = (fn: () => void, ms: number) => { const x = { at: t + ms, fn, dead: false }; me.timers.push(x); return () => void (x.dead = true); };
    const storage = () => { if (mode === "blocked") throw Object.assign(new Error("The operation is insecure."), { name: "SecurityError" }); return s; };
    // (cached) the page's BroadcastChannel: a message reaches every other tab that is alive and awake, at once
    const slot = { me, fn: null as ((e: { data?: unknown }) => void) | null };
    if (o.cached) channels.push(slot);
    const channel = o.cached ? { postMessage: (m: unknown) => { for (const c of channels) if (c !== slot && c.me.alive && !c.me.frozen && c.fn) c.fn({ data: JSON.parse(JSON.stringify(m)) }); }, addEventListener: (_: string, fn: any) => void (slot.fn = fn) } : null;
    const locks = o.locks ? { request(name: string, _o: unknown, cb: (lock: unknown) => unknown) { if (lockHeld.has(name)) return Promise.resolve(cb(null)); lockHeld.set(name, me.name); const done = cb({ name }); return Promise.resolve(done).finally(() => { if (lockHeld.get(name) === me.name) lockHeld.delete(name); }); } } : undefined;
    me.l = sendLedger(storage, (f: any) => (me.on = f), () => t, { tab: me.name, timer, channel, ...(locks ? { locks } : {}) } as any);
    tabs.push(me); return me;
  };
  let forgetting = false;
  /** (locks) the browser's Web Locks, by name: the tab that holds each */
  const lockHeld = new Map<string, string>();
  /** (locks) a page that goes away: the browser releases its locks; (stale) after its writes reached every cache */
  const away = (tb: Tab) => { if (o.stale) for (const x of tabs) if (x.alive) x.cache = new Map(disk); for (const [n, h] of [...lockHeld]) if (h === tb.name) lockHeld.delete(n); };
  const channels: { me: Tab; fn: ((e: { data?: unknown }) => void) | null }[] = [];
  /** (cached) a key's change reaches this tab's cache: with its event (`hear`), or with the event lost */
  const reach = (tb: Tab, k: string) => { if (!o.cached) return; const v = disk.get(k); if (v === undefined) tb.cache.delete(k); else tb.cache.set(k, v); };
  /** (cached) every change on its way to this tab reaches it, each with its event */
  const flush = (tb: Tab) => { let n = 0; while (tb.q.length && n++ < 500) { const [k] = tb.q.splice(0, 1); reach(tb, k); tb.on(k); } };
  // (cached) a change reaches every cache within a few ms: once time moves on, every tab's cache holds every value (its event may still
  // come late, or never)
  const advance = (ms: number) => { if (o.cached) for (const tb of tabs) if (tb.alive) tb.cache = new Map(disk); const end = t + ms; for (;;) { let best: any = null, bt: Tab | null = null; for (const tb of tabs) if (tb.alive && !tb.frozen) for (const x of tb.timers) if (!x.dead && x.at <= end && (!best || x.at < best.at)) { best = x; bt = tb; } if (!best) break; t = Math.max(t, best.at, end - 20_000); best.dead = true; best.fn(); } t = end; };
  const live = () => tabs.filter((x) => x.alive);
  const awake = () => tabs.filter((x) => x.alive && !x.frozen);
  const trulyPending = (z: Truth) => z.gated && !z.refused && !z.end && !(z.unlock && z.unlock.saw === z.hash) && !((z as any).saws ?? []).includes(z.hash);
  // the true hash is in no readable stored copy (its write was refused, or a spoil destroyed it): it lives only in its writer's memory
  const onlyInMemory = (z: Truth) => { if (!z.hash) return false; const t = disk.get(keyOf(z.id)); const e = t ? entryOf(t) : null; return !e || e.hash !== z.hash; };
  // THE DOCUMENTED LIMIT, exactly (seventeenth review): the send has a hash, no readable stored copy holds it, its sender is alive and holds
  // it in memory, and no other tab's memory holds it
  // (eighteenth review) with reloads and crashes: a sender alive that holds it, or one that went away holding it SOLELY (`diedSole`: at its
  // death no readable stored copy and no other live tab held that hash)
  const solely = (z: Truth) =>
    !!o.excuse && !!z.hash && onlyInMemory(z) && tabs.every((x) => x === z.holder || !x.alive || x.l.get(z.id)?.hash !== z.hash) && (z.holder.alive ? z.holder.l.get(z.id)?.hash === z.hash : !!(z as any).diedSole);
  // a page about to go away: each hash it holds solely is marked so (the documented limit, nothing more)
  const goingAway = (tb: Tab) => { for (const z of truths) if (z.holder === tb && z.hash && tb.l.get(z.id)?.hash === z.hash && onlyInMemory(z) && tabs.every((x) => x === tb || !x.alive || x.l.get(z.id)?.hash !== z.hash)) (z as any).diedSole = true; };
  const syncCheck = () => {
    // (cached) a check is made once the tabs had their few ms: every write reaches every cache with its event, and each tab merges it (a
    // write from a cache that lagged is merged back by the tab that holds the fact, as a browser's storage events do), until none is left
    if (o.cached) for (let i = 0; i < 20 && (i === 0 || awake().some((x) => x.q.length)); i++) for (const tb of awake()) { tb.cache = new Map(disk); flush(tb); tb.l.fresh(); }
    for (const tb of awake()) tb.l.fresh();
    for (const tb of awake()) tb.l.fresh();
    for (const z of truths) {
      if (!trulyPending(z)) continue;
      for (const tb of awake()) {
        const e = tb.l.get(z.id); const k = keyOf(z.id);
        const junkHere = tb.l.unreadable().includes(k);
        const ok = (e && e.status === "pending") || junkHere;
        if (!ok) {
          const holderUnsaved = z.lostUnsaved || (z.holder.alive && z.holder.l.unsaved(z.id)) ;
          const frozenSpoiled = (z as any).spoiledHash && (z.holder.frozen || !z.holder.alive) && onlyInMemory(z);
          const inv = z.hash ? "I1/I3-hashed-not-pending" : "I4-asked-not-pending";
          // (twentieth review) excused only as the documented limit (the hash solely in its sender's memory); what the ledger KNEW (it
          // measured that send unsaved, or its holder's one stored copy spoiled) is in the name, and every excuse must carry it (asserted)
          fail(`${inv}${corrupt.size ? "+corrupt" : ""}${holderUnsaved ? "+holderUnsaved" : ""}${frozenSpoiled ? "+frozenHolderSpoiled" : ""}`, `${tb.name} sees ${z.id.slice(-4)} as ${e ? `${e.status} hash=${e.hash?.slice(0, 6)}` : "absent"}; truth hash=${z.hash?.slice(0, 6)} unlockSaw=${z.unlock ? z.unlock.saw?.slice(0, 6) ?? "null" : "-"}`, solely(z));
        }
      }
    }
    // I6: a way out: every pending hashless entry not held here has an unlock time; every junk key is listed or known
    for (const tb of awake()) for (const a of ACCTS) for (const kd of ["jar", "claim"]) for (const e of tb.l.pending(1, a, kd)) {
      if (!e.hash && !tb.l.isLive(e.id) && tb.l.unlockAt(e.id) === null && !tb.l.kept(e.id)) fail("I6-no-way-out", `${tb.name} ${e.id.slice(-4)}`);
    }
  };
  const ops: Record<string, () => void> = {
    open() { const tb = pick(awake()); if (!tb) return; const acct = pick(ACCTS), kind = pick(["jar", "claim"]);
      const e = tb.l.open(kind === "jar" ? { chainId: 1, account: acct, kind, call, asked: false } : { chainId: 1, account: acct, kind, voucher, asked: false });
      truths.push({ id: e.id, acct, kind, holder: tb, gated: false, open: false, hash: null, end: false, refused: false, erred: false, unlock: null, lost: false });
      trace.push(`${tb.name}.open(${acct.slice(-2)},${kind}) -> ${e.id.slice(-4)}`); },
    gate() { const c = truths.filter((z) => !z.gated && z.holder.alive && !z.holder.frozen && !z.refused); if (!c.length) return; const z = pick(c);
      if (o.cached && !o.stale) flush(z.holder);
      // (locks) the pages take the send lock before the gate (a modelled lock answers at once)
      if (o.locks) void z.holder.l.sendLock(z.id);
      const g = z.holder.l.lastGate(z.id, { durable: true }); trace.push(`${z.holder.name}.lastGate(${z.id.slice(-4)}) = ${g}`);
      if (g !== "ok") { z.refused = true; return; }
      for (const o of truths) if (o !== z && o.acct === z.acct && o.kind === z.kind && trulyPending(o)) {
        const holderUnsaved = !!(o.lostUnsaved || (o.holder.alive && o.holder.l.unsaved(o.id)));
        const frozenSpoiled = !!((o as any).spoiledHash && (o.holder.frozen || !o.holder.alive) && onlyInMemory(o));
        fail(`G-gate-passed-beside-pending${corrupt.size ? "+corrupt" : ""}${holderUnsaved ? "+holderUnsaved" : ""}${frozenSpoiled ? "+frozenHolderSpoiled" : ""}`, `${z.id.slice(-4)} ok while ${o.id.slice(-4)} truly pending (hash=${o.hash?.slice(0, 6)} unlockSaw=${o.unlock ? o.unlock.saw?.slice(0, 6) ?? "null" : "-"})`, solely(o));
      }
      z.gated = true; z.open = true; },
    hash() { const c = truths.filter((z) => z.open && z.holder.alive && !z.holder.frozen); if (!c.length) return; const z = pick(c);
      z.hash = "0x" + (++hashN).toString(16).padStart(64, "a"); z.holder.l.hashed(z.id, z.hash); z.holder.l.answered(z.id); z.open = false;
      trace.push(`${z.holder.name}.hashed(${z.id.slice(-4)}, H${hashN}) + answered`); },
    refuse() { const c = truths.filter((z) => z.open && z.holder.alive && !z.holder.frozen); if (!c.length) return; const z = pick(c);
      z.holder.l.resolve(z.id, "refused"); z.holder.l.answered(z.id); z.open = false; z.refused = true; trace.push(`${z.holder.name}.refused(${z.id.slice(-4)})`); },
    erred() { const c = truths.filter((z) => z.open && z.holder.alive && !z.holder.frozen); if (!c.length) return; const z = pick(c);
      z.holder.l.errored(z.id); z.open = false; z.erred = true; trace.push(`${z.holder.name}.errored(${z.id.slice(-4)})`); },
    receipt() { const tb = pick(awake()); if (!tb) return; const c = truths.filter((z) => z.hash && !z.end && tb.l.get(z.id)?.hash === z.hash); if (!c.length) return; const z = pick(c);
      tb.l.resolve(z.id, "landed", { status: "success", block: 9n }); z.end = true; trace.push(`${tb.name}.resolve(${z.id.slice(-4)}, landed)`); },
    unlock() { const tb = pick(awake()); if (!tb) return; const c = truths.filter((z) => { const e = tb.l.get(z.id); return e && e.status === "pending" && (e.hash || tb.l.unlockable(z.id)); }); if (!c.length) return; const z = pick(c);
      const saw = tb.l.get(z.id).hash ?? null;
      // (cached) the pages' settled press: the tabs asked, the wait (this tab's cache catches up), the second read
      let res: any; if (o.cached && !o.bare) { const press = tb.l.unlockPress(z.id, saw); flush(tb); res = press.finish().entry; } else res = tb.l.unlock(z.id, saw);
      if (res && res.status === "unlocked" && res.unlock && res.unlock.sawHash === saw) { z.unlock = { saw }; ((z as any).saws ??= []).push(saw); }
      trace.push(`${tb.name}.unlock(${z.id.slice(-4)}, ${saw ? saw.slice(0, 6) : "null"}) -> ${res?.status}`); },
    shown() { const tb = pick(awake()); if (!tb || !truths.length) return; const z = pick(truths); tb.l.shown(z.id); trace.push(`${tb.name}.shown(${z.id.slice(-4)})`); },
    fresh() { const tb = pick(awake()); if (!tb) return; tb.l.fresh(); trace.push(`${tb.name}.fresh()`); },
    deliver() { const tb = pick(awake().filter((x) => x.q.length)); if (!tb) return; const i = o.stale ? 0 : Math.floor(r() * tb.q.length); const [k] = tb.q.splice(i, 1); reach(tb, k); tb.on(k); trace.push(`${tb.name} hears ${k.slice(-4)}`); },
    lose() { const tb = pick(live().filter((x) => x.q.length)); if (!tb) return; const [k] = tb.q.splice(o.stale ? 0 : Math.floor(r() * tb.q.length), 1); reach(tb, k); trace.push(`${tb.name} loses an event`); },
    reload() { const tb = pick(awake()); if (!tb) return; away(tb); goingAway(tb); for (const z of truths) if (z.holder === tb && tb.l.unsaved(z.id)) (z as any).lostUnsaved = true; tb.l.leave(false); tb.alive = false; for (const z of truths) if (z.holder === tb && z.open) { z.open = false; z.lost = true; } const n = mkTab(); trace.push(`${tb.name} reloads as ${n.name}`); },
    crash() { const tb = pick(awake()); if (!tb) return; away(tb); goingAway(tb); for (const z of truths) if (z.holder === tb && tb.l.unsaved(z.id)) (z as any).lostUnsaved = true; tb.alive = false; for (const x of tb.timers) x.dead = true; for (const z of truths) if (z.holder === tb && z.open) { z.open = false; z.lost = true; } const n = mkTab(); trace.push(`${tb.name} crashes (no pagehide) and is opened again as ${n.name}`); },
    freeze() { const tb = pick(awake()); if (!tb || awake().length < 2) return; tb.l.leave(true); tb.frozen = true; trace.push(`${tb.name} frozen (bfcache)`); },
    thaw() { const tb = pick(live().filter((x) => x.frozen)); if (!tb) return; tb.frozen = false; tb.l.resume(); trace.push(`${tb.name} shown again`); },
    tick() { const ms = Math.floor(r() * 120_000); advance(ms); trace.push(`+${Math.round(ms / 1000)}s`); },
    day() { advance(DAY + 1000); trace.push(`+24h`); },
    corrupt() { const ks = [...disk.keys()].filter((k) => k.startsWith(SENDS_PREFIX) && !corrupt.has(k)); if (!ks.length) return; const k = pick(ks); const v = `{bad${k.slice(-4)}`; { const was = entryOf(disk.get(k) ?? ""); const z = truths.find((q) => keyOf(q.id) === k); if (z && was && z.hash && was.hash === z.hash) (z as any).spoiledHash = true; } disk.set(k, v); corrupt.set(k, v); for (const o2 of tabs) if (o2.alive && (o.cached || r() < 0.5)) o2.q.push(k);
      // (cached) I5 is about what a tab READ as unreadable: a spoil that lands within the same few ms as a tab's own write of that key is a
      // race of two writers, not the ledger's choice, so the spoiled value is in every cache before the next step
      if (o.cached) for (const o2 of tabs) if (o2.alive) o2.cache.set(k, v);
      trace.push(`disk: ${k.slice(-4)} spoiled`); },
    forget() { const tb = pick(awake()); if (!tb) return; const u: string[] = tb.l.unreadable(); if (!u.length) return; const k = pick(u); const txt = tb.l.unreadText(k); forgetting = true; try { tb.l.forget(k, txt); } finally { forgetting = false; } if (!disk.has(k) || disk.get(k) !== corrupt.get(k)) { corrupt.delete(k); const z = truths.find((q) => keyOf(q.id) === k); if (z) { z.unlock = { saw: z.hash }; ((z as any).saws ??= []).push(z.hash); } } trace.push(`${tb.name}.forget(${k.slice(-4)})`); },
    repair() { const tb = pick(awake()); if (!tb) return; const c = truths.filter((z) => tb.l.kept(z.id)); if (!c.length) return; const z = pick(c); const k = keyOf(z.id); const txt = tb.l.unreadText(k); forgetting = true; try { tb.l.repair(z.id, txt); } finally { forgetting = false; } if (!disk.has(k) || disk.get(k) !== corrupt.get(k)) corrupt.delete(k); trace.push(`${tb.name}.repair(${k.slice(-4)})`); },
    fullOn() { mode = ALLOW.includes("modes") ? pick(["full", "blocked", "forgetful"] as const) : "full"; trace.push(`disk ${mode}`); }, fullOff() { mode = "ok"; trace.push("disk has room"); },
    // (twentieth review) a wallet's answer that is not a hash, or an error with an answer
    answer() { const c = truths.filter((z) => z.open && z.holder.alive && !z.holder.frozen); if (!c.length) return; const z = pick(c);
      if (r() < 0.5) z.holder.l.hashed(z.id, "not-a-hash\n" + "x".repeat(Math.floor(r() * 300))); else z.holder.l.errored(z.id, "0xbad\u2028" + "y".repeat(Math.floor(r() * 300)));
      z.holder.l.answered(z.id); z.open = false; z.erred = true; trace.push(`${z.holder.name}.badAnswer(${z.id.slice(-4)})`); },
    // (twentieth review) I7, SAVED IS MEASURED: with room, every awake tab's ask of an unrelated wallet is trusted (durable() now, and its own
    // open() read back), whatever any other entry did before; never excused
    live7() { if (mode !== "ok") return; for (const tb of awake()) { tb.l.fresh(); const P = "0x00000000000000000000000000000000000000f9"; const e = tb.l.open({ chainId: 1, account: P, kind: "jar", call, asked: false });
      const ok = tb.l.durable() && !tb.l.unsaved(e.id); tb.l.drop(e.id); tb.l.shown(e.id);
      if (!ok) fail("I7-never-trusted-again", `${tb.name} durable=${tb.l.durable()} fault=${tb.l.fault()} with room`); } trace.push("live7"); },
    // (twentieth review) while the storage itself is refused, no tab can read what another sent (and none can send on Ethereum): checked
    // again once it is not
    check() { if (mode === "blocked") return void trace.push("check skipped (storage blocked)"); syncCheck(); trace.push("sync+check"); },
  };
  const weights: [string, number][] = [["open", 8], ["gate", 8], ["hash", 5], ["refuse", 1], ["erred", 1], ["receipt", 2], ["unlock", 4], ["shown", 2], ["fresh", 3], ["deliver", 6], ["lose", 2], ["reload", 1], ["crash", 1], ["freeze", 1], ["thaw", 1], ["tick", 5], ["day", 1], ["corrupt", 1], ["forget", 2], ["repair", o.repair ? 2 : 0], ["fullOn", 0.5], ["fullOff", 1], ["check", 3], ["answer", ALLOW.includes("answer") ? 2 : 0], ["live7", ALLOW.includes("live7") ? 2 : 0]];
  const W2 = weights.filter(([n]) => ALLOW.includes("all") || ALLOW.includes(n) || !["corrupt", "fullOn", "reload", "crash", "freeze"].includes(n));
  const tot = W2.reduce((a, [, w]) => a + w, 0);
  // (twentieth review) the seventh build's blob, there before any page life of this build: hashed entries are sends truly pending (their
  // sender, the seventh build's page, is gone); some keys already spoiled
  if (ALLOW.includes("blob")) { const ghost: any = { name: "old", alive: false, frozen: false, l: null }; const all: Record<string, string> = {}; const n = 1 + Math.floor(r() * 3);
    for (let i = 0; i < n; i++) { const id = `old${i}`; const acct = pick(ACCTS); const h = r() < 0.7 ? "0x" + (i + 1).toString(16).padStart(64, "b") : null; const at = t - Math.floor(r() * 5) * 10 * DAY - 5000;
      all[id] = JSON.stringify({ id, kind: "jar", chainId: 1, account: acct, hash: h, askedAt: at, at, call: { name: "tip", to: ACCTS[0], data: "0x1234", value: "1", suffix: null, words: "w" }, status: "pending" });
      if (r() < 0.3) { const k = keyOf(id); const v = `{bad${id}`; disk.set(k, v); corrupt.set(k, v); }
      truths.push({ id, acct, kind: "jar", holder: ghost, gated: h !== null, open: false, hash: h, end: false, refused: false, erred: false, unlock: null, lost: false }); }
    disk.set("hook.sends", JSON.stringify(all)); trace.push(`blob ${Object.keys(all).join(",")}`); }
  mkTab(); mkTab();
  try {
    for (let i = 0; i < STEPS; i++) {
      let x = r() * tot, op = W2[0][0]; for (const [n, w] of W2) { if ((x -= w) < 0) { op = n; break; } }
      ops[op]();
      // I5 after every step: a spoiled key keeps its text until a Forget of it
      for (const [k, v] of corrupt) if (disk.get(k) !== v) fail("I5-unreadable-changed", `${k.slice(-4)} now ${String(disk.get(k)).slice(0, 40)}`);
    }
    mode = "ok"; syncCheck();
  } catch (e: any) { if (e.message !== "stop") { const prev = found.get("CRASH"); const tr = [...trace, String(e.stack).split("\n").slice(0, 3).join(" | ")]; if (!prev || tr.length < prev.len) found.set("CRASH", { len: tr.length, trace: tr, seed }); } }
}
for (let s = 1; s <= o.runs; s++) runOne(s * 7919);
return { found, excused };
}


// NINETEENTH REVIEW (2026-11-25): an excuse asks what the ledger knew. TWENTIETH REVIEW (2026-11-25): a break is excused only as the
// documented limit (its hash solely in its sender's memory), and the excuse's name says what the ledger knew (+holderUnsaved: it measured
// that send unsaved; +frozenHolderSpoiled: its holder's one stored copy spoiled while it was frozen or gone); every run that excuses asserts
// each excuse carries one, so a ledger that did not know is red there (each assertion has its own sabotage entry).
describe("the ledger's property check (sixteenth review of G-D4): seeded, corrupt + freeze", () => {
  it("ledger (prop.ts, 4000 seeded runs of 80 steps, spoiled keys and frozen tabs, Forget pressed): no invariant is broken", () => {
    const { found } = property({ runs: 4000, steps: 80, allow: ["corrupt", "freeze"], repair: false });
    expect([...found].map(([k, v]) => `${k} (seed ${v.seed})\n${v.trace.join("\n")}`)).toEqual([]);
  }, 120_000);

  it("ledger (prop.ts with Repair pressed too, 2000 seeded runs; seventeenth review): only the documented limit breaks, exactly: a hash that lives solely in its sender's memory; an excused break never ends its run, so a later break in it is still found", () => {
    const { found, excused } = property({ runs: 2000, steps: 80, allow: ["corrupt", "freeze"], repair: true, excuse: true });
    expect([...found].map(([k, v]) => `${k} (seed ${v.seed})\n${v.trace.join("\n")}`)).toEqual([]);
    // what is excused is only a hashed send's break (I1/I3) or a gate beside one (G)
    expect([...excused.keys()].filter((k) => !/^(I1\/I3-hashed-not-pending|G-gate-passed-beside-pending)/.test(k))).toEqual([]);
    // nineteenth review: every excuse carries what the ledger knew (it said that send unsaved, or its holder's stored copy spoiled)
    expect([...excused.keys()].filter((k) => !/\+(holderUnsaved|frozenHolderSpoiled)/.test(k))).toEqual([]);
  }, 120_000);

  it("words-tests (the property check with a full disk too, 3000 seeded runs of 120 steps, seventeenth review; red on HEAD with seeds 14412580, 19932123, 21420895): Repair pressed while site data is full breaks nothing but the documented limit (a hash held by another tab's memory too, or in a readable stored copy, is never excused)", () => {
    const { found, excused } = property({ runs: 3000, steps: 120, allow: ["corrupt", "freeze", "fullOn"], repair: true, excuse: true });
    expect([...found].map(([k, v]) => `${k} (seed ${v.seed})\n${v.trace.join("\n")}`)).toEqual([]);
    // twentieth review: every excuse carries what the ledger knew (it measured that send unsaved, or its holder's stored copy spoiled)
    expect([...excused.keys()].filter((k) => !/\+(holderUnsaved|frozenHolderSpoiled)/.test(k))).toEqual([]);
  }, 120_000);

  it("ledger (the property check with reloads and tab crashes too, 3000 seeded runs of 120 steps, eighteenth review): a full disk, spoiled keys, frozen tabs, Repair and Forget pressed, pages reloaded or crashed with no pagehide; only the documented limit breaks, exactly: a hash that lived solely in its sender's memory (alive, or gone with it)", () => {
    const { found, excused } = property({ runs: 3000, steps: 120, allow: ["corrupt", "freeze", "fullOn", "reload", "crash"], repair: true, excuse: true });
    expect([...found].map(([k, v]) => `${k} (seed ${v.seed})\n${v.trace.join("\n")}`)).toEqual([]);
    expect([...excused.keys()].filter((k) => !/^(I1\/I3-hashed-not-pending|G-gate-passed-beside-pending)/.test(k))).toEqual([]);
    // nineteenth review: every excuse carries what the ledger knew (it said that send unsaved, or its holder's stored copy spoiled)
    expect([...excused.keys()].filter((k) => !/\+(holderUnsaved|frozenHolderSpoiled)/.test(k))).toEqual([]);
  }, 300_000);

  it("twentieth review (saved is measured, not remembered): the four storage modes toggled over time (a quota error, blocked, a write not held, room), the seventh build's blob there first (any age, some keys spoiled), wallets' answers that are not a hash, reloads, crashes, spoiled keys, frozen tabs, Repair and Forget; with room, every tab's ask of an unrelated wallet is trusted at once (I7, never excused); only the documented limit breaks otherwise, each excuse carrying what the ledger knew", () => {
    const { found, excused } = property({ runs: 3000, steps: 120, allow: ["corrupt", "freeze", "fullOn", "reload", "crash", "modes", "blob", "answer", "live7"], repair: true, excuse: true });
    expect([...found].map(([k, v]) => `${k} (seed ${v.seed})\n${v.trace.join("\n")}`)).toEqual([]);
    expect([...excused.keys()].filter((k) => !/^(I1\/I3-hashed-not-pending|G-gate-passed-beside-pending)/.test(k))).toEqual([]);
    expect([...excused.keys()].filter((k) => !/\+(holderUnsaved|frozenHolderSpoiled)/.test(k))).toEqual([]);
  }, 300_000);

  it("twenty-third review (the fifth mode, DELAYED SYNC: each tab its own cached copy of the storage, synced only as its events arrive; the page's channel between awake tabs; every unlock the pages' settled press): with every other mode of the twentieth review on, only the documented limit breaks, each excuse carrying what the ledger knew", () => {
    const { found, excused } = property({ runs: 3000, steps: 120, allow: ["corrupt", "freeze", "fullOn", "reload", "crash", "modes", "blob", "answer", "live7"], repair: true, excuse: true, cached: true });
    expect([...found].map(([k, v]) => `${k} (seed ${v.seed})\n${v.trace.join("\n")}`)).toEqual([]);
    expect([...excused.keys()].filter((k) => !/^(I1\/I3-hashed-not-pending|G-gate-passed-beside-pending)/.test(k))).toEqual([]);
    expect([...excused.keys()].filter((k) => !/\+(holderUnsaved|frozenHolderSpoiled)/.test(k))).toEqual([]);
  }, 300_000);

  it("twenty-third review (the fifth mode's control): with the bare unlock the pages pressed before, the same delayed sync breaks the ledger (a hash erased by an unlock pressed from a stale cache)", () => {
    const { found } = property({ runs: 3000, steps: 120, allow: ["corrupt", "freeze"], repair: false, cached: true, bare: true });
    expect([...found.keys()].some((k) => /^(I1\/I3-hashed-not-pending|G-gate-passed-beside-pending)/.test(k))).toBe(true);
  }, 300_000);

  it("twenty-fourth review (the sixth mode, STALE GATES WITH WEB LOCKS: every mode of the fifth on, and a gate that runs from its tab's cache as it is, inside the sync window; each gate takes the send lock first, as the pages do): no gate passes beside a send truly pending, nothing but the documented limit breaks", () => {
    const { found, excused } = property({ runs: 3000, steps: 120, allow: ["corrupt", "freeze", "fullOn", "reload", "crash", "modes", "blob", "answer", "live7"], repair: true, excuse: true, cached: true, stale: true, locks: true });
    expect([...found.keys()], JSON.stringify([...found.values()][0]?.trace?.slice(-30))).toEqual([]);
    for (const k of excused.keys()) expect(k, k).toMatch(/\+holderUnsaved|\+frozenHolderSpoiled/);
  }, 300_000);

  it("twenty-fourth review (the sixth mode's control): a lock-less browser (no navigator.locks), the same stale gates: a gate passes beside a send truly pending (the limit the sends.ts header names)", () => {
    const { found } = property({ runs: 3000, steps: 120, allow: ["corrupt", "freeze"], repair: false, cached: true, stale: true });
    expect([...found.keys()].some((k) => k.startsWith("G-gate-passed-beside-pending"))).toBe(true);
  }, 300_000);
});
