// THE OVERVIEW'S WORDS AND NUMBERS: a change said as news (good or bad depending on what is wanted), the chart's points written out, the orders
// counted by stage, and the day's agenda marked done, next and later from the time in the business's own zone.

import { describe, expect, it } from "vitest";

import { agendaOf, minutesOf, minutesOfDay } from "../lib/agenda";
import { board } from "../lib/delivery";
import { change } from "../lib/money";
import { axisUsd, moneyChart, openOrders, shortDay, sparkOf, stageCounts, statChange } from "../lib/overview";
import { SAMPLE_BOOKINGS, sampleOrders } from "../lib/sample";
import { daily, sampleSales } from "../lib/sales";

describe("statChange", () => {
  it("is good news when something wanted goes up and bad when it goes down", () => {
    expect(statChange(change(112_500n, 100_000n), "the 7 days before")).toEqual({ direction: "up", short: "12.5%", words: "Up 12.5% on the 7 days before", tone: "good" });
    expect(statChange(change(80_000n, 100_000n), "the 7 days before")).toMatchObject({ direction: "down", short: "20%", tone: "bad" });
  });

  it("reverses for something that should fall (a failure count)", () => {
    expect(statChange(change(80_000n, 100_000n), "before", "less").tone).toBe("good");
    expect(statChange(change(112_500n, 100_000n), "before", "less").tone).toBe("bad");
    expect(statChange(change(3n, 0n), "before", "less").tone).toBe("bad");
  });

  it("says no change plainly, and calls a rise from nothing new", () => {
    expect(statChange(change(5n, 5n), "before")).toMatchObject({ direction: "flat", short: "No change", tone: "neutral" });
    expect(statChange(change(5n, 0n), "before")).toMatchObject({ direction: "new", short: "New", tone: "good" });
  });
});

describe("shortDay", () => {
  it("names the weekday, the day and the month: Sunday 15 November 2026", () => {
    expect(shortDay("2026-11-15")).toBe("Sun 15 Nov");
    expect(shortDay("2026-01-01")).toBe("Thu 1 Jan");
    expect(shortDay("2026-12-31")).toBe("Thu 31 Dec");
  });
});

describe("moneyChart", () => {
  const rows = daily(sampleSales("2026-11-15T14:00:00.000Z"), 7, "2026-11-15");
  const data = moneyChart(rows, 6);

  it("has a point for every day, with the number plain and the text a person reads", () => {
    expect(data).toHaveLength(7);
    expect(data.at(-1)?.label).toBe("Sun 15 Nov");
    expect(data.at(-1)?.short).toBe("15");
    data.forEach((d, i) => {
      expect(d.value).toBeCloseTo(Number(rows[i]?.gross) / 1e6, 6);
      expect(d.text).toMatch(/^\$[\d,]+\.\d\d · \d+ payments?$/);
    });
  });

  it("says one payment and no payments in the right words", () => {
    const one = moneyChart([{ day: "2026-11-15", count: 1, gross: 5_000_000n, fee: 50_000n, net: 4_950_000n }], 6)[0];
    expect(one?.text).toBe("$5.00 · 1 payment");
    expect(moneyChart([{ day: "2026-11-14", count: 0, gross: 0n, fee: 0n, net: 0n }], 6)[0]?.text).toBe("$0.00 · 0 payments");
  });
});

describe("axisUsd and sparkOf", () => {
  it("writes an axis in whole dollars and a small one in cents", () => {
    expect([0, 250, 1000, 12.5, 2, 0.5, 1_250_000].map(axisUsd)).toEqual(["$0", "$250", "$1,000", "$13", "$2", "$0.50", "$1,250,000"]);
  });

  it("takes the daily numbers as plain numbers for a sparkline", () => {
    const rows = [
      { day: "2026-11-14", count: 2, gross: 3_000_000n, fee: 30_000n, net: 2_970_000n },
      { day: "2026-11-15", count: 1, gross: 500_000n, fee: 5_000n, net: 495_000n },
    ];
    expect(sparkOf(rows, 6)).toEqual([3, 0.5]);
    expect(sparkOf(rows, 6, "count")).toEqual([2, 1]);
    expect(sparkOf(rows, 6, "net")).toEqual([2.97, 0.495]);
  });
});

describe("the orders by stage", () => {
  const orders = sampleOrders("2026-11-15T14:00:00.000Z");

  it("has all five stages, a count for each, and the bars drawn against the largest", () => {
    const counts = stageCounts(orders);
    expect(counts.map((c) => c.id)).toEqual(["new", "preparing", "on-the-way", "delivered", "problem"]);
    expect(counts.map((c) => c.count)).toEqual([1, 1, 1, 1, 1]);
    expect(counts.every((c) => c.share === 100)).toBe(true);
    expect(counts.find((c) => c.id === "problem")?.tone).toBe("bad");
    expect(stageCounts([])).toEqual(counts.map((c) => ({ ...c, count: 0, share: 0 })));
  });

  it("counts the orders still open as every order that is not delivered, a problem included", () => {
    expect(openOrders(orders)).toBe(4);
    expect(openOrders([])).toBe(0);
    expect(board(orders).reduce((n, c) => n + c.orders.length, 0)).toBe(orders.length);
  });
});

describe("the agenda", () => {
  it("reads minutes of the day in a time zone, and a time of day as minutes", () => {
    expect(minutesOfDay("2026-11-15T14:30:00.000Z")).toBe(870);
    expect(minutesOfDay("2026-11-15T14:30:00.000Z", "America/New_York")).toBe(9 * 60 + 30);
    expect(minutesOf("09:30")).toBe(570);
    expect(minutesOf("24:00")).toBeNull();
    expect(minutesOf("9:30")).toBeNull();
    expect(minutesOf("noon")).toBeNull();
  });

  it("marks what is done, the next one, and what comes later, in time order", () => {
    const got = agendaOf(SAMPLE_BOOKINGS, 14 * 60);
    expect(got.map((b) => [b.time, b.state])).toEqual([["09:00", "done"], ["10:30", "done"], ["12:00", "done"], ["14:30", "next"], ["16:00", "later"]]);
  });

  it("has no next one before the day starts but the first, and none after it ends", () => {
    expect(agendaOf(SAMPLE_BOOKINGS, 0).map((b) => b.state)).toEqual(["next", "later", "later", "later", "later"]);
    expect(agendaOf(SAMPLE_BOOKINGS, 23 * 60).map((b) => b.state)).toEqual(["done", "done", "done", "done", "done"]);
  });

  it("treats a booking at exactly the time it is now as the next one, not done", () => {
    expect(agendaOf(SAMPLE_BOOKINGS, 14 * 60 + 30).map((b) => b.state)).toEqual(["done", "done", "done", "next", "later"]);
  });

  it("puts bookings in order even if they were given out of order, and drops one with no valid time", () => {
    const messy = [SAMPLE_BOOKINGS[3], { id: "x", time: "bad", customer: "?", service: "?" }, SAMPLE_BOOKINGS[0]].filter(Boolean) as typeof SAMPLE_BOOKINGS[number][];
    expect(agendaOf(messy, 600).map((b) => b.time)).toEqual(["09:00", "14:30"]);
  });
});
