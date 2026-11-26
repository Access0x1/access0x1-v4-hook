// LIVE READINGS (owner, 2026-11-21: "chainlink must always be available. we cannot have a lazy app that never has fresh prices"). A page
// read the pool and Chainlink's price once, when it opened, and again only on a press; left open, it showed a price and a gap the chain had
// moved past. Now every page that shows a pool reads it again every LIVE_EVERY_MS while the tab is visible, at once when the tab comes back
// (or the window regains focus, or the network returns), and at once on a press. The money page still reads the head again before it
// builds any call (screens/money.tsx `mayJoin`), so what is sent never rests on a timer's reading.
//
// Measured 2026-11-21 at Unichain Sepolia block 68,429,417 (tools: cast, 60 rounds of each feed): ETH/USD updates on a move of about 0.5%
// (gaps from 30 s to 19,171 s), USDC/USD every 86,402 s to 86,429 s (its heartbeat). The hook takes the OLDER of the two times
// (ChainlinkSource.price) and accepts up to maxAge 172,800 s: twice the slowest feed's heartbeat, so one missed update still leaves the price
// live. extend/tests/live.test.ts holds the rules below.

import { priceAge, type PoolView } from "./pool-view";

/** How often a visible page reads the chain again: Unichain makes a block a second, and Chainlink's fastest move was 30 s apart. */
export const LIVE_EVERY_MS = 12_000;

export type Poller = {
  /** Read now, then again `every` ms after each read ends. */
  start(): void;
  /** Read now (a press, the tab came back); a read already running is followed by one more, never by two at once. */
  now(): void;
  /** No more reads; a read still running is dropped when it ends. */
  stop(): void;
};

export type PollerOptions<T> = {
  load: () => Promise<T>;
  every: number;
  onValue: (value: T, at: number) => void;
  onError: (error: unknown, at: number) => void;
  /** Whether the page is in view: a hidden tab is not read on the timer (it is read at once when it comes back). */
  visible: () => boolean;
  clock?: () => number;
  setTimer?: (f: () => void, ms: number) => unknown;
  clearTimer?: (t: unknown) => void;
};

/**
 * One reader per page: never two reads at once (so answers arrive in the order the reads began), the next timed read `every` ms after the
 * last one ended (a slow network never stacks reads), nothing read on the clock while the tab is hidden, and an answer to a read begun
 * before a stop never used, even after a start again (each stop opens a new generation; a read carries the generation it began in).
 */
export function poller<T>(o: PollerOptions<T>): Poller {
  const clock = o.clock ?? Date.now;
  const setTimer = o.setTimer ?? ((f: () => void, ms: number) => setTimeout(f, ms));
  const clearTimer = o.clearTimer ?? ((t: unknown) => clearTimeout(t as ReturnType<typeof setTimeout>));
  let timer: unknown = null;
  let running = false;
  let again = false;
  let stopped = true;
  let gen = 0;

  const schedule = () => {
    if (timer !== null) clearTimer(timer);
    timer = stopped ? null : setTimer(tick, o.every);
  };
  const tick = () => {
    timer = null;
    if (stopped) return;
    if (!o.visible()) return schedule();
    read();
  };
  const read = () => {
    if (stopped) return;
    if (running) {
      again = true;
      return;
    }
    running = true;
    const g = gen;
    o.load().then(
      (v) => finish(g, () => o.onValue(v, clock())),
      (e: unknown) => finish(g, () => o.onError(e, clock())),
    );
  };
  const finish = (g: number, use: () => void) => {
    if (g !== gen) return; // begun before a stop: dropped, and it no longer holds the reader
    running = false;
    use();
    if (again) {
      again = false;
      read();
      return;
    }
    schedule();
  };

  return {
    start() {
      if (!stopped) return;
      stopped = false;
      read();
    },
    now() {
      if (stopped) return;
      if (timer !== null) {
        clearTimer(timer);
        timer = null;
      }
      read();
    },
    stop() {
      stopped = true;
      gen++;
      running = false;
      again = false;
      if (timer !== null) clearTimer(timer);
      timer = null;
    },
  };
}

/** The words for a failed read: with nothing shown yet, the failure; with an older reading shown, that it is older and from which block.
 *  Twenty-second review: one true thing beside the page's Read again button, never also "it reads again on its own". */
export function readFailedWords(message: string, shownBlock: bigint | null): string {
  if (shownBlock === null) return message;
  return `The newest reading failed (${message}); what you see is from block ${shownBlock.toString()}.`;
}

/** A span of seconds in words, exact to the second under an hour: "45 s", "12 min 5 s", "3 h 17 min 43 s", "48 h". */
export function spanWords(seconds: bigint | number): string {
  const s = Number(seconds);
  if (!Number.isFinite(s) || s < 0) return "unknown";
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  const r = Math.floor(s % 60);
  const parts = [h ? `${h} h` : "", m ? `${m} min` : "", r || (!h && !m) ? `${r} s` : ""].filter(Boolean);
  return parts.join(" ");
}

/** The live line's words, from one reading: the block, how long ago it returned, Chainlink's age at that block against the pool's limit. */
export function liveWords(a: { block: bigint; sinceSeconds: number; priceAge: bigint | null; maxAge: number; every: number }): string {
  const price =
    a.priceAge === null
      ? "Chainlink gave no usable price at that block"
      : `Chainlink's price was ${spanWords(a.priceAge)} old at that block; the hook takes it up to ${spanWords(a.maxAge)} old`;
  return `Live: read at block ${a.block.toString()}, ${spanWords(a.sinceSeconds)} ago, and again every ${spanWords(a.every / 1000)}. ${price}.`;
}

/** The live line for one reading at the browser time `now` (ms), or null when nothing live is shown: the sample, nothing read yet, no clock. */
export function liveLine(view: PoolView | null, readAt: number | null, now: number | null): string | null {
  if (!view || view.sample || readAt === null || now === null) return null;
  const age = priceAge(view);
  return liveWords({ block: view.block, sinceSeconds: Math.max(0, Math.round((now - readAt) / 1000)), priceAge: age.age, maxAge: age.maxAge, every: LIVE_EVERY_MS });
}
