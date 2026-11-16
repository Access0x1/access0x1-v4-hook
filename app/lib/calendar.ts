// THE CALENDAR, AS PURE FUNCTIONS. Dates are calendar dates ("2026-06-09") in the business's own time zone, and a time is a slot label the app
// supplies ("09:30"): nothing here reads a clock or a time zone, so a month is the same month on every machine and a test can walk every path.
// The component (components/kit/calendar.tsx) only draws what these functions decide.
//
//   - A month is always six weeks of seven days, so the grid never changes height when the month changes.
//   - A day is open (it has times), full (it was open and has none left), closed, or past. Each is said in words, never by colour alone.
//   - The keyboard works the way the ARIA grid pattern says: arrows move a day or a week, Home and End the ends of the week, PageUp and
//     PageDown a month. Moving past the end of a month moves the month.
//   - Times are grouped by the part of the day and shown at most five at a time (Miller); the rest are one press away.

export type Ymd = string;
export type DayInfo = { status: "open" | "full" | "closed"; slots: readonly string[]; note?: string };
export type DayStatus = "past" | "closed" | "full" | "open";

export const WEEKDAYS = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"] as const;
export const MONTHS = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"] as const;

export const daysInMonth = (y: number, m: number): number => new Date(Date.UTC(y, m, 0)).getUTCDate();

export const ymd = (y: number, m: number, d: number): Ymd => `${String(y).padStart(4, "0")}-${String(m).padStart(2, "0")}-${String(d).padStart(2, "0")}`;

/** A real calendar date or null: "2023-02-29" is not one. */
export function parseYmd(value: string): { y: number; m: number; d: number } | null {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value);
  if (!match) return null;
  const y = Number(match[1]);
  const m = Number(match[2]);
  const d = Number(match[3]);
  if (m < 1 || m > 12 || d < 1 || d > daysInMonth(y, m)) return null;
  return { y, m, d };
}

const must = (value: Ymd) => {
  const parsed = parseYmd(value);
  if (!parsed) throw new Error(`not a calendar date: ${value}`);
  return parsed;
};

/** 0 is Sunday. */
export const weekdayOf = (value: Ymd): number => {
  const { y, m, d } = must(value);
  return new Date(Date.UTC(y, m - 1, d)).getUTCDay();
};

export function addDays(value: Ymd, days: number): Ymd {
  const { y, m, d } = must(value);
  const next = new Date(Date.UTC(y, m - 1, d + days));
  return ymd(next.getUTCFullYear(), next.getUTCMonth() + 1, next.getUTCDate());
}

/** The same day in another month, or its last day when that month is shorter (31 January plus a month is the 29th of February in a leap year). */
export function addMonths(value: Ymd, months: number): Ymd {
  const { y, m, d } = must(value);
  const index = y * 12 + (m - 1) + months;
  const ny = Math.floor(index / 12);
  const nm = (index % 12 + 12) % 12 + 1;
  return ymd(ny, nm, Math.min(d, daysInMonth(ny, nm)));
}

export const monthOf = (value: Ymd): { y: number; m: number } => {
  const { y, m } = must(value);
  return { y, m };
};

export const monthTitle = (y: number, m: number): string => `${MONTHS[m - 1]} ${y}`;

/** "Tuesday 9 June 2026": what a screen reader says for a day. */
export const dayLabel = (value: Ymd): string => {
  const { y, m, d } = must(value);
  return `${WEEKDAYS[weekdayOf(value)]} ${d} ${MONTHS[m - 1]} ${y}`;
};

/** The column heads, starting on `weekStart` (1 is Monday, 0 is Sunday). */
export function weekdayHeads(weekStart: 0 | 1 = 1): { name: string; short: string }[] {
  return Array.from({ length: 7 }, (_, i) => {
    const name = WEEKDAYS[(weekStart + i) % 7] as string;
    return { name, short: name.slice(0, 2) };
  });
}

export type Cell = { ymd: Ymd; day: number; inMonth: boolean };

/** Six weeks of seven days that contain the month, so the grid keeps its height from month to month. */
export function monthGrid(y: number, m: number, weekStart: 0 | 1 = 1): Cell[][] {
  const first = ymd(y, m, 1);
  const lead = (weekdayOf(first) - weekStart + 7) % 7;
  const start = addDays(first, -lead);
  return Array.from({ length: 6 }, (_, week) =>
    Array.from({ length: 7 }, (_, day) => {
      const value = addDays(start, week * 7 + day);
      const p = must(value);
      return { ymd: value, day: p.d, inMonth: p.y === y && p.m === m };
    }),
  );
}

export type Key = "ArrowLeft" | "ArrowRight" | "ArrowUp" | "ArrowDown" | "Home" | "End" | "PageUp" | "PageDown";
export const KEYS: readonly Key[] = ["ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown", "Home", "End", "PageUp", "PageDown"];
export const isKey = (value: string): value is Key => (KEYS as readonly string[]).includes(value);

/** Where the focus goes from `value` when `key` is pressed (the ARIA grid pattern). */
export function moveFocus(value: Ymd, key: Key, weekStart: 0 | 1 = 1): Ymd {
  const inWeek = (weekdayOf(value) - weekStart + 7) % 7;
  switch (key) {
    case "ArrowLeft":
      return addDays(value, -1);
    case "ArrowRight":
      return addDays(value, 1);
    case "ArrowUp":
      return addDays(value, -7);
    case "ArrowDown":
      return addDays(value, 7);
    case "Home":
      return addDays(value, -inWeek);
    case "End":
      return addDays(value, 6 - inWeek);
    case "PageUp":
      return addMonths(value, -1);
    case "PageDown":
      return addMonths(value, 1);
  }
}

/** What a day is: past, closed (or not listed), full (open but with no time left), or open. */
export function statusOf(value: Ymd, today: Ymd, info?: DayInfo): DayStatus {
  if (value < today) return "past";
  if (!info || info.status === "closed") return "closed";
  if (info.status === "full" || info.slots.length === 0) return "full";
  return "open";
}

/** The words for a day's status, said beside the date (never colour alone). */
export const STATUS_WORDS: Record<DayStatus, string> = { past: "in the past", closed: "closed", full: "fully booked", open: "available" };

export type SlotGroup = { id: "morning" | "afternoon" | "evening" | "times"; title: string; shown: string[]; more: string[] };
const SHOWN = 5;

/**
 * Times grouped by the part of the day (before noon, noon to five, after five), at most five shown in each and the rest in `more`. A label
 * that is not "HH:MM" puts every time in one group, because a grouping that guesses is wrong more often than none.
 */
export function groupSlots(slots: readonly string[]): SlotGroup[] {
  const sorted = [...slots].sort();
  const hours = sorted.map((s) => /^(\d{2}):(\d{2})$/.exec(s)?.[1]);
  const split = (id: SlotGroup["id"], title: string, list: string[]): SlotGroup | null => (list.length === 0 ? null : { id, title, shown: list.slice(0, SHOWN), more: list.slice(SHOWN) });
  if (hours.some((h) => h === undefined)) return [split("times", "Times", sorted)].filter((g): g is SlotGroup => g !== null);
  const part = (from: number, to: number) => sorted.filter((_, i) => Number(hours[i]) >= from && Number(hours[i]) < to);
  return [split("morning", "Morning", part(0, 12)), split("afternoon", "Afternoon", part(12, 17)), split("evening", "Evening", part(17, 24))].filter((g): g is SlotGroup => g !== null);
}
