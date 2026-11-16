// TODAY'S AGENDA, AS PURE FUNCTIONS: which of the day's bookings are done, which is next and which come later, from the time it is in the business's own
// time zone. The panel (components/kit/side-panel.tsx Agenda) only draws it.

export type Booking = { id: string; time: string; customer: string; service: string };
export type AgendaState = "done" | "next" | "later";

/** Minutes since midnight in a time zone (UTC when none is given). */
export function minutesOfDay(iso: string, timeZone = "UTC"): number {
  const parts = new Intl.DateTimeFormat("en-GB", { hour: "2-digit", minute: "2-digit", hourCycle: "h23", timeZone }).formatToParts(new Date(iso));
  const get = (type: string) => Number(parts.find((p) => p.type === type)?.value ?? 0);
  return get("hour") * 60 + get("minute");
}

/** "09:30" as minutes (570), or null for a time that is not one. */
export function minutesOf(time: string): number | null {
  const m = /^([01]\d|2[0-3]):([0-5]\d)$/.exec(time);
  return m ? Number(m[1]) * 60 + Number(m[2]) : null;
}

/** The bookings in time order, each with its state: before now is done, the first at or after now is next, the rest are later. */
export function agendaOf(bookings: readonly Booking[], nowMinutes: number): (Booking & { state: AgendaState })[] {
  const ordered = [...bookings].filter((b) => minutesOf(b.time) !== null).sort((a, b) => (minutesOf(a.time) as number) - (minutesOf(b.time) as number));
  let nextSeen = false;
  return ordered.map((b) => {
    if ((minutesOf(b.time) as number) < nowMinutes) return { ...b, state: "done" as const };
    if (!nextSeen) {
      nextSeen = true;
      return { ...b, state: "next" as const };
    }
    return { ...b, state: "later" as const };
  });
}
