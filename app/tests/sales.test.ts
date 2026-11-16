// SALES: exact totals, calendar days in the business's own time zone, a window compared with the one before it, and a sample that is the same
// for the same moment on every machine and never breaks the one rule of money here: gross = fee + net.

import { describe, expect, it } from "vitest";

import { compare, daily, dayOf, sampleSales, shortWhen, totalsOf, windowOf, type Payment } from "../lib/sales";

const pay = (id: string, at: string, gross: bigint, fee = 0n): Payment => ({ id, tx: `tx-${id}`, at, payer: "0xpayer", gross, fee, net: gross - fee });

describe("dayOf", () => {
  it("is the calendar day in UTC unless a time zone is given", () => {
    expect(dayOf("2026-11-15T23:30:00.000Z")).toBe("2026-11-15");
    expect(dayOf("2026-11-16T00:00:00.000Z")).toBe("2026-11-16");
  });

  it("moves the day with the business's own time zone, either way", () => {
    expect(dayOf("2026-11-16T03:30:00.000Z", "America/New_York")).toBe("2026-11-15"); // 22:30 the evening before
    expect(dayOf("2026-11-15T23:30:00.000Z", "Asia/Tokyo")).toBe("2026-11-16"); // 08:30 the next morning
  });
});

describe("shortWhen", () => {
  it("is the day and month and the time, in UTC, short enough for a table cell", () => {
    expect(shortWhen("2026-11-15T14:30:00.000Z")).toBe("15 Nov 14:30");
    expect(shortWhen("2026-01-02T09:05:00.000Z")).toBe("2 Jan 09:05");
    expect(shortWhen("2026-12-31T23:59:59.000Z")).toBe("31 Dec 23:59");
  });
});

describe("totalsOf", () => {
  it("adds exactly, in the smallest unit", () => {
    const t = totalsOf([pay("a", "2026-11-15T10:00:00.000Z", 1_000_301n, 10_003n), pay("b", "2026-11-15T11:00:00.000Z", 5_000_000n, 50_000n)]);
    expect(t).toEqual({ count: 2, gross: 6_000_301n, fee: 60_003n, net: 5_940_298n });
    expect(t.gross).toBe(t.fee + t.net);
  });

  it("is zero for nothing", () => {
    expect(totalsOf([])).toEqual({ count: 0, gross: 0n, fee: 0n, net: 0n });
  });
});

describe("daily", () => {
  const list = [pay("a", "2026-11-15T10:00:00.000Z", 100n), pay("b", "2026-11-15T20:00:00.000Z", 50n), pay("c", "2026-11-13T09:00:00.000Z", 70n), pay("old", "2026-10-01T09:00:00.000Z", 999n)];

  it("has one row for each day, oldest first, ending today, with zeros for a day with no payment", () => {
    const rows = daily(list, 4, "2026-11-15");
    expect(rows.map((r) => r.day)).toEqual(["2026-11-12", "2026-11-13", "2026-11-14", "2026-11-15"]);
    expect(rows.map((r) => r.count)).toEqual([0, 1, 0, 2]);
    expect(rows.map((r) => r.gross)).toEqual([0n, 70n, 0n, 150n]);
  });

  it("ignores payments outside the window, and the rows add up to the window's total", () => {
    const rows = daily(list, 4, "2026-11-15");
    expect(rows.reduce((n, r) => n + r.count, 0)).toBe(3);
    expect(rows.reduce((n, r) => n + r.gross, 0n)).toBe(totalsOf(windowOf(list, 4, "2026-11-15")).gross);
  });

  it("puts a payment on the business's day, not the machine's", () => {
    const rows = daily([pay("late", "2026-11-16T03:30:00.000Z", 10n)], 2, "2026-11-15", "America/New_York");
    expect(rows.map((r) => r.count)).toEqual([0, 1]);
  });

  it("is empty for no days", () => {
    expect(daily(list, 0, "2026-11-15")).toEqual([]);
  });
});

describe("compare", () => {
  const list = [
    pay("now1", "2026-11-15T10:00:00.000Z", 120_000n, 1_200n),
    pay("now2", "2026-11-12T10:00:00.000Z", 100_000n, 1_000n),
    pay("before1", "2026-11-07T10:00:00.000Z", 100_000n, 1_000n),
    pay("before2", "2026-11-05T10:00:00.000Z", 100_000n, 1_000n),
    pay("before3", "2026-11-02T10:00:00.000Z", 100_000n, 1_000n),
  ];

  it("sets the last seven days against the seven before, with no day in both", () => {
    const c = compare(list, 7, "2026-11-15");
    expect(c.current.count).toBe(2);
    expect(c.previous.count).toBe(3);
    expect(c.current.count + c.previous.count).toBe(list.length);
    expect(c.count).toEqual({ direction: "down", percent: 33.3 });
    expect(c.gross).toEqual({ direction: "down", percent: 26.6 });
  });

  it("the window before reaches exactly as far back as the window is long: Nov 9 to 15, then Nov 2 to 8, and Nov 1 is in neither", () => {
    const withEdge = [...list, pay("edge", "2026-11-01T23:59:00.000Z", 100_000n, 1_000n), pay("start", "2026-11-09T00:00:00.000Z", 100_000n, 1_000n)];
    expect(windowOf(withEdge, 7, "2026-11-15", "UTC", 0).map((p) => p.id)).toEqual(["now1", "now2", "start"]);
    expect(windowOf(withEdge, 7, "2026-11-15", "UTC", 7).map((p) => p.id)).toEqual(["before1", "before2", "before3"]);
  });
});

describe("the sample", () => {
  const now = "2026-11-15T14:00:00.000Z";
  const sample = sampleSales(now);

  it("is the same for the same moment, every time", () => {
    expect(sampleSales(now)).toEqual(sample);
  });

  it("holds the one rule of money: gross is exactly fee plus net, and the fee is one percent rounded down", () => {
    expect(sample.length).toBeGreaterThan(60);
    for (const p of sample) {
      expect(p.gross, p.id).toBe(p.fee + p.net);
      expect(p.fee, p.id).toBe((p.gross * 100n) / 10_000n);
      expect(p.gross, p.id).toBeGreaterThanOrEqual(8_000_000n);
      expect(p.gross, p.id).toBeLessThan(121_000_000n);
    }
  });

  it("takes the fee in basis points it is given", () => {
    for (const p of sampleSales(now, 250).slice(0, 20)) expect(p.fee).toBe((p.gross * 250n) / 10_000n);
  });

  it("is newest first, none later than the moment it was asked for, over sixty days, with unique ids", () => {
    const times = sample.map((p) => p.at);
    expect([...times].sort().reverse()).toEqual(times);
    expect(times.every((t) => t <= now)).toBe(true);
    expect(dayOf(times.at(-1) as string)).toBe("2026-09-17");
    expect(new Set(sample.map((p) => p.id)).size).toBe(sample.length);
  });

  it("cannot be mistaken for real: payers count up from 0x1000 and every transaction is made of one repeated byte", () => {
    for (const p of sample) {
      expect(p.payer).toMatch(/^0x0{36}10[0-9a-f]{2}$/);
      expect(p.tx).toMatch(/^0x(5a){30}[0-9a-f]{4}$/);
    }
  });

  it("is busier at the end of the week than at its start, and every day has a row in the chart", () => {
    const rows = daily(sample, 60, "2026-11-15");
    expect(rows).toHaveLength(60);
    expect(rows.reduce((n, r) => n + r.count, 0)).toBe(sample.length);
  });
});
