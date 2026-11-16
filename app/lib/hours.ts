// OPENING HOURS, AS PURE FUNCTIONS: whether a day's hours make sense, the times a customer can book inside them, the calendar those hours make over the next
// weeks, and the sentence that says them. The editor and the calendar (components/kit/hours.tsx) only draw what these decide, so changing an hour changes
// the calendar because both read the same functions.
//
//   - A week is seven days indexed by weekday number, 0 for Sunday (the same as lib/calendar.ts), and shown Monday first.
//   - A day is closed, or open from one time to a later one, for at least one booking (30 minutes), times written as 24-hour HH:MM.
//   - A booking can start at any step (30 minutes) from the opening time as long as it can finish by closing time.

import { minutesOf } from "./agenda";
import { addDays, weekdayOf, type DayInfo, type Ymd } from "./calendar";

export type DayHours = { open: boolean; from: string; to: string };
export type WeekHours = readonly [DayHours, DayHours, DayHours, DayHours, DayHours, DayHours, DayHours];

export const STEP = 30;
/** Weekday numbers in the order a week is shown: Monday first. */
export const DISPLAY_ORDER = [1, 2, 3, 4, 5, 6, 0] as const;
export const DAY_NAMES = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"] as const;
const SHORT = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"] as const;

const weekday = (from: string, to: string): DayHours => ({ open: true, from, to });
export const DEFAULT_HOURS: WeekHours = [
  { open: false, from: "09:00", to: "17:00" },
  weekday("09:00", "18:00"),
  weekday("09:00", "18:00"),
  weekday("09:00", "18:00"),
  weekday("09:00", "18:00"),
  weekday("09:00", "18:00"),
  weekday("09:00", "13:00"),
];

/** What is wrong with a day's hours, in words, or null when they are fine (a closed day is always fine). */
export function validateDay(day: DayHours): string | null {
  if (!day.open) return null;
  const from = minutesOf(day.from);
  const to = minutesOf(day.to);
  if (from === null || to === null) return "Set both times.";
  if (to <= from) return "Closing time must be after opening time.";
  if (to - from < STEP) return `Be open for at least ${STEP} minutes.`;
  return null;
}

/** Every first time of the day a booking can start: at each step from opening while it can still finish by closing. Nothing for a closed or invalid day. */
export function slotsFor(day: DayHours, step = STEP): string[] {
  if (!day.open || validateDay(day) !== null) return [];
  const from = minutesOf(day.from) as number;
  const to = minutesOf(day.to) as number;
  const slots: string[] = [];
  for (let t = from; t + step <= to; t += step) slots.push(`${String(Math.floor(t / 60)).padStart(2, "0")}:${String(t % 60).padStart(2, "0")}`);
  return slots;
}

/** The days that are fully booked in the sample: the 3rd, 10th, 17th, 24th and 31st of a month, so the calendar shows a ring somewhere. */
export const sampleFullDays = (today: Ymd, days = 45): Set<Ymd> => new Set(Array.from({ length: days }, (_, i) => addDays(today, i)).filter((d) => Number(d.slice(8)) % 7 === 3));

/** The calendar these hours make: for each of the next `days` days from `today`, closed, fully booked, or open with its times. */
export function availabilityFrom(hours: WeekHours, today: Ymd, days = 45, full: ReadonlySet<Ymd> = new Set()): Record<Ymd, DayInfo> {
  const out: Record<Ymd, DayInfo> = {};
  for (let i = 0; i < days; i++) {
    const day = addDays(today, i);
    const week = hours[weekdayOf(day)] as DayHours;
    const slots = slotsFor(week);
    if (!week.open || slots.length === 0) out[day] = { status: "closed", slots: [] };
    else if (full.has(day)) out[day] = { status: "full", slots: [] };
    else out[day] = { status: "open", slots };
  }
  return out;
}

/** "Mon–Fri 09:00–18:00; Sat 09:00–13:00; closed Sun": runs of days with the same hours together, Monday first. */
export function weekSummary(hours: WeekHours): string {
  type Run = { days: number[]; key: string; open: boolean; label: string };
  const runs: Run[] = [];
  for (const d of DISPLAY_ORDER) {
    const h = hours[d] as DayHours;
    const open = h.open && validateDay(h) === null;
    const key = open ? `${h.from}–${h.to}` : "closed";
    const last = runs.at(-1);
    if (last && last.key === key) last.days.push(d);
    else runs.push({ days: [d], key, open, label: key });
  }
  const name = (r: Run) => (r.days.length === 1 ? SHORT[r.days[0] as number] : r.days.length === 2 ? `${SHORT[r.days[0] as number]} and ${SHORT[r.days[1] as number]}` : `${SHORT[r.days[0] as number]}–${SHORT[r.days.at(-1) as number]}`);
  const opens = runs.filter((r) => r.open).map((r) => `${name(r)} ${r.label}`);
  const closed = runs.filter((r) => !r.open).map(name);
  const parts = [...opens, ...(closed.length > 0 ? [`closed ${closed.join(", ")}`] : [])];
  return parts.length === 0 ? "No hours set." : parts.join("; ");
}

/** The words for one date: its weekday's hours, or that it is closed. */
export function hoursWords(hours: WeekHours, day: Ymd): string {
  const h = hours[weekdayOf(day)] as DayHours;
  return h.open && validateDay(h) === null ? `Open ${h.from}–${h.to}` : `Closed on ${DAY_NAMES[weekdayOf(day)]}s`;
}
