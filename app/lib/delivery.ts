// A DELIVERY, AS PURE FUNCTIONS: which of the four steps is done, which is next, when a problem stopped it, what the arrival time says, and which
// column of the merchant's board an order sits in. The components (components/kit/delivery.tsx) only draw what these decide.
//
//   - Four steps, in order: placed, being prepared, on the way, delivered. A step is done, current (the next one), upcoming, or a problem.
//   - A problem stops the line: the step it stopped before says so, and nothing after it claims to be next.
//   - Times are written for a person (14:20) in the business's own time zone, which is passed in; nothing here reads the machine's zone.
//   - There is no map: an address, a time and a courier, and a picture as proof. A map tile server learns where people are, and the kit has no remote host.
//   - The merchant's board has five columns at most (Miller): new, preparing, on the way, delivered, and a problem.

export const STEPS = [
  { id: "placed", label: "Order placed" },
  { id: "preparing", label: "Being prepared" },
  { id: "on-the-way", label: "On the way" },
  { id: "delivered", label: "Delivered" },
] as const;
export type StepId = (typeof STEPS)[number]["id"];
export type StepState = "done" | "current" | "upcoming" | "problem";

/** A step that happened, with the time it did (ISO 8601, UTC). */
export type DeliveryEvent = { step: StepId; at: string };
/** What stopped the delivery, in words a customer can read. */
export type Problem = { note: string } | null;

export type TimelineStep = { id: StepId; label: string; state: StepState; at?: string };

const indexOf = (id: StepId): number => STEPS.findIndex((s) => s.id === id);

/** The furthest step that has happened, as an index into STEPS, or -1 when nothing has. */
export function furthest(events: readonly DeliveryEvent[]): number {
  return events.reduce((best, e) => Math.max(best, indexOf(e.step)), -1);
}

/** The four steps and the state of each. Every step up to the furthest one is done, even when its own event was not recorded. */
export function timeline(events: readonly DeliveryEvent[], problem: Problem = null): TimelineStep[] {
  const f = furthest(events);
  const finished = f === STEPS.length - 1;
  return STEPS.map((step, i) => {
    const at = events.find((e) => e.step === step.id)?.at;
    let state: StepState;
    if (i <= f) state = "done";
    else if (i === f + 1 && !finished) state = problem ? "problem" : "current";
    else state = "upcoming";
    return at ? { id: step.id, label: step.label, state, at } : { id: step.id, label: step.label, state };
  });
}

export const isDelivered = (events: readonly DeliveryEvent[]): boolean => furthest(events) === STEPS.length - 1;

/** How far along, as a whole percentage of the steps done: nothing 0, placed 25, delivered 100. */
export const percentDone = (events: readonly DeliveryEvent[]): number => Math.round(((furthest(events) + 1) / STEPS.length) * 100);

/** "14:20" in the given time zone (UTC when none is given), 24-hour, so it reads the same everywhere. */
export function clock(iso: string, timeZone = "UTC"): string {
  const parts = new Intl.DateTimeFormat("en-GB", { hour: "2-digit", minute: "2-digit", hourCycle: "h23", timeZone }).formatToParts(new Date(iso));
  const get = (type: string) => parts.find((p) => p.type === type)?.value ?? "00";
  return `${get("hour")}:${get("minute")}`;
}

/** What the arrival time says: a headline and a detail, or "No arrival time yet". Delivered orders say when. */
export function etaWords(input: { eta: string | null; now: string; delivered?: string | null; timeZone?: string }): { headline: string; detail: string } {
  const tz = input.timeZone ?? "UTC";
  if (input.delivered) return { headline: `Delivered at ${clock(input.delivered, tz)}`, detail: "It has arrived." };
  if (!input.eta) return { headline: "No arrival time yet", detail: "The time appears when the courier has the order." };
  const minutes = Math.round((new Date(input.eta).getTime() - new Date(input.now).getTime()) / 60000);
  if (minutes <= 0) return { headline: `Due at ${clock(input.eta, tz)}`, detail: "It should be with you now." };
  return { headline: `About ${clock(input.eta, tz)}`, detail: minutes === 1 ? "In about 1 minute." : `In about ${minutes} minutes.` };
}

export const COLUMNS = [
  { id: "new", title: "New" },
  { id: "preparing", title: "Preparing" },
  { id: "on-the-way", title: "On the way" },
  { id: "delivered", title: "Delivered" },
  { id: "problem", title: "Problem" },
] as const;
export type ColumnId = (typeof COLUMNS)[number]["id"];

export type Order = { id: string; customer: string; items: string; events: readonly DeliveryEvent[]; problem?: Problem };

/** The board column an order sits in: a problem wins; else the furthest step it has reached. */
export function columnOf(order: Pick<Order, "events" | "problem">): ColumnId {
  if (order.problem) return "problem";
  const f = furthest(order.events);
  return f <= 0 ? "new" : (STEPS[f]?.id as ColumnId);
}

/** The orders in each column, in the order given, and every column present even when empty. */
export function board<T extends Pick<Order, "events" | "problem">>(orders: readonly T[]): { id: ColumnId; title: string; orders: T[] }[] {
  return COLUMNS.map((c) => ({ id: c.id, title: c.title, orders: orders.filter((o) => columnOf(o) === c.id) }));
}

/** The step that would come next for an order, or null when it is already delivered. */
export function nextStep(events: readonly DeliveryEvent[]): StepId | null {
  const f = furthest(events);
  return f + 1 < STEPS.length ? ((STEPS[f + 1] as (typeof STEPS)[number]).id) : null;
}

/** What the merchant's button says to take an order to a step. */
export const STEP_ACTION: Record<StepId, string> = {
  placed: "Mark as placed",
  preparing: "Start preparing",
  "on-the-way": "Send it out",
  delivered: "Mark as delivered",
};
