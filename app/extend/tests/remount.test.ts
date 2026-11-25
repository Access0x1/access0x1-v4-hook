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
import { a, BADGES, drawRecord, goodDrawRead, HUMAN, readyFor } from "./partr-fixture";
import { elements, mount, textOf } from "./hooks";

/** Ethereum as both pages read it; `gen` is the page's life: a reader made before a reload never answers again (that page is gone). */
const chain = vi.hoisted(() => ({ gen: 0, impl: null as unknown as Record<string, (...a: unknown[]) => Promise<unknown>> }));
vi.mock("../lens", async (orig) => {
  const m = await orig<typeof import("../lens")>();
  return {
    ...m,
    drawClient: () => {
      const g = chain.gen;
      const call =
        (k: string) =>
        (...args: unknown[]) =>
          g === chain.gen ? chain.impl[k]!(...args) : new Promise(() => {});
      return { getBlock: call("getBlock"), readContract: call("readContract"), getBalance: call("getBalance"), getTransactionReceipt: call("getTransactionReceipt") };
    },
  };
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

beforeEach(() => {
  vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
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
  vi.stubGlobal("ethereum", w);
  vi.stubGlobal("localStorage", {
    getItem: (k: string) => kept.get(k) ?? null,
    setItem: (k: string, x: string) => {
      kept.set(k, x);
      queueMicrotask(() => {
        for (const f of [...tabs]) f({ key: k });
      });
    },
  });
  // per tab, and never what holds a send: a new tab starts with none
  vi.stubGlobal("sessionStorage", { getItem: () => null, setItem: () => {} });
  vi.stubGlobal("addEventListener", (type: string, f: (e: { key: string | null }) => void) => {
    if (type === "storage") tabs.push(f);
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

/** A page load (a reload, or another tab): every module of ours afresh (localStorage is what carries over), the stand-ins above kept. */
async function load() {
  chain.gen++;
  vi.resetModules();
  const page = await import("../screens/draw");
  const panel = await import("../components/world-verify");
  const sends = await import("../sends");
  return { ...page, ...panel, ...sends };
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
/** The pending entries localStorage holds for a wallet on Ethereum, each read from its own text. */
const keptFor = (who: string) =>
  Object.values(JSON.parse(kept.get("hook.sends") ?? "{}") as Record<string, string>)
    .map((t) => JSON.parse(t) as { account: string; chainId: number; hash: string | null; status: string; kind: string })
    .filter((e) => e.chainId === 1 && e.account === who.toLowerCase() && e.status === "pending");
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
    const P = await load();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(page, "0.01");
    await elapse();
    let html = page.html();
    expect(html).toContain(HASH);
    expect(html).toContain("Check again");
    expect(html).toContain("Unlock: I checked my wallet");
    expect(html).not.toContain("after two minutes");
    expect(html).toMatch(/sent from this page before and not seen yet/);
    expect(offered(html, ENTER)).toBe(false);
    expect(offered(html, "Tip")).toBe(false);
    // pressed anyway (an old render): refused, the wallet never asked
    press(page, "Tip");
    await elapse();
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
    let P = await load();
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    lineOf(page, P.SentLine)!.unlock();
    await elapse(4000);
    expect(page.html()).toContain("unlocked on your word");
    expect(kept1(A)).toBeFalsy();
    page.unmount();
    P = await load();
    const again = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    expect(again.html()).not.toContain(HASH);
    expect(offered(again.html(), ENTER)).toBe(true);
  });

  it("another wallet's kept send does not lock this wallet; switching to the wallet that sent it locks again", async () => {
    const first = await tipped();
    first.unmount();
    w.account = B;
    const P = await load();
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

  it("a localStorage that throws: leaving the page and coming back in the same tab still keeps the lock, in memory", async () => {
    vi.stubGlobal("localStorage", {
      getItem: () => {
        throw new Error("SecurityError");
      },
      setItem: () => {
        throw new Error("QuotaExceededError");
      },
    });
    const first = await tipped();
    // the send is shown and locked as with any storage: the storage's failure is said nowhere
    expect(first.html()).toMatch(/sent, waiting for the network/);
    expect(first.html()).not.toContain('role="alert"');
    first.unmount();
    // the same modules (no reload): the page is drawn again
    const P = await import("../screens/draw");
    const page = mount(P.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    expect(page.html()).toContain(HASH);
    expect(offered(page.html(), ENTER)).toBe(false);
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
    const R = await load();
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
    const R = await load();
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
    const R = await load();
    const again = mount(R.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    expect(again.html()).not.toMatch(/cannot follow that request/);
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

  it("a send the wallet was asked for in another tab (no hash here): locked, said plainly, unlocked only on the person's word; a hash that arrives after that unlock locks again and says the wallet sent it", async () => {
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
    // tab 2: the wallet's request is not this page's to follow
    const T2 = await load();
    const two = mount(T2.DrawPage, { rec: REC, given: GIVEN });
    await elapse();
    type(two, "0.01");
    await elapse();
    let html = two.html();
    expect(html).toMatch(/This page cannot follow that request/);
    expect(offered(html, "Tip")).toBe(false);
    expect(offered(html, "Unlock: my wallet shows no request")).toBe(true);
    expect(html).toContain("check its activity first");
    // Tip pressed anyway (an old render): refused, the wallet never asked
    press(two, "Tip");
    await elapse();
    expect(w.sends).toBe(1);
    expect(two.html()).toMatch(/A send of this wallet has not resolved yet/);
    (elements(two.tree()).find((e) => e.type === T2.LostLine)!.props as { unlock: () => void }).unlock();
    await elapse();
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
  const LOST =
    "Before this page was reloaded your wallet was asked to confirm a claim. This page cannot follow that request any more: reject it in your wallet. If you already confirmed it, wait until your wallet shows it done.";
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
    await back.act().unlock();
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
    await back.act().unlock();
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
    P = await load();
    const back = await panelFor(P, A);
    const html = back.m.html();
    // the old page's wallet request cannot be followed here: said so, never "confirm it"; the unlock at once, with its words beside it
    expect(html).toContain(LOST);
    expect(html).not.toMatch(/confirm or reject it there/);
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
    P = await load();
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
    await p.act().unlock();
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
    await p.act().unlock();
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
    expect(html).not.toMatch(/still asking|asked to confirm|cannot follow that request/);
    expect(html).not.toContain(NO_REQUEST);
    expect(claimOn(html)).toBe(false);
    // the claim is held from before those reads: the new panel shows it, never Verify, and Verify pressed anyway asks the site nothing
    expect(verifyOn(html)).toBe(false);
    expect(html).toMatch(/being read on the chain before your wallet is asked/);
    await back.act().begin();
    expect(site).toHaveLength(1);
    free();
    await elapse(2000);
    // the unmounted panel's claim stops there: nothing is sent, and Claim comes back on the new panel
    expect(w.sends).toBe(0);
    expect(claimOn(back.m.html())).toBe(true);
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
