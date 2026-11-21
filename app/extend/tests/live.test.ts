// LIVE READINGS (owner, 2026-11-21: "we cannot have a lazy app that never has fresh prices"). The poller behind every pool page: it reads
// again on a clock while the tab is visible, at once on a press or when the tab comes back, never two reads at once, never an older answer
// over a newer one, nothing after it is stopped. And the words: the live line, a failed re-read over an older reading.

import { readFileSync } from "node:fs";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { LIVE_EVERY_MS, liveLine, liveWords, poller, readFailedWords, spanWords } from "../live";
import { sampleView, type PoolView } from "../pool-view";

/** A load whose answers the test hands out one at a time, in any order. */
function controlled() {
  const pending: { resolve: (v: number) => void; reject: (e: unknown) => void }[] = [];
  let calls = 0;
  const load = () =>
    new Promise<number>((resolve, reject) => {
      calls++;
      pending.push({ resolve, reject });
    });
  return { load, pending, calls: () => calls };
}

describe("the poller", () => {
  beforeEach(() => vi.useFakeTimers());
  afterEach(() => vi.useRealTimers());

  it("reads at start, then again `every` ms after each read ends, not before", async () => {
    const c = controlled();
    const seen: number[] = [];
    const p = poller({ load: c.load, every: 12_000, onValue: (v) => seen.push(v), onError: () => {}, visible: () => true });
    p.start();
    expect(c.calls()).toBe(1);
    await vi.advanceTimersByTimeAsync(30_000); // the first read has not ended: no second read, however long
    expect(c.calls()).toBe(1);
    c.pending[0]!.resolve(1);
    await vi.advanceTimersByTimeAsync(0);
    expect(seen).toEqual([1]);
    await vi.advanceTimersByTimeAsync(11_999);
    expect(c.calls()).toBe(1);
    await vi.advanceTimersByTimeAsync(1);
    expect(c.calls()).toBe(2);
    p.stop();
  });

  it("a press while a read runs gives exactly one more read after it, never two at once", async () => {
    const c = controlled();
    const p = poller({ load: c.load, every: 12_000, onValue: () => {}, onError: () => {}, visible: () => true });
    p.start();
    p.now();
    p.now();
    expect(c.calls()).toBe(1);
    c.pending[0]!.resolve(1);
    await vi.advanceTimersByTimeAsync(0);
    expect(c.calls()).toBe(2);
    c.pending[1]!.resolve(2);
    await vi.advanceTimersByTimeAsync(0);
    expect(c.calls()).toBe(2); // the next is the timer's
    await vi.advanceTimersByTimeAsync(12_000);
    expect(c.calls()).toBe(3);
    p.stop();
  });

  it("a press between reads reads at once and starts the clock again from that read", async () => {
    const c = controlled();
    const p = poller({ load: c.load, every: 12_000, onValue: () => {}, onError: () => {}, visible: () => true });
    p.start();
    c.pending[0]!.resolve(1);
    await vi.advanceTimersByTimeAsync(5_000);
    p.now();
    expect(c.calls()).toBe(2);
    c.pending[1]!.resolve(2);
    await vi.advanceTimersByTimeAsync(11_999);
    expect(c.calls()).toBe(2);
    await vi.advanceTimersByTimeAsync(1);
    expect(c.calls()).toBe(3);
    p.stop();
  });

  it("a hidden tab is not read on the clock; it is read at once when it comes back", async () => {
    const c = controlled();
    let visible = true;
    const p = poller({ load: c.load, every: 12_000, onValue: () => {}, onError: () => {}, visible: () => visible });
    p.start();
    c.pending[0]!.resolve(1);
    await vi.advanceTimersByTimeAsync(0);
    visible = false;
    await vi.advanceTimersByTimeAsync(60_000);
    expect(c.calls()).toBe(1);
    visible = true;
    p.now(); // what the page does on visibilitychange
    expect(c.calls()).toBe(2);
    p.stop();
  });

  it("a failed read is said and the clock goes on; the next answer is used", async () => {
    const c = controlled();
    const seen: number[] = [];
    const errors: string[] = [];
    const p = poller({ load: c.load, every: 12_000, onValue: (v) => seen.push(v), onError: (e) => errors.push(String(e)), visible: () => true });
    p.start();
    c.pending[0]!.reject(new Error("node down"));
    await vi.advanceTimersByTimeAsync(0);
    expect(errors).toEqual(["Error: node down"]);
    await vi.advanceTimersByTimeAsync(12_000);
    c.pending[1]!.resolve(7);
    await vi.advanceTimersByTimeAsync(0);
    expect(seen).toEqual([7]);
    p.stop();
  });

  it("after stop nothing is read and a late answer is dropped", async () => {
    const c = controlled();
    const seen: number[] = [];
    const p = poller({ load: c.load, every: 12_000, onValue: (v) => seen.push(v), onError: () => {}, visible: () => true });
    p.start();
    p.stop();
    c.pending[0]!.resolve(1);
    await vi.advanceTimersByTimeAsync(60_000);
    p.now();
    expect(seen).toEqual([]);
    expect(c.calls()).toBe(1);
  });

  it("started again after a stop, it reads at once and never uses an answer begun before the stop, whenever it lands", async () => {
    const c = controlled();
    const seen: number[] = [];
    const p = poller({ load: c.load, every: 12_000, onValue: (v) => seen.push(v), onError: () => {}, visible: () => true });
    p.start();
    p.stop();
    p.start();
    expect(c.calls()).toBe(2); // the old read does not hold the new one back
    c.pending[0]!.resolve(1); // the answer from before the stop lands late
    await vi.advanceTimersByTimeAsync(0);
    expect(seen).toEqual([]);
    c.pending[1]!.resolve(2);
    await vi.advanceTimersByTimeAsync(0);
    expect(seen).toEqual([2]);
    await vi.advanceTimersByTimeAsync(12_000); // and the clock runs from the new read, once
    expect(c.calls()).toBe(3);
    p.stop();
  });

  it("reads every 12 seconds on the pages", () => {
    expect(LIVE_EVERY_MS).toBe(12_000);
  });
});

describe("the live words", () => {
  it("spans in words, exact to the second under an hour", () => {
    expect(spanWords(0)).toBe("0 s");
    expect(spanWords(45)).toBe("45 s");
    expect(spanWords(725)).toBe("12 min 5 s");
    expect(spanWords(11_863n)).toBe("3 h 17 min 43 s");
    expect(spanWords(172_800)).toBe("48 h");
    expect(spanWords(86_429)).toBe("24 h 29 s");
    expect(spanWords(-1)).toBe("unknown");
  });

  it("the live line names the block, how long ago, Chainlink's age at that block and the pool's limit", () => {
    const w = liveWords({ block: 68_429_417n, sinceSeconds: 3, priceAge: 4767n, maxAge: 172_800, every: 12_000 });
    expect(w).toBe(
      "Live: read at block 68429417, 3 s ago, and again every 12 s. Chainlink's price was 1 h 19 min 27 s old at that block; the hook takes it up to 48 h old.",
    );
    expect(liveWords({ block: 1n, sinceSeconds: 0, priceAge: null, maxAge: 172_800, every: 12_000 })).toContain("Chainlink gave no usable price at that block");
  });

  it("a failed re-read over an older reading says which block is shown", () => {
    expect(readFailedWords("node down", null)).toBe("node down");
    expect(readFailedWords("node down", 68_429_417n)).toBe("The newest reading failed (node down); what you see is from block 68429417. It reads again on its own.");
  });
});

describe("the live line from one reading", () => {
  const NOW = 1_795_267_922n;
  /** A read (not sample) view at block 68,429,417, Chainlink's price `ago` seconds old at that block's time. */
  const read = (ago: bigint): PoolView => {
    const v = sampleView();
    return {
      ...v,
      sample: false,
      block: 68_429_417n,
      now: { ...v.now, value: NOW },
      settings: { ...v.settings, value: { ...v.settings.value, maxAge: 172_800 } },
      ref: { ...v.ref, value: { ...v.ref.value, updatedAt: NOW - ago } },
    };
  };
  const READ_AT = 1_795_267_925_000; // ms, the browser's clock when the reading returned

  it("counts whole seconds since the reading, never below 0, and Chainlink's age at the read block", () => {
    expect(liveLine(read(4767n), READ_AT, READ_AT + 12_400)).toBe(
      "Live: read at block 68429417, 12 s ago, and again every 12 s. Chainlink's price was 1 h 19 min 27 s old at that block; the hook takes it up to 48 h old.",
    );
    expect(liveLine(read(0n), READ_AT, READ_AT - 2_000)).toContain("read at block 68429417, 0 s ago");
  });

  it("an old price is said as old, past the hook's limit", () => {
    expect(liveLine(read(172_801n), READ_AT, READ_AT)).toContain("Chainlink's price was 48 h 1 s old at that block; the hook takes it up to 48 h old.");
  });

  it("nothing live for the sample, before the first reading, or before the page has a clock", () => {
    expect(liveLine(sampleView(), READ_AT, READ_AT)).toBeNull();
    expect(liveLine(null, READ_AT, READ_AT)).toBeNull();
    expect(liveLine(read(1n), null, READ_AT)).toBeNull();
    expect(liveLine(read(1n), READ_AT, null)).toBeNull();
  });
});

describe("the pages read on their own", () => {
  const read = (p: string) => readFileSync(join(__dirname, "..", p), "utf8");

  it("the live line is the component's only words", () => {
    const src = read("components/live-line.tsx");
    expect(src).toContain("const words = liveLine(view, readAt, now);");
    expect(src).toContain("setInterval(() => setNow(Date.now()), 1000)");
  });

  it("usePool reads through the poller, on the clock, and at once when the tab comes back, the window regains focus or the network returns", () => {
    const src = read("use-pool.ts");
    expect(src).toContain("every: LIVE_EVERY_MS");
    expect(src).toContain('document.addEventListener("visibilitychange", onVisible)');
    expect(src).toContain('window.addEventListener("focus", wake)');
    expect(src).toContain('window.addEventListener("online", wake)');
    expect(src).toContain("p.stop();");
    expect(src).toMatch(/const refresh = useCallback\(\(\) => reader\.current\?\.now\(\), \[\]\);/);
    // a failed re-read keeps the older reading on the page, and says so
    expect(src).toContain("setProblem(readFailedWords(message, shown.current));");
    expect(src).toContain('if (shown.current === null) setStatus("failed");');
  });

  it("every page that reads the pool shows the live line", () => {
    for (const page of ["screens/home.tsx", "screens/money.tsx", "screens/pool.tsx", "screens/curators.tsx", "screens/sign.tsx"]) {
      expect(read(page), page).toContain("<LiveLine view={view} readAt={readAt} />");
    }
  });
});
