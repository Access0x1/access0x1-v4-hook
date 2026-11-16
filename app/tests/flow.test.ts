// FLOWS AND FEEDBACK: the keys of a roving list, where a person is in a few steps, the notices that come and go, and what a plan costs by the month or the year.

import { describe, expect, it } from "vitest";

import { FREE_MONTHS, MAX_TOASTS, dismissToast, planPrice, pushToast, stepStates, stepWords, toastMs, yearlyCents, type Toast } from "../lib/flow";
import { moveIndex } from "../lib/roving";

describe("moveIndex", () => {
  it("moves to the next and the previous with the keys of the axis, wrapping round the ends", () => {
    expect(moveIndex(0, "ArrowRight", 3)).toBe(1);
    expect(moveIndex(2, "ArrowRight", 3)).toBe(0);
    expect(moveIndex(0, "ArrowLeft", 3)).toBe(2);
    expect(moveIndex(1, "ArrowDown", 3, "y")).toBe(2);
    expect(moveIndex(0, "ArrowUp", 3, "y")).toBe(2);
  });

  it("goes to the ends with Home and End on either axis", () => {
    for (const axis of ["x", "y"] as const) {
      expect(moveIndex(1, "Home", 4, axis)).toBe(0);
      expect(moveIndex(1, "End", 4, axis)).toBe(3);
    }
  });

  it("leaves a key that is not for this axis alone (null: it goes through)", () => {
    expect(moveIndex(1, "ArrowDown", 3, "x")).toBeNull();
    expect(moveIndex(1, "ArrowRight", 3, "y")).toBeNull();
    expect(moveIndex(1, "Enter", 3)).toBeNull();
    expect(moveIndex(1, "a", 3, "y")).toBeNull();
  });

  it("stays at zero for an empty list", () => {
    expect(moveIndex(0, "ArrowRight", 0)).toBe(0);
    expect(moveIndex(0, "End", 0)).toBe(0);
    expect(moveIndex(0, "Enter", 0)).toBeNull();
  });
});

describe("steps", () => {
  it("marks what is before the current step done and what is after it upcoming", () => {
    expect(stepStates(4, 0)).toEqual(["current", "upcoming", "upcoming", "upcoming"]);
    expect(stepStates(4, 2)).toEqual(["done", "done", "current", "upcoming"]);
    expect(stepStates(4, 3)).toEqual(["done", "done", "done", "current"]);
  });

  it("keeps the current step inside the steps", () => {
    expect(stepStates(3, 9)).toEqual(["done", "done", "current"]);
    expect(stepStates(3, -2)).toEqual(["current", "upcoming", "upcoming"]);
    expect(stepStates(0, 0)).toEqual([]);
  });

  it("says where you are in words", () => {
    expect(stepWords(1, 4, "Pick a time")).toBe("Step 2 of 4: Pick a time");
    expect(stepWords(9, 4, "Pay")).toBe("Step 4 of 4: Pay");
  });
});

describe("toasts", () => {
  const t = (id: number, tone: Toast["tone"] = "ok", text = "Saved."): Toast => ({ id, tone, text });

  it("adds at the end and never keeps more than three, dropping the oldest", () => {
    let list: Toast[] = [];
    for (let i = 1; i <= MAX_TOASTS + 2; i++) list = pushToast(list, t(i));
    expect(list.map((x) => x.id)).toEqual([3, 4, 5]);
  });

  it("dismisses one by its id and leaves the rest, and does not change the list it was given", () => {
    const list = [t(1), t(2), t(3)];
    expect(dismissToast(list, 2).map((x) => x.id)).toEqual([1, 3]);
    expect(dismissToast(list, 9)).toEqual(list);
    expect(list).toHaveLength(3);
  });

  it("stays long enough to read, longer for a problem, and longer for more words", () => {
    expect(toastMs(t(1, "ok", "Saved."))).toBe(6000);
    expect(toastMs(t(1, "bad", "That did not save."))).toBe(10_000);
    expect(toastMs(t(1, "info", "x".repeat(200)))).toBe(16_000);
  });
});

describe("plans", () => {
  it("charges a month for a month, and ten months for a year (two free), and says so exactly", () => {
    expect(FREE_MONTHS).toBe(2);
    expect(yearlyCents(2900)).toBe(29_000);
    expect(planPrice({ monthlyCents: 2900 }, "monthly")).toEqual({ chargeCents: 2900, every: "month", perMonthCents: 2900 });
    expect(planPrice({ monthlyCents: 2900 }, "yearly")).toEqual({ chargeCents: 29_000, every: "year", perMonthCents: 2417 });
  });

  it("rounds the cost by the month to the nearest cent, half up, and never invents a cent", () => {
    expect(planPrice({ monthlyCents: 1200 }, "yearly").perMonthCents).toBe(1000);
    expect(planPrice({ monthlyCents: 1900 }, "yearly").perMonthCents).toBe(1583);
    expect(planPrice({ monthlyCents: 100 }, "yearly").perMonthCents).toBe(83);
    for (const monthly of [100, 900, 1900, 2900, 5900, 24_900]) {
      const { chargeCents, perMonthCents } = planPrice({ monthlyCents: monthly }, "yearly");
      expect(Math.abs(perMonthCents * 12 - chargeCents)).toBeLessThanOrEqual(6);
    }
  });
});
