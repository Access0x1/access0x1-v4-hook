// THE CALENDAR: the date maths that a month, a day's status and the keyboard are built from. Known dates are checked against known weekdays
// (2026-06-09 is a Tuesday; 2024-02-01 is a Thursday and 2024 is a leap year), and every edge a calendar breaks on is walked: leap days, month
// ends, a year turning over, a grid that must keep its height.

import { describe, expect, it } from "vitest";

import { LIMITS } from "../lib/design";
import {
  KEYS,
  STATUS_WORDS,
  addDays,
  addMonths,
  dayLabel,
  daysInMonth,
  groupSlots,
  isKey,
  monthGrid,
  monthOf,
  monthTitle,
  moveFocus,
  parseYmd,
  statusOf,
  weekdayHeads,
  weekdayOf,
  ymd,
} from "../lib/calendar";

describe("dates are real calendar dates", () => {
  it("knows which dates exist (leap years included)", () => {
    expect(parseYmd("2024-02-29")).toEqual({ y: 2024, m: 2, d: 29 });
    expect(parseYmd("2023-02-29")).toBeNull();
    expect(parseYmd("2024-13-01")).toBeNull();
    expect(parseYmd("2024-04-31")).toBeNull();
    expect(parseYmd("24-01-01")).toBeNull();
    expect(parseYmd("2024-1-1")).toBeNull();
    expect(parseYmd("")).toBeNull();
    expect(daysInMonth(2024, 2)).toBe(29);
    expect(daysInMonth(2023, 2)).toBe(28);
    expect(daysInMonth(2026, 6)).toBe(30);
    expect(daysInMonth(2026, 12)).toBe(31);
    expect(ymd(2026, 6, 9)).toBe("2026-06-09");
  });

  it("knows the weekday (0 is Sunday) and says a day the way a person would", () => {
    expect(weekdayOf("2026-06-09")).toBe(2);
    expect(weekdayOf("2024-02-01")).toBe(4);
    expect(weekdayOf("2026-06-07")).toBe(0);
    expect(dayLabel("2026-06-09")).toBe("Tuesday 9 June 2026");
    expect(monthTitle(2024, 2)).toBe("February 2024");
    expect(() => weekdayOf("2023-02-29")).toThrow(/not a calendar date/);
  });

  it("adds days across month ends, leap days and a new year", () => {
    expect(addDays("2024-02-28", 1)).toBe("2024-02-29");
    expect(addDays("2024-02-28", 2)).toBe("2024-03-01");
    expect(addDays("2023-02-28", 1)).toBe("2023-03-01");
    expect(addDays("2023-12-31", 1)).toBe("2024-01-01");
    expect(addDays("2024-03-01", -1)).toBe("2024-02-29");
    expect(addDays("2026-06-09", 0)).toBe("2026-06-09");
  });

  it("adds months and keeps the day, or the last day of a shorter month", () => {
    expect(addMonths("2024-01-31", 1)).toBe("2024-02-29");
    expect(addMonths("2023-01-31", 1)).toBe("2023-02-28");
    expect(addMonths("2024-03-31", -1)).toBe("2024-02-29");
    expect(addMonths("2024-12-15", 1)).toBe("2025-01-15");
    expect(addMonths("2024-01-15", -1)).toBe("2023-12-15");
    expect(addMonths("2024-01-15", 13)).toBe("2025-02-15");
    expect(monthOf("2026-06-09")).toEqual({ y: 2026, m: 6 });
  });
});

describe("a month is six weeks of seven days", () => {
  it("February 2024 starts on a Thursday: a Monday-first grid begins on 29 January", () => {
    const grid = monthGrid(2024, 2, 1);
    expect(grid).toHaveLength(6);
    for (const week of grid) expect(week).toHaveLength(7);
    expect(grid[0]?.[0]?.ymd).toBe("2024-01-29");
    expect(grid[0]?.[3]).toEqual({ ymd: "2024-02-01", day: 1, inMonth: true });
    expect(grid[5]?.[6]?.ymd).toBe("2024-03-10");
    expect(grid.flat().filter((c) => c.inMonth)).toHaveLength(29);
  });

  it("a Sunday-first grid begins on 28 January and has the same number of days", () => {
    const grid = monthGrid(2024, 2, 0);
    expect(grid[0]?.[0]?.ymd).toBe("2024-01-28");
    expect(grid.flat().filter((c) => c.inMonth)).toHaveLength(29);
  });

  it("a month that starts on the first column still has six weeks (the height never changes)", () => {
    // 2026-06-01 is a Monday.
    const grid = monthGrid(2026, 6, 1);
    expect(grid).toHaveLength(6);
    expect(grid[0]?.[0]).toEqual({ ymd: "2026-06-01", day: 1, inMonth: true });
  });

  it("the column heads start on the chosen day", () => {
    expect(weekdayHeads(1).map((h) => h.short)).toEqual(["Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"]);
    expect(weekdayHeads(0)[0]?.name).toBe("Sunday");
  });
});

describe("the keyboard moves the way the ARIA grid pattern says", () => {
  it("arrows move a day or a week, across month ends", () => {
    expect(moveFocus("2026-06-09", "ArrowLeft")).toBe("2026-06-08");
    expect(moveFocus("2026-06-09", "ArrowRight")).toBe("2026-06-10");
    expect(moveFocus("2026-06-09", "ArrowUp")).toBe("2026-06-02");
    expect(moveFocus("2026-06-09", "ArrowDown")).toBe("2026-06-16");
    expect(moveFocus("2026-06-30", "ArrowRight")).toBe("2026-07-01");
    expect(moveFocus("2026-06-01", "ArrowLeft")).toBe("2026-05-31");
  });

  it("Home and End go to the ends of the week, whichever day the week starts on", () => {
    expect(moveFocus("2026-06-09", "Home", 1)).toBe("2026-06-08");
    expect(moveFocus("2026-06-09", "End", 1)).toBe("2026-06-14");
    expect(moveFocus("2026-06-09", "Home", 0)).toBe("2026-06-07");
    expect(moveFocus("2026-06-09", "End", 0)).toBe("2026-06-13");
    expect(moveFocus("2026-06-08", "Home", 1)).toBe("2026-06-08");
    expect(moveFocus("2026-06-14", "End", 1)).toBe("2026-06-14");
  });

  it("PageUp and PageDown move a month and keep the day when they can", () => {
    expect(moveFocus("2026-06-09", "PageDown")).toBe("2026-07-09");
    expect(moveFocus("2026-06-09", "PageUp")).toBe("2026-05-09");
    expect(moveFocus("2024-01-31", "PageDown")).toBe("2024-02-29");
  });

  it("knows which keys are its own", () => {
    expect(KEYS).toHaveLength(8);
    expect(isKey("ArrowLeft")).toBe(true);
    expect(isKey("Enter")).toBe(false);
  });
});

describe("what a day is", () => {
  const open = { status: "open", slots: ["09:00"] } as const;
  const today = "2026-06-09";

  it("past, closed, full or open: today itself is not past", () => {
    expect(statusOf("2026-06-08", today, open)).toBe("past");
    expect(statusOf("2026-06-09", today, open)).toBe("open");
    expect(statusOf("2026-06-10", today, undefined)).toBe("closed");
    expect(statusOf("2026-06-10", today, { status: "closed", slots: [] })).toBe("closed");
    expect(statusOf("2026-06-10", today, { status: "full", slots: [] })).toBe("full");
    expect(statusOf("2026-06-10", today, { status: "open", slots: [] })).toBe("full");
  });

  it("each status has words, so it is never colour alone", () => {
    for (const status of ["past", "closed", "full", "open"] as const) expect(STATUS_WORDS[status].length).toBeGreaterThan(0);
  });
});

describe("times are grouped by the part of the day, at most five shown", () => {
  it("splits morning, afternoon and evening and puts the rest behind 'more'", () => {
    const groups = groupSlots(["18:00", "09:00", "09:30", "10:00", "10:30", "11:00", "11:30", "13:00"]);
    expect(groups.map((g) => g.id)).toEqual(["morning", "afternoon", "evening"]);
    expect(groups[0]?.shown).toEqual(["09:00", "09:30", "10:00", "10:30", "11:00"]);
    expect(groups[0]?.more).toEqual(["11:30"]);
    expect(groups[1]?.shown).toEqual(["13:00"]);
    expect(groups[2]?.shown).toEqual(["18:00"]);
    for (const group of groups) expect(group.shown.length).toBeLessThanOrEqual(LIMITS.group);
  });

  it("noon is the afternoon, five is the evening, and an empty group is left out", () => {
    expect(groupSlots(["12:00", "17:00"]).map((g) => [g.id, g.shown])).toEqual([
      ["afternoon", ["12:00"]],
      ["evening", ["17:00"]],
    ]);
    expect(groupSlots([])).toEqual([]);
  });

  it("does not guess at labels it cannot read: one group, still at most five shown", () => {
    const groups = groupSlots(["Early", "Late", "Midday", "Evening", "Night", "Dawn"]);
    expect(groups).toHaveLength(1);
    expect(groups[0]?.id).toBe("times");
    expect(groups[0]?.shown).toHaveLength(5);
    expect(groups[0]?.more).toHaveLength(1);
  });
});
