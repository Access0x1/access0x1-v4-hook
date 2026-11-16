// SALES, AS PURE FUNCTIONS: what a payment is, the days a window of payments spans, the totals and how they compare with the window before, and a
// sample set of payments for a page that has no real ones. The pages that show money (the Overview and Sales) draw what these decide; the reads
// that fetch real payments (the chain, The Graph) are lib/sales-source.ts and only produce `Payment`s.
//
//   - Every amount is an integer of the token's smallest unit (lib/money.ts), so a total is exact. gross = fee + net, always.
//   - A day is a calendar day in the business's own time zone, passed in; nothing here reads the machine's zone.
//   - The sample is the same for the same moment on every machine (no randomness the clock or the machine can change), and is only ever shown
//     with the Sample data tag.

import { addDays, weekdayOf, type Ymd } from "./calendar";
import { change, type Change } from "./money";

/** One payment through the router, in the token's smallest unit. `at` is ISO 8601, UTC. */
export type Payment = { id: string; tx: string; at: string; payer: string; gross: bigint; fee: bigint; net: bigint };
export type Asset = { symbol: string; decimals: number };
export type SalesSource = "sample" | "chain" | "graph";
/** Payments, where they came from, and what the page says about that (always shown: a number's source is part of the number). */
export type Snapshot = { source: SalesSource; payments: Payment[]; asset: Asset; note: string; block?: string; /** Why the chosen source could not be read, when it could not: there are then no payments, and the page says why. */ error?: string };

/** A payment as it crosses from the server to the browser: the amounts as digits (a bigint is not something every browser part is sent). */
export type PaymentRow = Omit<Payment, "gross" | "fee" | "net"> & { gross: string; fee: string; net: string };
export const toRow = (p: Payment): PaymentRow => ({ ...p, gross: p.gross.toString(), fee: p.fee.toString(), net: p.net.toString() });

/** The calendar day (YYYY-MM-DD) of a moment, in a time zone (UTC when none is given). */
export const dayOf = (iso: string, timeZone = "UTC"): Ymd => new Intl.DateTimeFormat("en-CA", { timeZone, year: "numeric", month: "2-digit", day: "2-digit" }).format(new Date(iso));

const MONTH_SHORT = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"] as const;

/** "15 Nov 14:30": a moment short enough for a table cell, in UTC (the full moment, with its zone, is in the cell's title and the side panel). */
export const shortWhen = (iso: string): string => `${Number(iso.slice(8, 10))} ${MONTH_SHORT[Number(iso.slice(5, 7)) - 1]} ${iso.slice(11, 16)}`;

export type Totals = { count: number; gross: bigint; fee: bigint; net: bigint };
export const emptyTotals = (): Totals => ({ count: 0, gross: 0n, fee: 0n, net: 0n });

export function totalsOf(payments: readonly Payment[]): Totals {
  return payments.reduce<Totals>((sum, p) => ({ count: sum.count + 1, gross: sum.gross + p.gross, fee: sum.fee + p.fee, net: sum.net + p.net }), emptyTotals());
}

export type DayRow = Totals & { day: Ymd };

/** One row for each of the last `days` days ending `today` (oldest first), a day with no payment a row of zeros, so a chart has no gaps. */
export function daily(payments: readonly Payment[], days: number, today: Ymd, timeZone = "UTC"): DayRow[] {
  const rows: DayRow[] = Array.from({ length: Math.max(0, days) }, (_, i) => ({ day: addDays(today, i - (days - 1)), ...emptyTotals() }));
  const at = new Map(rows.map((row, i) => [row.day, i] as const));
  for (const p of payments) {
    const i = at.get(dayOf(p.at, timeZone));
    const row = i === undefined ? undefined : rows[i];
    if (row) {
      row.count += 1;
      row.gross += p.gross;
      row.fee += p.fee;
      row.net += p.net;
    }
  }
  return rows;
}

/** The payments of the `days` days ending `offset` days before `today` (offset 0 is the last `days` days, offset `days` the same length before). */
export function windowOf(payments: readonly Payment[], days: number, today: Ymd, timeZone = "UTC", offset = 0): Payment[] {
  const last = addDays(today, -offset);
  const first = addDays(last, -(days - 1));
  return payments.filter((p) => {
    const day = dayOf(p.at, timeZone);
    return day >= first && day <= last;
  });
}

export type Comparison = { current: Totals; previous: Totals; count: Change; gross: Change; net: Change; fee: Change };

/** The last `days` days against the `days` days just before them. */
export function compare(payments: readonly Payment[], days: number, today: Ymd, timeZone = "UTC"): Comparison {
  const current = totalsOf(windowOf(payments, days, today, timeZone, 0));
  const previous = totalsOf(windowOf(payments, days, today, timeZone, days));
  return { current, previous, count: change(BigInt(current.count), BigInt(previous.count)), gross: change(current.gross, previous.gross), net: change(current.net, previous.net), fee: change(current.fee, previous.fee) };
}

// ---- the sample -------------------------------------------------------------------------------------------------------------------------

/** A small deterministic generator (the same seed always gives the same run), so the sample never changes between renders. */
function lcg(seed: number): () => number {
  let state = seed >>> 0;
  return () => {
    state = (Math.imul(state, 1664525) + 1013904223) >>> 0;
    return state / 2 ** 32;
  };
}

/** Twelve fictional payers: the addresses count up from 0x1000, so none can be mistaken for a real one. */
const SAMPLE_PAYERS = Array.from({ length: 12 }, (_, i) => `0x${(0x1000 + i).toString(16).padStart(40, "0")}`);

/** The share of a typical day's payments for each weekday, Sunday first: quiet at the start of the week, busiest at its end. */
const WEEKDAY_WEIGHT = [0.6, 0.8, 0.9, 1, 1.1, 1.4, 1.5] as const;

/**
 * Sixty days of payments ending `now`, newest first. The platform fee is `feeBps` basis points of each payment (default 100, one percent, the
 * router's rate at the time of the record). A payment is never later than `now`, so today's count grows as the day does.
 */
export function sampleSales(now: string, feeBps = 100): Payment[] {
  const today = dayOf(now);
  const rand = lcg(20261115);
  const out: Payment[] = [];
  let n = 0;
  for (let back = 59; back >= 0; back--) {
    const day = addDays(today, -back);
    const weight = WEEKDAY_WEIGHT[weekdayOf(day)] ?? 1;
    const trend = 0.7 + ((60 - back) / 60) * 0.6; // the business grows a little over the two months
    const count = Math.round(rand() * 2 + weight * trend * 2);
    for (let k = 0; k < count; k++) {
      const minute = 9 * 60 + Math.floor(rand() * 11 * 60);
      const at = `${day}T${String(Math.floor(minute / 60)).padStart(2, "0")}:${String(minute % 60).padStart(2, "0")}:00.000Z`;
      const dollars = 8 + Math.floor(rand() * 112);
      const cents = Math.floor(rand() * 100);
      const gross = BigInt(dollars) * 1_000_000n + BigInt(cents) * 10_000n;
      const fee = (gross * BigInt(feeBps)) / 10_000n;
      const payer = SAMPLE_PAYERS[Math.floor(rand() * SAMPLE_PAYERS.length)] as string;
      n += 1;
      if (at <= now) out.push({ id: `P-${1000 + n}`, tx: `0x${"5a".repeat(30)}${n.toString(16).padStart(4, "0")}`, at, payer, gross, fee, net: gross - fee });
    }
  }
  return out.sort((a, b) => b.at.localeCompare(a.at) || b.id.localeCompare(a.id));
}
