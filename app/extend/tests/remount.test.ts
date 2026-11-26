// THE SIXTH REVIEW OF G-D4 (2026-11-24): the draw page and its badge panel, MOUNTED, UNMOUNTED AND RELOADED as React does it (tests/hooks.ts:
// the real components, their hooks and effects, with no DOM), over a made-up Ethereum (lens.drawClient, the only stand-in), a made-up wallet
// (globalThis.ethereum), a made-up site (fetch) and a made-up localStorage. A reload, or another tab, is a new copy of every module over the
// same storage; localStorage.setItem tells every page life's 'storage' listener, as a browser tells the other tabs.
// What is held here: a send the page has not seen resolve stays locked across a reload and a return to the page, per wallet, until its own
// final receipt or the person's unlock; a badge claim held with no hash is never a dead end; a panel that unmounted writes nothing onto the
// page and sends nothing; the page never shows one wallet's figures for another; a held claim outlives the panel. No network.

import { encodeFunctionData, decodeFunctionData, encodeFunctionResult, getAddress, type Address, type Hex } from "viem";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { CREDENTIAL_ABI, HUMAN_CRED_TYPE, PARTR_ABI } from "../calls";
import { a, BADGES, drawRecord, goodDrawRead, HUMAN, partRRecord, readyFor } from "./partr-fixture";
import { elements, mount, textOf } from "./hooks";
import { ASK_UNLOCK_MS, LIVE_MS, SENDS_PREFIX, entryOf, statusOf } from "../sends";

/** Ethereum as both pages read it; `gen` is the page's life: a reader made before a reload never answers again (that page is gone). */
const chain = vi.hoisted(() => ({ gen: 0, impl: null as unknown as Record<string, (...a: unknown[]) => Promise<unknown>> }));
vi.mock("../lens", async (orig) => {
  const m = await orig<typeof import("../lens")>();
  const client = () => {
    const g = chain.gen;
    const call =
      (k: string) =>
      (...args: unknown[]) =>
        g === chain.gen ? chain.impl[k]!(...args) : new Promise(() => {});
    return { getBlock: call("getBlock"), readContract: call("readContract"), getBalance: call("getBalance"), getTransactionReceipt: call("getTransactionReceipt") };
  };
  // Unichain Sepolia's reads (the /human panel, seventeenth review) answer from the same made-up chain: no network
  return { ...m, drawClient: client, lensClient: client };
});

const REC = drawRecord();
const GIVEN = { check: readyFor(REC), read: goodDrawRead(REC), block: 7n, checking: false, problem: null };
const A = a(0xe1);
const B = a(0xe3);
const HASH: Hex = `0x${"44".repeat(32)}`;
const CLAIM_HASH: Hex = `0x${"55".repeat(32)}`;
const NOW = 1_800_000_000n;
const ZERO = "0x0000000000000000000000000000000000000000";
const ISSUER: Address = getAddress("0x39a5774e0d3f4c9c0b941bb0c1bdb0e11adafd4a");
const low = (x: unknown) => String(x).toLowerCase();
const notFound = () => Object.assign(new Error("not found"), { name: "TransactionReceiptNotFoundError" });
const VOUCHER = {
  ok: true,
  again: true,
  chainId: 1,
  badges: BADGES,
  step: {
    to: BADGES,
    data: encodeFunctionData({ abi: CREDENTIAL_ABI, functionName: "claim", args: [ISSUER, A, HUMAN_CRED_TYPE, 1, 0n, 7n, NOW + 3600n, `0x${"ab".repeat(65)}`] }),
  },
};

type Receipt = { status: "success" | "reverted"; blockNumber: bigint };
let c: {
  block: bigint;
  humans: Set<string>;
  entered: Set<string>;
  balances: Map<string, bigint>;
  receipts: Map<string, Receipt>;
  used: boolean;
  reads: { fn: string; args: readonly unknown[] }[];
  onBlock?: () => Promise<void> | void;
  onReceipt?: (hash: string) => Promise<Receipt> | undefined;
};

/** The person's wallet: its account (null: none), its events, and what each send does (by default the hash at once). */
let w: {
  account: string | null;
  asked: string[];
  sends: number;
  onSend: (method: string) => Promise<Hex>;
  fns: Map<string, Set<(x: unknown) => void>>;
  request(r: { method: string; params?: unknown[] }): Promise<unknown>;
  on(e: string, f: (x: unknown) => void): void;
  removeListener(e: string, f: (x: unknown) => void): void;
  to(account: string | null): void;
};
let kept: Map<string, string>;
let site: string[];
/** every page life's 'storage' listener: localStorage.setItem tells them, as a browser tells every other tab */
let tabs: ((e: { key: string | null }) => void)[];
/** every page life's 'pagehide' listener: a reload runs them, as a browser does when the page goes away */
let hides: (() => void)[];

beforeEach(() => {
  // the clock moves with the timers: the ledger's waits (a minute after the last fact it saw) are read from it
  vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout", "Date"] });
  chain.gen++;
  c = { block: 90n, humans: new Set([low(A), low(B)]), entered: new Set(), balances: new Map([[low(A), 10n ** 18n], [low(B), 2n * 10n ** 18n]]), receipts: new Map(), used: false, reads: [] };
  chain.impl = {
    async getBlock() {
      await c.onBlock?.();
      return { number: c.block, timestamp: NOW };
    },
    async getBalance(p) {
      return c.balances.get(low((p as { address: string }).address)) ?? 0n;
    },
    async readContract(p) {
      const q = p as { functionName: string; args?: readonly unknown[] };
      const args = q.args ?? [];
      c.reads.push({ fn: q.functionName, args });
      switch (q.functionName) {
        case "today":
          return 20_413n;
        case "subId":
          return 42n;
        case "coins":
          return [ZERO];
        case "nextToClose":
          return [false, 0n];
        case "open":
          return 5n * 10n ** 15n;
        case "isHuman":
          return c.humans.has(low(args[0]));
        case "entered":
          return c.entered.has(low(args[1]));
        case "dayOf":
          return { entries: 0, state: 0, askedAt: 0, winner: ZERO, requestId: 0n };
        case "isNonceUsed":
          return c.used;
      }
      throw new Error(`not read here: ${q.functionName}`);
    },
    async getTransactionReceipt(p) {
      const hash = (p as { hash: string }).hash;
      const held = c.onReceipt?.(hash);
      if (held) return held;
      const r = c.receipts.get(hash);
      if (!r) throw notFound();
      return r;
    },
  };
  w = {
    account: A,
    asked: [],
    sends: 0,
    onSend: async () => HASH,
    fns: new Map(),
    async request(r) {
      this.asked.push(r.method);
      if (r.method === "eth_accounts") return this.account ? [this.account] : [];
      if (r.method === "eth_chainId") return "0x1";
      if (r.method === "eth_call") {
        const fn = decodeFunctionData({ abi: PARTR_ABI.TipJar, data: (r.params as [{ data: Hex }])[0].data }).functionName as "human" | "subId";
        return encodeFunctionResult({ abi: PARTR_ABI.TipJar, functionName: fn, result: fn === "human" ? HUMAN : 42n } as never);
      }
      if (r.method === "eth_sendTransaction") {
        this.sends++;
        return this.onSend(r.method);
      }
      throw new Error(`unexpected ${r.method}`);
    },
    on(e, f) {
      if (!this.fns.has(e)) this.fns.set(e, new Set());
      this.fns.get(e)!.add(f);
    },
    removeListener(e, f) {
      this.fns.get(e)?.delete(f);
    },
    to(account) {
      this.account = account;
      for (const f of [...(this.fns.get("accountsChanged") ?? [])]) f(account ? [account] : []);
    },
  };
  kept = new Map();
  site = [];
  tabs = [];
  hides = [];
  vi.stubGlobal("ethereum", w);
  const told = (k: string) =>
    queueMicrotask(() => {
      for (const f of [...tabs]) f({ key: k });
    });
  vi.stubGlobal("localStorage", {
    get length() {
      return kept.size;
    },
    key: (i: number) => [...kept.keys()][i] ?? null,
    getItem: (k: string) => kept.get(k) ?? null,
    setItem: (k: string, x: string) => {
      kept.set(k, x);
      told(k);
    },
    removeItem: (k: string) => {
      kept.delete(k);
      told(k);
    },
  });
  // per tab, and never what holds a send: a new tab starts with none
  vi.stubGlobal("sessionStorage", { getItem: () => null, setItem: () => {} });
  vi.stubGlobal("addEventListener", (type: string, f: (e: { key: string | null }) => void) => {
    if (type === "storage") tabs.push(f);
    if (type === "pagehide") hides.push(f as () => void);
  });
  vi.stubGlobal("fetch", async (url: string) => {
    site.push(url);
    return new Response(JSON.stringify(VOUCHER), { status: 200 });
  });
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllGlobals();
});

/** Time going by, in steps, with every promise it frees settled between them. */
async function elapse(ms = 0) {
  const drain = async () => {
    for (let i = 0; i < 6; i++) await new Promise<void>((r) => setImmediate(r));
  };
  await drain();
  for (let left = ms; left > 0; left -= 1000) {
    await vi.advanceTimersByTimeAsync(Math.min(1000, left));
    await drain();
  }
}

/** A page load (another tab, or the first page): every module of ours afresh (localStorage is what carries over), the stand-ins above kept.
 *  The pages loaded before stay open (their ledgers hear every change), but their reads of Ethereum never answer again; with `alive`
 *  they do (two tabs both reading). */
async function load(o: { alive?: boolean } = {}) {
  if (!o.alive) chain.gen++;
  vi.resetModules();
  const page = await import("../screens/draw");
  const panel = await import("../components/world-verify");
  const sends = await import("../sends");
  return { ...page, ...panel, ...sends };
}
/** A reload: the page before goes away (its 'pagehide', and it hears no more 'storage' events), then the page loads again. */
async function reload() {
  for (const f of hides.splice(0)) f();
  tabs.length = 0;
  return load();
}

type Mounted = ReturnType<typeof mount>;
const tagOf = (html: string, label: string) => html.match(new RegExp(`<button([^>]*)>${label}</button>`))?.[1] ?? null;
const offered = (html: string, label: string) => {
  const t = tagOf(html, label);
  return t !== null && !/disabled=""/.test(t);
};
const ENTER = "Enter today&#x27;s draw";
const type = (m: Mounted, text: string) => (elements(m.tree()).find((e) => e.type === "input")!.props.onChange as (e: unknown) => void)({ target: { value: text } });
const press = (m: Mounted, label: string) => (elements(m.tree()).find((e) => e.type === "button" && textOf(e.props.children) === label)!.props.onClick as () => void)();
const lineOf = (m: Mounted, SentLine: unknown) => elements(m.tree()).find((e) => e.type === SentLine)?.props as { checkAgain: () => void; unlock: () => void } | undefined;
/** The pending entries localStorage holds for a wallet on Ethereum, each read from its own key (the status derived from its facts). */
const keptFor = (who: string) =>
  [...kept.entries()]
    .filter(([k]) => k.startsWith(SENDS_PREFIX))
    .map(([, t]) => entryOf(t))
    .filter((e) => e !== null && e.chainId === 1 && e.account === who.toLowerCase() && statusOf(e) === "pending")
    .map((e) => ({ ...e!, status: statusOf(e!) }));
const kept1 = (who: string, hash: string = HASH) => keptFor(who).some((e) => e.hash === hash);

describe("a send the draw page has not seen resolve stays locked across a reload and a return to the page", () => {
  /** The page open for A, a tip typed and pressed: the wallet answers its hash, the watch begins. */
  async function tipped() {
    const P = await load();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    expect(offered(page.html(), ENTER)).toBe(true);
    type(page, "0.01");
    await elapse();
    expect(offered(page.html(), "Tip")).toBe(true);
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    return page;
  }

  it("a reload during an unseen Tip: the new page shows the Tip's hash with Check again and Unlock, every send locked; Check again with nothing found says the block and time; only its receipt unlocks", async () => {
    const first = await tipped();
    expect(kept1(A)).toBe(true);
    // the person reloads while the watch runs: that page and its watch are gone
    first.unmount();
    const P = await reload();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(page, "0.01");
    await elapse();
    let html = page.html();
    expect(html).toContain(HASH);
    expect(html).toContain("Check again");
    expect(html).toContain("Unlock: I checked my wallet");
    expect(html).not.toContain("after two minutes");
    expect(html).toMatch(/sent earlier and not seen yet/);
    expect(offered(html, ENTER)).toBe(false);
    expect(offered(html, "Tip")).toBe(false);
    // pressed anyway (an old render): refused, the wallet never asked (not even read: the press-time check, before the last gate)
    const askedBefore = w.asked.length;
    press(page, "Tip");
    await elapse();
    expect(w.asked.slice(askedBefore)).toEqual([]);
    expect(w.sends).toBe(1);
    expect(page.html()).toMatch(/has not been seen on Ethereum yet/);
    // Check again, nothing found: says so, at the block and time it read, still locked
    lineOf(page, P.SentLine)!.checkAgain();
    await elapse(4000);
    html = page.html();
    expect(html).toMatch(/Still not seen at block 90, \d\d:\d\d UTC/);
    expect(offered(html, "Tip")).toBe(false);
    expect(kept1(A)).toBe(true);
    // its receipt lands: done, the lock opens, nothing kept
    c.receipts.set(HASH, { status: "success", blockNumber: 91n });
    lineOf(page, P.SentLine)!.checkAgain();
    await elapse(4000);
    html = page.html();
    expect(html).toContain("done in block 91");
    expect(offered(html, "Tip")).toBe(true);
    expect(kept1(A)).toBeFalsy();
  });

  it("the person's Unlock ends it, and a reload after the unlock shows no lock", async () => {
    const first = await tipped();
    first.unmount();
    let P = await reload();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    lineOf(page, P.SentLine)!.unlock();
    await elapse(4000);
    expect(page.html()).toContain("unlocked on your word");
    expect(kept1(A)).toBeFalsy();
    page.unmount();
    P = await reload();
    const again = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    expect(again.html()).not.toContain(HASH);
    expect(offered(again.html(), ENTER)).toBe(true);
  });

  it("another wallet's kept send does not lock this wallet; switching to the wallet that sent it locks again", async () => {
    const first = await tipped();
    first.unmount();
    w.account = B;
    const P = await reload();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    expect(page.html()).not.toContain(HASH);
    expect(offered(page.html(), ENTER)).toBe(true);
    w.to(A);
    await elapse();
    expect(page.html()).toContain(HASH);
    expect(offered(page.html(), ENTER)).toBe(false);
    w.to(B);
    await elapse();
    expect(page.html()).not.toContain(HASH);
    expect(offered(page.html(), ENTER)).toBe(true);
  });

  it("ledger D3: a localStorage that throws (site data blocked, or the origin full): the draw page says it cannot save what it sends, offers no send and asks the wallet nothing; a reload says the same, never a free Tip", async () => {
    vi.stubGlobal("localStorage", {
      getItem: () => {
        throw new Error("SecurityError");
      },
      setItem: () => {
        throw new Error("QuotaExceededError");
      },
    });
    for (let life = 0; life < 2; life++) {
      const P = life === 0 ? await load() : await reload();
      const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
      await elapse();
      type(page, "0.01");
      await elapse();
      const html = page.html();
      // the probe's write is refused first, by a quota: site data full (eighteenth review: said by its cause)
      expect(html).toContain(P.notSavedWords("full"));
      expect(offered(html, "Tip")).toBe(false);
      expect(offered(html, ENTER)).toBe(false);
      // pressed anyway (an old render): refused, the wallet never asked (not even read: the press-time check, before the last gate)
      const askedBefore = w.asked.length;
      press(page, "Tip");
      await elapse();
      expect(w.asked.slice(askedBefore)).toEqual([]);
      expect(w.sends).toBe(0);
      expect(w.asked).not.toContain("wallet_switchEthereumChain");
      page.unmount();
    }
  });

  it("ledger D3: a localStorage whose getter throws (Chrome's 'sites cannot save data'): the same words, no send offered, nothing asked", async () => {
    const was = Object.getOwnPropertyDescriptor(globalThis, "localStorage");
    Object.defineProperty(globalThis, "localStorage", {
      configurable: true,
      get() {
        throw new Error("SecurityError: access is denied for this document");
      },
    });
    try {
      const P = await load();
      const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
      await elapse();
      type(page, "0.01");
      await elapse();
      // no storage at all: site data blocked (eighteenth review: said by its cause)
      expect(page.html()).toContain(P.notSavedWords("blocked"));
      expect(offered(page.html(), "Tip")).toBe(false);
      press(page, "Tip");
      await elapse();
      expect(w.sends).toBe(0);
    } finally {
      if (was) Object.defineProperty(globalThis, "localStorage", was);
    }
  });

  it("ledger D3: the Tip asked on a storage that fills before its hash is saved: its own words stand beside the pending send and every send stays locked; a reload shows the words and that send, never a free Tip", async () => {
    let full = false;
    vi.stubGlobal("localStorage", {
      get length() {
        return kept.size;
      },
      key: (i: number) => [...kept.keys()][i] ?? null,
      getItem: (k: string) => kept.get(k) ?? null,
      setItem: (k: string, x: string) => {
        if (full) throw new Error("QuotaExceededError");
        kept.set(k, x);
      },
      removeItem: (k: string) => void kept.delete(k),
    });
    w.onSend = async () => {
      full = true;
      return HASH;
    };
    const first = await tipped();
    let html = first.html();
    expect(html).toContain(HASH);
    // twelfth review: beside a hash only this page's memory holds, never "reload" (it would forget that hash)
    expect(html).toContain("but this page could not save it. Keep this tab open until it is seen on the chain; do not reload or clear site data.");
    expect(html).not.toContain("This page cannot save what it sends here");
    expect(offered(html, "Tip")).toBe(false);
    expect(keptFor(A)).toHaveLength(1);
    first.unmount();
    const P = await reload();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(page, "0.01");
    await elapse();
    html = page.html();
    // twenty-fourth review: that Tip is still pending (asked, its hash lost with the page that held it): held, so never "free some site data"
    expect(html).toContain((P as unknown as { notSavedWords: (...a: unknown[]) => string }).notSavedWords("full", false, false, true));
    expect(html).not.toContain("Free some site data");
    expect(offered(html, "Tip")).toBe(false);
    expect(offered(html, ENTER)).toBe(false);
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
  });

  // ---- the seventh review of G-D4 (2026-11-24): one ledger of sends, written by entry id, mirrored into localStorage ----

  it("a left page's watch resolves only its own send: H1 lands after the person left, unlocked H1 and sent H2 from the page they came back to; H2 stays locked, also after a reload", async () => {
    const H2: Hex = `0x${"66".repeat(32)}`;
    const left = await tipped();
    // the person leaves the page: its watch of H1 goes on
    left.unmount();
    const P = await import("../screens/draw");
    const back = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    expect(back.html()).toContain(HASH);
    // H1 unlocked on the person's word, and H2 sent
    lineOf(back, P.SentLine)!.unlock();
    await elapse(4000);
    expect(back.html()).toContain("unlocked on your word");
    w.onSend = async () => H2;
    type(back, "0.01");
    await elapse();
    press(back, "Tip");
    await elapse();
    expect(w.sends).toBe(2);
    expect(kept1(A, H2)).toBe(true);
    // H1 lands: the left page's watch reads it, and may end only H1
    c.receipts.set(HASH, { status: "success", blockNumber: 91n });
    await elapse(6000);
    expect(kept1(A, H2)).toBe(true);
    expect(offered(back.html(), "Tip")).toBe(false);
    // a reload: H2 is still locked
    back.unmount();
    const R = await reload();
    const again = mount(R.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    expect(again.html()).toContain(H2);
    expect(offered(again.html(), ENTER)).toBe(false);
    expect(offered(again.html(), "Tip")).toBe(false);
  });

  it("a left page's watch that ends 'unknown' never writes H1 over H2", async () => {
    const H2: Hex = `0x${"66".repeat(32)}`;
    const left = await tipped();
    left.unmount();
    const P = await import("../screens/draw");
    const back = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    lineOf(back, P.SentLine)!.unlock();
    await elapse(4000);
    w.onSend = async () => H2;
    type(back, "0.01");
    await elapse();
    press(back, "Tip");
    await elapse();
    // both watches run out with no receipt: H1's unknown is H1's, and H2 is kept
    await elapse(125_000);
    expect(kept1(A, H2)).toBe(true);
    expect(kept1(A, HASH)).toBe(false);
    back.unmount();
    const R = await reload();
    const again = mount(R.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    expect(again.html()).toContain(H2);
    expect(offered(again.html(), "Tip")).toBe(false);
  });

  it("a new tab (its own empty sessionStorage, the same localStorage) is locked by the send the first tab has not seen resolve", async () => {
    await tipped();
    expect(kept1(A)).toBe(true);
    const T = await load();
    const tab = mount(T.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(tab, "0.01");
    await elapse();
    expect(tab.html()).toContain(HASH);
    expect(offered(tab.html(), "Tip")).toBe(false);
    expect(offered(tab.html(), ENTER)).toBe(false);
    press(tab, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
  });

  it("the wallet refuses a Tip: nothing went out, so nothing is held, and Tip is offered again (also after a reload)", async () => {
    w.onSend = async () => {
      throw Object.assign(new Error("User rejected the request."), { code: 4001 });
    };
    const P = await load();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(page, "0.01");
    await elapse();
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    expect(keptFor(A)).toEqual([]);
    expect(offered(page.html(), "Tip")).toBe(true);
    page.unmount();
    const R = await reload();
    const again = mount(R.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    expect(again.html()).not.toMatch(/can no longer follow a request/);
    expect(offered(again.html(), ENTER)).toBe(true);
  });

  it("another tab's send locks this tab live, through the 'storage' event", async () => {
    const T1 = await load();
    const T2 = await load();
    const page = mount(T2.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(page, "0.01");
    await elapse();
    expect(offered(page.html(), "Tip")).toBe(true);
    // tab 1 asks the wallet for a Tip and gets its hash
    const call = { name: "tip", to: A, data: "0x1234", value: 10n ** 16n, suffix: null, words: "w" } as never;
    const e = T1.SENDS.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    await elapse();
    expect(offered(page.html(), "Tip")).toBe(false);
    T1.SENDS.hashed(e, HASH);
    await elapse();
    expect(page.html()).toContain(HASH);
    expect(offered(page.html(), ENTER)).toBe(false);
  });

  it("a send the wallet was asked for in another tab, still open there: this tab says so, offers no unlock and asks nothing; once that tab is gone, it says the wallet may still show the request and offers the unlock a minute later, never at once; a hash after that unlock locks again and says the wallet sent it", async () => {
    let answer: (h: Hex) => void = () => {};
    w.onSend = () => new Promise<Hex>((r) => (answer = r));
    const T1 = await load();
    const one = mount(T1.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(one, "0.01");
    await elapse();
    press(one, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    // tab 2, while tab 1 waits for the wallet (its heartbeat goes on)
    const T2 = await load({ alive: true });
    const two = mount(T2.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(two, "0.01");
    await elapse(30_000);
    let html = two.html();
    expect(html).toContain("Another tab or an earlier visit of this page is waiting for your wallet to confirm this. Finish it there.");
    expect(html).not.toMatch(/can no longer follow|before this page was reloaded/i);
    expect(html).not.toContain("Unlock: my wallet shows no request");
    expect(offered(html, "Tip")).toBe(false);
    // Tip pressed anyway (an old render): refused, the wallet never asked (not even read: the press-time check, before the last gate)
    const askedBefore = w.asked.length;
    press(two, "Tip");
    await elapse();
    expect(w.asked.slice(askedBefore)).toEqual([]);
    expect(w.sends).toBe(1);
    expect(two.html()).toMatch(/A send of this wallet has not resolved yet/);
    // tab 1 goes away (its page is closed or reloaded): its heartbeat ends at once, which is a hint for words only
    T1.SENDS.leave();
    await elapse();
    html = two.html();
    // the words never promise an unlock that is not drawn (tenth review): they say when it appears, counted down
    expect(html).toContain("Your wallet may still show this request, from another tab or an earlier visit. Approve or reject it there. If your wallet shows nothing, an unlock appears here in 60 s.");
    expect(html).not.toContain("you can unlock it");
    expect(html).not.toMatch(/Another tab or an earlier visit of this page is waiting|can no longer follow/);
    expect(html).not.toContain("Unlock: my wallet shows no request");
    await elapse(59_000);
    expect(two.html()).not.toContain("Unlock: my wallet shows no request");
    expect(two.html()).toContain("an unlock appears here in 1 s.");
    await elapse(2000);
    html = two.html();
    expect(offered(html, "Unlock: my wallet shows no request")).toBe(true);
    expect(html).toContain("Approve or reject it there. If your wallet shows nothing, you can unlock it.");
    expect(html).toContain("check its activity first");
    (elements(two.tree()).find((e) => e.type === T2.LostLine)!.props as { unlock: () => void }).unlock();
    await elapse(1000); // the unlock press settles (SETTLE_MS) first
    expect(offered(two.html(), "Tip")).toBe(true);
    // the wallet answers tab 1 after all
    answer(HASH);
    await elapse();
    html = two.html();
    expect(html).toContain(HASH);
    expect(html).toMatch(/your wallet sent it after all/i);
    expect(offered(html, "Tip")).toBe(false);
    expect(kept1(A)).toBe(true);
  });

  // ---- the eighth review of G-D4 (2026-11-24): a merge of facts, a heartbeat, "shown" per tab ----

  it("leaving the page during the wallet's confirm and coming back in the same tab: the page says the wallet was asked, offers the unlock 60 s after the ask, and the unlock frees every button; a hash after it locks again", async () => {
    let answer: (h: Hex) => void = () => {};
    w.onSend = () => new Promise<Hex>((r) => (answer = r));
    const P = await load();
    const left = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(left, "0.01");
    await elapse();
    press(left, "Tip");
    await elapse();
    left.unmount();
    const back = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(back, "0.01");
    await elapse();
    let html = back.html();
    expect(html).toContain("Your wallet was asked to confirm this send (Tip): confirm or reject it there. Nothing else is sent meanwhile.");
    expect(html).not.toContain("Unlock: my wallet shows no request");
    expect(offered(html, "Tip")).toBe(false);
    await elapse(60_000);
    html = back.html();
    expect(offered(html, "Unlock: my wallet shows no request")).toBe(true);
    (elements(back.tree()).find((e) => e.type === P.LostLine)!.props as { unlock: () => void }).unlock();
    await elapse(1000); // the unlock press settles (SETTLE_MS) first
    expect(offered(back.html(), "Tip")).toBe(true);
    expect(offered(back.html(), ENTER)).toBe(true);
    answer(HASH);
    await elapse();
    html = back.html();
    expect(html).toContain(HASH);
    expect(html).toMatch(/your wallet sent it after all/i);
    expect(offered(html, "Tip")).toBe(false);
  });

  it("the page's own request unlocked after 60 s, then the wallet gives its hash after all: locked again and said; when its watch ends the page is no longer busy", async () => {
    let answer: (h: Hex) => void = () => {};
    w.onSend = () => new Promise<Hex>((r) => (answer = r));
    const P = await load();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(page, "0.01");
    await elapse();
    press(page, "Tip");
    await elapse(61_000);
    (elements(page.tree()).find((e) => e.type === P.LostLine)!.props as { unlock: () => void }).unlock();
    await elapse(1000); // the unlock press settles (SETTLE_MS) first
    expect(offered(page.html(), "Tip")).toBe(true);
    answer(HASH);
    await elapse();
    let html = page.html();
    expect(html).toContain(HASH);
    expect(html).toMatch(/your wallet sent it after all/i);
    expect(offered(html, "Tip")).toBe(false);
    c.receipts.set(HASH, { status: "success", blockNumber: 91n });
    await elapse(4000);
    html = page.html();
    expect(html).toContain("done in block 91");
    expect(html).not.toMatch(/Waiting for the network|Confirm in your wallet/);
    expect(offered(html, ENTER)).toBe(true);
  });

  it("the page's own wallet request that never answers: the page offers the same unlock 60 s after the ask, and the unlock frees the page it was pressed on", async () => {
    w.onSend = () => new Promise<Hex>(() => {});
    const P = await load();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(page, "0.01");
    await elapse();
    press(page, "Tip");
    await elapse(1000);
    expect(page.html()).not.toContain("Unlock: my wallet shows no request");
    await elapse(60_000);
    expect(offered(page.html(), "Unlock: my wallet shows no request")).toBe(true);
    (elements(page.tree()).find((e) => e.type === P.LostLine)!.props as { unlock: () => void }).unlock();
    await elapse(1000); // the unlock press settles (SETTLE_MS) first
    const html = page.html();
    expect(offered(html, "Tip")).toBe(true);
    expect(html).not.toContain("Confirm in your wallet");
    expect(keptFor(A)).toEqual([]);
  });

  it("the draw page in another tab learns how a send ended: tab 1's watch sees the receipt, tab 2 leaves 'not seen yet' and its buttons open", async () => {
    const T1 = await load();
    const one = mount(T1.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(one, "0.01");
    await elapse();
    press(one, "Tip");
    await elapse();
    const T2 = await load({ alive: true });
    const two = mount(T2.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(two, "0.01");
    await elapse();
    expect(two.html()).toMatch(/sent earlier and not seen yet/);
    expect(offered(two.html(), "Tip")).toBe(false);
    c.receipts.set(HASH, { status: "success", blockNumber: 91n });
    await elapse(6000);
    expect(one.html()).toContain("done in block 91");
    const html = two.html();
    expect(html).toContain("done in block 91");
    expect(html).not.toMatch(/not seen yet/);
    expect(offered(html, "Tip")).toBe(true);
  });

  it("LostLine's unlock pressed from the render before the hash came: nothing is unlocked; the hash is shown and every send stays locked, also after a reload", async () => {
    const T1 = await load();
    const call = { name: "tip", to: A, data: "0x1234", value: 10n ** 16n, suffix: null, words: "w" } as never;
    const e = T1.SENDS.open({ chainId: 1, account: A, kind: "jar", call, asked: true });
    T1.SENDS.leave();
    const T2 = await load({ alive: true });
    const two = mount(T2.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(two, "0.01");
    await elapse();
    // a minute after this page first saw that request, its unlock is offered (ninth review: never at once)
    await elapse(61_000);
    const stale = elements(two.tree()).find((x) => x.type === T2.LostLine)!.props as { unlock: () => void };
    expect(offered(two.html(), "Unlock: my wallet shows no request")).toBe(true);
    // the wallet answers tab 1, and tab 2's old render is pressed
    T1.SENDS.hashed(e.id, HASH);
    stale.unlock();
    await elapse(1000); // the unlock press settles (SETTLE_MS) first
    const html = two.html();
    expect(html).toContain(HASH);
    expect(offered(html, "Tip")).toBe(false);
    expect(kept1(A)).toBe(true);
    const R = await reload();
    const again = mount(R.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    expect(again.html()).toContain(HASH);
    expect(offered(again.html(), ENTER)).toBe(false);
  });

  it("a record of an earlier send this page cannot read: every send locked, said, and its own unlock removes that key only", async () => {
    kept.set(`${SENDS_PREFIX}spoiled`, "{not json");
    kept.set(`${SENDS_PREFIX}fine`, "x");
    const P = await load();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(page, "0.01");
    await elapse();
    let html = page.html();
    expect(html).toMatch(/a record of an earlier send this page cannot read/);
    expect(offered(html, "Tip")).toBe(false);
    expect(offered(html, ENTER)).toBe(false);
    expect(offered(html, "Unlock: forget that record")).toBe(true);
    const forget = () => (elements(page.tree()).find((e) => e.type === P.UnreadLine)!.props as { forget: () => void }).forget();
    forget();
    await elapse();
    html = page.html();
    expect(kept.has(`${SENDS_PREFIX}fine`)).toBe(true);
    expect(html).toMatch(/a record of an earlier send this page cannot read/);
    forget();
    await elapse();
    html = page.html();
    expect(kept.has(`${SENDS_PREFIX}spoiled`)).toBe(false);
    expect(kept.has(`${SENDS_PREFIX}fine`)).toBe(false);
    expect(html).not.toMatch(/cannot read/);
    expect(offered(html, "Tip")).toBe(true);
  });

  it("ledger d1b on the page: 'Unlock: forget that record' reads storage first: in a tab whose event never came, where another tab wrote a readable send back under that key, it removes nothing and shows that send, locked", async () => {
    const id = "1-0-tabA";
    const key = `${SENDS_PREFIX}${id}`;
    kept.set(key, "{garbled");
    const P = await load();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(page, "0.01");
    await elapse();
    expect(page.html()).toMatch(/a record of an earlier send this page cannot read/);
    // another tab forgot it and wrote its own readable copy back (pending, with its hash); this tab's 'storage' event never comes
    const t = Date.now();
    kept.set(key, P.textOf({ id, kind: "jar", chainId: 1, account: A.toLowerCase(), hash: HASH, askedAt: t, at: t, call: { name: "tip", to: A, data: "0x12", value: 10n ** 16n, suffix: null, words: "" } } as never));
    (elements(page.tree()).find((e) => e.type === P.UnreadLine)!.props as { forget: () => void }).forget();
    await elapse();
    const html = page.html();
    expect(kept1(A)).toBe(true);
    expect(html).not.toMatch(/cannot read/);
    expect(html).toContain(HASH);
    expect(offered(html, "Tip")).toBe(false);
  });

  it("a wallet switch during the watch: when it ends the page reads again for the wallet it has now, never the first wallet's figures", async () => {
    const page = await tipped();
    expect(page.html()).toMatch(/1 ETH/);
    w.to(B);
    await elapse(125_000);
    const html = page.html();
    expect(html).toMatch(/2 ETH/);
    expect(html).not.toMatch(/>1 ETH</);
    // A's send is not B's lock; back on A it is
    expect(html).not.toContain(HASH);
    w.to(A);
    await elapse();
    expect(page.html()).toContain(HASH);
    expect(offered(page.html(), ENTER)).toBe(false);
  });

  it("A's late onDone (A's claim landed after A, no wallet, then B) never puts A's figures on B's page", async () => {
    c.humans.delete(low(A));
    c.entered.add(low(B));
    const P = await load();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    const panel = elements(page.tree()).find((e) => e.type === P.EnterPanel)!.props as { onDone: () => void };
    expect(page.html()).toContain("Verify with World ID");
    w.to(null);
    await elapse();
    w.to(B);
    await elapse();
    expect(page.html()).toMatch(/2 ETH/);
    const before = c.reads.length;
    panel.onDone();
    await elapse();
    expect(c.reads.slice(before).some((r) => r.args.some((x) => low(x) === low(A)))).toBe(false);
    const html = page.html();
    expect(html).toMatch(/2 ETH/);
    expect(html).not.toMatch(/>1 ETH</);
    expect(html).toMatch(/In today&#x27;s draw<\/dt><dd>yes/);
  });
});

describe("the badge panel, mounted and unmounted as the draw page does it", () => {
  /** WorldVerify for an account, as the draw page mounts it; `done` counts its onDone. */
  async function panelFor(P: Awaited<ReturnType<typeof load>>, account: string, done = { n: 0 }) {
    const m = mount(P.WorldVerify, { rec: REC, account, connect: () => {}, onDone: () => void done.n++ });
    await elapse();
    const act = () => (m.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    const s = () => (m.tree() as { props: { s: import("../components/world-verify").PanelState } }).props.s;
    return { m, act, s, done };
  }
  const claimOn = (html: string) => offered(html, "Claim my badge");
  const verifyOn = (html: string) => offered(html, "Verify with World ID");
  const NO_REQUEST = "Unlock: my wallet shows no request";
  const LOST = "Your wallet may still show this request, from another tab or an earlier visit. Approve or reject it there.";
  beforeEach(() => {
    c.humans.clear();
    w.onSend = async () => CLAIM_HASH;
  });

  it("the wallet disconnects while the voucher is read before the claim (the page unmounts the panel): nothing is sent", async () => {
    const P = await load();
    const p = await panelFor(P, A);
    await p.act().begin();
    await elapse();
    expect(claimOn(p.m.html())).toBe(true);
    c.onBlock = () => {
      c.onBlock = undefined;
      p.m.unmount();
    };
    void p.act().claim();
    await elapse(5000);
    expect(w.sends).toBe(0);
  });

  it("A's claim lands after the panel unmounted (A, no wallet, then B): its onDone never runs, and nothing more is read for A", async () => {
    const P = await load();
    const p = await panelFor(P, A);
    await p.act().begin();
    await elapse();
    void p.act().claim();
    await elapse(1000);
    expect(w.sends).toBe(1);
    p.m.unmount();
    c.receipts.set(CLAIM_HASH, { status: "success", blockNumber: 60n });
    c.humans.add(low(A));
    const before = c.reads.length;
    await elapse(10_000);
    expect(p.done.n).toBe(0);
    expect(c.reads.slice(before).filter((r) => r.fn === "isHuman")).toEqual([]);
  });

  it("a held claim outlives the panel: unmounted with its hash not seen, a new panel for A shows that claim with Check again, never Verify or a second claim", async () => {
    const P = await load();
    const p = await panelFor(P, A);
    await p.act().begin();
    await elapse();
    void p.act().claim();
    await elapse(1000);
    p.m.unmount();
    const back = await panelFor(P, A);
    await elapse(4000);
    const html = back.m.html();
    expect(back.s()).toMatchObject({ step: "unseen", tx: CLAIM_HASH });
    expect(html).toContain("Check again");
    expect(verifyOn(html)).toBe(false);
    expect(claimOn(html)).toBe(false);
    await back.act().begin();
    await back.act().claim();
    await elapse();
    expect(w.sends).toBe(1);
    expect(site).toHaveLength(1);
  });

  it("the wallet never answers the claim, the panel mounts again: it says the wallet was asked, offers 'Unlock: my wallet shows no request', and the unlock (the check and the voucher read again) brings Claim back", async () => {
    w.onSend = () => new Promise(() => {});
    const P = await load();
    const p = await panelFor(P, A);
    await p.act().begin();
    await elapse();
    void p.act().claim();
    await elapse(1000);
    expect(w.sends).toBe(1);
    p.m.unmount();
    const back = await panelFor(P, A);
    let html = back.m.html();
    expect(html).toMatch(/Your wallet was asked to confirm this wallet&#x27;s claim/);
    // this page life still holds the wallet's request: the unlock comes 60 s after the wallet was asked, never at once
    expect(html).not.toContain(NO_REQUEST);
    expect(claimOn(html)).toBe(false);
    await elapse(60_000);
    html = back.m.html();
    expect(offered(html, NO_REQUEST)).toBe(true);
    expect(html).toContain("check its activity first");
    const before = c.reads.length;
    await Promise.all([back.act().unlock(), elapse(1000)]);
    await elapse();
    expect(c.reads.slice(before).map((r) => r.fn).sort()).toEqual(["isHuman", "isNonceUsed"]);
    html = back.m.html();
    expect(claimOn(html)).toBe(true);
    expect(html).not.toContain(NO_REQUEST);
  });

  it("the unlock finds the claim landed (the check counts the wallet): it says so, never Claim", async () => {
    w.onSend = () => new Promise(() => {});
    const P = await load();
    const p = await panelFor(P, A);
    await p.act().begin();
    await elapse();
    void p.act().claim();
    await elapse(1000);
    p.m.unmount();
    const back = await panelFor(P, A);
    await elapse(60_000);
    c.humans.add(low(A));
    await Promise.all([back.act().unlock(), elapse(1000)]);
    await elapse();
    expect(back.s()).toMatchObject({ step: "done" });
    expect(back.m.html()).toContain("yes: this wallet counts as a verified human");
    expect(back.done.n).toBe(1);
  });

  it("a reload while the wallet's confirm is open: the new page shows the claim the wallet was asked for, with the unlock", async () => {
    w.onSend = () => new Promise(() => {});
    let P = await load();
    const p = await panelFor(P, A);
    await p.act().begin();
    await elapse();
    void p.act().claim();
    await elapse(1000);
    p.m.unmount();
    P = await reload();
    const back = await panelFor(P, A);
    let html = back.m.html();
    // the old page's wallet request: said truly, never "confirm it"; its unlock a minute after this page first saw it, never at once,
    // with its words beside it
    expect(html).toContain(LOST);
    expect(html).not.toMatch(/confirm or reject it there/);
    expect(html).not.toContain(NO_REQUEST);
    await elapse(61_000);
    html = back.m.html();
    expect(offered(html, NO_REQUEST)).toBe(true);
    expect(html).toContain("check its activity first");
    expect(verifyOn(html)).toBe(false);
    expect(claimOn(html)).toBe(false);
  });

  it("a claim confirmed after a reload is found by the watch of the voucher's own number and the check: it resolves as landed and says so", async () => {
    w.onSend = () => new Promise(() => {});
    let P = await load();
    const p = await panelFor(P, A);
    await p.act().begin();
    await elapse();
    void p.act().claim();
    await elapse(1000);
    p.m.unmount();
    P = await reload();
    const back = await panelFor(P, A);
    expect(back.m.html()).toContain(LOST);
    // the person confirms the old request in the wallet now; the panel watches that voucher's own number, and the check
    const before = c.reads.length;
    await elapse(6000);
    expect(c.reads.slice(before).map((r) => r.fn)).toEqual(expect.arrayContaining(["isNonceUsed", "isHuman"]));
    expect(keptFor(A)).toHaveLength(1);
    // the voucher's own number is used (the check is read beside it and shown as it reads)
    c.used = true;
    await elapse(6000);
    const html = back.m.html();
    expect(html).toContain("Your claim landed: this voucher&#x27;s number is used on the chain.");
    expect(html).not.toContain(NO_REQUEST);
    expect(claimOn(html)).toBe(false);
    expect(keptFor(A)).toEqual([]);
    expect(w.sends).toBe(1);
  });

  it("claim #1's late refusal in the wallet after claim #2 was sent: #2 stays held, and the panel never says nothing was sent", async () => {
    let refuse: (e: unknown) => void = () => {};
    w.onSend = () => new Promise<Hex>((_, no) => (refuse = no));
    const P = await load();
    const p = await panelFor(P, A);
    await p.act().begin();
    await elapse();
    void p.act().claim();
    await elapse(1000);
    expect(w.sends).toBe(1);
    // the normal wait for the wallet is no error, and its unlock waits 60 s
    let html = p.m.html();
    expect(html).toMatch(/<p role="status"[^>]*>Your wallet was asked to confirm/);
    expect(html).not.toMatch(/role="alert"[^>]*>Your wallet was asked/);
    expect(html).not.toContain(NO_REQUEST);
    await elapse(60_000);
    await Promise.all([p.act().unlock(), elapse(1000)]);
    await elapse(4000);
    expect(claimOn(p.m.html())).toBe(true);
    w.onSend = async () => CLAIM_HASH;
    void p.act().claim();
    await elapse(1000);
    expect(w.sends).toBe(2);
    expect(kept1(A, CLAIM_HASH)).toBe(true);
    // claim #1's request is refused in the wallet now
    refuse(Object.assign(new Error("User rejected the request."), { code: 4001 }));
    await elapse(1000);
    html = p.m.html();
    expect(p.s()).toMatchObject({ tx: CLAIM_HASH });
    expect(html).not.toMatch(/Nothing was sent|declined/);
    expect(claimOn(html)).toBe(false);
    expect(kept1(A, CLAIM_HASH)).toBe(true);
    // #1's refusal is a fact of #1 only: #2's own facts hold no refusal
    expect(keptFor(A).find((e) => e.hash === CLAIM_HASH)?.refused).toBeUndefined();
    void p.act().claim();
    await elapse();
    expect(w.sends).toBe(2);
  });

  it("claim #1's hash arrives after its unlock and after claim #2: #1 is held again, said plainly, and nothing more is sent", async () => {
    const CLAIM_2: Hex = `0x${"77".repeat(32)}`;
    let answer: (h: Hex) => void = () => {};
    w.onSend = () => new Promise<Hex>((r) => (answer = r));
    const P = await load();
    const p = await panelFor(P, A);
    await p.act().begin();
    await elapse();
    void p.act().claim();
    await elapse(60_000);
    await Promise.all([p.act().unlock(), elapse(1000)]);
    await elapse(4000);
    w.onSend = async () => CLAIM_2;
    void p.act().claim();
    await elapse(1000);
    answer(CLAIM_HASH);
    await elapse(1000);
    expect(kept1(A, CLAIM_HASH)).toBe(true);
    expect(kept1(A, CLAIM_2)).toBe(true);
    expect(p.m.html()).toMatch(/your wallet sent it after all/i);
    void p.act().claim();
    await elapse();
    expect(w.sends).toBe(2);
  });

  it("the hash arrives after the panel mounted again: the new panel shows it 'unseen' with its hash and Check again", async () => {
    let answer: (h: Hex) => void = () => {};
    w.onSend = () => new Promise<Hex>((r) => (answer = r));
    const P = await load();
    const p = await panelFor(P, A);
    await p.act().begin();
    await elapse();
    void p.act().claim();
    await elapse(1000);
    p.m.unmount();
    const back = await panelFor(P, A);
    expect(back.m.html()).toMatch(/Your wallet was asked to confirm this wallet&#x27;s claim/);
    answer(CLAIM_HASH);
    await elapse();
    expect(back.s()).toMatchObject({ step: "unseen", tx: CLAIM_HASH });
    expect(back.m.html()).toContain("Check again");
    expect(back.m.html()).not.toContain(NO_REQUEST);
  });

  it("while the voucher is read, before the wallet is asked, a panel mounted again never says the wallet is asking", async () => {
    let free: () => void = () => {};
    const P = await load();
    const p = await panelFor(P, A);
    await p.act().begin();
    await elapse();
    c.onBlock = () =>
      new Promise<void>((r) => {
        c.onBlock = undefined;
        free = r;
      });
    void p.act().claim();
    await elapse();
    p.m.unmount();
    const back = await panelFor(P, A);
    const html = back.m.html();
    expect(html).not.toMatch(/still asking|asked to confirm|can no longer follow a request/);
    expect(html).not.toContain(NO_REQUEST);
    expect(claimOn(html)).toBe(false);
    // the claim is held from before those reads: the new panel shows it, never Verify, and Verify pressed anyway asks the site nothing
    expect(verifyOn(html)).toBe(false);
    // this page life holds the claim, not asked yet (twelfth review): its own words, never "asked to confirm"
    expect(html).toContain("Getting your wallet ready…");
    await back.act().begin();
    expect(site).toHaveLength(1);
    free();
    await elapse(2000);
    // the unmounted panel's claim stops there: nothing is sent, and Claim comes back on the new panel
    expect(w.sends).toBe(0);
    expect(claimOn(back.m.html())).toBe(true);
  });

  // ---- the eighth review of G-D4 (2026-11-24): the claim across tabs ----

  it("a claim open in the wallet from another tab: this panel says another tab is waiting, offers no unlock, and asks nothing; when that tab goes away it says the request cannot be followed and offers the unlock", async () => {
    w.onSend = () => new Promise(() => {});
    const T1 = await load();
    const p1 = await panelFor(T1, A);
    await p1.act().begin();
    await elapse();
    void p1.act().claim();
    await elapse(1000);
    expect(w.sends).toBe(1);
    const T2 = await load({ alive: true });
    const p2 = await panelFor(T2, A);
    await elapse(30_000);
    let html = p2.m.html();
    expect(html).toContain("Another tab or an earlier visit of this page is waiting for your wallet to confirm this. Finish it there.");
    expect(html).not.toContain(NO_REQUEST);
    expect(html).not.toMatch(/can no longer follow|reloaded/);
    expect(claimOn(html)).toBe(false);
    expect(verifyOn(html)).toBe(false);
    await p2.act().begin();
    await p2.act().claim();
    await elapse();
    expect(w.sends).toBe(1);
    expect(site).toHaveLength(1);
    // the asking tab still says its own wait, and was never unlocked from the other tab
    expect(p1.m.html()).toMatch(/Your wallet was asked to confirm this wallet&#x27;s claim/);
    expect(p1.m.html()).not.toMatch(/Unlocked on your word/);
    T1.SENDS.leave();
    await elapse();
    html = p2.m.html();
    expect(html).toContain(LOST);
    expect(html).not.toContain(NO_REQUEST);
    await elapse(61_000);
    expect(offered(p2.m.html(), NO_REQUEST)).toBe(true);
  });

  it("two tabs press Claim while the first tab's voucher is still read: the second sees that claim at once and asks nothing", async () => {
    let free: () => void = () => {};
    const T1 = await load();
    const p1 = await panelFor(T1, A);
    await p1.act().begin();
    await elapse();
    const T2 = await load({ alive: true });
    const p2 = await panelFor(T2, A);
    await p2.act().begin();
    await elapse();
    expect(claimOn(p1.m.html())).toBe(true);
    expect(claimOn(p2.m.html())).toBe(true);
    c.onBlock = () =>
      new Promise<void>((r) => {
        c.onBlock = undefined;
        free = r;
      });
    void p1.act().claim();
    // no wait: tab 2's 'storage' event has not run yet
    const askedBefore = w.asked.length;
    await p2.act().claim();
    await elapse();
    // tab 1's claim waits on its voucher read, so any wallet request now is tab 2's: there is none (the press-time re-read, before the gate)
    expect(w.asked.slice(askedBefore)).toEqual([]);
    expect(p2.m.html()).toMatch(/being read on the chain before your wallet is asked/);
    free();
    await elapse(2000);
    expect(w.sends).toBe(1);
  });

  it("a claim whose voucher read no page holds any more (its tab went away before the wallet was asked): treated as a lost ask, said truly, its unlock a minute later; then Claim comes back", async () => {
    const T1 = await load();
    const p1 = await panelFor(T1, A);
    await p1.act().begin();
    await elapse();
    c.onBlock = () =>
      new Promise<void>(() => {
        c.onBlock = undefined;
      });
    void p1.act().claim();
    await elapse();
    T1.SENDS.leave();
    const T2 = await load({ alive: true });
    const p2 = await panelFor(T2, A);
    await p2.act().begin();
    await elapse();
    let html = p2.m.html();
    expect(html).not.toMatch(/being read on the chain|can no longer follow|Another tab/);
    expect(html).toContain("A claim was being prepared in another tab or an earlier visit.");
    expect(claimOn(html)).toBe(false);
    expect(html).not.toContain(NO_REQUEST);
    await elapse(61_000);
    html = p2.m.html();
    expect(offered(html, NO_REQUEST)).toBe(true);
    await Promise.all([p2.act().unlock(), elapse(1000)]);
    await elapse();
    expect(claimOn(p2.m.html())).toBe(true);
    expect(w.sends).toBe(0);
  });

  it("a -32603 from the wallet after it was asked for a Tip: nothing is said as refused; the page stays locked, says it cannot tell whether it sent, and offers the unlock only a minute later", async () => {
    w.onSend = async () => {
      throw Object.assign(new Error("Internal JSON-RPC error."), { code: -32603 });
    };
    const P = await load();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(page, "0.01");
    await elapse();
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    let html = page.html();
    expect(html).toContain("Your wallet gave an error, so we cannot tell if it sent.");
    expect(offered(html, "Tip")).toBe(false);
    expect(offered(html, ENTER)).toBe(false);
    expect(html).not.toContain("Unlock: my wallet shows no request");
    expect(keptFor(A)).toHaveLength(1);
    // pressed anyway (an old render): refused, the wallet never asked (not even read: the press-time check, before the last gate)
    const askedBefore = w.asked.length;
    press(page, "Tip");
    await elapse();
    expect(w.asked.slice(askedBefore)).toEqual([]);
    expect(w.sends).toBe(1);
    await elapse(61_000);
    html = page.html();
    expect(offered(html, "Unlock: my wallet shows no request")).toBe(true);
    (elements(page.tree()).find((e) => e.type === P.LostLine)!.props as { unlock: () => void }).unlock();
    await elapse(1000); // the unlock press settles (SETTLE_MS) first
    expect(offered(page.html(), "Tip")).toBe(true);
  });

  it("a send the wallet was asked for in this tab, with another tab's unlock of it (offered once its heartbeat went stale): this tab never shows Tip beside its own open request", async () => {
    w.onSend = () => new Promise<Hex>(() => {});
    const T1 = await load();
    const one = mount(T1.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(one, "0.01");
    await elapse();
    press(one, "Tip");
    await elapse();
    const id = keptFor(A)[0]!.id;
    // tab 1 is frozen in the back/forward cache: its timers stop, its last heartbeat runs out
    T1.SENDS.leave(true);
    const T2 = await load({ alive: true });
    const two = mount(T2.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    await elapse(100_000);
    expect(offered(two.html(), "Unlock: my wallet shows no request")).toBe(true);
    expect(T2.SENDS.unlock(id, null)?.status).toBe("unlocked");
    await elapse();
    T1.SENDS.resume();
    await elapse();
    const html = one.html();
    expect(offered(html, "Tip")).toBe(false);
    expect(html).toContain("Your wallet was asked to confirm this send (Tip)");
  });

  it("a record of an earlier send this page cannot read: the panel says so, asks nothing, and its own unlock removes that key only", async () => {
    kept.set(`${SENDS_PREFIX}spoiled`, "{not json");
    const P = await load();
    const p = await panelFor(P, A);
    let html = p.m.html();
    expect(html).toMatch(/a record of an earlier send this page cannot read/);
    expect(verifyOn(html)).toBe(false);
    await p.act().begin();
    await elapse();
    expect(site).toHaveLength(0);
    p.act().forgetUnread();
    await elapse();
    html = p.m.html();
    expect(kept.has(`${SENDS_PREFIX}spoiled`)).toBe(false);
    expect(html).not.toMatch(/cannot read/);
    expect(verifyOn(html)).toBe(true);
  });

  it("words-tests (eleventh review): the badge panel MOUNTED draws itself again each second while its unlock is counted down (a lost claim, Ethereum not readable), not only when the ledger or a read changes", async () => {
    w.onSend = () => new Promise(() => {});
    let P = await load();
    const p = await panelFor(P, A);
    await p.act().begin();
    await elapse();
    void p.act().claim();
    await elapse(1000);
    p.m.unmount();
    P = await reload();
    // Ethereum cannot be read now: the panel's watch of the claim changes nothing on screen
    c.onBlock = () => {
      throw new Error("HTTP request failed");
    };
    const back = await panelFor(P, A);
    expect(back.s()).toMatchObject({ step: "sending", wait: "lost", noRequest: false });
    expect(back.m.html()).toContain("an unlock appears here in");
    const before = back.m.renders();
    await elapse(6000);
    expect(back.m.renders() - before).toBeGreaterThanOrEqual(5);
    await elapse(60_000);
    expect(offered(back.m.html(), NO_REQUEST)).toBe(true);
    const settled = back.m.renders();
    await elapse(5000);
    expect(back.m.renders() - settled).toBeLessThan(3);
  });

  it("human-step nit: the wallet's own words for an erred claim survive a panel remount in the same page life; a reload starts without them", async () => {
    w.onSend = async () => {
      throw { code: -32000, message: "insufficient funds for gas * price + value" };
    };
    let P = await load();
    const p = await panelFor(P, A);
    await p.act().begin();
    await elapse();
    await p.act().claim();
    await elapse();
    const said = "Your wallet said: insufficient funds for gas * price + value";
    expect(p.m.html()).toContain(said);
    p.m.unmount();
    const again = await panelFor(P, A);
    expect(again.m.html()).toContain(said);
    expect(again.m.html()).toContain("Your wallet gave an error, so we cannot tell if it sent.");
    again.m.unmount();
    P = await reload();
    const fresh = await panelFor(P, A);
    expect(fresh.m.html()).not.toContain(said);
    expect(fresh.m.html()).toContain("Your wallet gave an error, so we cannot tell if it sent.");
  });

  it("ledger d1b on the panel: 'Unlock: forget that record' reads storage first: where another tab wrote this wallet's readable claim back under that key (its event never came here), it removes nothing and shows that claim", async () => {
    const id = "1-0-tabA";
    const key = `${SENDS_PREFIX}${id}`;
    kept.set(key, "{garbled");
    const P = await load();
    const p = await panelFor(P, A);
    expect(p.m.html()).toMatch(/a record of an earlier send this page cannot read/);
    const t = Date.now();
    kept.set(key, P.textOf({ id, kind: "claim", chainId: 1, account: A.toLowerCase(), hash: CLAIM_HASH, askedAt: t, at: t, voucher: VOUCHER } as never));
    p.act().forgetUnread();
    await elapse();
    const html = p.m.html();
    expect(kept.has(key)).toBe(true);
    expect(html).not.toMatch(/cannot read/);
    expect(html).toContain(CLAIM_HASH);
    expect(offered(html, "Claim my badge")).toBe(false);
    expect(offered(html, "Verify with World ID")).toBe(false);
  });

  it("the unmounted panel's last receipt read sees the claim refused: the panel mounted again shows the refusal, not 'not seen yet'", async () => {
    let refuse: (r: Receipt) => void = () => {};
    const P = await load();
    const p = await panelFor(P, A);
    await p.act().begin();
    await elapse();
    c.onReceipt = () => {
      c.onReceipt = undefined;
      return new Promise<Receipt>((r) => (refuse = r));
    };
    void p.act().claim();
    await elapse(3000);
    p.m.unmount();
    const back = await panelFor(P, A);
    await elapse(4000);
    expect(back.s()).toMatchObject({ step: "unseen", tx: CLAIM_HASH });
    refuse({ status: "reverted", blockNumber: 61n });
    await elapse();
    expect(back.s()).toMatchObject({ step: "idle", tx: null, voucher: null });
    expect(back.s().msg).toMatch(/refused the claim in block 61/);
    expect(verifyOn(back.m.html())).toBe(true);
  });
});

describe("the tenth review of G-D4 (2026-11-25), on the pages as mounted", () => {
  const NO_REQUEST = "Unlock: my wallet shows no request";
  const ERRED = "Your wallet gave an error, so we cannot tell if it sent. Check the activity in your wallet: if this send is there, wait until it is done.";
  /** The wallet on another network (a 1301 page moved it), and its switch to Ethereum: refused, held open, or approved. */
  const onNetwork = (sw: "refuse" | "hold") => {
    const base = w.request.bind(w);
    const ctl = { chain: "0x1", approve: () => {} };
    w.request = async (r: { method: string; params?: unknown[] }) => {
      if (r.method === "eth_chainId") return (w.asked.push(r.method), ctl.chain);
      if (r.method === "wallet_switchEthereumChain") {
        w.asked.push(r.method);
        if (sw === "refuse") throw Object.assign(new Error("User rejected the request."), { code: 4001 });
        return new Promise<null>((ok) => (ctl.approve = () => ((ctl.chain = "0x1"), ok(null))));
      }
      return base(r);
    };
    return ctl;
  };
  async function tipPage() {
    const P = await load();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(page, "0.01");
    await elapse();
    return { P, page };
  }

  it("money-network: a wallet error after the Tip was asked (insufficient funds, a gas estimate, a code-less 'rejected'): the page says it cannot tell, with the wallet's own words, never 'Nothing was sent' or 'You declined it'; the unlock's words count down to it and say 'you can unlock it' only beside the button", async () => {
    const errors: [unknown, string][] = [
      [{ code: -32000, message: "insufficient funds for gas * price + value" }, "Your wallet said: insufficient funds for gas * price + value"],
      [{ code: -32603, message: "gas required exceeds allowance (0)" }, "Your wallet said: gas required exceeds allowance (0)"],
      [{ code: -32603, message: "User rejected the request." }, "Your wallet said it was rejected, but gave no rejection code, so we cannot be sure"],
    ];
    for (const [error, words] of errors) {
      kept.clear();
      w.sends = 0;
      w.onSend = async () => {
        throw error;
      };
      const { P, page } = await tipPage();
      press(page, "Tip");
      await elapse();
      const name = JSON.stringify(error);
      expect(w.sends, name).toBe(1);
      let html = page.html();
      expect(html, name).toContain(`${ERRED} If your wallet shows nothing, an unlock appears here in 60 s.`);
      expect(html, name).toContain(words);
      expect(html, name).not.toMatch(/[Nn]othing was sent|You declined it|you can unlock it/);
      expect(html, name).not.toContain(NO_REQUEST);
      expect(offered(html, "Tip"), name).toBe(false);
      expect(keptFor(A), name).toHaveLength(1);
      await elapse(30_000);
      html = page.html();
      expect(html, name).toContain("an unlock appears here in 30 s.");
      await elapse(31_000);
      html = page.html();
      expect(offered(html, NO_REQUEST), name).toBe(true);
      expect(html, name).toContain(`${ERRED} If your wallet shows nothing, you can unlock it.`);
      expect(html, name).toContain(words);
      (elements(page.tree()).find((e) => e.type === P.LostLine)!.props as { unlock: () => void }).unlock();
      await elapse(1000); // the unlock press settles (SETTLE_MS) first
      expect(offered(page.html(), "Tip"), name).toBe(true);
      page.unmount();
    }
  });

  it("human-step h2: the unlock's minute is counted from stored facts, so a reload never restarts it: a page reloaded 50 s after the asking page went away offers the unlock 10 s later", async () => {
    w.onSend = () => new Promise<Hex>(() => {});
    let { P, page } = await tipPage();
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    page.unmount();
    // the asking page reloads (its pagehide ends its heartbeat): the new page says the wallet may still show it, the unlock in 60 s
    P = await reload();
    page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    expect(page.html()).toContain("Approve or reject it there. If your wallet shows nothing, an unlock appears here in 60 s.");
    await elapse(50_000);
    page.unmount();
    P = await reload();
    page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    let html = page.html();
    expect(html).not.toContain(NO_REQUEST);
    expect(html).toContain("an unlock appears here in 10 s.");
    await elapse(11_000);
    html = page.html();
    expect(offered(html, NO_REQUEST)).toBe(true);
    expect(html).toContain("If your wallet shows nothing, you can unlock it.");
  });

  it("an error before eth_sendTransaction was asked (the wallet on 1301 refuses the switch to Ethereum): nothing is held, Tip is back, and the page's own words say nothing was sent", async () => {
    const net = onNetwork("refuse");
    const { page } = await tipPage();
    // the draw page's wallet, moved to Unichain Sepolia by a 1301 page of the same site
    net.chain = "0x515";
    press(page, "Tip");
    await elapse();
    expect(w.asked).toContain("wallet_switchEthereumChain");
    expect(w.sends).toBe(0);
    expect(keptFor(A)).toEqual([]);
    const html = page.html();
    expect(html).toContain("Switch your wallet to Ethereum (chain 1) and try again: nothing was sent.");
    expect(html).not.toContain("we cannot tell if it sent");
    expect(offered(html, "Tip")).toBe(true);
    expect(offered(html, ENTER)).toBe(true);
  });

  it("the same for the badge panel on the draw page: the switch refused before the claim was sent holds nothing, and Claim is back with the page's words", async () => {
    c.humans.clear();
    const net = onNetwork("refuse");
    const P = await load();
    const m = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {} });
    await elapse();
    net.chain = "0x515";
    const act = () => (m.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    await act().begin();
    await elapse();
    await act().claim();
    await elapse();
    expect(w.sends).toBe(0);
    expect(keptFor(A)).toEqual([]);
    const html = m.html();
    expect(html).toContain("Switch your wallet to Ethereum (chain 1) and try again: nothing was sent.");
    expect(html).not.toContain("we cannot tell if it sent");
    expect(offered(html, "Claim my badge")).toBe(true);
  });

  it("words-tests nit (eleventh review): the Tip while the wallet is asked to SWITCH to Ethereum: the page says so, offers no 'no request' unlock after 90 s, and its Cancel drops the Tip: a late switch then sends nothing", async () => {
    const net = onNetwork("hold");
    const { P, page } = await tipPage();
    net.chain = "0x515";
    press(page, "Tip");
    await elapse(90_000);
    expect(w.asked).toContain("wallet_switchEthereumChain");
    let html = page.html();
    expect(html).toContain(P.SWITCH_WORDS);
    expect(html).not.toContain("Your wallet was asked to confirm this send");
    expect(offered(html, NO_REQUEST)).toBe(false);
    expect(offered(html, "Cancel")).toBe(true);
    expect(offered(html, "Tip")).toBe(false);
    (elements(page.tree()).find((e) => e.type === P.LostLine)!.props as { cancel: () => void }).cancel();
    await elapse();
    expect(offered(page.html(), "Tip")).toBe(true);
    net.approve();
    await elapse(5000);
    expect(w.sends).toBe(0);
    expect(keptFor(A)).toEqual([]);
    html = page.html();
    expect(offered(html, "Tip")).toBe(true);
    expect(html).not.toContain(P.SWITCH_WORDS);
  });

  it("a Tip whose switch prompt stayed open more than a day while its page was frozen, pruned by another tab meanwhile: approved at last, it sends nothing, and the page never says it was unlocked", async () => {
    const net = onNetwork("hold");
    const { P, page } = await tipPage();
    net.chain = "0x515";
    press(page, "Tip");
    await elapse();
    expect(w.asked).toContain("wallet_switchEthereumChain");
    // the page goes into the back/forward cache: its heartbeat stops; a day later another tab prunes the send that never asked the wallet
    P.SENDS.leave(true);
    vi.setSystemTime(Date.now() + 86_400_000 + 60_000);
    const T2 = await load({ alive: true });
    T2.SENDS.fresh();
    net.approve();
    await elapse();
    expect(w.sends).toBe(0);
    const html = page.html();
    expect(html).toContain(P.STOPPED_BEFORE_SEND);
    expect(html).not.toContain(P.UNLOCKED_BEFORE_SEND);
  });

  it("the switch approved after 90 s: askedAt and the 60 s unlock start at the eth_sendTransaction ask, never at the press", async () => {
    const net = onNetwork("hold");
    w.onSend = () => new Promise<Hex>(() => {});
    const { P, page } = await tipPage();
    net.chain = "0x515";
    press(page, "Tip");
    await elapse(90_000);
    const at = Date.now();
    net.approve();
    await elapse();
    expect(w.sends).toBe(1);
    expect(keptFor(A)[0]?.askedAt).toBe(at);
    let html = page.html();
    expect(html).toContain("Your wallet was asked to confirm this send (Tip)");
    expect(html).not.toContain(P.SWITCH_WORDS);
    await elapse(30_000);
    expect(offered(page.html(), NO_REQUEST)).toBe(false);
    await elapse(31_000);
    html = page.html();
    expect(offered(html, NO_REQUEST)).toBe(true);
  });
});

describe("the twelfth review of G-D4 (2026-11-25), on the pages as mounted: one last gate before every send", () => {
  const NO_REQUEST = "Unlock: my wallet shows no request";
  const AFTER = "but this page could not save it. Keep this tab open until it is seen on the chain; do not reload or clear site data.";
  const BEFORE = "This page cannot save what it sends here";
  /** The wallet's network and its switch to Ethereum, held open until approved. */
  const onNetwork = () => {
    const base = w.request.bind(w);
    const ctl = { chain: "0x1", approve: () => {} };
    w.request = async (r: { method: string; params?: unknown[] }) => {
      if (r.method === "eth_chainId") return (w.asked.push(r.method), ctl.chain);
      if (r.method === "wallet_switchEthereumChain") {
        w.asked.push(r.method);
        return new Promise<null>((ok) => (ctl.approve = () => ((ctl.chain = "0x1"), ok(null))));
      }
      return base(r);
    };
    return ctl;
  };
  /** A localStorage that tells every tab, and can be made to throw on every write (site data full). */
  const fillable = () => {
    const ctl = { full: false };
    const told = (k: string) =>
      queueMicrotask(() => {
        for (const f of [...tabs]) f({ key: k });
      });
    vi.stubGlobal("localStorage", {
      get length() {
        return kept.size;
      },
      key: (i: number) => [...kept.keys()][i] ?? null,
      getItem: (k: string) => kept.get(k) ?? null,
      setItem: (k: string, x: string) => {
        if (ctl.full) throw new Error("QuotaExceededError");
        kept.set(k, x);
        told(k);
      },
      removeItem: (k: string) => {
        kept.delete(k);
        told(k);
      },
    });
    return ctl;
  };
  async function tipPage(o: { alive?: boolean } = {}) {
    const P = await load(o);
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(page, "0.01");
    await elapse();
    return { P, page };
  }
  const lostLine = (P: Awaited<ReturnType<typeof load>>, page: Mounted) => elements(page.tree()).find((e) => e.type === P.LostLine)!.props as { unlock: () => void; cancel: () => void };
  const count = (html: string, words: string) => html.split(words).length - 1;

  it("money-network must-fix: tip X unlocked on 'no request', then its late hash comes during tip Y's switch prompt: Y is never sent, the page says a send is held, and X is shown with its hash", async () => {
    let late: (h: Hex) => void = () => {};
    w.onSend = () => new Promise<Hex>((ok) => (late = ok));
    const net = onNetwork();
    const { P, page } = await tipPage();
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    await elapse(61_000);
    expect(offered(page.html(), NO_REQUEST)).toBe(true);
    lostLine(P, page).unlock();
    await elapse(1000); // the unlock press settles (SETTLE_MS) first
    expect(offered(page.html(), "Tip")).toBe(true);
    // tip Y: the wallet is on another network now, so its switch prompt opens
    net.chain = "0x515";
    press(page, "Tip");
    await elapse();
    expect(page.html()).toContain(P.SWITCH_WORDS);
    // tip X's hidden popup is confirmed meanwhile: its hash comes
    late(HASH);
    await elapse();
    net.approve();
    await elapse();
    expect(w.sends).toBe(1);
    const html = page.html();
    expect(html).toContain(P.HELD_WORDS);
    expect(html).toContain(HASH);
    expect(offered(html, "Tip")).toBe(false);
    expect(keptFor(A).map((e) => e.hash)).toEqual([HASH]);
  });

  it("money-network: the storage fills during the switch prompt (heartbeats fail): approved, the Tip is not sent, its entry is dropped, and the page says it cannot save", async () => {
    const st = fillable();
    const net = onNetwork();
    const { P, page } = await tipPage();
    net.chain = "0x515";
    press(page, "Tip");
    await elapse();
    expect(page.html()).toContain(P.SWITCH_WORDS);
    st.full = true;
    await elapse(10_000);
    net.approve();
    await elapse();
    expect(w.sends).toBe(0);
    const html = page.html();
    expect(count(html, P.notSavedWords("full"))).toBe(1);
    expect(offered(html, "Tip")).toBe(false);
    expect(P.SENDS.list(1, A, "jar").every((e) => e.status !== "pending")).toBe(true);
  });

  it("words-tests: the storage fills after the wallet gave the hash: the page says the wallet sent it, with the hash and its Etherscan link, to keep the tab open, never 'reload' or 'will not ask your wallet'; it keeps watching from memory and says when it lands", async () => {
    const st = fillable();
    w.onSend = async () => {
      st.full = true;
      return HASH;
    };
    const { P, page } = await tipPage();
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    let html = page.html();
    expect(html).toContain(`sent this tip (hash <code>${HASH}</code>`);
    expect(html).toContain(`https://etherscan.io/tx/${HASH}`);
    expect(html).toContain(AFTER);
    expect(html).not.toMatch(/reload\.|Allow site data|will not ask your wallet/);
    expect(count(html, AFTER)).toBe(1);
    expect(offered(html, "Tip")).toBe(false);
    expect(P.notSavedAfterWords(HASH, "tip", A.toLowerCase())).toBe(`The wallet ${A.toLowerCase()} sent this tip (hash ${HASH}), ${AFTER}`);
    // the watch goes on from this page's memory
    c.receipts.set(HASH, { status: "success", blockNumber: 91n });
    await elapse(4000);
    html = page.html();
    expect(html).toContain("done in block 91");
    expect(html).not.toContain(AFTER);
  });

  it("human-step: a wallet already on Ethereum whose jar read hangs before the ask: the page says it is getting the wallet ready (never 'asked to confirm'), offers Cancel after 10 s, and a read that answers after the Cancel sends nothing", async () => {
    const { P, page } = await tipPage();
    const base = w.request.bind(w);
    const hung: (() => void)[] = [];
    let hang = true;
    w.request = async (r: { method: string; params?: unknown[] }) => {
      if (r.method === "eth_call" && hang) await new Promise<void>((ok) => hung.push(ok));
      return base(r);
    };
    press(page, "Tip");
    await elapse();
    let html = page.html();
    expect(html).toContain(P.READY_WORDS);
    // the line itself, not only the busy button (thirteenth review: the button says it too)
    expect(html).toContain(`<p role="status">${P.READY_WORDS}</p>`);
    expect(html).not.toMatch(/asked to confirm/);
    expect(offered(html, "Cancel")).toBe(false);
    expect(html).not.toContain(NO_REQUEST);
    await elapse(5000);
    expect(offered(page.html(), "Cancel")).toBe(false);
    await elapse(5000);
    html = page.html();
    expect(offered(html, "Cancel")).toBe(true);
    expect(html).not.toContain(NO_REQUEST);
    lostLine(P, page).cancel();
    await elapse();
    expect(offered(page.html(), "Tip")).toBe(true);
    hang = false;
    for (const ok of hung.splice(0)) ok();
    await elapse(5000);
    expect(w.sends).toBe(0);
    expect(keptFor(A)).toEqual([]);
    expect(offered(page.html(), "Tip")).toBe(true);
  });

  it("human-step: a wallet on another network whose first network read hangs: Cancel after 10 s, and the read that answers later asks the wallet nothing, not even to switch", async () => {
    const net = onNetwork();
    const { P, page } = await tipPage();
    net.chain = "0x515";
    const inner = w.request;
    const hung: (() => void)[] = [];
    let hang = true;
    w.request = async (r: { method: string; params?: unknown[] }) => {
      if (r.method === "eth_chainId" && hang) await new Promise<void>((ok) => hung.push(ok));
      return inner(r);
    };
    press(page, "Tip");
    await elapse(10_000);
    expect(page.html()).toContain(P.READY_WORDS);
    lostLine(P, page).cancel();
    await elapse();
    hang = false;
    for (const ok of hung.splice(0)) ok();
    await elapse(5000);
    expect(w.asked).not.toContain("wallet_switchEthereumChain");
    expect(w.sends).toBe(0);
    expect(offered(page.html(), "Tip")).toBe(true);
  });

  it("human-step: the badge claim whose wallet read hangs before the ask (a wallet on another network): 'Getting your wallet ready…', Cancel after 10 s, and the late answer asks nothing, not even to switch", async () => {
    c.humans.clear();
    const net = onNetwork();
    net.chain = "0x515";
    const base = w.request;
    const hung: (() => void)[] = [];
    let hang = true;
    w.request = async (r: { method: string; params?: unknown[] }) => {
      if (r.method === "eth_chainId" && hang) await new Promise<void>((ok) => hung.push(ok));
      return base(r);
    };
    const P = await load();
    const m = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {} });
    await elapse();
    const act = () => (m.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    await act().begin();
    await elapse();
    void act().claim();
    await elapse();
    let html = m.html();
    expect(html).toContain(P.READY_WORDS);
    expect(html).not.toMatch(/asked to confirm|being read on the chain/);
    expect(offered(html, "Cancel")).toBe(false);
    await elapse(10_000);
    html = m.html();
    expect(offered(html, "Cancel")).toBe(true);
    act().cancelSwitch();
    await elapse();
    expect(offered(m.html(), "Claim my badge")).toBe(true);
    hang = false;
    for (const ok of hung.splice(0)) ok();
    await elapse(5000);
    expect(w.sends).toBe(0);
    expect(w.asked).not.toContain("wallet_switchEthereumChain");
    expect(keptFor(A)).toEqual([]);
  });

  it("words-tests nit: the badge claim's hash could not be saved on the draw page: the page says so once, with the hash (thirteenth review: page-wide, the panel inside it leaves them to the page), and says no NOT_SAVED beside it", async () => {
    c.humans.clear();
    const st = fillable();
    w.onSend = async () => {
      st.full = true;
      return CLAIM_HASH;
    };
    const P = await load();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    // the page's own panel, mounted as the page mounts it (inPage): its state and effects run here
    const m = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {}, inPage: true });
    await elapse();
    const act = () => (m.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    await act().begin();
    await elapse();
    void act().claim();
    await elapse();
    expect(w.sends).toBe(1);
    const panel = m.html();
    expect(count(panel, AFTER)).toBe(0);
    expect(panel).not.toContain(BEFORE);
    // the page around it says the claim's words once, and no NOT_SAVED of its own beside them
    const html = page.html();
    expect(html).toContain("data-world-verify");
    expect(html).toContain(`sent this badge claim (hash <code>${CLAIM_HASH}</code>`);
    expect(html).not.toContain(BEFORE);
    expect(count(html, AFTER)).toBe(1);
  });

  it("human-step nit: another tab sees the switch prompt as a switch prompt (the mirrored fact), never 'being read on the chain' or 'waiting for your wallet to confirm'", async () => {
    const net = onNetwork();
    const t1 = await tipPage();
    // the second tab, open on the same wallet before the first tab's Tip
    const t2 = await tipPage({ alive: true });
    net.chain = "0x515";
    press(t1.page, "Tip");
    await elapse();
    expect(t1.page.html()).toContain(t1.P.SWITCH_WORDS);
    let html = t2.page.html();
    expect(html).toContain(t2.P.SWITCH_THERE_WORDS);
    expect(html).not.toContain(t2.P.OTHER_TAB_WORDS);
    expect(offered(html, "Cancel")).toBe(false);
    // the switch approved: the wallet is asked to send, and the other tab says another tab waits for its confirm
    w.onSend = () => new Promise<Hex>(() => {});
    net.approve();
    await elapse();
    html = t2.page.html();
    expect(html).toContain(t2.P.OTHER_TAB_WORDS);
    expect(html).not.toContain(t2.P.SWITCH_THERE_WORDS);
  });

  it("human-step nit: the badge panel in another tab says the same while the first tab's claim waits on the switch", async () => {
    c.humans.clear();
    const net = onNetwork();
    net.chain = "0x515";
    const P1 = await load();
    const m1 = mount(P1.WorldVerify, { rec: REC, account: A, connect: () => {} });
    await elapse();
    const act1 = () => (m1.tree() as { props: { act: ReturnType<typeof P1.panelActions> } }).props.act;
    await act1().begin();
    await elapse();
    void act1().claim();
    await elapse();
    expect(m1.html()).toContain(P1.SWITCH_WORDS);
    const P2 = await load({ alive: true });
    const m2 = mount(P2.WorldVerify, { rec: REC, account: A, connect: () => {} });
    await elapse();
    const html = m2.html();
    expect(html).toContain(P2.SWITCH_THERE_WORDS);
    expect(html).not.toMatch(/being read on the chain/);
  });

  it("words-tests nit: on a storage that cannot hold the ledger, the draw page says NOT_SAVED once for an uncounted wallet (not again in its badge panel), and Verify is not offered beside it", async () => {
    c.humans.clear();
    vi.stubGlobal("localStorage", {
      getItem: () => {
        throw new Error("SecurityError");
      },
      setItem: () => {
        throw new Error("QuotaExceededError");
      },
    });
    const P = await load();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    const html = page.html();
    expect(html).toContain("data-world-verify");
    expect(count(html, BEFORE)).toBe(1);
    expect(offered(html, "Verify with World ID")).toBe(false);
  });
});

describe("the thirteenth review of G-D4 (2026-11-25), on the pages as mounted: facts only in memory are said page-wide, the words before the ask, the gate's unreadable record", () => {
  const AFTER = "but this page could not save it. Keep this tab open until it is seen on the chain; do not reload or clear site data.";
  const BEFORE = "This page cannot save what it sends here";
  const CONFIRM = "Confirm in your wallet";
  const onNetwork = () => {
    const base = w.request.bind(w);
    const ctl = { chain: "0x1", approve: () => {} };
    w.request = async (r: { method: string; params?: unknown[] }) => {
      if (r.method === "eth_chainId") return (w.asked.push(r.method), ctl.chain);
      if (r.method === "wallet_switchEthereumChain") {
        w.asked.push(r.method);
        return new Promise<null>((ok) => (ctl.approve = () => ((ctl.chain = "0x1"), ok(null))));
      }
      return base(r);
    };
    return ctl;
  };
  const fillable = () => {
    const ctl = { full: false };
    const told = (k: string) =>
      queueMicrotask(() => {
        for (const f of [...tabs]) f({ key: k });
      });
    vi.stubGlobal("localStorage", {
      get length() {
        return kept.size;
      },
      key: (i: number) => [...kept.keys()][i] ?? null,
      getItem: (k: string) => kept.get(k) ?? null,
      setItem: (k: string, x: string) => {
        if (ctl.full) throw new Error("QuotaExceededError");
        kept.set(k, x);
        told(k);
      },
      removeItem: (k: string) => {
        kept.delete(k);
        told(k);
      },
    });
    return ctl;
  };
  /** The wallet's jar reads (eth_call) held until let go. */
  const hangReads = () => {
    const base = w.request.bind(w);
    const ctl = { hang: true, held: [] as (() => void)[], go: () => {} };
    ctl.go = () => {
      ctl.hang = false;
      for (const ok of ctl.held.splice(0)) ok();
    };
    w.request = async (r: { method: string; params?: unknown[] }) => {
      if (r.method === "eth_call" && ctl.hang) await new Promise<void>((ok) => ctl.held.push(ok));
      return base(r);
    };
    return ctl;
  };
  async function tipPage(o: { alive?: boolean } = {}) {
    const P = await load(o);
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(page, "0.01");
    await elapse();
    return { P, page };
  }
  /** words as the server renderer writes them (an apostrophe escaped) */
  const esc = (t: string) => t.replace(/'/g, "&#x27;");
  const count = (html: string, words: string) => html.split(esc(words)).length - 1;
  const buttonSays = (html: string, label: string) => new RegExp(`<button[^>]*>${label}</button>`).test(html);

  it("human-step (wallet switch after an unsaved claim hash): the claim's facts only in this page's memory are still said, with its hash, its wallet and keep-this-tab-open, after the wallet changes; never 'Allow site data and reload'", async () => {
    c.humans.clear();
    const st = fillable();
    w.onSend = async () => {
      st.full = true;
      return CLAIM_HASH;
    };
    const P = await load();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    const m = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {}, inPage: true });
    await elapse();
    const act = () => (m.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    await act().begin();
    await elapse();
    void act().claim();
    await elapse();
    expect(w.sends).toBe(1);
    w.to(B);
    await elapse();
    const html = page.html();
    expect(html).toContain(`sent this badge claim (hash <code>${CLAIM_HASH}</code>`);
    expect(html).toContain(A.toLowerCase());
    expect(count(html, AFTER)).toBe(1);
    expect(html).not.toContain(BEFORE);
    expect(html).not.toMatch(/Allow site data|reload\.|cannot save what it sends here/);
  });

  it("human-step (wallet switch after an unsaved tip hash): the Tip's hash in memory only is said page-wide after the wallet changes, never 'reload'", async () => {
    const st = fillable();
    w.onSend = async () => {
      st.full = true;
      return HASH;
    };
    const { page } = await tipPage();
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    w.to(B);
    await elapse();
    const html = page.html();
    expect(html).toContain(`sent this tip (hash <code>${HASH}</code>`);
    expect(html).toContain(A.toLowerCase());
    expect(count(html, AFTER)).toBe(1);
    expect(html).not.toContain(BEFORE);
  });

  it("words-tests (hung jar read button label): while the wallet's jar read hangs before the ask, the Enter button says 'Getting your wallet ready…', never 'Confirm in your wallet…'; once asked to send, it does", async () => {
    const reads = hangReads();
    w.onSend = () => new Promise<Hex>(() => {});
    const { P, page } = await tipPage();
    press(page, "Tip");
    await elapse();
    let html = page.html();
    expect(html).toContain(P.READY_WORDS);
    expect(html).not.toContain(CONFIRM);
    expect(buttonSays(html, P.READY_WORDS)).toBe(true);
    reads.go();
    await elapse();
    expect(w.sends).toBe(1);
    html = page.html();
    expect(buttonSays(html, `${CONFIRM}…`)).toBe(true);
  });

  it("words-tests (second tab during READY): another tab's Tip not asked yet and not switching is said as getting the wallet ready there, never 'waiting for your wallet to confirm'", async () => {
    hangReads();
    const t1 = await tipPage();
    const t2 = await tipPage({ alive: true });
    press(t1.page, "Tip");
    await elapse();
    expect(t1.page.html()).toContain(t1.P.READY_WORDS);
    const html = t2.page.html();
    expect(html).toContain(t2.P.READY_THERE_WORDS);
    expect(html).not.toContain(t2.P.OTHER_TAB_WORDS);
    expect(html).not.toContain(CONFIRM);
  });

  it("words-tests (gate junk check): a record this page cannot read appears during the switch prompt: approved, the Tip is not sent, and the page says the unreadable record with its Forget, never that a send of this wallet is pending", async () => {
    const net = onNetwork();
    const { P, page } = await tipPage();
    net.chain = "0x515";
    press(page, "Tip");
    await elapse();
    expect(page.html()).toContain(P.SWITCH_WORDS);
    // written by another build or spoiled, its event never came here
    kept.set("hook.sends.zz", "{garbled");
    net.approve();
    await elapse();
    expect(w.sends).toBe(0);
    const html = page.html();
    expect(count(html, P.UNREAD_WORDS)).toBe(1);
    expect(offered(html, P.FORGET_UNLOCK)).toBe(true);
    expect(html).not.toContain(P.HELD_WORDS);
    expect(html).not.toContain(P.STOPPED_BEFORE_SEND);
  });

  it("words-tests (gate junk check, the badge claim): a record this page cannot read appears during the claim's switch prompt: the claim is not sent, and the panel says the record once, with its Forget, never HELD_WORDS", async () => {
    c.humans.clear();
    const net = onNetwork();
    net.chain = "0x515";
    const P = await load();
    const m = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {} });
    await elapse();
    const act = () => (m.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    await act().begin();
    await elapse();
    void act().claim();
    await elapse();
    expect(m.html()).toContain(P.SWITCH_WORDS);
    kept.set("hook.sends.zz", "{garbled");
    net.approve();
    await elapse();
    expect(w.sends).toBe(0);
    const html = m.html();
    expect(count(html, P.UNREAD_WORDS)).toBe(1);
    expect(offered(html, P.FORGET_UNLOCK)).toBe(true);
    expect(html).not.toContain(P.HELD_WORDS);
  });

  it("words-tests (hung read, the badge claim's button): while the claim's wallet is got ready, its button says 'Getting your wallet ready…', never 'Waiting for your wallet'", async () => {
    c.humans.clear();
    const base = w.request.bind(w);
    w.request = async (r: { method: string; params?: unknown[] }) => {
      if (r.method === "eth_chainId") await new Promise<void>(() => {});
      return base(r);
    };
    const P = await load();
    const m = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {} });
    await elapse();
    const act = () => (m.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    await act().begin();
    await elapse();
    void act().claim();
    await elapse();
    const html = m.html();
    expect(buttonSays(html, P.READY_WORDS)).toBe(true);
    expect(html).not.toMatch(/Waiting for your wallet|Confirm in your wallet/);
  });

  it("human-step (wallet switch after an unsaved claim hash, the panel on its own page): a panel for another wallet still says the first wallet's claim facts only in memory, and never 'reload' beside them, its own refusal included", async () => {
    c.humans.clear();
    const st = fillable();
    w.onSend = async () => {
      st.full = true;
      return CLAIM_HASH;
    };
    const P = await load();
    const m = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {} });
    await elapse();
    const act = () => (m.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    await act().begin();
    await elapse();
    void act().claim();
    await elapse();
    expect(w.sends).toBe(1);
    m.unmount();
    const mb = mount(P.WorldVerify, { rec: REC, account: B, connect: () => {} });
    await elapse();
    const actB = () => (mb.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    await actB().begin();
    await elapse();
    await actB().claim();
    await elapse();
    const html = mb.html();
    expect(html).toContain(`sent this badge claim (hash <code>${CLAIM_HASH}</code>`);
    expect(html).toContain(A.toLowerCase());
    // twenty-first review: its own refusal is said (a refused press is never silent), with no reload advice
    expect(html).toContain(P.notSavedWords("full", true, true));
    expect(html).not.toMatch(/and reload|Reload and try again/);
  });

  it("words-tests: a Tip refused for storage while a claim is in the wallet, then the claim's hash cannot be saved: the page says the claim's facts, and never 'reload' beside them", async () => {
    c.humans.clear();
    const st = fillable();
    let give: (h: Hex) => void = () => {};
    w.onSend = () => new Promise<Hex>((ok) => (give = ok));
    const { P, page } = await tipPage();
    const m = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {}, inPage: true });
    await elapse();
    const act = () => (m.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    await act().begin();
    await elapse();
    void act().claim();
    await elapse();
    expect(w.sends).toBe(1);
    st.full = true;
    press(page, "Tip");
    await elapse();
    expect(page.html()).toContain(BEFORE);
    give(CLAIM_HASH);
    await elapse();
    const html = page.html();
    expect(html).toContain(`sent this badge claim (hash <code>${CLAIM_HASH}</code>`);
    // twenty-first review: the Tip's refusal is still said (a refused press is never silent), now with no reload advice
    expect(html).toContain(P.notSavedWords("full", false, true));
    expect(html).not.toMatch(/and reload|Reload and try again/);
  });

  it("human-step nit (Cancel scoped to its own claim): a claim cancelled while its voucher read hung, whose read then fails, never writes its words over the newer claim in the wallet", async () => {
    c.humans.clear();
    const P = await load();
    const m = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {} });
    await elapse();
    const act = () => (m.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    await act().begin();
    await elapse();
    let fail: (e: Error) => void = () => {};
    let first = true;
    c.onBlock = () => {
      if (!first) return;
      first = false;
      return new Promise<void>((_, no) => (fail = no));
    };
    void act().claim();
    await elapse(10_000);
    expect(offered(m.html(), "Cancel")).toBe(true);
    act().cancelSwitch();
    await elapse();
    w.onSend = () => new Promise<Hex>(() => {});
    void act().claim();
    await elapse();
    expect(w.sends).toBe(1);
    expect(m.html()).toContain(esc(P.IN_WALLET_WORDS));
    fail(new Error("node down"));
    await elapse();
    const html = m.html();
    expect(html).toContain(esc(P.IN_WALLET_WORDS));
    expect(html).not.toMatch(/could not be read just now/);
  });

  it("human-step nit: inside the draw page, on a storage that cannot hold the ledger, the panel says why Verify is not offered", async () => {
    c.humans.clear();
    vi.stubGlobal("localStorage", {
      getItem: () => {
        throw new Error("SecurityError");
      },
      setItem: () => {
        throw new Error("QuotaExceededError");
      },
    });
    const P = await load();
    const m = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {}, inPage: true });
    await elapse();
    const html = m.html();
    expect(offered(html, "Verify with World ID")).toBe(false);
    expect(html).toContain(P.VERIFY_HELD_WORDS);
    expect(html).not.toContain(BEFORE);
  });

  it("human-step nit: inside the draw page, a claim refused for storage is said in claim words, never 'real ETH'", async () => {
    c.humans.clear();
    const st = fillable();
    const P = await load();
    const m = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {}, inPage: true });
    await elapse();
    const act = () => (m.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    await act().begin();
    await elapse();
    st.full = true;
    await act().claim();
    await elapse();
    expect(w.sends).toBe(0);
    const html = m.html();
    // twenty-second review: by its cause and remedy, like every other refusal (never the bare 'cannot be saved' line)
    expect(html).toContain(P.notSavedWords("full", true));
    expect(html).not.toMatch(/real ETH/);
  });
});

describe("the fourteenth review of G-D4 (2026-11-25), on the pages as mounted: every lock is said, a copy only read is forgettable, a stopped watch offers Check again, the account pinned at the send", () => {
  const onNetwork = () => {
    const base = w.request.bind(w);
    const ctl = { chain: "0x1", approve: () => {} };
    w.request = async (r: { method: string; params?: unknown[] }) => {
      if (r.method === "eth_chainId") return (w.asked.push(r.method), ctl.chain);
      if (r.method === "wallet_switchEthereumChain") {
        w.asked.push(r.method);
        return new Promise<null>((ok) => (ctl.approve = () => ((ctl.chain = "0x1"), ok(null))));
      }
      return base(r);
    };
    return ctl;
  };
  const fillable = () => {
    const ctl = { full: false };
    const told = (k: string) =>
      queueMicrotask(() => {
        for (const f of [...tabs]) f({ key: k });
      });
    vi.stubGlobal("localStorage", {
      get length() {
        return kept.size;
      },
      key: (i: number) => [...kept.keys()][i] ?? null,
      getItem: (k: string) => kept.get(k) ?? null,
      setItem: (k: string, x: string) => {
        if (ctl.full) throw new Error("QuotaExceededError");
        kept.set(k, x);
        told(k);
      },
      removeItem: (k: string) => {
        kept.delete(k);
        told(k);
      },
    });
    return ctl;
  };
  async function tipPage(o: { alive?: boolean } = {}) {
    const P = await load(o);
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(page, "0.01");
    await elapse();
    return { P, page };
  }
  const esc = (t: string) => t.replace(/'/g, "&#x27;");
  const count = (html: string, words: string) => html.split(esc(words)).length - 1;
  const buttonSays = (html: string, label: string) => new RegExp(`<button[^>]*>${label}</button>`).test(html);
  /** localStorage.setItem as another tab's write: every page life hears it */
  const write = (k: string, x: string) => localStorage.setItem(k, x);
  const keyOfHash = (hash: string) => [...kept.keys()].find((k) => k.startsWith(SENDS_PREFIX) && entryOf(kept.get(k)!)?.hash === hash)!;
  const TIP_CALL = { name: "tip", to: REC.tipJar!.address, data: "0x", value: 0n, suffix: null, words: "" };

  it("money-network/words-tests (spoiled key of a mirrored hashed send → hash still shown, same wallet still locked, Forget does not free it; its receipt read twice frees it): tab 2, connected as another wallet, only read tab 1's pending Tip", async () => {
    const t1 = await tipPage();
    press(t1.page, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    const t2 = await tipPage({ alive: true });
    w.to(B);
    await elapse();
    const key = keyOfHash(HASH);
    const a = A.toLowerCase();
    write(key, "{spoiled");
    await elapse();
    let html = t2.page.html();
    // the hash tab 2 knew is never thrown away: said page-wide, with its Etherscan link and its own Check again; no unreadable record
    expect(html).not.toContain(esc(t2.P.UNREAD_WORDS));
    expect(html).toContain(`The wallet <code>${a}</code> sent this tip (hash <code>${HASH}</code>`);
    expect(html).toContain(`/tx/${HASH}`);
    expect(offered(html, "Check again")).toBe(true);
    // it locks only A's sends: B's Tip is offered
    expect(offered(html, "Tip")).toBe(true);
    expect(t2.P.SENDS.locked(1, A, "jar")).toBe(true);
    // Check again with no receipt yet: not seen, still held
    const lines = () => elements(t2.page.tree()).find((e) => e.type === t2.P.UnsavedLines)!.props as { sends: { id: string }[]; checkAgain: (id: string) => void };
    lines().checkAgain(lines().sends[0]!.id);
    await elapse(4000);
    expect(t2.page.html()).toContain("Not seen on the chain yet.");
    expect(t2.P.SENDS.locked(1, A, "jar")).toBe(true);
    // a Forget of that key (another tab's, or a stale button) removes the key, never tab 2's facts: written back at once, A still locked
    t2.P.SENDS.forget(key, "{spoiled");
    await elapse();
    expect(kept1(A)).toBe(true);
    expect(t2.P.SENDS.locked(1, A, "jar")).toBe(true);
    // spoiled again, then its receipt read twice: it lands, and A is free
    write(key, "{spoiled again");
    await elapse();
    expect(t2.page.html()).toContain(`sent this tip (hash <code>${HASH}</code>`);
    c.receipts.set(HASH, { status: "success", blockNumber: 95n });
    lines().checkAgain(lines().sends[0]!.id);
    await elapse(4000);
    html = t2.page.html();
    expect(html).not.toContain("could not save it");
    expect(t2.P.SENDS.locked(1, A, "jar")).toBe(false);
  });

  it("money-network/human-step/words-tests (hashless unsaved X → Y sees words): wallet A's Tip is open in the wallet when the storage fills; switched to B, the page says that tip waits in A's wallet, unsaved, and not to reload until it is answered, and never the reload advice (fifteenth review)", async () => {
    const st = fillable();
    w.onSend = () => new Promise<Hex>(() => {});
    const { P, page } = await tipPage();
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    st.full = true;
    await elapse(62_000);
    w.to(B);
    await elapse();
    const html = page.html();
    const a = A.toLowerCase();
    expect(html).toContain(`A tip from wallet ${a} is waiting in your wallet, and this page could not save it. Answer it in your wallet (switch back to ${a} to see it here); do not reload until it is answered.`);
    expect(offered(html, "Tip")).toBe(false);
    // a reload would lose the page's hold on the wallet's answer: no reload advice while any unsaved send exists (fifteenth review)
    expect(html).not.toContain("This page cannot save what it sends here");
    expect(P.SENDS.unsavedSends(1).map((e) => e.hash)).toEqual([null]);
  });

  it("words-tests (watch stopped → Check again for that id): A's unsaved Tip hash, the page switched to B: while the watch runs it says keep this tab open; once the watch gave up it offers Check again for THAT send, names it and its wallet, and a receipt found clears it", async () => {
    const st = fillable();
    w.onSend = async () => {
      st.full = true;
      return HASH;
    };
    const { P, page } = await tipPage();
    press(page, "Tip");
    await elapse();
    w.to(B);
    await elapse();
    const a = A.toLowerCase();
    let html = page.html();
    expect(html).toContain(`The wallet <code>${a}</code> sent this tip (hash <code>${HASH}</code>`);
    expect(html).toContain("Keep this tab open until it is seen on the chain");
    expect(offered(html, "Check again")).toBe(false);
    await elapse(125_000);
    html = page.html();
    expect(html).not.toContain("Keep this tab open until it is seen on the chain");
    expect(html).toContain("Press Check again to read it on the chain; do not reload or clear site data until it is seen.");
    expect(html).toContain(`The wallet <code>${a}</code> sent this tip`);
    expect(offered(html, "Check again")).toBe(true);
    c.receipts.set(HASH, { status: "success", blockNumber: 95n });
    const lines = elements(page.tree()).find((e) => e.type === P.UnsavedLines)!.props as { sends: { id: string }[]; checkAgain: (id: string) => void };
    lines.checkAgain(lines.sends[0]!.id);
    await elapse(4000);
    expect(page.html()).not.toContain("could not save it");
  });

  it("words-tests (watch stopped, the badge panel on its own page): its claim's unsaved hash says Press Check again once the claim's watch gave up, never keep this tab open", async () => {
    c.humans.clear();
    const st = fillable();
    w.onSend = async () => {
      st.full = true;
      return CLAIM_HASH;
    };
    const P = await load();
    const m = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {} });
    await elapse();
    const act = () => (m.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    await act().begin();
    await elapse();
    void act().claim();
    await elapse();
    expect(m.html()).toContain("Keep this tab open until it is seen on the chain");
    await elapse(125_000);
    const html = m.html();
    expect(html).not.toContain("Keep this tab open until it is seen on the chain");
    expect(html).toContain("Press Check again to read it on the chain");
    expect(html).toContain("sent this badge claim");
  });

  it("money-network/human-step (account switched during switch prompt → nothing sent): the Tip, the wallet moved to B before the send was asked: nothing sent, the Tip dropped, said with the account and the button", async () => {
    const net = onNetwork();
    const { P, page } = await tipPage();
    net.chain = "0x515";
    press(page, "Tip");
    await elapse();
    expect(page.html()).toContain(P.SWITCH_WORDS);
    // the wallet moved; its event has not reached the page
    w.account = B;
    net.approve();
    await elapse();
    expect(w.sends).toBe(0);
    expect(page.html()).toContain(`Your wallet moved to ${B} before the send was asked, so nothing was sent. Press Tip again.`);
    expect(keptFor(A)).toEqual([]);
    expect(P.SENDS.pending(1, A, "jar")).toEqual([]);
  });

  it("money-network/human-step (account switched during switch prompt → nothing sent): the page heard the move too: nothing sent, and the words stay on the page for B", async () => {
    const net = onNetwork();
    const { page } = await tipPage();
    net.chain = "0x515";
    press(page, "Tip");
    await elapse();
    w.to(B);
    await elapse();
    net.approve();
    await elapse();
    expect(w.sends).toBe(0);
    expect(page.html()).toContain(`Your wallet moved to ${B} before the send was asked, so nothing was sent. Press Tip again.`);
    expect(keptFor(A)).toEqual([]);
  });

  it("human-step (account switched during switch prompt → nothing sent): the badge claim: nothing sent, the claim dropped, said with the account and the button", async () => {
    c.humans.clear();
    const net = onNetwork();
    net.chain = "0x515";
    const P = await load();
    const m = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {} });
    await elapse();
    const act = () => (m.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    await act().begin();
    await elapse();
    void act().claim();
    await elapse();
    expect(m.html()).toContain(P.SWITCH_WORDS);
    w.account = B;
    net.approve();
    await elapse();
    expect(w.sends).toBe(0);
    expect(m.html()).toContain(`Your wallet moved to ${B} before the send was asked, so nothing was sent. Press Claim my badge again.`);
    expect(keptFor(A)).toEqual([]);
  });

  // every lock the page counts for the wallet connected now is said on the page: never a disabled Tip with no words
  const LOCKS: { name: string; set: (P: Awaited<ReturnType<typeof load>>) => void | Promise<void>; words: (P: Awaited<ReturnType<typeof load>>) => string }[] = [
    { name: "an unreadable record", set: () => void kept.set(`${SENDS_PREFIX}zz`, "{garbled"), words: (P) => P.UNREAD_WORDS },
    {
      name: "site data full (a quota refuses every write)",
      set: () =>
        void vi.stubGlobal("localStorage", {
          length: 0,
          key: () => null,
          getItem: () => null,
          setItem: () => {
            throw new Error("QuotaExceededError");
          },
          removeItem: () => {},
        }),
      words: (P) => P.notSavedWords("full"),
    },
    {
      name: "B's own send held in another tab",
      set: (P) => {
        const t = Date.now();
        kept.set(`${SENDS_PREFIX}held-b`, P.textOf({ id: "held-b", kind: "jar", chainId: 1, account: B.toLowerCase(), hash: null, askedAt: t, at: t, call: TIP_CALL as never, live: { other: t + 90_000 } }));
      },
      words: (P) => P.OTHER_TAB_WORDS,
    },
    {
      name: "B's own send not seen yet",
      set: (P) => {
        const t = Date.now();
        kept.set(`${SENDS_PREFIX}seen-b`, P.textOf({ id: "seen-b", kind: "jar", chainId: 1, account: B.toLowerCase(), hash: HASH, askedAt: t, at: t, call: TIP_CALL as never }));
      },
      words: () => "sent earlier and not seen yet",
    },
    {
      // fifteenth review: a read copy with a hash or an ask is kept (it locks only A); one with neither is an unreadable record
      name: "A's send read here (no hash, no ask yet), its key then spoiled",
      set: async (P) => {
        const t = Date.now();
        kept.set(`${SENDS_PREFIX}read-a`, P.textOf({ id: "read-a", kind: "jar", chainId: 1, account: A.toLowerCase(), hash: null, askedAt: null, at: t, call: TIP_CALL as never }));
        P.SENDS.fresh();
        write(`${SENDS_PREFIX}read-a`, "{spoiled");
        await elapse();
      },
      words: (P) => P.UNREAD_WORDS,
    },
  ];
  for (const lock of LOCKS) {
    it(`words-tests (every lock is said): ${lock.name}: wallet B's Tip is not offered, and the page says why`, async () => {
      w.account = B;
      const P = await load();
      await lock.set(P);
      const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
      await elapse();
      type(page, "0.01");
      await elapse();
      const html = page.html();
      expect(offered(html, "Tip")).toBe(false);
      expect(html).toContain(esc(lock.words(P)));
    });
  }

  it("human-step nit: inside the draw page an unreadable record is said once, with one Forget (the badge panel leaves it to the page)", async () => {
    c.humans.clear();
    kept.set(`${SENDS_PREFIX}zz`, "{garbled");
    const { P, page } = await tipPage();
    const html = page.html();
    expect(html).toContain("data-world-verify");
    expect(count(html, P.UNREAD_WORDS)).toBe(1);
    expect(count(html, `>${P.FORGET_UNLOCK}</button>`)).toBe(1);
    // the badge panel as the page mounts it (inPage) leaves the record to the page: no words, no second Forget, and no Verify beside it
    const m = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {}, inPage: true });
    await elapse();
    const inPage = m.html();
    expect(count(inPage, P.UNREAD_WORDS)).toBe(0);
    expect(inPage).not.toContain(P.FORGET_UNLOCK);
    expect(inPage).not.toContain("Verify with World ID");
    // on its own page it says the record, with its Forget
    const own = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {} });
    await elapse();
    expect(count(own.html(), P.UNREAD_WORDS)).toBe(1);
  });

  it("human-step nit: the Claim button never says 'Getting your wallet ready…' for another tab's claim", async () => {
    c.humans.clear();
    w.onSend = async () => CLAIM_HASH;
    const T1 = await load();
    const m1 = mount(T1.WorldVerify, { rec: REC, account: A, connect: () => {} });
    await elapse();
    const act1 = () => (m1.tree() as { props: { act: ReturnType<typeof T1.panelActions> } }).props.act;
    await act1().begin();
    await elapse();
    c.onBlock = () => new Promise<void>(() => {});
    void act1().claim();
    await elapse();
    expect(buttonSays(m1.html(), T1.READY_WORDS)).toBe(true);
    const T2 = await load({ alive: true });
    const m2 = mount(T2.WorldVerify, { rec: REC, account: A, connect: () => {} });
    await elapse();
    const html = m2.html();
    expect(html).toMatch(/being read on the chain before your wallet is asked/);
    expect(buttonSays(html, T2.READY_WORDS)).toBe(false);
  });

  it("words-tests nit: after the draw page's Forget, the gate's UNREAD_WORDS alert is gone with the record", async () => {
    const net = onNetwork();
    const { P, page } = await tipPage();
    net.chain = "0x515";
    press(page, "Tip");
    await elapse();
    kept.set(`${SENDS_PREFIX}zz`, "{garbled");
    net.approve();
    await elapse();
    expect(w.sends).toBe(0);
    expect(count(page.html(), P.UNREAD_WORDS)).toBe(1);
    (elements(page.tree()).find((e) => e.type === P.UnreadLine)!.props as { forget: () => void }).forget();
    await elapse();
    expect(page.html()).not.toContain(esc(P.UNREAD_WORDS));
  });

  it("words-tests nit: READY_THERE_WORDS name the Cancel the other tab offers", async () => {
    const P = await load();
    expect(P.READY_THERE_WORDS).toMatch(/press Cancel there/);
  });
});

describe("the fifteenth review of G-D4 (2026-11-25), on the pages as mounted: the chain read last, no reload advice beside an unsaved send, its words by its state, the account pin's empty answers", () => {
  /** The wallet's network as the test moves it; wallet_switchEthereumChain waits for `approve`. */
  const onNetwork = () => {
    const base = w.request.bind(w);
    const ctl = { chain: "0x1", approve: () => {}, onAccounts: () => {} };
    w.request = async (r: { method: string; params?: unknown[] }) => {
      if (r.method === "eth_chainId") return (w.asked.push(r.method), ctl.chain);
      if (r.method === "eth_accounts") ctl.onAccounts();
      if (r.method === "wallet_switchEthereumChain") {
        w.asked.push(r.method);
        return new Promise<null>((ok) => (ctl.approve = () => ((ctl.chain = "0x1"), ok(null))));
      }
      return base(r);
    };
    return ctl;
  };
  const fillable = () => {
    const ctl = { full: false };
    const told = (k: string) =>
      queueMicrotask(() => {
        for (const f of [...tabs]) f({ key: k });
      });
    vi.stubGlobal("localStorage", {
      get length() {
        return kept.size;
      },
      key: (i: number) => [...kept.keys()][i] ?? null,
      getItem: (k: string) => kept.get(k) ?? null,
      setItem: (k: string, x: string) => {
        if (ctl.full) throw new Error("QuotaExceededError");
        kept.set(k, x);
        told(k);
      },
      removeItem: (k: string) => {
        kept.delete(k);
        told(k);
      },
    });
    return ctl;
  };
  async function tipPage() {
    const P = await load();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(page, "0.01");
    await elapse();
    return { P, page };
  }
  async function claimPanel(o: { inPage?: boolean } = {}) {
    c.humans.clear();
    const P = await load();
    const m = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {}, inPage: o.inPage });
    await elapse();
    const act = () => (m.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    await act().begin();
    await elapse();
    return { P, m, act };
  }
  const esc = (t: string) => t.replace(/'/g, "&#x27;");
  const count = (html: string, words: string) => html.split(esc(words)).length - 1;
  const buttons = (html: string, label: string) => html.split(`>${label}</button>`).length - 1;
  const a = A.toLowerCase();
  const MOVED_CHAIN = "Your wallet is on chain 1301. Switch it to Ethereum (chain 1) first: nothing was sent.";

  it("money-network/words-tests (wallet moves chain during eth_accounts → nothing sent): the Tip: the wallet answers the account while it moves to 1301; the chain read after the pin is the last read, nothing is sent, the Tip is dropped", async () => {
    const net = onNetwork();
    const { P, page } = await tipPage();
    net.onAccounts = () => void (net.chain = "0x515");
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(0);
    expect(w.asked).not.toContain("eth_sendTransaction");
    expect(w.asked.slice(-2)).toEqual(["eth_accounts", "eth_chainId"]);
    expect(page.html()).toContain(MOVED_CHAIN);
    expect(keptFor(A)).toEqual([]);
    expect(P.SENDS.pending(1, A, "jar")).toEqual([]);
  });

  it("money-network/words-tests (wallet moves chain during eth_accounts → nothing sent): the badge claim: nothing sent, the claim dropped, said with the network words", async () => {
    const net = onNetwork();
    const { P, m, act } = await claimPanel();
    net.onAccounts = () => void (net.chain = "0x515");
    await act().claim();
    await elapse();
    expect(w.sends).toBe(0);
    expect(m.html()).toContain(MOVED_CHAIN);
    expect(keptFor(A)).toEqual([]);
    expect(P.SENDS.pending(1, A, "claim")).toEqual([]);
  });

  // the account pin's failed or empty eth_accounts (words-tests 7): an error, no account, a locked wallet (EIP-1193 4100)
  const EMPTY: { name: string; answer: () => Promise<unknown> }[] = [
    { name: "eth_accounts throws", answer: async () => Promise.reject(new Error("Internal JSON-RPC error.")) },
    { name: "eth_accounts answers []", answer: async () => [] },
    { name: "a locked wallet (4100)", answer: async () => Promise.reject(Object.assign(new Error("The requested account has not been authorized."), { code: 4100 })) },
  ];
  for (const e of EMPTY) {
    it(`words-tests (account pin, ${e.name} → nothing sent): the Tip is dropped, said with the account and the button`, async () => {
      const { P, page } = await tipPage();
      const base = w.request.bind(w);
      w.request = async (r: { method: string; params?: unknown[] }) => (r.method === "eth_accounts" ? (w.asked.push(r.method), e.answer()) : base(r));
      press(page, "Tip");
      await elapse();
      expect(w.sends).toBe(0);
      expect(page.html()).toMatch(/did not show the account 0x[0-9a-fA-F]{40} before the send was asked, so nothing was sent\. Press Tip again\./);
      expect(keptFor(A)).toEqual([]);
      expect(P.SENDS.pending(1, A, "jar")).toEqual([]);
    });
    it(`words-tests (account pin, ${e.name} → nothing sent): the badge claim is dropped, said with the account and the button`, async () => {
      const { P, m, act } = await claimPanel();
      const base = w.request.bind(w);
      w.request = async (r: { method: string; params?: unknown[] }) => (r.method === "eth_accounts" ? (w.asked.push(r.method), e.answer()) : base(r));
      await act().claim();
      await elapse();
      expect(w.sends).toBe(0);
      expect(m.html()).toMatch(/did not show the account 0x[0-9a-fA-F]{40} before the send was asked, so nothing was sent\. Press Claim my badge again\./);
      expect(keptFor(A)).toEqual([]);
      expect(P.SENDS.pending(1, A, "claim")).toEqual([]);
    });
  }

  it("human-step/ledger (hashless unsaved claim, the panel on its own page): its words name the badge claim, and the reload advice is never beside them", async () => {
    const st = fillable();
    w.onSend = () => new Promise<Hex>(() => {});
    const { P, m, act } = await claimPanel();
    void act().claim();
    await elapse();
    expect(w.sends).toBe(1);
    st.full = true;
    await elapse(62_000);
    const html = m.html();
    expect(html).toContain(`A badge claim from wallet ${a} is waiting in your wallet, and this page could not save it.`);
    expect(html).not.toContain("This page cannot save what it sends here");
  });

  it("money-network/ledger (erred unsaved send → ERRED words, never 'waiting'): the wallet errs after the Tip was asked while the storage is full; switched to B, the page says the wallet's error and its reason, that it cannot tell, and the unlock on the 60 s rule, never 'waiting' or 'answer it'", async () => {
    const st = fillable();
    w.onSend = async () => {
      st.full = true;
      throw Object.assign(new Error("Internal JSON-RPC error."), { code: -32603 });
    };
    const { P, page } = await tipPage();
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    w.to(B);
    await elapse();
    let html = page.html();
    expect(html).toContain(`A tip from wallet ${a} was asked, and this page could not save it. ${P.ERRED_WORDS} Your wallet said: Internal JSON-RPC error. If your wallet`);
    expect(html).not.toMatch(/is waiting in your wallet|Answer it in your wallet|cannot save what it sends here/);
    expect(offered(html, P.NO_REQUEST_UNLOCK)).toBe(false);
    await elapse(61_000);
    html = page.html();
    expect(html).toContain("If your wallet shows nothing, you can unlock it.");
    expect(offered(html, P.NO_REQUEST_UNLOCK)).toBe(true);
    const lines = elements(page.tree()).find((e) => e.type === P.UnsavedLines)!.props as { sends: { id: string }[]; unlock: (id: string, hash: null) => void };
    lines.unlock(lines.sends[0]!.id, null);
    await elapse(1000); // the unlock press settles (SETTLE_MS) first
    expect(P.SENDS.pending(1, A, "jar")).toEqual([]);
    expect(page.html()).not.toContain(`A tip from wallet ${a}`);
  });

  it("words-tests (unsaved entry never asked → stopped, never 'waiting' or 'finish'; sixteenth review): the Tip's switch prompt is open when the storage fills: the page says the tip was stopped, nothing was sent, cancel a network prompt, no reload advice; approved with the same account, the STORAGE GATE stops it (the account pin passed), nothing is sent", async () => {
    const st = fillable();
    const net = onNetwork();
    const { P, page } = await tipPage();
    net.chain = "0x515";
    press(page, "Tip");
    await elapse();
    expect(page.html()).toContain(P.SWITCH_WORDS);
    st.full = true;
    await elapse(6000);
    // the page is drawn again (the wallet's switch to B), so the heartbeat's failed write is read
    w.to(B);
    await elapse();
    const html = page.html();
    expect(html).toContain(
      `A tip from wallet ${a} was stopped before your wallet was asked to send it, because this page could not save it. Nothing was sent; if your wallet shows a network prompt, cancel it.`,
    );
    expect(html).not.toMatch(/is waiting in your wallet|cannot save what it sends here|[Ff]inish or cancel|being prepared/);
    // back to A: the account pin passes, so what stops it is the last gate's own storage check
    w.to(A);
    await elapse();
    net.approve();
    await elapse();
    expect(w.asked).toContain("eth_accounts");
    expect(w.asked.at(-1)).toBe("eth_chainId");
    expect(w.sends).toBe(0);
    expect(page.html()).not.toMatch(/did not show the account|Your wallet moved to/);
    expect(P.SENDS.pending(1, A, "jar")).toEqual([]);
  });

  it("human-step/words-tests nit (inside the draw page one unsaved badge claim gets ONE Check again): once its watch gave up, the panel's Check again is the only one", async () => {
    c.humans.clear();
    const st = fillable();
    w.onSend = async () => {
      st.full = true;
      return CLAIM_HASH;
    };
    const P = await load();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    const m = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {}, inPage: true });
    await elapse();
    const act = () => (m.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    await act().begin();
    await elapse();
    void act().claim();
    await elapse(125_000);
    // the page's line (its own panel here is drawn without its effects: `m` is that panel, mounted as the page mounts it)
    const html = page.html();
    expect(html).toContain(`sent this badge claim (hash <code>${CLAIM_HASH}</code>`);
    expect(buttons(m.html(), "Check again")).toBe(1);
    expect(buttons(html, "Check again") + buttons(m.html(), "Check again")).toBe(1);
  });

  it("words-tests nit (page-wide Check again, receipt read failed → 'could not read the chain'): never 'Not seen on the chain yet'", async () => {
    const st = fillable();
    w.onSend = async () => {
      st.full = true;
      return HASH;
    };
    const { P, page } = await tipPage();
    press(page, "Tip");
    await elapse();
    w.to(B);
    await elapse(125_000);
    c.onReceipt = () => Promise.reject(new Error("node down"));
    const lines = elements(page.tree()).find((e) => e.type === P.UnsavedLines)!.props as { sends: { id: string }[]; checkAgain: (id: string) => void };
    lines.checkAgain(lines.sends[0]!.id);
    await elapse(4000);
    const html = page.html();
    expect(html).toContain(P.CHECK_FAILED_WORDS);
    expect(html).not.toContain("Not seen on the chain yet.");
  });

  it("ledger nit (a page frozen for days asks nothing): a Tip whose switch prompt is answered more than a day after it was opened in this page life sends nothing: 'This page waited too long; press Tip again.'", async () => {
    const net = onNetwork();
    const { P, page } = await tipPage();
    net.chain = "0x515";
    press(page, "Tip");
    await elapse();
    vi.setSystemTime(Date.now() + 86_400_000 + 1000);
    net.approve();
    await elapse();
    expect(w.sends).toBe(0);
    expect(page.html()).toContain("This page waited too long; press Tip again.");
    expect(P.SENDS.pending(1, A, "jar")).toEqual([]);
  });
});

describe("the sixteenth review of G-D4 (2026-11-25), on the pages as mounted: the gate last with no await after it, a kept copy repaired never unlocked, every page-wide unlock once and with its words", () => {
  const fillable = () => {
    const ctl = { full: false };
    const told = (k: string) =>
      queueMicrotask(() => {
        for (const f of [...tabs]) f({ key: k });
      });
    vi.stubGlobal("localStorage", {
      get length() {
        return kept.size;
      },
      key: (i: number) => [...kept.keys()][i] ?? null,
      getItem: (k: string) => kept.get(k) ?? null,
      setItem: (k: string, x: string) => {
        if (ctl.full) throw new Error("QuotaExceededError");
        kept.set(k, x);
        told(k);
      },
      removeItem: (k: string) => {
        kept.delete(k);
        told(k);
      },
    });
    return ctl;
  };
  async function tipPage() {
    const P = await load();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(page, "0.01");
    await elapse();
    return { P, page };
  }
  async function claimPanel() {
    c.humans.clear();
    const P = await load();
    const m = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {} });
    await elapse();
    const act = () => (m.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    await act().begin();
    await elapse();
    return { P, m, act };
  }
  const esc = (t: string) => t.replace(/'/g, "&#x27;");
  const count = (html: string, words: string) => html.split(esc(words)).length - 1;
  const buttons = (html: string, label: string) => html.split(`>${esc(label)}</button>`).length - 1;
  const a = A.toLowerCase();
  const CLAIM_HASH2: Hex = `0x${"77".repeat(32)}`;

  it("words-tests nit (busy label, a later read stops the send): the wallet moves network during eth_accounts; while the chain read after it runs, the Enter button never says 'Confirm in your wallet…'; nothing is sent and the ask is never written", async () => {
    const { P, page } = await tipPage();
    const base = w.request.bind(w);
    let pinned = 0;
    let during = "";
    w.request = async (r: { method: string; params?: unknown[] }) => {
      if (r.method === "eth_accounts") pinned++;
      if (r.method === "eth_chainId" && pinned > 0) {
        w.asked.push(r.method);
        await elapse();
        during = page.html();
        return "0x515";
      }
      return base(r);
    };
    press(page, "Tip");
    await elapse(2000);
    expect(pinned).toBe(1);
    expect(during).not.toBe("");
    expect(during).not.toContain("Confirm in your wallet");
    expect(w.sends).toBe(0);
    expect(page.html()).toContain("Your wallet is on chain 1301.");
    const mine = [...kept.entries()].filter(([k]) => k.startsWith(SENDS_PREFIX)).map(([, t]) => entryOf(t)).filter((e) => e?.account === a);
    expect(mine.length).toBeGreaterThan(0);
    expect(mine.every((e) => e!.askedAt === null)).toBe(true);
    expect(P.SENDS.pending(1, A, "jar")).toEqual([]);
  });

  it("money-network/words-tests (the call order on the draw page): the Tip asks [..., eth_accounts, eth_chainId, eth_sendTransaction], and its entry's ask is written only right before the send", async () => {
    const { P, page } = await tipPage();
    const base = w.request.bind(w);
    let askedAtSend: number | null | undefined;
    let askedAtLastRead: number | null | undefined;
    let pinned = false;
    w.request = async (r: { method: string; params?: unknown[] }) => {
      if (r.method === "eth_accounts") pinned = true;
      // the chain read after the account pin: the gate has not run, so the ask is not written yet
      if (r.method === "eth_chainId" && pinned) askedAtLastRead = P.SENDS.pending(1, A, "jar")[0]?.askedAt;
      if (r.method === "eth_sendTransaction") askedAtSend = P.SENDS.pending(1, A, "jar")[0]?.askedAt;
      return base(r);
    };
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    expect(w.asked.slice(-3)).toEqual(["eth_accounts", "eth_chainId", "eth_sendTransaction"]);
    expect(askedAtLastRead).toBeNull();
    expect(typeof askedAtSend).toBe("number");
  });

  it("money-network (the call order of the badge claim, mounted): [..., eth_accounts, eth_chainId, eth_sendTransaction], its ask not written at the last chain read", async () => {
    const { P, act } = await claimPanel();
    const base = w.request.bind(w);
    let askedAtLastRead: number | null | undefined;
    let pinned = false;
    w.request = async (r: { method: string; params?: unknown[] }) => {
      if (r.method === "eth_accounts") pinned = true;
      if (r.method === "eth_chainId" && pinned) askedAtLastRead = P.SENDS.pending(1, A, "claim")[0]?.askedAt;
      return base(r);
    };
    void act().claim();
    await elapse();
    expect(w.sends).toBe(1);
    expect(w.asked.slice(-3)).toEqual(["eth_accounts", "eth_chainId", "eth_sendTransaction"]);
    expect(askedAtLastRead).toBeNull();
    expect(typeof P.SENDS.pending(1, A, "claim")[0]?.askedAt).toBe("number");
  });

  it("words-tests (page-wide unlock drawn once, draw page): wallet A's Tip errs while the storage is full; 61 s later LostLine offers the unlock and the page-wide line does not draw a second; with wallet B connected the page-wide line draws it, once, with UNLOCK_WORDS", async () => {
    const st = fillable();
    w.onSend = async () => {
      st.full = true;
      throw Object.assign(new Error("Internal JSON-RPC error."), { code: -32603 });
    };
    const { P, page } = await tipPage();
    press(page, "Tip");
    await elapse(61_000);
    let html = page.html();
    expect(html).toContain(`A tip from wallet ${a} was asked, and this page could not save it.`);
    expect(buttons(html, P.NO_REQUEST_UNLOCK)).toBe(1);
    expect(count(html, P.UNLOCK_WORDS)).toBe(1);
    w.to(B);
    await elapse();
    html = page.html();
    expect(buttons(html, P.NO_REQUEST_UNLOCK)).toBe(1);
    expect(count(html, P.UNLOCK_WORDS)).toBe(1);
  });

  it("words-tests (page-wide Check again and unlock drawn once, draw page): a Tip with a hash whose watch gave up: SentLine offers Check again and its unlock, the page-wide line neither", async () => {
    const st = fillable();
    w.onSend = async () => {
      st.full = true;
      return HASH;
    };
    const { P, page } = await tipPage();
    press(page, "Tip");
    await elapse(125_000);
    const html = page.html();
    expect(html).toContain(`sent this tip (hash <code>${HASH}</code>`);
    expect(buttons(html, "Check again")).toBe(1);
    expect(buttons(html, P.CHECKED_UNLOCK)).toBe(1);
  });

  it("human-step nit (a SECOND pending unsaved claim of the connected wallet inside the draw page): the panel shows one claim; the page-wide line draws Check again for the other, and after it found no receipt (read twice, 3 s apart) its unlock, once, with UNLOCK_WORDS; never for the claim the panel shows", async () => {
    c.humans.clear();
    const st = fillable();
    const P = await load();
    const L = P.SENDS;
    const c1 = L.open({ chainId: 1, account: A, kind: "claim", voucher: VOUCHER as never, asked: false }).id;
    expect(L.lastGate(c1, { durable: true })).toBe("ok");
    const c2 = L.open({ chainId: 1, account: A, kind: "claim", voucher: VOUCHER as never, asked: false }).id;
    L.asked(c2);
    st.full = true;
    L.hashed(c1, CLAIM_HASH);
    vi.advanceTimersByTime(10);
    L.hashed(c2, CLAIM_HASH2);
    L.answered(c1);
    L.answered(c2);
    expect(P.claimShown(L, 1, A)?.id).toBe(c2);
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    let html = page.html();
    expect(html).toContain(`sent this badge claim (hash <code>${CLAIM_HASH}</code>`);
    expect(html).toContain(`sent this badge claim (hash <code>${CLAIM_HASH2}</code>`);
    expect(buttons(html, "Check again")).toBe(1);
    expect(buttons(html, P.CHECKED_UNLOCK)).toBe(0);
    const lines = elements(page.tree()).find((e) => e.type === P.UnsavedLines)!.props as { checkAgain: (id: string) => void; ownCheck: (id: string) => boolean };
    expect(lines.ownCheck(c1)).toBe(false);
    expect(lines.ownCheck(c2)).toBe(true);
    lines.checkAgain(c1);
    await elapse(4000);
    html = page.html();
    expect(html).toContain("Not seen on the chain yet.");
    expect(buttons(html, P.CHECKED_UNLOCK)).toBe(1);
    expect(count(html, P.UNLOCK_WORDS)).toBe(1);
  });

  it("words-tests (page-wide unlock drawn once, the panel's own page): a claim the wallet errs on while the storage is full; 61 s later the panel offers its unlock and its page-wide line does not draw a second", async () => {
    const st = fillable();
    w.onSend = async () => {
      st.full = true;
      throw Object.assign(new Error("Internal JSON-RPC error."), { code: -32603 });
    };
    const { P, m, act } = await claimPanel();
    void act().claim();
    await elapse(61_000);
    const html = m.html();
    expect(html).toContain(`A badge claim from wallet ${a} was asked, and this page could not save it.`);
    expect(buttons(html, P.NO_REQUEST_UNLOCK)).toBe(1);
    expect(count(html, P.UNLOCK_WORDS)).toBe(1);
  });

  it("ledger/words-tests (kept-unlock on the page: a copy only read here, its key spoiled, its writer still live): the page offers no unlock however long, only 'Repair that record' with its words; repaired, the writer's facts land again", async () => {
    const P = await load();
    const S = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "S", timer: () => () => {} });
    const x = S.open({ chainId: 1, account: A, kind: "jar", call: { name: "tip", to: A, data: "0x1234", value: 10n ** 16n, suffix: null, words: "w" } as never, asked: false }).id;
    expect(S.lastGate(x, { durable: true })).toBe("ok");
    P.SENDS.fresh();
    kept.set(`${SENDS_PREFIX}${x}`, "{spoiled");
    P.SENDS.fresh();
    expect(P.SENDS.kept(x)).toBe(true);
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse(200_000);
    let html = page.html();
    expect(html).toContain(`A tip from wallet ${a} was asked by another tab or an earlier visit, and this page could not save it.`);
    expect(buttons(html, P.NO_REQUEST_UNLOCK)).toBe(0);
    expect(buttons(html, P.CHECKED_UNLOCK)).toBe(0);
    expect(html).not.toContain("you can unlock it");
    expect(html).not.toContain("an unlock appears");
    expect(buttons(html, P.REPAIR_UNLOCK)).toBe(1);
    expect(count(html, P.REPAIR_WORDS)).toBe(1);
    // the writer sends after all: its hash is refused on the spoiled key
    S.hashed(x, HASH);
    const lines = elements(page.tree()).find((e) => e.type === P.UnsavedLines)!.props as { repair: (id: string, shown: string) => void };
    lines.repair(x, "{spoiled");
    await elapse();
    expect(kept.get(`${SENDS_PREFIX}${x}`)).not.toBe("{spoiled");
    S.fresh();
    expect(entryOf(kept.get(`${SENDS_PREFIX}${x}`) ?? "")).toMatchObject({ id: x, hash: HASH });
    P.SENDS.fresh();
    await elapse();
    expect(P.SENDS.get(x)).toMatchObject({ hash: HASH, status: "pending" });
    expect(buttons(page.html(), P.REPAIR_UNLOCK)).toBe(0);
  });
});

describe("the seventeenth review of G-D4 (2026-11-25), on the pages as mounted: the Repair button wherever its words are, no SentLine for a kept copy, a page-wide unlock reads the receipt at the press", () => {
  const esc = (t: string) => t.replace(/'/g, "&#x27;");
  const count = (html: string, words: string) => html.split(esc(words)).length - 1;
  const buttons = (html: string, label: string) => html.split(`>${esc(label)}</button>`).length - 1;
  const fillable = () => {
    const ctl = { full: false };
    const told = (k: string) =>
      queueMicrotask(() => {
        for (const f of [...tabs]) f({ key: k });
      });
    vi.stubGlobal("localStorage", {
      get length() {
        return kept.size;
      },
      key: (i: number) => [...kept.keys()][i] ?? null,
      getItem: (k: string) => kept.get(k) ?? null,
      setItem: (k: string, x: string) => {
        if (ctl.full) throw new Error("QuotaExceededError");
        kept.set(k, x);
        told(k);
      },
      removeItem: (k: string) => {
        kept.delete(k);
        told(k);
      },
    });
    return ctl;
  };
  /** The panel's tree as PanelView draws it (its child components' elements, with their props). */
  const panelTree = (P: Awaited<ReturnType<typeof load>>, m: Mounted) => elements(P.PanelView((m.tree() as { props: Parameters<typeof P.PanelView>[0] }).props));
  const REC1301 = partRRecord();
  /** Another tab (S) sent wallet A's badge claim on Unichain Sepolia (with `hash`, or none) and went away; this page read it; then its key
   *  spoiled: this page keeps it (a kept copy). */
  async function keptClaim1301(hash: Hex | null) {
    c.humans.clear();
    const P = await load();
    const S = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "S", timer: () => () => {} });
    const x = S.open({ chainId: 1301, account: A, kind: "claim", voucher: VOUCHER as never, asked: false }).id;
    expect(S.lastGate(x, { durable: false })).toBe("ok");
    if (hash) S.hashed(x, hash);
    S.answered(x);
    S.leave(false);
    P.SENDS.fresh();
    kept.set(`${SENDS_PREFIX}${x}`, "{spoiled");
    P.SENDS.fresh();
    expect(P.SENDS.kept(x)).toBe(true);
    return { P, S, x };
  }

  for (const [where, hash] of [
    ["/human (1301), a kept claim with its hash", CLAIM_HASH],
    ["/hook/human (the same HumanPage panel under /hook, 1301), a kept claim with no hash", null],
  ] as const) {
    it(`human-step (kept1301.ts, ${where}): the panel says to repair the record AND draws exactly one Repair button; pressing it frees the claim for its normal rules`, async () => {
      const { P, x } = await keptClaim1301(hash);
      const m = mount(P.WorldVerify, { rec: REC1301, account: A, connect: () => {} });
      await elapse(200_000);
      let html = m.html();
      expect(html).toContain(esc(P.REPAIR_FIRST_WORDS));
      expect(buttons(html, P.REPAIR_UNLOCK)).toBe(1);
      expect(count(html, P.REPAIR_WORDS)).toBe(1);
      expect(buttons(html, P.CHECKED_UNLOCK)).toBe(0);
      expect(buttons(html, P.NO_REQUEST_UNLOCK)).toBe(0);
      // the button the panel draws, pressed
      const line = panelTree(P, m).find((e) => e.type === P.RepairLine)!.props as { repair: () => void };
      line.repair();
      await elapse();
      expect(P.SENDS.kept(x)).toBe(false);
      expect(entryOf(kept.get(`${SENDS_PREFIX}${x}`) ?? "")).toMatchObject({ id: x, hash });
      html = m.html();
      expect(buttons(html, P.REPAIR_UNLOCK)).toBe(0);
      expect(html).not.toContain(esc(P.REPAIR_FIRST_WORDS));
      // eighteenth review: a Repair that wrote the record back says so
      expect(html).toContain(P.REPAIRED_WORDS);
      if (hash) {
        // its normal rules: Check again and "Unlock: I checked my wallet"
        expect(buttons(html, "Check again")).toBe(1);
        expect(buttons(html, P.CHECKED_UNLOCK)).toBe(1);
      } else {
        // its normal rules: the no-request unlock 60 s after the repair (its last stored fact), never at once
        expect(buttons(html, P.NO_REQUEST_UNLOCK)).toBe(0);
        await elapse(61_000);
        expect(buttons(m.html(), P.NO_REQUEST_UNLOCK)).toBe(1);
      }
    });
  }

  it("human-step (a kept claim on Ethereum): the panel's own page draws exactly one Repair button (its page-wide line), the panel inside the draw page none (the page draws it), and the draw page exactly one", async () => {
    c.humans.clear();
    const P = await load();
    const S = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "S", timer: () => () => {} });
    const x = S.open({ chainId: 1, account: A, kind: "claim", voucher: VOUCHER as never, asked: false }).id;
    expect(S.lastGate(x, { durable: true })).toBe("ok");
    S.hashed(x, CLAIM_HASH);
    S.answered(x);
    S.leave(false);
    P.SENDS.fresh();
    kept.set(`${SENDS_PREFIX}${x}`, "{spoiled");
    P.SENDS.fresh();
    expect(P.SENDS.kept(x)).toBe(true);
    const own = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {} });
    await elapse(5000);
    let html = own.html();
    expect(html).toContain(esc(P.REPAIR_FIRST_WORDS));
    expect(buttons(html, P.REPAIR_UNLOCK)).toBe(1);
    own.unmount();
    const inPage = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {}, inPage: true });
    await elapse(5000);
    html = inPage.html();
    expect(html).toContain(esc(P.REPAIR_FIRST_WORDS));
    expect(buttons(html, P.REPAIR_UNLOCK)).toBe(0);
    inPage.unmount();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    expect(buttons(page.html(), P.REPAIR_UNLOCK)).toBe(1);
  });

  it("ledger (repair-full.ts, mounted on /human): Repair while site data is full says the record could not be repaired (site data full), keeps the button, and the spoiled text stays in storage", async () => {
    const st = fillable();
    const { P, x } = await keptClaim1301(CLAIM_HASH);
    const m = mount(P.WorldVerify, { rec: REC1301, account: A, connect: () => {} });
    await elapse(5000);
    st.full = true;
    (panelTree(P, m).find((e) => e.type === P.RepairLine)!.props as { repair: () => void }).repair();
    await elapse();
    const html = m.html();
    expect(kept.get(`${SENDS_PREFIX}${x}`)).toBe("{spoiled");
    expect(P.SENDS.kept(x)).toBe(true);
    expect(count(html, P.repairFailedWords("full"))).toBe(1);
    expect(buttons(html, P.REPAIR_UNLOCK)).toBe(1);
    expect(buttons(html, P.CHECKED_UNLOCK)).toBe(0);
  });

  it("words-tests (kept.ts part B: a hashed send shown in SentLine, then its key spoils): SentLine is gone, the page-wide line says it with Repair and no unlock; a stale SentLine unlock pressed after SentLine left reads no receipt, writes nothing and never says 'unlocked'", async () => {
    const P = await load();
    const S = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "S", timer: () => () => {} });
    const x = S.open({ chainId: 1, account: A, kind: "jar", call: { name: "tip", to: A, data: "0x1234", value: 10n ** 16n, suffix: null, words: "w" } as never, asked: false }).id;
    expect(S.lastGate(x, { durable: true })).toBe("ok");
    S.hashed(x, HASH);
    S.answered(x);
    S.leave(false);
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    let html = page.html();
    expect(html).toContain(HASH);
    expect(buttons(html, P.CHECKED_UNLOCK)).toBe(1);
    const stale = lineOf(page, P.SentLine)!;
    // the key spoils after it was shown (the 'storage' event reaches this page)
    kept.set(`${SENDS_PREFIX}${x}`, "{spoiled");
    for (const f of [...tabs]) f({ key: `${SENDS_PREFIX}${x}` });
    await elapse();
    expect(P.SENDS.kept(x)).toBe(true);
    html = page.html();
    expect(lineOf(page, P.SentLine)).toBeUndefined();
    expect(buttons(html, P.CHECKED_UNLOCK)).toBe(0);
    expect(buttons(html, P.REPAIR_UNLOCK)).toBe(1);
    expect(html).toContain(`sent this tip (hash <code>${HASH}</code>`);
    // the old render's unlock pressed anyway (eighteenth review: what this tests, by its name): SentLine shows nothing now, so the press
    // finds no send shown and does nothing: no receipt is read, nothing is written, and the page never says it was unlocked (the ledger's
    // own refusal of a press is the next test's, "pressed")
    const reads: string[] = [];
    c.onReceipt = (h) => void reads.push(h) as undefined;
    stale.unlock();
    await elapse(4000);
    expect(reads).toEqual([]);
    expect(P.SENDS.get(x)?.unlock).toBeUndefined();
    html = page.html();
    expect(html).not.toContain("unlocked on your word");
    expect(P.SENDS.get(x)).toMatchObject({ hash: HASH, status: "pending" });
    expect(P.SENDS.locked(1, A, "jar")).toBe(true);
    expect(buttons(html, P.REPAIR_UNLOCK)).toBe(1);
  });

  it("words-tests (kept.ts part B, pressed: SentLine's unlock is pressed and the key spoils while it reads the receipt): the ledger refuses the unlock, so the page never says 'unlocked' or 'send again'; the send stays held, said page-wide with its Repair", async () => {
    const P = await load();
    const S = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "S", timer: () => () => {} });
    const x = S.open({ chainId: 1, account: A, kind: "jar", call: { name: "tip", to: A, data: "0x1234", value: 10n ** 16n, suffix: null, words: "w" } as never, asked: false }).id;
    expect(S.lastGate(x, { durable: true })).toBe("ok");
    S.hashed(x, HASH);
    S.answered(x);
    S.leave(false);
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    expect(buttons(page.html(), P.CHECKED_UNLOCK)).toBe(1);
    lineOf(page, P.SentLine)!.unlock();
    await elapse(1000);
    kept.set(`${SENDS_PREFIX}${x}`, "{spoiled");
    for (const f of [...tabs]) f({ key: `${SENDS_PREFIX}${x}` });
    await elapse(4000);
    const html = page.html();
    expect(P.SENDS.kept(x)).toBe(true);
    expect(html).not.toContain("unlocked on your word");
    expect(html).not.toContain("lets you send again");
    expect(P.SENDS.get(x)).toMatchObject({ hash: HASH, status: "pending" });
    expect(P.SENDS.locked(1, A, "jar")).toBe(true);
    expect(buttons(html, P.CHECKED_UNLOCK)).toBe(0);
    expect(buttons(html, P.REPAIR_UNLOCK)).toBe(1);
  });

  it("ledger nit (badhash.ts on the pages: a wallet that answers eth_sendTransaction with something that is not a 32-byte hash): never stored as a hash; the Tip and the badge claim stay held as erred, the wallet's answer quoted as an answer that is not a hash (eighteenth review, words-tests nit e; nineteenth review: the words reconciled with the way out, its unlock 'I checked my wallet'); another tab reads the record, none unreadable", async () => {
    w.onSend = async () => "0x1234" as Hex;
    const P = await load();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(page, "0.01");
    await elapse();
    press(page, "Tip");
    await elapse(2000);
    expect(w.sends).toBe(1);
    const [tipE] = P.SENDS.pending(1, A, "jar");
    expect(tipE).toMatchObject({ hash: null, erred: true, status: "pending", badAnswer: '"0x1234"' });
    // eighteenth review: said as an answer that is not a hash, never "gave an error"; its own unlock label once the 60 s are over
    const html = (t: string) => t.replace(/&/g, "&amp;").replace(/"/g, "&quot;").replace(/'/g, "&#x27;");
    const said = 'Your wallet answered with something that is not a transaction hash ("0x1234").';
    expect(page.html()).toContain(html(`${said} Check your wallet's activity. If it shows this send still pending, wait for it there first. If it shows the send done, or shows nothing, an unlock appears here in`));
    expect(page.html()).not.toContain("Your wallet gave an error");
    expect(page.html()).not.toContain(`>${html(P.BAD_ANSWER_UNLOCK)}</button>`);
    await elapse(61_000);
    expect(page.html()).toContain(html(P.badAnswerWords(said, true, null)));
    expect(page.html()).toContain(`>${html(P.BAD_ANSWER_UNLOCK)}</button>`);
    expect(page.html()).not.toContain(`>${P.NO_REQUEST_UNLOCK}</button>`);
    expect(entryOf(kept.get(`${SENDS_PREFIX}${tipE!.id}`) ?? "")).toMatchObject({ id: tipE!.id, hash: null, erred: true });
    const other = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "O", timer: () => () => {} });
    other.fresh();
    expect(other.unreadable()).toEqual([]);
    // the badge claim on the panel's own page: the same
    c.humans.clear();
    const m = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {} });
    await elapse();
    const act = () => (m.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    await act().begin();
    await elapse();
    void act().claim();
    await elapse(2000);
    const [claimE] = P.SENDS.pending(1, A, "claim");
    // nineteenth review: the wallet's answer is a stored fact of the claim too
    expect(claimE).toMatchObject({ hash: null, erred: true, status: "pending", badAnswer: '"0x1234"' });
    expect(m.html()).toContain(html(`${said} Check your wallet's activity. If it shows this send still pending, wait for it there first. If it shows the send done, or shows nothing, an unlock appears here in`));
    expect(m.html()).not.toContain("Your wallet gave an error");
    await elapse(61_000);
    expect(m.html()).toContain(html(P.badAnswerWords(said, true, null)));
    expect(m.html()).toContain(`>${html(P.BAD_ANSWER_UNLOCK)}</button>`);
    expect(m.html()).not.toContain(`>${P.NO_REQUEST_UNLOCK}</button>`);
  });

  it("money-network nit (a page-wide unlock of a hashed send, the draw page): the receipt is read at the press, twice, 3 s apart; found, the send is said as landed, never unlocked", async () => {
    c.humans.clear();
    const st = fillable();
    const P = await load();
    const L = P.SENDS;
    // wallet B's tip, its hash in this page's memory only (site data full): the page-wide line, whatever wallet is connected
    const x = L.open({ chainId: 1, account: B, kind: "jar", call: { name: "tip", to: A, data: "0x1234", value: 10n ** 16n, suffix: null, words: "w" } as never, asked: false }).id;
    expect(L.lastGate(x, { durable: true })).toBe("ok");
    st.full = true;
    L.hashed(x, HASH);
    L.answered(x);
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    const lines = () => elements(page.tree()).find((e) => e.type === P.UnsavedLines)!.props as { checkAgain: (id: string) => void; unlock: (id: string, h: Hex | null) => Promise<void> | void };
    lines().checkAgain(x);
    await elapse(4000);
    expect(buttons(page.html(), P.CHECKED_UNLOCK)).toBe(1);
    // it lands meanwhile: the press reads it
    c.receipts.set(HASH, { status: "success", blockNumber: 91n });
    void lines().unlock(x, HASH);
    await elapse(4000);
    expect(L.get(x)?.status).toBe("landed");
    expect(L.get(x)?.unlock).toBeUndefined();
  });

  it("money-network nit (a page-wide unlock of a hashed send, the panel's own page): the receipt is read at the press; found, the send is said as landed, never unlocked", async () => {
    const st = fillable();
    c.humans.clear();
    const P = await load();
    const L = P.SENDS;
    const mk = (h: Hex) => {
      const id = L.open({ chainId: 1, account: B, kind: "jar", call: { name: "tip", to: A, data: "0x1234", value: 10n ** 16n, suffix: null, words: "w" } as never, asked: false }).id;
      expect(L.lastGate(id, { durable: true })).toBe("ok");
      st.full = true;
      L.hashed(id, h);
      L.answered(id);
      st.full = false;
      return id;
    };
    const x = mk(HASH);
    const m = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {} });
    await elapse();
    const act = () => (m.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    c.receipts.set(HASH, { status: "success", blockNumber: 91n });
    await Promise.all([act().unlockSaved(x, HASH), elapse(4000)]);
    expect(L.get(x)?.status).toBe("landed");
    expect(L.get(x)?.unlock).toBeUndefined();
  });
});

describe("the eighteenth review of G-D4 (2026-11-25), on the pages as mounted: SentLine's unlock by what the ledger holds, a failed Repair and the storage's state on Ethereum", () => {
  const esc = (t: string) => t.replace(/'/g, "&#x27;");
  const count = (html: string, words: string) => html.split(esc(words)).length - 1;
  const buttons = (html: string, label: string) => html.split(`>${esc(label)}</button>`).length - 1;
  const OTHER: Hex = `0x${"77".repeat(32)}`;
  const TIP = { name: "tip", to: A, data: "0x1234", value: 10n ** 16n, suffix: null, words: "w" } as never;
  const fillable = () => {
    const ctl = { full: false };
    const told = (k: string) =>
      queueMicrotask(() => {
        for (const f of [...tabs]) f({ key: k });
      });
    vi.stubGlobal("localStorage", {
      get length() {
        return kept.size;
      },
      key: (i: number) => [...kept.keys()][i] ?? null,
      getItem: (k: string) => kept.get(k) ?? null,
      setItem: (k: string, x: string) => {
        if (ctl.full) throw new Error("QuotaExceededError");
        kept.set(k, x);
        told(k);
      },
      removeItem: (k: string) => {
        kept.delete(k);
        told(k);
      },
    });
    return ctl;
  };
  /** The page open for A, a tip typed. */
  async function tipPage() {
    const P = await load();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(page, "0.01");
    await elapse();
    return { P, page };
  }

  it("words-tests (takesUnlock by behavior, a different hash): SentLine shows the hash the wallet gave while the ledger holds another for that send (another tab wrote its hash first): no unlock is drawn beside it", async () => {
    const { P, page } = await tipPage();
    w.onSend = async () => {
      // another tab wrote another hash for this very send first (the stored hash is kept)
      const [e] = P.SENDS.pending(1, A, "jar");
      const S = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "S", timer: () => () => {} });
      S.fresh();
      S.hashed(e!.id, OTHER);
      return HASH;
    };
    press(page, "Tip");
    await elapse(125_000);
    const line = elements(page.tree()).find((e) => e.type === P.SentLine)?.props as { sent: { hash: Hex; result: string } } | undefined;
    expect(line?.sent).toMatchObject({ hash: HASH, result: "unknown" });
    const [e] = P.SENDS.pending(1, A, "jar");
    expect(e?.hash).toBe(OTHER);
    const html = page.html();
    expect(buttons(html, "Check again")).toBeGreaterThanOrEqual(1);
    expect(buttons(html, P.CHECKED_UNLOCK)).toBe(0);
  });

  it("words-tests (takesUnlock by behavior, a non-pending status): another tab unlocked the send this page's watch was reading; when the watch ends the ledger holds it unlocked, and SentLine draws no unlock of its own", async () => {
    const { P, page } = await tipPage();
    press(page, "Tip");
    await elapse(4000);
    const [e] = P.SENDS.pending(1, A, "jar");
    expect(e?.hash).toBe(HASH);
    const S = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "S", timer: () => () => {} });
    S.fresh();
    expect(S.unlock(e!.id, HASH)?.status).toBe("unlocked");
    await elapse(125_000);
    expect(P.SENDS.get(e!.id)?.status).toBe("unlocked");
    const line = elements(page.tree()).find((x) => x.type === P.SentLine)?.props as { sent: { hash: Hex; result: string } } | undefined;
    expect(line?.sent.hash).toBe(HASH);
    expect(buttons(page.html(), P.CHECKED_UNLOCK)).toBe(0);
  });

  it("words-tests (takesUnlock by behavior, a kept copy): a send shown in SentLine whose key spoils is no longer drawn there; no unlock of it anywhere on the page, only its Repair", async () => {
    const P = await load();
    const S = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "S", timer: () => () => {} });
    const x = S.open({ chainId: 1, account: A, kind: "jar", call: TIP, asked: false }).id;
    expect(S.lastGate(x, { durable: true })).toBe("ok");
    S.hashed(x, HASH);
    S.answered(x);
    S.leave(false);
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    expect(buttons(page.html(), P.CHECKED_UNLOCK)).toBe(1);
    kept.set(`${SENDS_PREFIX}${x}`, "{spoiled");
    for (const f of [...tabs]) f({ key: `${SENDS_PREFIX}${x}` });
    await elapse();
    expect(P.SENDS.kept(x)).toBe(true);
    const html = page.html();
    expect(buttons(html, P.CHECKED_UNLOCK)).toBe(0);
    expect(buttons(html, P.REPAIR_UNLOCK)).toBe(1);
  });

  it("words-tests (takesUnlock by behavior, takeable): a send pending on the hash SentLine shows draws its unlock; the press reads the receipt twice, 3 s apart, then the ledger records the person's unlock", async () => {
    const P = await load();
    const S = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "S", timer: () => () => {} });
    const x = S.open({ chainId: 1, account: A, kind: "jar", call: TIP, asked: false }).id;
    expect(S.lastGate(x, { durable: true })).toBe("ok");
    S.hashed(x, HASH);
    S.answered(x);
    S.leave(false);
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    expect(buttons(page.html(), P.CHECKED_UNLOCK)).toBe(1);
    const reads: string[] = [];
    c.onReceipt = (h) => void reads.push(h) as undefined;
    lineOf(page, P.SentLine)!.unlock();
    await elapse(1000);
    expect(reads.filter((h) => h === HASH)).toHaveLength(1);
    expect(P.SENDS.get(x)?.status).toBe("pending");
    await elapse(3000);
    expect(reads.filter((h) => h === HASH)).toHaveLength(2);
    expect(P.SENDS.get(x)).toMatchObject({ status: "unlocked", unlock: { sawHash: HASH } });
    expect(page.html()).toContain("unlocked on your word");
  });

  it("words-tests (afterrepair.ts, mounted on Ethereum): a Repair that fails (site data full) marks the storage as not holding, so the Tip of the connected wallet is not offered and the words say why beside the button; once a Repair writes it back and a fresh probe passes, the page says 'That record is repaired.', the storage words go and the Tip is offered", async () => {
    const st = fillable();
    const P = await load();
    // another tab sent wallet B's tip (hash HASH) and went away; this page read it; then its key spoiled: this page keeps it
    const S = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "S", timer: () => () => {} });
    const x = S.open({ chainId: 1, account: B, kind: "jar", call: TIP, asked: false }).id;
    expect(S.lastGate(x, { durable: true })).toBe("ok");
    S.hashed(x, HASH);
    S.answered(x);
    S.leave(false);
    P.SENDS.fresh();
    kept.set(`${SENDS_PREFIX}${x}`, "{spoiled");
    P.SENDS.fresh();
    expect(P.SENDS.kept(x)).toBe(true);
    const { page } = await (async () => {
      const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
      await elapse();
      type(page, "0.01");
      await elapse();
      return { page };
    })();
    let html = page.html();
    expect(buttons(html, P.REPAIR_UNLOCK)).toBe(1);
    expect(offered(html, "Tip")).toBe(true);
    // the kept copy says what it locks in this tab (words-tests nit b)
    expect(count(html, P.keptLocksWords({ kind: "jar", account: B.toLowerCase(), call: { name: "tip" } }))).toBe(1);
    // the page-wide line's Repair, pressed as its button does: with the spoiled text the line shows
    const repair = () => (elements(page.tree()).find((e) => e.type === P.UnsavedLines)!.props as { repair: (id: string, shown: string) => void }).repair(x, P.SENDS.unreadText(`${SENDS_PREFIX}${x}`)!);
    st.full = true;
    repair();
    await elapse();
    html = page.html();
    expect(kept.get(`${SENDS_PREFIX}${x}`)).toBe("{spoiled");
    expect(count(html, P.repairFailedWords("full"))).toBe(1);
    expect(P.SENDS.durable()).toBe(false);
    expect(offered(html, "Tip")).toBe(false);
    expect(html).not.toContain(P.REPAIRED_WORDS);
    // room again, the Repair pressed again: written back, read back, and the probe passes
    st.full = false;
    repair();
    await elapse();
    html = page.html();
    expect(P.SENDS.kept(x)).toBe(false);
    expect(P.SENDS.durable()).toBe(true);
    expect(html).toContain(P.REPAIRED_WORDS);
    expect(html).not.toContain("This page cannot save what it sends here");
    expect(count(html, P.repairFailedWords("full"))).toBe(0);
    expect(offered(html, "Tip")).toBe(true);
  });

  it("words-tests (afterrepair.ts, the storage words while it stays false): a Repair that writes the record back while the probe key still does not hold leaves the storage words, by the cause that still stands, and no Tip", async () => {
    const st = fillable();
    const P = await load();
    const S = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "S", timer: () => () => {} });
    const x = S.open({ chainId: 1, account: B, kind: "jar", call: TIP, asked: false }).id;
    expect(S.lastGate(x, { durable: true })).toBe("ok");
    S.hashed(x, HASH);
    S.answered(x);
    S.leave(false);
    P.SENDS.fresh();
    kept.set(`${SENDS_PREFIX}${x}`, "{spoiled");
    P.SENDS.fresh();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(page, "0.01");
    await elapse();
    // the page-wide line's Repair, pressed as its button does: with the spoiled text the line shows
    const repair = () => (elements(page.tree()).find((e) => e.type === P.UnsavedLines)!.props as { repair: (id: string, shown: string) => void }).repair(x, P.SENDS.unreadText(`${SENDS_PREFIX}${x}`)!);
    st.full = true;
    repair();
    await elapse();
    st.full = false;
    // the probe key alone is refused now (a quota left on it): the record is written back, the storage is not trusted
    const real = localStorage.setItem.bind(localStorage);
    localStorage.setItem = (k: string, v: string) => (k === P.PROBE_KEY ? (() => { throw new Error("QuotaExceededError"); })() : real(k, v));
    repair();
    await elapse();
    const html = page.html();
    expect(P.SENDS.kept(x)).toBe(false);
    expect(P.SENDS.durable()).toBe(false);
    expect(html).toContain(P.REPAIRED_WORDS);
    // twenty-fourth review: B's send is still pending (saved again by the Repair): held, so the storage words never say to free site data
    expect(count(html, (P.notSavedWords as (...a: unknown[]) => string)("full", false, false, true))).toBe(1);
    expect(html).not.toContain("Free some site data");
    expect(offered(html, "Tip")).toBe(false);
  });
});

describe("the nineteenth review of G-D4 (2026-11-25), on the pages as mounted: a kept copy never blocks the storage's trust, a wallet's answer that is not a hash after a reload and in another tab, 'That record is repaired.' clears", () => {
  const esc = (t: string) => t.replace(/&/g, "&amp;").replace(/"/g, "&quot;").replace(/'/g, "&#x27;");
  const count = (html: string, words: string) => html.split(esc(words)).length - 1;
  const buttons = (html: string, label: string) => html.split(`>${esc(label)}</button>`).length - 1;
  const OTHER: Hex = `0x${"77".repeat(32)}`;
  const NEXT: Hex = `0x${"88".repeat(32)}`;
  const a = A.toLowerCase();
  const TIP = { name: "tip", to: A, data: "0x1234", value: 10n ** 16n, suffix: null, words: "w" } as never;
  const SAID = 'Your wallet answered with something that is not a transaction hash ("0x1234").';
  const fillable = () => {
    const ctl = { full: false };
    const told = (k: string) =>
      queueMicrotask(() => {
        for (const f of [...tabs]) f({ key: k });
      });
    vi.stubGlobal("localStorage", {
      get length() {
        return kept.size;
      },
      key: (i: number) => [...kept.keys()][i] ?? null,
      getItem: (k: string) => kept.get(k) ?? null,
      setItem: (k: string, x: string) => {
        if (ctl.full) throw Object.assign(new Error("The quota has been exceeded."), { name: "QuotaExceededError" });
        kept.set(k, x);
        told(k);
      },
      removeItem: (k: string) => {
        kept.delete(k);
        told(k);
      },
    });
    return ctl;
  };
  /** Another tab (S) sent wallet `who`'s tip (hash OTHER) and went away; this page read it; then its key spoiled: this page keeps it. */
  async function keptTip(who: string) {
    const P = await load();
    const S = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "S", timer: () => () => {} });
    const x = S.open({ chainId: 1, account: who, kind: "jar", call: TIP, asked: false }).id;
    expect(S.lastGate(x, { durable: true })).toBe("ok");
    S.hashed(x, OTHER);
    S.answered(x);
    S.leave(false);
    P.SENDS.fresh();
    kept.set(`${SENDS_PREFIX}${x}`, "{spoiled");
    P.SENDS.fresh();
    expect(P.SENDS.kept(x)).toBe(true);
    return { P, x };
  }
  async function tipPage(P: Awaited<ReturnType<typeof load>>) {
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(page, "0.01");
    await elapse();
    return page;
  }

  it("ledger/words-tests (kept-full.ts and keptblocks.ts on the draw page): with wallet B's copy kept, A's own Tip meets full site data at its hash; with room again its watch lands the receipt: the storage is trusted again, A's Tip is offered and goes to the wallet, B's line still says what it locks, with its Repair, and no storage words are left", async () => {
    const st = fillable();
    const { P, x } = await keptTip(B);
    const page = await tipPage(P);
    expect(offered(page.html(), "Tip")).toBe(true);
    w.onSend = async () => {
      st.full = true;
      return HASH;
    };
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    expect(P.SENDS.durable()).toBe(false);
    expect(offered(page.html(), "Tip")).toBe(false);
    st.full = false;
    c.receipts.set(HASH, { status: "success", blockNumber: 91n });
    await elapse(10_000);
    type(page, "0.01");
    await elapse();
    const html = page.html();
    expect(P.SENDS.durable()).toBe(true);
    expect(P.SENDS.fault()).toBeNull();
    expect(P.SENDS.kept(x)).toBe(true);
    expect(P.SENDS.locked(1, B, "jar")).toBe(true);
    expect(count(html, P.keptLocksWords({ kind: "jar", account: B.toLowerCase(), call: { name: "tip" } }))).toBe(1);
    expect(buttons(html, P.REPAIR_UNLOCK)).toBe(1);
    expect(html).not.toContain("This page cannot save what it sends here");
    expect(offered(html, "Tip")).toBe(true);
    w.onSend = async () => NEXT;
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(2);
  });

  it("words-tests (the wallet's answer that is not a hash, after a reload and in a second tab): its stored answer is said the same way, with 'Unlock: I checked my wallet' once its unlock is drawn; never 'Your wallet gave an error' or 'my wallet shows no request'", async () => {
    w.onSend = async () => "0x1234" as Hex;
    const P = await load();
    const first = await tipPage(P);
    press(first, "Tip");
    await elapse(2000);
    expect(w.sends).toBe(1);
    const [tipE] = P.SENDS.pending(1, A, "jar");
    expect(tipE).toMatchObject({ hash: null, erred: true, badAnswer: '"0x1234"' });
    expect(entryOf(kept.get(`${SENDS_PREFIX}${tipE!.id}`) ?? "")).toMatchObject({ erred: true, badAnswer: '"0x1234"' });
    const check = async (Q: Awaited<ReturnType<typeof load>>, m: Mounted, offeredNow: boolean) => {
      const html = m.html();
      expect(html).toContain(esc(`${SAID} Check your wallet's activity. If it shows this send still pending, wait for it there first. If it shows the send done, or shows nothing, `));
      expect(html).not.toContain(esc("; if it shows it still pending"));
      expect(html).not.toContain("Your wallet gave an error");
      expect(html).not.toContain(esc(Q.NO_REQUEST_UNLOCK));
      expect(buttons(html, Q.BAD_ANSWER_UNLOCK)).toBe(offeredNow ? 1 : 0);
      // twentieth review: told apart from the hashed send's receipt-first unlock by its own label
      expect(buttons(html, Q.CHECKED_UNLOCK)).toBe(0);
      if (offeredNow) expect(html).toContain(esc(Q.badAnswerWords(SAID, true, null)));
    };
    await check(P, first, false);
    // a second tab, the first still open
    const Q = await load({ alive: true });
    const second = mount(Q.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    await check(Q, second, false);
    await elapse(61_000);
    await check(P, first, true);
    await check(Q, second, true);
    // a reload
    const R = await reload();
    const third = mount(R.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    await check(R, third, true);
    // the unlock, pressed: that send only
    (elements(third.tree()).find((e) => e.type === R.LostLine)!.props as { unlock: () => void }).unlock();
    await elapse(1000); // the unlock press settles (SETTLE_MS) first
    expect(R.SENDS.get(tipE!.id)?.status).toBe("unlocked");
  });

  it("words-tests (the page-wide UnsavedAskLine of a wallet's answer that is not a hash, site data full): the line says the answer and the way out, its unlock is 'Unlock: I checked my wallet' once drawn, never 'my wallet shows no request'", async () => {
    const st = fillable();
    w.onSend = async () => {
      st.full = true;
      return "0x1234" as Hex;
    };
    const P = await load();
    const page = await tipPage(P);
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    w.to(B);
    await elapse();
    let html = page.html();
    expect(P.SENDS.unsavedSends(1)).toHaveLength(1);
    expect(html).toContain(esc(`A tip from wallet ${a} was asked, and this page could not save it. ${SAID} Check your wallet's activity. If it shows this send still pending, wait for it there first. If it shows the send done, or shows nothing, an unlock appears here in`));
    expect(html).not.toContain("Your wallet gave an error");
    expect(buttons(html, P.BAD_ANSWER_UNLOCK)).toBe(0);
    await elapse(61_000);
    html = page.html();
    expect(html).toContain(esc(`A tip from wallet ${a} was asked, and this page could not save it. ${P.badAnswerWords(SAID, true, null)}`));
    expect(buttons(html, P.BAD_ANSWER_UNLOCK)).toBe(1);
    expect(buttons(html, P.NO_REQUEST_UNLOCK)).toBe(0);
    expect(buttons(html, P.CHECKED_UNLOCK)).toBe(0);
  });

  it("human-step nit (the draw page): 'That record is repaired.' clears when the wallet changes, on the next action, and when that record's send resolves", async () => {
    const { P, x } = await keptTip(B);
    const repair = (page: Mounted) => (elements(page.tree()).find((e) => e.type === P.UnsavedLines)!.props as { repair: (id: string, shown: string) => void }).repair(x, "{spoiled");
    // the wallet changes
    let page = await tipPage(P);
    repair(page);
    await elapse();
    expect(page.html()).toContain(P.REPAIRED_WORDS);
    w.to(B);
    await elapse();
    expect(page.html()).not.toContain(P.REPAIRED_WORDS);
    w.to(A);
    await elapse();
    expect(page.html()).not.toContain(P.REPAIRED_WORDS);
    page.unmount();
    // the next action (a Tip of A)
    kept.set(`${SENDS_PREFIX}${x}`, "{spoiled");
    P.SENDS.fresh();
    expect(P.SENDS.kept(x)).toBe(true);
    page = await tipPage(P);
    repair(page);
    await elapse();
    expect(page.html()).toContain(P.REPAIRED_WORDS);
    w.onSend = async () => NEXT;
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    expect(page.html()).not.toContain(P.REPAIRED_WORDS);
    page.unmount();
    // that record's send resolves (another tab reads its receipt)
    kept.set(`${SENDS_PREFIX}${x}`, "{spoiled");
    P.SENDS.fresh();
    expect(P.SENDS.kept(x)).toBe(true);
    page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    repair(page);
    await elapse();
    expect(page.html()).toContain(P.REPAIRED_WORDS);
    const U = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "U", timer: () => () => {} });
    U.fresh();
    U.resolve(x, "landed", { status: "success", block: 9n });
    await elapse();
    expect(P.SENDS.get(x)?.status).toBe("landed");
    expect(page.html()).not.toContain(P.REPAIRED_WORDS);
  });

  it("human-step nit (the panel): 'That record is repaired.' clears after a switch to another wallet with no record, on the next action, and when that record's claim lands", async () => {
    c.humans.clear();
    const P = await load();
    const REC1301 = partRRecord();
    const S = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "S", timer: () => () => {} });
    const x = S.open({ chainId: 1301, account: A, kind: "claim", voucher: VOUCHER as never, asked: false }).id;
    expect(S.lastGate(x, { durable: false })).toBe("ok");
    S.hashed(x, CLAIM_HASH);
    S.answered(x);
    S.leave(false);
    P.SENDS.fresh();
    kept.set(`${SENDS_PREFIX}${x}`, "{spoiled");
    P.SENDS.fresh();
    expect(P.SENDS.kept(x)).toBe(true);
    const panelTree = (m: Mounted) => elements(P.PanelView((m.tree() as { props: Parameters<typeof P.PanelView>[0] }).props));
    const m = mount(P.WorldVerify, { rec: REC1301, account: A, connect: () => {} });
    await elapse(5000);
    (panelTree(m).find((e) => e.type === P.RepairLine)!.props as { repair: () => void }).repair();
    await elapse();
    expect(m.html()).toContain(P.REPAIRED_WORDS);
    m.rerender({ account: B });
    await elapse(5000);
    expect(m.html()).not.toContain(P.REPAIRED_WORDS);
    m.rerender({ account: A });
    await elapse(5000);
    expect(m.html()).not.toContain(P.REPAIRED_WORDS);
    // repaired again, then the next action (Check again)
    const act = () => (m.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    kept.set(`${SENDS_PREFIX}${x}`, "{spoiled");
    P.SENDS.fresh();
    await elapse();
    (panelTree(m).find((e) => e.type === P.RepairLine)!.props as { repair: () => void }).repair();
    await elapse();
    expect(m.html()).toContain(P.REPAIRED_WORDS);
    void act().checkAgain();
    await elapse(5000);
    expect(m.html()).not.toContain(P.REPAIRED_WORDS);
    // repaired again, then the claim lands (another tab reads its receipt)
    kept.set(`${SENDS_PREFIX}${x}`, "{spoiled");
    P.SENDS.fresh();
    await elapse();
    (panelTree(m).find((e) => e.type === P.RepairLine)!.props as { repair: () => void }).repair();
    await elapse();
    expect(m.html()).toContain(P.REPAIRED_WORDS);
    const U = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "U", timer: () => () => {} });
    U.fresh();
    U.resolve(x, "landed", { status: "success", block: 9n });
    await elapse(5000);
    expect(P.SENDS.get(x)?.status).toBe("landed");
    expect(m.html()).not.toContain(P.REPAIRED_WORDS);
  });
});

describe("the twentieth review of G-D4 (2026-11-25), on the pages as mounted: saved is measured, not remembered", () => {
  const esc = (t: string) => t.replace(/&/g, "&amp;").replace(/"/g, "&quot;").replace(/'/g, "&#x27;");
  const count = (html: string, words: string) => html.split(esc(words)).length - 1;
  const buttons = (html: string, label: string) => html.split(`>${esc(label)}</button>`).length - 1;
  const OTHER: Hex = `0x${"77".repeat(32)}`;
  const NEXT: Hex = `0x${"88".repeat(32)}`;
  const TIP = { name: "tip", to: A, data: "0x1234", value: 10n ** 16n, suffix: null, words: "w" } as never;
  /** A localStorage every tab hears: every write lands ("ok"), throws a quota error ("full"), or is dropped without a word for the ledger's
   *  keys ("forgetful": the probe key still holds). */
  const storageOf = () => {
    const ctl = { mode: "ok" as "ok" | "full" | "forgetful" };
    const told = (k: string) =>
      queueMicrotask(() => {
        for (const f of [...tabs]) f({ key: k });
      });
    vi.stubGlobal("localStorage", {
      get length() {
        return kept.size;
      },
      key: (i: number) => [...kept.keys()][i] ?? null,
      getItem: (k: string) => kept.get(k) ?? null,
      setItem: (k: string, x: string) => {
        if (ctl.mode === "full") throw Object.assign(new Error("The quota has been exceeded."), { name: "QuotaExceededError" });
        if (ctl.mode === "forgetful" && k.startsWith(SENDS_PREFIX)) return;
        kept.set(k, x);
        told(k);
      },
      removeItem: (k: string) => {
        kept.delete(k);
        told(k);
      },
    });
    return ctl;
  };
  async function tipPage(P: Awaited<ReturnType<typeof load>>) {
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(page, "0.01");
    await elapse();
    return page;
  }

  it("money-network/human-step/ledger/words-tests (kept-resolved.ts on the draw page): wallet B's kept copy is ended by the page-wide Check again (its receipt found); the line says it ended, with its Repair and no Check again; A's Tip then meets full site data at its hash; with room again its watch lands the receipt and A's next Tip is offered and goes to the wallet", async () => {
    const st = storageOf();
    const P = await load();
    const S = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "S", timer: () => () => {} });
    const x = S.open({ chainId: 1, account: B, kind: "jar", call: TIP, asked: false }).id;
    expect(S.lastGate(x, { durable: true })).toBe("ok");
    S.hashed(x, OTHER);
    S.answered(x);
    S.leave(false);
    P.SENDS.fresh();
    kept.set(`${SENDS_PREFIX}${x}`, "{spoiled");
    P.SENDS.fresh();
    expect(P.SENDS.kept(x)).toBe(true);
    const page = await tipPage(P);
    c.receipts.set(OTHER, { status: "success", blockNumber: 50n });
    const lines = () => elements(page.tree()).find((e) => e.type === P.UnsavedLines)!.props as { sends: { id: string }[]; checkAgain: (id: string) => void };
    lines().checkAgain(x);
    await elapse(5000);
    expect(P.SENDS.get(x)?.status).toBe("landed");
    let html = page.html();
    const ended = P.endedNotSavedWords({ kind: "jar", account: B.toLowerCase(), call: { name: "tip" }, end: { status: "success", block: 50n } }, OTHER, true);
    expect(count(html, ended)).toBe(1);
    expect(buttons(html, P.REPAIR_UNLOCK)).toBe(1);
    expect(html).not.toContain("Keep this tab open until it is seen on the chain");
    expect(offered(html, "Tip")).toBe(true);
    // one quota error at A's hash, then room again: A's watch lands its receipt, and the storage is measured again at once
    w.onSend = async () => {
      st.mode = "full";
      return HASH;
    };
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    expect(offered(page.html(), "Tip")).toBe(false);
    st.mode = "ok";
    c.receipts.set(HASH, { status: "success", blockNumber: 91n });
    await elapse(10_000);
    type(page, "0.01");
    await elapse();
    html = page.html();
    expect(P.SENDS.durable()).toBe(true);
    expect(P.SENDS.fault()).toBeNull();
    expect(html).not.toContain("This page cannot save what it sends here");
    expect(count(html, ended)).toBe(1);
    expect(offered(html, "Tip")).toBe(true);
    w.onSend = async () => NEXT;
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(2);
  });

  it("twentieth review (a Tip over a storage that does not keep what it is given, the probe key still holding): durable() is true now, but the Tip's own record did not read back, so the wallet is asked nothing at all and the page says why, by that cause", async () => {
    const st = storageOf();
    const P = await load();
    const page = await tipPage(P);
    st.mode = "forgetful";
    expect(P.SENDS.durable()).toBe(true);
    const askedBefore = w.asked.length;
    press(page, "Tip");
    await elapse();
    expect(w.asked.slice(askedBefore)).toEqual([]);
    expect(w.sends).toBe(0);
    expect(P.SENDS.pending(1, A, "jar")).toEqual([]);
    // twenty-second review: the probe passes and nothing is unsaved, so said in the past, by that cause
    expect(page.html()).toContain(esc(P.notSentWords("unwritten")));
  });

  it("words-tests (forgetful.ts on the draw page): a Tip whose hash write is not held (dropped without a word) is said page-wide with its hash and 'do not reload', never with reload advice; with room again its facts are written back", async () => {
    const st = storageOf();
    const P = await load();
    const page = await tipPage(P);
    w.onSend = async () => {
      st.mode = "forgetful";
      return HASH;
    };
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    const [tip] = P.SENDS.pending(1, A, "jar");
    expect(entryOf(kept.get(`${SENDS_PREFIX}${tip!.id}`) ?? "")?.hash).toBeNull();
    expect(P.SENDS.unsaved(tip!.id)).toBe(true);
    expect(P.SENDS.unsavedSends(1).map((e) => e.hash)).toEqual([HASH]);
    expect(P.SENDS.fault()).toBe("unwritten");
    w.to(B);
    await elapse();
    const html = page.html();
    expect(html).toContain(`The wallet <code>${A.toLowerCase()}</code> sent this tip (hash <code>${HASH}</code>`);
    expect(html).toContain("do not reload");
    expect(html).not.toContain("This page cannot save what it sends here");
    expect(html).not.toMatch(/and reload|Reload and try again/);
    st.mode = "ok";
    P.SENDS.fresh();
    expect(entryOf(kept.get(`${SENDS_PREFIX}${tip!.id}`) ?? "")?.hash).toBe(HASH);
    expect(P.SENDS.unsaved(tip!.id)).toBe(false);
  });
});

describe("the twenty-first review of G-D4 (2026-11-26), on the pages as mounted: a refused press is never silent; a tab's own spoiled key is repaired; an ended own send's Forget", () => {
  const esc = (t: string) => t.replace(/&/g, "&amp;").replace(/"/g, "&quot;").replace(/'/g, "&#x27;");
  const count = (html: string, words: string) => html.split(esc(words)).length - 1;
  const buttons = (html: string, label: string) => html.split(`>${esc(label)}</button>`).length - 1;
  const TIP = { name: "tip", to: A, data: "0x1234", value: 10n ** 16n, suffix: null, words: "w" } as never;
  /** A localStorage every tab hears, with a cap on what it holds (key and value lengths, as a browser's quota: over it a write throws a
   *  quota error), or dropping the ledger's writes without a word ("forgetful": the probe key still holds). */
  const storageOf = () => {
    const ctl = { mode: "ok" as "ok" | "forgetful", cap: Infinity };
    const used = () => [...kept].reduce((n, [k, x]) => n + k.length + x.length, 0);
    const told = (k: string) =>
      queueMicrotask(() => {
        for (const f of [...tabs]) f({ key: k });
      });
    vi.stubGlobal("localStorage", {
      get length() {
        return kept.size;
      },
      key: (i: number) => [...kept.keys()][i] ?? null,
      getItem: (k: string) => kept.get(k) ?? null,
      setItem: (k: string, x: string) => {
        const before = kept.get(k);
        if (used() - (before === undefined ? 0 : k.length + before.length) + k.length + x.length > ctl.cap)
          throw Object.assign(new Error("The quota has been exceeded."), { name: "QuotaExceededError", code: 22 });
        if (ctl.mode === "forgetful" && k.startsWith(SENDS_PREFIX)) return;
        kept.set(k, x);
        told(k);
      },
      removeItem: (k: string) => {
        kept.delete(k);
        told(k);
      },
    });
    return { ctl, used };
  };
  async function tipPage(P: Awaited<ReturnType<typeof load>>) {
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(page, "0.01");
    await elapse();
    return page;
  }
  /** The Tip's wallet answers its hash after the Tip's own key was spoiled (another build, an extension), so the hash cannot be written. */
  const spoilThenHash = (P: Awaited<ReturnType<typeof load>>) => async () => {
    const [e] = P.SENDS.pending(1, A, "jar");
    kept.set(`${SENDS_PREFIX}${e!.id}`, "{spoiled");
    return HASH;
  };

  it("human-step/words-tests (quota.ts, site data nearly full, the draw page): the probe fits but the Tip's own record does not (a quota error: fault 'full', durable() true): the press asks the wallet nothing and the words show beside the button, naming the cause", async () => {
    const st = storageOf();
    const P = await load();
    const page = await tipPage(P);
    kept.set("other.site.data", "x".repeat(4000));
    st.ctl.cap = st.used() + 200;
    expect(P.SENDS.durable()).toBe(true);
    expect(offered(page.html(), "Tip")).toBe(true);
    const before = w.asked.length;
    press(page, "Tip");
    await elapse();
    expect(w.asked.slice(before)).toEqual([]);
    expect(w.sends).toBe(0);
    expect(P.SENDS.pending(1, A, "jar")).toEqual([]);
    expect([P.SENDS.durable(), P.SENDS.fault()]).toEqual([true, "full"]);
    const html = page.html();
    // twenty-second review: the probe passes and nothing is unsaved, so the refusal is said in the past (what failed at the press);
    // twenty-third review: the quota error is still the ledger's last write, so its remedy stays (the probe fits, a record may not)
    expect(count(html, P.notSentWords("full", false, false))).toBe(1);
    expect(html).toContain("(site data for access0x1.com was full)");
    expect(html).toContain("so your wallet was not asked to send. If site data is still full, free some, then press again.");
  });

  it("human-step/words-tests (forgetful-other.ts, the draw page): wallet A's tip hash is not held (the ledger's writes dropped, the probe key holding); switched to B, B's Tip is refused for its own record: the press asks the wallet nothing, and the words show by their cause beside the button, with no reload advice while A's tip is unsaved", async () => {
    const st = storageOf();
    const P = await load();
    const page = await tipPage(P);
    w.onSend = async () => {
      st.ctl.mode = "forgetful";
      return HASH;
    };
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    expect(P.SENDS.unsavedSends(1).map((e) => e.hash)).toEqual([HASH]);
    w.to(B);
    // A's watch gives up (two minutes): the page is no longer busy, and B's Tip is offered
    await elapse(125_000);
    type(page, "0.01");
    await elapse();
    expect(offered(page.html(), "Tip")).toBe(true);
    const before = w.asked.length;
    press(page, "Tip");
    await elapse();
    expect(w.asked.slice(before)).toEqual([]);
    expect(w.sends).toBe(1);
    expect(P.SENDS.pending(1, B, "jar")).toEqual([]);
    const html = page.html();
    expect(count(html, P.notSavedWords("unwritten", false, true))).toBe(1);
    expect(html).toContain("did not read back as written");
    expect(html).toContain(`sent this tip (hash <code>${HASH}</code>`);
    expect(html).not.toMatch(/and reload|Reload and try again/);
  });

  it("ledger/human-step (a tab's own send whose key spoiled, the draw page): the page-wide line says its record could not be saved and to keep this page open, with Repair; Repair writes the hash over the spoiled text, the page says 'That record is repaired.', and a new tab reads the hash and keeps the wallet locked", async () => {
    storageOf();
    const P = await load();
    const page = await tipPage(P);
    w.onSend = spoilThenHash(P);
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    const [tip] = P.SENDS.pending(1, A, "jar");
    const key = `${SENDS_PREFIX}${tip!.id}`;
    expect(tip!.hash).toBe(HASH);
    expect(kept.get(key)).toBe("{spoiled");
    expect(P.SENDS.unsaved(tip!.id)).toBe(true);
    let html = page.html();
    expect(buttons(html, P.REPAIR_UNLOCK)).toBe(1);
    expect(count(html, P.OWN_REPAIR_WORDS)).toBe(1);
    // the line's own Repair, pressed with the spoiled text it showed
    (elements(page.tree()).find((e) => e.type === P.UnsavedLines)!.props as { repair: (id: string, shown: string) => void }).repair(tip!.id, "{spoiled");
    await elapse();
    html = page.html();
    expect(entryOf(kept.get(key) ?? "")).toMatchObject({ id: tip!.id, hash: HASH });
    expect(count(html, P.REPAIRED_WORDS)).toBe(1);
    expect(buttons(html, P.REPAIR_UNLOCK)).toBe(0);
    expect(count(html, P.OWN_REPAIR_WORDS)).toBe(0);
    const N = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "N", timer: () => () => {} });
    N.fresh();
    expect(N.get(tip!.id)).toMatchObject({ status: "pending", hash: HASH });
    expect(N.locked(1, A, "jar")).toBe(true);
    const g = N.open({ chainId: 1, account: A, kind: "jar", call: TIP, asked: false }).id;
    expect(N.lastGate(g, { durable: true })).toBe("other");
  });

  it("words-tests (ownended.ts, the draw page): a tab's own Tip whose key spoiled ends here by its receipt: the page-wide line says it is done and 'Forget that record below to send again.', with no Repair, and the record's Forget below it; the Forget writes the landed facts back and the Tip is offered again", async () => {
    storageOf();
    const P = await load();
    const page = await tipPage(P);
    w.onSend = spoilThenHash(P);
    press(page, "Tip");
    await elapse();
    const [tip] = P.SENDS.pending(1, A, "jar");
    const key = `${SENDS_PREFIX}${tip!.id}`;
    c.receipts.set(HASH, { status: "success", blockNumber: 91n });
    await elapse(10_000);
    expect(P.SENDS.get(tip!.id)?.status).toBe("landed");
    let html = page.html();
    const words = P.endedNotSavedWords({ kind: "jar", account: A.toLowerCase(), call: { name: "tip" }, end: { status: "success", block: 91n } }, HASH, false);
    expect(words).toContain("Forget that record below to send again.");
    expect(count(html, words)).toBe(1);
    expect(buttons(html, P.REPAIR_UNLOCK)).toBe(0);
    expect(buttons(html, P.FORGET_UNLOCK)).toBe(1);
    expect(html.indexOf(esc(words))).toBeLessThan(html.indexOf(`>${esc(P.FORGET_UNLOCK)}</button>`));
    (elements(page.tree()).find((e) => e.type === P.UnreadLine)!.props as { forget: () => void }).forget();
    await elapse();
    html = page.html();
    expect(count(html, words)).toBe(0);
    expect(entryOf(kept.get(key) ?? "")?.end?.block).toBe(91n);
    type(page, "0.01");
    await elapse();
    expect(offered(page.html(), "Tip")).toBe(true);
  });
});

describe("the twenty-second review of G-D4 (2026-11-26), on the draw page as mounted: one storage instruction at a time; the claim's refusal names its cause; a refusal said in the past once nothing holds", () => {
  const esc = (t: string) => t.replace(/&/g, "&amp;").replace(/"/g, "&quot;").replace(/'/g, "&#x27;");
  const count = (html: string, words: string) => html.split(esc(words)).length - 1;
  /** A localStorage every tab hears, with a cap on what it holds (over it a write throws a quota error), a quota left only for the small
   *  probe key (`sendsFull`: every write of a ledger key throws a quota error), or blocked (every call throws). */
  const storageOf = () => {
    const ctl = { cap: Infinity, blocked: false, sendsFull: false };
    const used = () => [...kept].reduce((n, [k, x]) => n + k.length + x.length, 0);
    const told = (k: string) =>
      queueMicrotask(() => {
        for (const f of [...tabs]) f({ key: k });
      });
    const shut = () => {
      if (ctl.blocked) throw Object.assign(new Error("The operation is insecure."), { name: "SecurityError" });
    };
    vi.stubGlobal("localStorage", {
      get length() {
        shut();
        return kept.size;
      },
      key: (i: number) => (shut(), [...kept.keys()][i] ?? null),
      getItem: (k: string) => (shut(), kept.get(k) ?? null),
      setItem: (k: string, x: string) => {
        shut();
        const before = kept.get(k);
        if ((ctl.sendsFull && k.startsWith(SENDS_PREFIX)) || used() - (before === undefined ? 0 : k.length + before.length) + k.length + x.length > ctl.cap)
          throw Object.assign(new Error("The quota has been exceeded."), { name: "QuotaExceededError", code: 22 });
        kept.set(k, x);
        told(k);
      },
      removeItem: (k: string) => {
        shut();
        kept.delete(k);
        told(k);
      },
    });
    return { ctl, used };
  };
  async function tipPage(P: Awaited<ReturnType<typeof load>>) {
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(page, "0.01");
    await elapse();
    return page;
  }

  it("words-tests (hold.py on the page, hold+full): wallet A's tip hash cannot be saved (site data full); B's Tip is refused for its own record: the refusal says keep this page open and finish or check A's tip first, never 'Free some site data', beside A's line that says do not clear site data", async () => {
    const st = storageOf();
    const P = await load();
    const page = await tipPage(P);
    w.onSend = async () => {
      // room for the small probe, none for the ledger's records
      st.ctl.sendsFull = true;
      return HASH;
    };
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    expect(P.SENDS.unsavedSends(1).map((e) => e.hash)).toEqual([HASH]);
    w.to(B);
    await elapse(125_000);
    type(page, "0.01");
    await elapse();
    expect(P.SENDS.durable()).toBe(true);
    const before = w.asked.length;
    press(page, "Tip");
    await elapse();
    expect(w.asked.slice(before)).toEqual([]);
    expect(P.SENDS.pending(1, B, "jar")).toEqual([]);
    const html = page.html();
    expect(count(html, P.notSavedWords("full", false, true))).toBe(1);
    expect(html).toContain(P.HOLD_KEEP_WORDS);
    expect(html).not.toContain("Free some site data");
    expect(html).toContain(`sent this tip (hash <code>${HASH}</code>`);
    expect(html).toContain("do not reload or clear site data");
  });

  it("human-step/words-tests (quota.ts for the badge claim, the panel as the draw page mounts it, inPage): the probe fits but the claim's own record does not: the wallet is asked nothing, and the panel names the cause and its remedy (never the bare 'cannot be saved' line)", async () => {
    c.humans.clear();
    const st = storageOf();
    const P = await load();
    // the panel as the draw page mounts it (inPage, the page's own ledger): the test harness runs one component's hooks per mount
    const page = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {}, inPage: true });
    await elapse();
    const act = () => (page.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    await act().begin();
    await elapse();
    kept.set("other.site.data", "x".repeat(4000));
    st.ctl.cap = st.used() + 200;
    expect(P.SENDS.durable()).toBe(true);
    await act().claim();
    await elapse();
    expect(w.sends).toBe(0);
    expect(w.asked).not.toContain("eth_sendTransaction");
    expect(P.SENDS.pending(1, A, "claim")).toEqual([]);
    const html = page.html();
    expect(count(html, P.notSentWords("full", true, false))).toBe(1);
    expect(html).toContain("site data for access0x1.com was full");
    // twenty-third review: the claim's own write failed for a quota and no write landed since (fault() still 'full'): the cause is not
    // gone, so its remedy stays; "not asked to send", never "asked nothing"
    expect(html).toContain("so your wallet was not asked to send. If site data is still full, free some, then press again.");
    expect(html).not.toContain("cannot be saved, so this page will not ask your wallet to send the claim");
    expect(html).not.toMatch(/real ETH\. Free/);
  });

  it("words-tests (hold+full for the badge claim, the panel as the draw page mounts it): another wallet's tip hash cannot be saved; this wallet's claim is refused for its own record: the claim's words say keep this page open and finish or check that send first, never free, clear or reload", async () => {
    c.humans.clear();
    const st = storageOf();
    const P = await load();
    const tip = P.SENDS.open({ chainId: 1, account: B, kind: "jar", call: { name: "tip", to: A, data: "0x1234", value: 10n ** 16n, suffix: null, words: "w" } as never, asked: false }).id;
    expect(P.SENDS.lastGate(tip, { durable: true })).toBe("ok");
    const page = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {}, inPage: true });
    await elapse();
    const act = () => (page.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    await act().begin();
    await elapse();
    st.ctl.sendsFull = true;
    P.SENDS.hashed(tip, HASH);
    P.SENDS.answered(tip);
    expect(P.SENDS.unsavedSends(1).map((e) => e.id)).toEqual([tip]);
    await act().claim();
    await elapse();
    expect(w.sends).toBe(0);
    const html = page.html();
    expect(count(html, P.notSavedWords("full", true, true))).toBe(1);
    expect(html).not.toContain("Free some site data");
    expect(html).not.toMatch(/and reload|Reload and try again/);
  });

  it("human-step (draw.tsx refusal line): a Tip refused while site data is blocked says so in the present; once site data is allowed (a fresh probe passes, nothing unsaved) the line says what happened in the past, never 'cannot save' or 'is blocked'", async () => {
    const st = storageOf();
    const P = await load();
    const page = await tipPage(P);
    st.ctl.blocked = true;
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(0);
    let html = page.html();
    expect(count(html, P.notSavedWords("blocked"))).toBe(1);
    st.ctl.blocked = false;
    type(page, "0.02");
    await elapse();
    expect(P.SENDS.durable()).toBe(true);
    expect(P.SENDS.unsavedSends(1)).toEqual([]);
    html = page.html();
    expect(html).not.toContain("This page cannot save what it sends here");
    expect(html).not.toContain("site data for access0x1.com is blocked");
    expect(count(html, P.notSentWords("blocked"))).toBe(1);
  });

  it("human-step (quota.ts, then room again): the refused Tip's line never says site data 'is full' once the probe passes and nothing is unsaved: it says the Tip was not sent because site data was full", async () => {
    const st = storageOf();
    const P = await load();
    const page = await tipPage(P);
    kept.set("other.site.data", "x".repeat(4000));
    st.ctl.cap = st.used() + 200;
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(0);
    expect([P.SENDS.durable(), P.SENDS.fault()]).toEqual([true, "full"]);
    let html = page.html();
    expect(count(html, P.notSentWords("full", false, false))).toBe(1);
    expect(html).not.toContain("site data for access0x1.com is full");
    kept.delete("other.site.data");
    st.ctl.cap = Infinity;
    type(page, "0.02");
    await elapse();
    html = page.html();
    expect(html).not.toContain("This page cannot save what it sends here");
    expect(count(html, P.notSentWords("full", false, false))).toBe(1);
    // twenty-fourth review (4b): never an unconditional "free": the person may have freed it already
    expect(html).toContain("If site data is still full, free some, then press again.");
    expect(html).not.toContain("Free some site data");
  });
});

describe("the twenty-third review of G-D4 (2026-11-26), on the pages as mounted: every unlock press settles before it releases", () => {
  const esc = (t: string) => t.replace(/'/g, "&#x27;");
  const lost = (P: Awaited<ReturnType<typeof load>>, page: Mounted) => elements(page.tree()).find((e) => e.type === P.LostLine)!.props as { unlock: () => void };
  const fillable = () => {
    const ctl = { full: false };
    const told = (k: string) =>
      queueMicrotask(() => {
        for (const f of [...tabs]) f({ key: k });
      });
    vi.stubGlobal("localStorage", {
      get length() {
        return kept.size;
      },
      key: (i: number) => [...kept.keys()][i] ?? null,
      getItem: (k: string) => kept.get(k) ?? null,
      setItem: (k: string, x: string) => {
        if (ctl.full) throw new Error("QuotaExceededError");
        kept.set(k, x);
        told(k);
      },
      removeItem: (k: string) => {
        kept.delete(k);
        told(k);
      },
    });
    return ctl;
  };
  /** time goes by in small steps until the page says the press settles */
  const untilChecking = async (P: Awaited<ReturnType<typeof load>>, m: Mounted) => {
    for (let i = 0; i < 80 && !m.html().includes(esc(P.UNLOCK_CHECKING_WORDS)); i++) await elapse(100);
    expect(m.html()).toContain(esc(P.UNLOCK_CHECKING_WORDS));
  };

  it("ledger (a live holder answers over the page's channel, the draw page's 'no request' unlock): tab 1 still holds the Tip's wallet request (its heartbeat lapsed, its timers stopped); tab 2's press says 'Checking…' while it settles, then 'Not unlocked: another open tab…'; nothing is unlocked and the Tip stays locked; once tab 1 is gone the same unlock frees it", async () => {
    w.onSend = () => new Promise<Hex>(() => {});
    const T1 = await load();
    const one = mount(T1.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(one, "0.01");
    await elapse();
    press(one, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    const [e] = T1.SENDS.pending(1, A, "jar");
    // tab 1's timers stop (its heartbeat lapses); it is not gone
    T1.SENDS.leave(true);
    const T2 = await load({ alive: true });
    const two = mount(T2.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(two, "0.01");
    await elapse(LIVE_MS + ASK_UNLOCK_MS + 2000);
    expect(offered(two.html(), T2.NO_REQUEST_UNLOCK)).toBe(true);
    lost(T2, two).unlock();
    await elapse(100);
    expect(two.html()).toContain(esc(T2.UNLOCK_CHECKING_WORDS));
    expect(T2.SENDS.get(e!.id)?.unlock).toBeUndefined();
    await elapse(1000);
    let html = two.html();
    expect(html).not.toContain(esc(T2.UNLOCK_CHECKING_WORDS));
    expect(html).toContain(esc(T2.unlockRefusedWords("held")));
    expect(T2.SENDS.get(e!.id)?.status).toBe("pending");
    expect(T2.SENDS.get(e!.id)?.unlock).toBeUndefined();
    expect(offered(html, "Tip")).toBe(false);
    // tab 1 goes away (its pagehide): it answers no more
    T1.SENDS.leave(false);
    await elapse(ASK_UNLOCK_MS + 2000);
    lost(T2, two).unlock();
    await elapse(1000);
    html = two.html();
    expect(T2.SENDS.get(e!.id)?.status).toBe("unlocked");
    expect(html).not.toContain(esc(T2.unlockRefusedWords("held")));
    expect(offered(html, "Tip")).toBe(true);
  });

  it("ledger (SentLine's 'Unlock: I checked my wallet' settles too): the receipt read twice finds nothing, the press settles, and another tab reads the final receipt meanwhile: the Tip is said done, no unlock is written, and the page says its record changed", async () => {
    const P0 = await load();
    const first = mount(P0.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(first, "0.01");
    await elapse();
    press(first, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    // a reload: the page shows the Tip's hash, not watched, with its unlock
    first.unmount();
    const P = await reload();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    const [e] = P.SENDS.pending(1, A, "jar");
    expect(e?.hash).toBe(HASH);
    const T2 = await load({ alive: true });
    T2.SENDS.fresh();
    lineOf(page, P.SentLine)!.unlock();
    await untilChecking(P, page);
    expect(P.SENDS.get(e!.id)?.unlock).toBeUndefined();
    // tab 2 reads the final receipt while the press settles
    T2.SENDS.resolve(e!.id, "landed", { status: "success", block: 91n });
    await elapse(1000);
    const html = page.html();
    expect(P.SENDS.get(e!.id)?.status).toBe("landed");
    expect(P.SENDS.get(e!.id)?.unlock).toBeUndefined();
    expect(html).toContain(esc(P.unlockRefusedWords("changed")));
    expect(html).toContain("done in block 91");
    expect(html).not.toContain("unlocked on your word");
  });

  it("words-tests (the draw page's page-wide unlock of a hashed send settles): after its receipt read finds nothing, the page says 'Checking…' and writes nothing until the press settles, then unlocks it", async () => {
    const st = fillable();
    const P = await load();
    const L = P.SENDS;
    const x = L.open({ chainId: 1, account: B, kind: "jar", call: { name: "tip", to: A, data: "0x1234", value: 10n ** 16n, suffix: null, words: "w" } as never, asked: false }).id;
    expect(L.lastGate(x, { durable: true })).toBe("ok");
    st.full = true;
    L.hashed(x, HASH);
    L.answered(x);
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    const lines = () => elements(page.tree()).find((e) => e.type === P.UnsavedLines)!.props as { checkAgain: (id: string) => void; unlock: (id: string, h: Hex | null) => Promise<void> | void };
    lines().checkAgain(x);
    await elapse(4000);
    void lines().unlock(x, HASH);
    await untilChecking(P, page);
    expect(L.get(x)?.unlock).toBeUndefined();
    expect(L.get(x)?.status).toBe("pending");
    await elapse(1000);
    expect(L.get(x)?.status).toBe("unlocked");
    expect(page.html()).not.toContain(esc(P.UNLOCK_CHECKING_WORDS));
  });

  it("words-tests (the badge panel's page-wide unlock of a hashed send settles): 'Checking…' and nothing written until the press settles, then unlocked", async () => {
    const st = fillable();
    c.humans.clear();
    const P = await load();
    const L = P.SENDS;
    const x = L.open({ chainId: 1, account: B, kind: "jar", call: { name: "tip", to: A, data: "0x1234", value: 10n ** 16n, suffix: null, words: "w" } as never, asked: false }).id;
    expect(L.lastGate(x, { durable: true })).toBe("ok");
    st.full = true;
    L.hashed(x, HASH);
    L.answered(x);
    st.full = false;
    const m = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {} });
    await elapse();
    const act = () => (m.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    const pressing = act().unlockSaved(x, HASH);
    await untilChecking(P, m);
    expect(L.get(x)?.unlock).toBeUndefined();
    await Promise.all([pressing, elapse(1000)]);
    expect(L.get(x)?.status).toBe("unlocked");
    expect(m.html()).not.toContain(esc(P.UNLOCK_CHECKING_WORDS));
  });
});

describe("the twenty-fourth review of G-D4 (2026-11-26), on the pages as mounted: held means every pending send; the last gate settles across tabs", () => {
  const esc = (t: string) => t.replace(/&/g, "&amp;").replace(/"/g, "&quot;").replace(/'/g, "&#x27;");
  const count = (html: string, words: string) => html.split(esc(words)).length - 1;
  /** a line that tells the person to free, clear or allow site data: an instruction, every "do not …" left out */
  const advises = (html: string) => /\b(free|clear|allow|change)\b[^.;:<]*\b(site data|space|setting)\b/i.test(html.replace(/\bdo not\b[^.;<]*/gi, ""));
  /** A localStorage every tab hears, with a cap on what it holds (key and value lengths; over it a write throws a quota error). */
  const storageOf = () => {
    const ctl = { cap: Infinity };
    const used = () => [...kept].reduce((n, [k, x]) => n + k.length + x.length, 0);
    const told = (k: string) =>
      queueMicrotask(() => {
        for (const f of [...tabs]) f({ key: k });
      });
    vi.stubGlobal("localStorage", {
      get length() {
        return kept.size;
      },
      key: (i: number) => [...kept.keys()][i] ?? null,
      getItem: (k: string) => kept.get(k) ?? null,
      setItem: (k: string, x: string) => {
        const before = kept.get(k);
        if (used() - (before === undefined ? 0 : k.length + before.length) + k.length + x.length > ctl.cap)
          throw Object.assign(new Error("The quota has been exceeded."), { name: "QuotaExceededError", code: 22 });
        kept.set(k, x);
        told(k);
      },
      removeItem: (k: string) => {
        kept.delete(k);
        told(k);
      },
    });
    return { ctl, used };
  };
  async function tipPage(P: Awaited<ReturnType<typeof load>>) {
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(page, "0.01");
    await elapse();
    return page;
  }
  type Words = { notSavedWords: (...a: unknown[]) => string; notSentWords: (...a: unknown[]) => string; PENDING_HOLD_WORDS: string };

  it("money-network (full2.ts on the pages): wallet A's Tip is pending with its hash SAVED, then another part of access0x1.com fills site data: the draw page, the badge panel inside it and the panel on its own page say keep this tab open and finish or check that send first; no 'Free' anywhere; B's press is refused the same way; and the free + reload those words would have invited erases the record", async () => {
    const st = storageOf();
    const P = await load();
    const page = await tipPage(P);
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    const [x] = P.SENDS.pending(1, A, "jar");
    expect(x?.hash).toBe(HASH);
    expect(P.SENDS.unsaved(x!.id)).toBe(false);
    kept.set("other.app.cache", "x".repeat(4000));
    st.ctl.cap = st.used() + 10;
    type(page, "0.02");
    await elapse();
    expect([P.SENDS.durable(), P.SENDS.fault(), P.SENDS.unsavedSends(1).length]).toEqual([false, "full", 0]);
    const W = P as unknown as Words;
    let html = page.html();
    expect(count(html, W.notSavedWords("full", false, false, true))).toBe(1);
    expect(html).toContain(esc(W.PENDING_HOLD_WORDS));
    expect(html).not.toMatch(/Free|free some/);
    expect(advises(html)).toBe(false);
    // wallet B (nothing of its own pending): its press is refused, and still no "free"
    w.to(B);
    await elapse(125_000);
    type(page, "0.01");
    await elapse();
    const before = w.asked.length;
    press(page, "Tip");
    await elapse();
    expect(w.asked.slice(before)).not.toContain("eth_sendTransaction");
    html = page.html();
    expect(count(html, W.notSavedWords("full", false, false, true))).toBe(1);
    expect(html).not.toMatch(/Free|free some/);
    expect(advises(html)).toBe(false);
    // the badge panel, inside the draw page and on its own page
    for (const inPage of [true, false]) {
      const panel = mount(P.WorldVerify, { rec: REC, account: B, connect: () => {}, inPage });
      await elapse();
      expect(panel.html(), String(inPage)).not.toMatch(/Free|free some/);
      expect(advises(panel.html()), String(inPage)).toBe(false);
      panel.unmount();
    }
    // the free + reload no line invited: the page goes away, site data is cleared, and a new page's ledger holds nothing of A's Tip
    page.unmount();
    for (const f of hides.splice(0)) f();
    tabs.length = 0;
    kept.clear();
    st.ctl.cap = Infinity;
    const N = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "N", timer: () => () => {} });
    expect(N.anyPending()).toBe(false);
    expect(N.pending(1, A, "jar")).toEqual([]);
  });

  it("money-network (full.ts on the page): wallet B's Tip is pending and saved; site data then holds the probe but not a record; wallet A's press is refused for its own record: the past tense says so with the hold words, no free step", async () => {
    w.account = B;
    const st = storageOf();
    const P = await load();
    const page = await tipPage(P);
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    expect(P.SENDS.pending(1, B, "jar")[0]?.hash).toBe(HASH);
    w.to(A);
    await elapse(125_000);
    type(page, "0.01");
    await elapse();
    kept.set("other.site.data", "x".repeat(4000));
    st.ctl.cap = st.used() + 200;
    expect(P.SENDS.durable()).toBe(true);
    const before = w.asked.length;
    press(page, "Tip");
    await elapse();
    expect(w.asked.slice(before)).toEqual([]);
    expect(w.sends).toBe(1);
    expect([P.SENDS.durable(), P.SENDS.fault(), P.SENDS.unsavedSends(1).length]).toEqual([true, "full", 0]);
    const W = P as unknown as Words;
    const html = page.html();
    expect(count(html, W.notSentWords("full", false, false, true))).toBe(1);
    expect(html).toContain("(site data for access0x1.com was full)");
    expect(html).not.toMatch(/Free|free some/);
    expect(advises(html)).toBe(false);
  });

  /** The browser's Web Locks as navigator.locks gives them to every tab of the origin: one exclusive lock per name, `ifAvailable` answered
   *  null while another holder has it; released when the holder's callback promise settles or its page goes away. */
  const lockModel = () => {
    const held = new Map<string, string>();
    const forTab = (tab: string) => ({
      request(name: string, opts: { mode?: string; ifAvailable?: boolean }, cb: (lock: unknown) => unknown): Promise<unknown> {
        if (held.has(name)) return Promise.resolve(cb(null));
        held.set(name, tab);
        return Promise.resolve(cb({ name, mode: opts.mode })).finally(() => {
          if (held.get(name) === tab) held.delete(name);
        });
      },
    });
    return { held, forTab, close: (tab: string) => [...held].forEach(([n, t]) => t === tab && held.delete(n)) };
  };

  it("money-network (3, mounted): another tab holds the send lock of wallet A's draw sends (its Tip opened inside the cache-sync window, so this tab's ledger does not hold it yet): A's Tip here is refused with 'Another tab is sending from this wallet. Finish it there first.', its wallet never asked to send; once that tab closes (the browser releases its lock) the Tip goes, and its lock is held until its hash is saved and SETTLE_MS more", async () => {
    const L = lockModel();
    vi.stubGlobal("navigator", { locks: L.forTab("here") });
    const name = `hook.send.1.${A.toLowerCase()}.jar`;
    L.held.set(name, "there");
    const P = await load();
    const page = await tipPage(P);
    press(page, "Tip");
    await elapse();
    expect(w.asked).not.toContain("eth_sendTransaction");
    expect(w.sends).toBe(0);
    expect(P.SENDS.pending(1, A, "jar")).toEqual([]);
    const words = (P as unknown as { SENDING_ELSEWHERE_WORDS: string }).SENDING_ELSEWHERE_WORDS;
    expect(words).toBe("A send from this wallet is still settling here or open in another tab. Wait a moment and press again; if it stays, finish that send there or close that tab.");
    expect(count(page.html(), words)).toBe(1);
    // that tab closes
    L.close("there");
    type(page, "0.02");
    await elapse();
    press(page, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    expect(page.html()).not.toContain(esc(words));
    // the hash was saved at once: the lock is released SETTLE_MS later
    expect(L.held.get(name)).toBe("here");
    await elapse(1000);
    expect(L.held.has(name)).toBe(false);
  });

  it("words-tests (4a, mounted): SentLine's unlock settles while ANOTHER TAB unlocks the same send: the page says it is unlocked (by that tab), never 'Not unlocked', and the Tip comes back", async () => {
    const P0 = await load();
    const first = mount(P0.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(first, "0.01");
    await elapse();
    press(first, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    first.unmount();
    const P = await reload();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    const [e] = P.SENDS.pending(1, A, "jar");
    expect(e?.hash).toBe(HASH);
    const T2 = await load({ alive: true });
    T2.SENDS.fresh();
    lineOf(page, P.SentLine)!.unlock();
    for (let i = 0; i < 80 && !page.html().includes(esc(P.UNLOCK_CHECKING_WORDS)); i++) await elapse(100);
    expect(page.html()).toContain(esc(P.UNLOCK_CHECKING_WORDS));
    // tab 2's own unlock of the same send, on the same hash, while this press settles
    expect(T2.SENDS.unlock(e!.id, HASH)?.status).toBe("unlocked");
    await elapse(1000);
    type(page, "0.01");
    await elapse();
    const html = page.html();
    expect(P.SENDS.get(e!.id)?.status).toBe("unlocked");
    expect(html).not.toContain("Not unlocked");
    expect(html).toContain(esc((P.unlockRefusedWords as (...a: unknown[]) => string)("changed", "unlocked")));
    expect(offered(html, "Tip")).toBe(true);
  });

  it("money-network (3, mounted, the badge claim): another tab holds the send lock of wallet A's claims: A's claim here is refused with the same words, its wallet never asked to send; once that tab closes the claim goes", async () => {
    c.humans.clear();
    const L = lockModel();
    vi.stubGlobal("navigator", { locks: L.forTab("here") });
    const name = `hook.send.1.${A.toLowerCase()}.claim`;
    L.held.set(name, "there");
    const P = await load();
    const page = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {}, inPage: true });
    await elapse();
    const act = () => (page.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    await act().begin();
    await elapse();
    void act().claim();
    await elapse(1000);
    expect(w.asked).not.toContain("eth_sendTransaction");
    expect(w.sends).toBe(0);
    expect(P.SENDS.pending(1, A, "claim")).toEqual([]);
    const words = (P as unknown as { SENDING_ELSEWHERE_WORDS: string }).SENDING_ELSEWHERE_WORDS;
    expect(count(page.html(), words)).toBe(1);
    L.close("there");
    void act().claim();
    await elapse(1000);
    expect(w.sends).toBe(1);
  });

  it("words-tests (4c, mounted): an ENDED kept copy (wallet B's tip, its key spoiled, its receipt found by the page-wide Check again) offers its Forget beside its Repair, on the draw page and on the panel's own page; the Forget removes the spoiled text and writes the ended facts back, and the line is gone", async () => {
    const OTHER: Hex = `0x${"77".repeat(32)}`;
    const TIP = { name: "tip", to: A, data: "0x1234", value: 10n ** 16n, suffix: null, words: "w" } as never;
    const buttons = (html: string, label: string) => html.split(`>${esc(label)}</button>`).length - 1;
    for (const where of ["draw", "panel"] as const) {
      kept.clear();
      const P = await load();
      const S = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "S", timer: () => () => {} });
      const x = S.open({ chainId: 1, account: B, kind: where === "draw" ? "jar" : "claim", ...(where === "draw" ? { call: TIP } : { voucher: VOUCHER }), asked: false } as never).id;
      expect(S.lastGate(x, { durable: true })).toBe("ok");
      S.hashed(x, OTHER);
      S.answered(x);
      S.leave(false);
      P.SENDS.fresh();
      kept.set(`${SENDS_PREFIX}${x}`, "{spoiled");
      P.SENDS.fresh();
      expect(P.SENDS.kept(x)).toBe(true);
      // its final receipt read here (as the page-wide Check again does)
      P.SENDS.resolve(x, "landed", { status: "success", block: 50n });
      const page = where === "draw" ? mount(P.DrawPage, { rec: REC, given: GIVEN }) : mount(P.WorldVerify, { rec: REC, account: A, connect: () => {} });
      await elapse();
      let html = page.html();
      expect(buttons(html, P.REPAIR_UNLOCK), where).toBe(1);
      expect(buttons(html, P.FORGET_UNLOCK), where).toBe(1);
      expect(html, where).toContain("or forget that record to send again.");
      // pressed as its button does: with the spoiled text the line shows
      const shown = P.SENDS.unreadText(`${SENDS_PREFIX}${x}`)!;
      if (where === "draw") (elements(page.tree()).find((e) => e.type === P.UnsavedLines)!.props as { forget: (id: string, shown: string) => void }).forget(x, shown);
      else ((page.tree() as { props: { act: { forgetSaved: (id: string, shown: string) => void } } }).props.act).forgetSaved(x, shown);
      await elapse();
      html = page.html();
      expect(P.SENDS.kept(x), where).toBe(false);
      expect(entryOf(kept.get(`${SENDS_PREFIX}${x}`) ?? "")?.end?.status, where).toBe("success");
      expect(buttons(html, P.FORGET_UNLOCK), where).toBe(0);
      expect(html, where).not.toContain("or forget that record to send again.");
      page.unmount();
    }
  });
});

describe("the twenty-fifth review of G-D4 (2026-11-26), on the draw page as mounted: the hold line names what it holds; a page shown again reads storage", () => {
  const esc = (t: string) => t.replace(/&/g, "&amp;").replace(/"/g, "&quot;").replace(/'/g, "&#x27;");
  const ctl = { cap: Infinity };
  const used = () => [...kept].reduce((n, [k, x]) => n + k.length + x.length, 0);
  /** localStorage with a cap (a quota error over it); `quiet` writes reach no other page's 'storage' listener (a lost event) */
  const storageOf = (o: { quiet?: boolean } = {}) => {
    ctl.cap = Infinity;
    const told = (k: string) =>
      queueMicrotask(() => {
        for (const f of [...tabs]) f({ key: k });
      });
    const box = {
      get length() {
        return kept.size;
      },
      key: (i: number) => [...kept.keys()][i] ?? null,
      getItem: (k: string) => kept.get(k) ?? null,
      setItem: (k: string, x: string) => {
        const before = kept.get(k);
        if (used() - (before === undefined ? 0 : k.length + before.length) + k.length + x.length > ctl.cap)
          throw Object.assign(new Error("The quota has been exceeded."), { name: "QuotaExceededError", code: 22 });
        kept.set(k, x);
        if (!o.quiet) told(k);
      },
      removeItem: (k: string) => {
        kept.delete(k);
        if (!o.quiet) told(k);
      },
    };
    return box;
  };
  const TIP = { name: "tip", to: A, data: "0x1234", value: 10n ** 16n, suffix: null, words: "w" } as never;
  const fill = () => {
    kept.set("other.app.cache", "x".repeat(4000));
    ctl.cap = used() + 10;
  };
  type Held = { PENDING_HOLD_WORDS: string };

  it("words-tests (other.ts B, mounted): wallet B's Tip, saved and pending, wallet A connected, site data then full: the refusal line names that send (Tip, its wallet, Ethereum) and says to finish it on this page (twenty-sixth review: no link to the page it is on), never 'Free', never 'keep this tab open'", async () => {
    vi.stubGlobal("localStorage", storageOf());
    const P = await load();
    const S = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "S", timer: () => () => {} });
    const x = S.open({ chainId: 1, account: B, kind: "jar", call: TIP, asked: true }).id;
    S.hashed(x, HASH);
    S.answered(x);
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    fill();
    type(page, "0.01");
    await elapse();
    const html = page.html();
    expect(html).toContain(esc((P as unknown as Held).PENDING_HOLD_WORDS));
    expect(html).toContain(`Tip from ${B.slice(0, 6).toLowerCase()}…${B.slice(-4).toLowerCase()} on Ethereum`);
    expect(html).toContain("finish or unlock it with that wallet on this page.");
    expect(html).not.toMatch(/<a href="[^"]*\/draw\/">/);
    expect(html).not.toMatch(/Free|free some/);
    expect(html).not.toMatch(/keep this tab open/i);
  });

  it("words-tests (other.ts C, mounted): wallet A's badge claim on 1301, asked and never answered, site data full: twenty-sixth review: a valueless test-network claim does not hold the draw page's Ethereum remedy back: no hold words, the claim is not named, the storage remedy is said", async () => {
    vi.stubGlobal("localStorage", storageOf());
    const P = await load();
    const S = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "S", timer: () => () => {} });
    S.open({ chainId: 1301, account: A, kind: "claim", voucher: VOUCHER, asked: true } as never);
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    fill();
    type(page, "0.01");
    await elapse();
    const html = page.html();
    expect(html).not.toContain(esc((P as unknown as Held).PENDING_HOLD_WORDS));
    expect(html).not.toContain("Badge claim from");
    expect(html).not.toMatch(/<a href="[^"]*\/human\/">/);
    expect(html).toContain("Free some site data and reload.");
  });

  it("words-tests (the panel on its own page, mounted): wallet B's saved Tip and wallet A's asked 1301 claim, site data full: twenty-sixth review: the hold counts Ethereum sends only: the Tip is named as held with no page to finish it on (the draw page is not in the export while the draw cannot run), the 1301 claim is not listed, no link at all", async () => {
    vi.stubGlobal("localStorage", storageOf());
    const P = await load();
    const S = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "S", timer: () => () => {} });
    const x = S.open({ chainId: 1, account: B, kind: "jar", call: TIP, asked: true }).id;
    S.hashed(x, HASH);
    S.answered(x);
    S.open({ chainId: 1301, account: A, kind: "claim", voucher: VOUCHER, asked: true } as never);
    fill();
    const panel = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {} });
    await elapse();
    const html = panel.html();
    expect(html).toContain(esc((P as unknown as Held).PENDING_HOLD_WORDS));
    expect(html).toContain(`Tip from ${B.slice(0, 6).toLowerCase()}…${B.slice(-4).toLowerCase()} on Ethereum`);
    expect(html).toContain("the page that finishes it is not on this site now; it stays held until it ends.");
    expect(html).not.toContain("Badge claim from");
    expect(html).not.toMatch(/href="[^"]*\/human\//);
    expect(html).not.toMatch(/href="[^"]*\/draw\//);
    expect(html).not.toMatch(/Free|free some/);
    panel.unmount();
  });

  it("words-tests (the panel inside the draw page, mounted): A's claim refused for its record while wallet B's Tip is pending and site data full: the claim's refusal line names B's Tip and says to finish it on this page (twenty-sixth review: no link to the page it is on)", async () => {
    c.humans.clear();
    vi.stubGlobal("localStorage", storageOf());
    const P = await load();
    const S = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "S", timer: () => () => {} });
    const x = S.open({ chainId: 1, account: B, kind: "jar", call: TIP, asked: true }).id;
    S.hashed(x, HASH);
    S.answered(x);
    const page = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {}, inPage: true });
    await elapse();
    const act = () => (page.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    await act().begin();
    await elapse();
    fill();
    void act().claim();
    await elapse(1000);
    expect(w.asked).not.toContain("eth_sendTransaction");
    const html = page.html();
    expect(html).toContain(esc((P as unknown as Held).PENDING_HOLD_WORDS));
    expect(html).toContain(`Tip from ${B.slice(0, 6).toLowerCase()}…${B.slice(-4).toLowerCase()} on Ethereum`);
    expect(html).toContain("finish or unlock it with that wallet on this page.");
    expect(html).not.toMatch(/<a href="[^"]*\/draw\/">/);
    page.unmount();
  });

  it("words-tests (the panel inside the draw page, the page already listing, mounted): twenty-sixth review: with heldByPage the panel draws the hold words but not a second list of B's Tip (the draw page lists it once)", async () => {
    c.humans.clear();
    vi.stubGlobal("localStorage", storageOf());
    const P = await load();
    const S = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "S", timer: () => () => {} });
    const x = S.open({ chainId: 1, account: B, kind: "jar", call: TIP, asked: true }).id;
    S.hashed(x, HASH);
    S.answered(x);
    const page = mount(P.WorldVerify, { rec: REC, account: A, connect: () => {}, inPage: true, heldByPage: true });
    await elapse();
    const act = () => (page.tree() as { props: { act: ReturnType<typeof P.panelActions> } }).props.act;
    await act().begin();
    await elapse();
    fill();
    void act().claim();
    await elapse(1000);
    expect(w.asked).not.toContain("eth_sendTransaction");
    const html = page.html();
    expect(html).toContain(esc((P as unknown as Held).PENDING_HOLD_WORDS));
    expect(html).not.toContain(`Tip from ${B.slice(0, 6).toLowerCase()}…${B.slice(-4).toLowerCase()} on Ethereum`);
    page.unmount();
  });

  it("words-tests (the draw page's enter panel, mounted): twenty-sixth review: the panel passes heldByPage on to the badge panel inside it, so the page's list is drawn once", async () => {
    vi.stubGlobal("localStorage", storageOf());
    const P = await load();
    const base = { rec: REC, on: true, account: A, connect: () => {}, v: { human: false, entered: false }, busy: false, phase: null, enter: () => {}, onDone: () => {} };
    for (const heldByPage of [true, false]) {
      const page = mount(P.EnterPanel, { ...base, heldByPage } as never);
      await elapse();
      const inner = elements(page.tree()).find((e) => e.type === P.WorldVerify)!.props as { inPage: boolean; heldByPage: boolean };
      expect(inner.inPage).toBe(true);
      expect(inner.heldByPage).toBe(heldByPage);
      page.unmount();
    }
  });

  it("money-network (bfcache, mounted): the draw page is shown again (pageshow) after another tab saved wallet B's pending Tip whose 'storage' event never came, and site data is full: the page reads storage again and draws the hold words naming that Tip, never 'Free'", async () => {
    const shows: (() => void)[] = [];
    vi.stubGlobal("addEventListener", (t: string, f: (e: { key: string | null }) => void) => {
      if (t === "storage") tabs.push(f);
      if (t === "pagehide") hides.push(f as () => void);
      if (t === "pageshow") shows.push(f as () => void);
    });
    vi.stubGlobal("localStorage", storageOf({ quiet: true }));
    const P = await load();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(page, "0.01");
    await elapse();
    const before = page.html();
    expect(before).not.toContain(esc((P as unknown as Held).PENDING_HOLD_WORDS));
    // another tab's Tip, saved with its hash; its event lost (the page was in the back/forward cache)
    const S = P.sendLedger(() => localStorage, undefined, () => Date.now(), { tab: "S", timer: () => () => {} });
    const x = S.open({ chainId: 1, account: B, kind: "jar", call: TIP, asked: true }).id;
    S.hashed(x, HASH);
    S.answered(x);
    fill();
    expect(shows.length).toBeGreaterThan(0);
    for (const f of shows) f();
    await elapse();
    const html = page.html();
    expect(html).toContain(esc((P as unknown as Held).PENDING_HOLD_WORDS));
    expect(html).toContain(`Tip from ${B.slice(0, 6).toLowerCase()}…${B.slice(-4).toLowerCase()} on Ethereum`);
    expect(html).not.toMatch(/Free|free some/);
  });
});
