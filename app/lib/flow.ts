// THE SMALL LOGIC OF FLOWS AND FEEDBACK, AS PURE FUNCTIONS: where a person is in a few steps, the notices that come and go, and what a plan costs by the month
// or the year. The parts that show them (components/kit/steps.tsx, toast.tsx, plans.tsx) only draw what these decide.

// ---- steps: where you are in a few ----------------------------------------------------------------------------------------------------------

export type StepState = "done" | "current" | "upcoming";

/** The state of each of `count` steps when the person is on step `current` (counted from zero): before it done, it current, after it upcoming. `current` is kept inside the steps. */
export function stepStates(count: number, current: number): StepState[] {
  const at = Math.min(Math.max(0, Math.floor(current)), Math.max(0, count - 1));
  return Array.from({ length: Math.max(0, count) }, (_, i) => (i < at ? "done" : i === at ? "current" : "upcoming"));
}

/** "Step 2 of 4: Pick a time": where the person is, in words that do not depend on the picture. */
export const stepWords = (current: number, count: number, title: string): string => `Step ${Math.min(Math.max(0, current), Math.max(0, count - 1)) + 1} of ${count}: ${title}`;

// ---- toasts: notices that come and go -------------------------------------------------------------------------------------------------------

export type Toast = { id: number; tone: "ok" | "info" | "bad"; text: string };
export const MAX_TOASTS = 3;

/** A new notice at the end, and never more than three at once: the oldest goes first. */
export const pushToast = (list: readonly Toast[], toast: Toast): Toast[] => [...list, toast].slice(-MAX_TOASTS);
export const dismissToast = (list: readonly Toast[], id: number): Toast[] => list.filter((t) => t.id !== id);

/** How long a notice stays, in milliseconds: long enough to read twice, and longer when it is about something that went wrong. */
export const toastMs = (toast: Pick<Toast, "tone" | "text">): number => Math.max(toast.tone === "bad" ? 10_000 : 6_000, toast.text.length * 80);

// ---- plans: what a plan costs ---------------------------------------------------------------------------------------------------------------

export type Plan = { id: string; name: string; monthlyCents: number; points: readonly string[]; recommended?: boolean };
export type Billing = "monthly" | "yearly";
/** A year costs ten months: two months free, and the page says exactly that. */
export const FREE_MONTHS = 2;
export const yearlyCents = (monthlyCents: number): number => monthlyCents * (12 - FREE_MONTHS);

/** What a plan costs in a billing period: the amount charged each time, how often, and the cost by the month (to the nearest cent, half up). */
export function planPrice(plan: Pick<Plan, "monthlyCents">, billing: Billing): { chargeCents: number; every: "month" | "year"; perMonthCents: number } {
  if (billing === "monthly") return { chargeCents: plan.monthlyCents, every: "month", perMonthCents: plan.monthlyCents };
  const charge = yearlyCents(plan.monthlyCents);
  return { chargeCents: charge, every: "year", perMonthCents: Math.floor((charge * 2 + 12) / 24) };
}
