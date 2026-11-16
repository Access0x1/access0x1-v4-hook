// A DELIVERY: the four steps, a problem that stops the line, the words for an arrival time, and the merchant's board. Times are checked in
// three time zones (a clock that reads the machine's zone passes on one laptop and fails on another).

import { describe, expect, it } from "vitest";

import { LIMITS } from "../lib/design";
import { COLUMNS, STEPS, board, clock, columnOf, etaWords, furthest, isDelivered, percentDone, timeline, type DeliveryEvent } from "../lib/delivery";

const at = (hhmm: string) => `2026-06-09T${hhmm}:00Z`;
const placed: DeliveryEvent = { step: "placed", at: at("13:00") };
const preparing: DeliveryEvent = { step: "preparing", at: at("13:10") };
const onTheWay: DeliveryEvent = { step: "on-the-way", at: at("13:40") };
const delivered: DeliveryEvent = { step: "delivered", at: at("14:05") };
const states = (events: DeliveryEvent[], problem: { note: string } | null = null) => timeline(events, problem).map((s) => s.state);

describe("the four steps", () => {
  it("are in order, and four: placed, being prepared, on the way, delivered", () => {
    expect(STEPS.map((s) => s.id)).toEqual(["placed", "preparing", "on-the-way", "delivered"]);
  });

  it("with nothing yet, the first is the one to come; as steps happen, the next is current", () => {
    expect(states([])).toEqual(["current", "upcoming", "upcoming", "upcoming"]);
    expect(states([placed])).toEqual(["done", "current", "upcoming", "upcoming"]);
    expect(states([placed, preparing])).toEqual(["done", "done", "current", "upcoming"]);
    expect(states([placed, preparing, onTheWay])).toEqual(["done", "done", "done", "current"]);
  });

  it("when it is delivered every step is done and none is current", () => {
    expect(states([placed, preparing, onTheWay, delivered])).toEqual(["done", "done", "done", "done"]);
    expect(isDelivered([placed, preparing, onTheWay, delivered])).toBe(true);
    expect(isDelivered([placed])).toBe(false);
  });

  it("a step that was skipped in the records is still done once a later one happened, and has no time of its own", () => {
    const result = timeline([onTheWay]);
    expect(result.map((s) => s.state)).toEqual(["done", "done", "done", "current"]);
    expect(result[0]?.at).toBeUndefined();
    expect(result[2]?.at).toBe(onTheWay.at);
  });

  it("events given out of order give the same answer (the furthest step decides)", () => {
    expect(furthest([onTheWay, placed, preparing])).toBe(2);
    expect(states([onTheWay, placed, preparing])).toEqual(["done", "done", "done", "current"]);
  });

  it("a problem stops the line: the step it stopped before says so and nothing after it claims to be next", () => {
    expect(states([placed], { note: "The shop is closed" })).toEqual(["done", "problem", "upcoming", "upcoming"]);
    expect(states([placed, preparing, onTheWay], { note: "Nobody answered the door" })).toEqual(["done", "done", "done", "problem"]);
    expect(states([placed, preparing, onTheWay, delivered], { note: "ignored once delivered" })).toEqual(["done", "done", "done", "done"]);
  });

  it("the percentage is of the steps done: 0, 25, 50, 75, 100", () => {
    expect(percentDone([])).toBe(0);
    expect(percentDone([placed])).toBe(25);
    expect(percentDone([placed, preparing])).toBe(50);
    expect(percentDone([placed, preparing, onTheWay])).toBe(75);
    expect(percentDone([placed, preparing, onTheWay, delivered])).toBe(100);
  });
});

describe("times are written for a person, in the business's own zone", () => {
  it("reads the same clock in three zones and never shows 24:xx", () => {
    expect(clock("2026-06-09T14:20:00Z")).toBe("14:20");
    expect(clock("2026-06-09T14:20:00Z", "America/New_York")).toBe("10:20");
    expect(clock("2026-06-09T14:20:00Z", "Europe/Madrid")).toBe("16:20");
    expect(clock("2026-06-09T00:05:00Z")).toBe("00:05");
    expect(clock("2026-06-09T23:59:00Z")).toBe("23:59");
  });

  it("says when it arrives, how long that is, and what to expect at each stage", () => {
    const now = at("14:00");
    expect(etaWords({ eta: at("14:12"), now })).toEqual({ headline: "About 14:12", detail: "In about 12 minutes." });
    expect(etaWords({ eta: at("14:01"), now })).toEqual({ headline: "About 14:01", detail: "In about 1 minute." });
    expect(etaWords({ eta: at("13:55"), now })).toEqual({ headline: "Due at 13:55", detail: "It should be with you now." });
    expect(etaWords({ eta: null, now }).headline).toBe("No arrival time yet");
    expect(etaWords({ eta: at("14:12"), now, delivered: at("14:05") })).toEqual({ headline: "Delivered at 14:05", detail: "It has arrived." });
    expect(etaWords({ eta: at("14:12"), now, timeZone: "America/New_York" }).headline).toBe("About 10:12");
  });
});

describe("the merchant's board", () => {
  it("has five columns at most, every one present even when empty", () => {
    expect(COLUMNS.length).toBeLessThanOrEqual(LIMITS.group);
    expect(board([]).map((c) => c.id)).toEqual(["new", "preparing", "on-the-way", "delivered", "problem"]);
  });

  it("puts an order where its furthest step puts it, and a problem wins", () => {
    expect(columnOf({ events: [] })).toBe("new");
    expect(columnOf({ events: [placed] })).toBe("new");
    expect(columnOf({ events: [placed, preparing] })).toBe("preparing");
    expect(columnOf({ events: [placed, preparing, onTheWay] })).toBe("on-the-way");
    expect(columnOf({ events: [placed, preparing, onTheWay, delivered] })).toBe("delivered");
    expect(columnOf({ events: [placed, preparing], problem: { note: "Out of stock" } })).toBe("problem");
  });

  it("groups orders by column, keeping the order they were given in", () => {
    const orders = [
      { id: "a", events: [placed] },
      { id: "b", events: [placed, preparing] },
      { id: "c", events: [placed] },
      { id: "d", events: [placed], problem: { note: "x" } },
    ];
    const grouped = board(orders);
    expect(grouped.find((c) => c.id === "new")?.orders.map((o) => o.id)).toEqual(["a", "c"]);
    expect(grouped.find((c) => c.id === "preparing")?.orders.map((o) => o.id)).toEqual(["b"]);
    expect(grouped.find((c) => c.id === "problem")?.orders.map((o) => o.id)).toEqual(["d"]);
    expect(grouped.flatMap((c) => c.orders)).toHaveLength(4);
  });
});
