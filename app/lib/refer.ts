// BRINGING SOMEONE, AND THE FREE MONTH IT EARNS. A port of ClickReserv's rules for businesses bringing businesses (the link and how it is kept: lib/business-referral.ts; the month: lib/referral-month.ts;
// the words of the Billing page: lib/business-referral-words.ts), with every rule kept as it is there. It is the referral month, the one ClickReserv gives today. It is NOT the older "fee-free days"
// rule that file also holds (closed since 2026-10-19: FEE_FREE_GRANTS_OPEN is false) and NOT Colmado's stores-bringing-stores, which is that same fee-free-days rule and has been closed to new links since
// 2026-11-04 (apps/colmado-next/lib/referral-terms.ts: newLinks is false). The rule, in the owner's words of 2026-10-24:
//
//   1. Every business has its own link: https://<the app>/?from=<its slug>.
//   2. A visitor who follows it has `linkDays` to create a business, and the FIRST link wins (it is kept once; a later link does not replace it).
//   3. When that business has PAID `paidMonthsNeeded` months of its plan (a monthly invoice is one month, a yearly one twelve, a free invoice none), the business whose link it was earns ONE month
//      of its own plan, free, taken off its next bill. Once per business brought. Never for a business of its own (the same owner). A sign-up that never pays earns nothing.
//
// This file holds the rule and the words, and nothing else: no storage, no clock, no money moves here (the app credits the month on its own bill; the kit only says it). An app passes its own
// terms; the ones below are ClickReserv's today. Pure, client-safe. tests/refer.test.ts.

export type ReferralTerms = {
  /** The query parameter of the link: ?from=<slug>. */
  param: string;
  /** How many days a visitor has, after following the link, to create a business. */
  linkDays: number;
  /** How many months the business brought must have PAID before it counts. */
  paidMonthsNeeded: number;
  /** How many free months the business that brought it earns, each time. */
  monthsEarned: number;
};

/** ClickReserv's terms today (lib/business-referral.ts BUSINESS_REFERRAL_TERMS and lib/referral-month.ts REFERRAL_MONTH). */
export const REFERRAL_TERMS: ReferralTerms = { param: "from", linkDays: 30, paidMonthsNeeded: 2, monthsEarned: 1 };

export const DAY_MS = 24 * 60 * 60 * 1000;

/** A business's slug as a link carries it, or null when it is not one: 3 to 30 letters and digits, not all digits (lib/slug-utils.ts validateSlug's shape in ClickReserv). */
export function fromSlug(value: string | null | undefined): string | null {
  const slug = (value ?? "").trim().toLowerCase();
  return /^[a-z0-9]{3,30}$/.test(slug) && !/^\d+$/.test(slug) ? slug : null;
}

/** A business's own link to give another owner. `origin` is the customer address with its scheme (https://example.com). */
export const referralLink = (origin: string, slug: string, terms: ReferralTerms = REFERRAL_TERMS): string => `${origin.replace(/\/+$/, "")}/?${terms.param}=${slug}`;

/**
 * What a server does with a request that carries ?from=: null when there is nothing to do. Otherwise the query without it, and the slug to keep, or null to keep what the visitor already has:
 * the first business's link wins, and anything that is not a slug is not kept.
 */
export function fromCapture(search: URLSearchParams, existingCookie: string | undefined, terms: ReferralTerms = REFERRAL_TERMS): { search: string; keep: string | null } | null {
  if (!search.has(terms.param)) return null;
  const slug = fromSlug(search.get(terms.param));
  const rest = new URLSearchParams(search);
  rest.delete(terms.param);
  const query = rest.toString();
  return { search: query ? `?${query}` : "", keep: slug && !fromSlug(existingCookie) ? slug : null };
}

/** Months paid for by a subscription's paid invoices: a monthly invoice is one, a yearly one twelve. A free invoice, or one not paid, is none. */
export function monthsPaid(invoices: readonly { amount_paid?: number; status?: string }[], interval: "month" | "year"): number {
  const paid = invoices.filter((i) => i.status === "paid" && (i.amount_paid ?? 0) > 0).length;
  return interval === "year" ? paid * 12 : paid;
}

/** One month of a plan, in cents: a yearly plan's twelfth, rounded. Null when there is no paid plan to take a month off (none, cancelled, or free). */
export function monthValueCents(plan: { status: string; interval: "month" | "year"; amountCents: number } | null): number | null {
  if (!plan || !plan.amountCents || plan.amountCents <= 0) return null;
  if (plan.status !== "active" && plan.status !== "trialing" && plan.status !== "past_due") return null;
  return plan.interval === "year" ? Math.round(plan.amountCents / 12) : plan.amountCents;
}

/** A business brought by a link, as far as the card needs it. `paidMonths` comes from monthsPaid (or the app's own count). */
export type Referred = { name: string; paidMonths: number };
export type ReferredState = "signed-up" | "on-the-way" | "counted";
export type ReferredStatus = { state: ReferredState; paid: number; needed: number; left: number };

/** Where one business brought stands: signed up and not yet paid anything, partway, or counted (it has paid what is needed, so the free month is earned). */
export function statusOf(paidMonths: number, terms: ReferralTerms = REFERRAL_TERMS): ReferredStatus {
  const paid = Math.max(0, Math.trunc(Number.isFinite(paidMonths) ? paidMonths : 0));
  const needed = terms.paidMonthsNeeded;
  const left = Math.max(0, needed - paid);
  return { state: left === 0 ? "counted" : paid === 0 ? "signed-up" : "on-the-way", paid, needed, left };
}

/** What the owner sees: how many businesses came by the link, how many have counted, and the free months earned (one month for each that counted, as the terms say). */
export function referralCard(referred: readonly Referred[], terms: ReferralTerms = REFERRAL_TERMS): { came: number; counted: number; earned: number } {
  const counted = referred.filter((r) => statusOf(r.paidMonths, terms).state === "counted").length;
  return { came: referred.length, counted, earned: counted * terms.monthsEarned };
}

// ---- the words (English and Spanish, as ClickReserv says them). Every number is the terms': nothing is typed twice. Another language reads the English until it is translated.

const EN = {
  title: "Bring another business, get a month free",
  text: "Give this link to another business owner. When their business has paid for {months} months of its plan, you get one month of your plan free, taken off your next bill. Every business you bring earns you another month.",
  linkLabel: "Your link",
  copy: "Copy link",
  copied: "Link copied.",
  cameNone: "No business has signed up with your link yet.",
  cameOne: "1 business signed up with your link.",
  cameMany: "{n} businesses signed up with your link.",
  earnedNone: "None has paid for {months} months yet. Your free month comes when one does.",
  earnedOne: "You earned 1 free month of your plan.",
  earnedMany: "You earned {n} free months of your plan.",
  shareText: "I run my business here. Start yours with my link:",
};
const ES: typeof EN = {
  title: "Trae otro negocio, recibe un mes gratis",
  text: "Comparte este enlace con otro dueño de negocio. Cuando su negocio haya pagado {months} meses de su plan, tú recibes un mes de tu plan gratis, descontado de tu próxima factura. Cada negocio que traigas te da otro mes.",
  linkLabel: "Tu enlace",
  copy: "Copiar enlace",
  copied: "Enlace copiado.",
  cameNone: "Todavía ningún negocio se ha registrado con tu enlace.",
  cameOne: "1 negocio se registró con tu enlace.",
  cameMany: "{n} negocios se registraron con tu enlace.",
  earnedNone: "Ninguno ha pagado {months} meses todavía. Tu mes gratis llega cuando uno lo haga.",
  earnedOne: "Ganaste 1 mes gratis de tu plan.",
  earnedMany: "Ganaste {n} meses gratis de tu plan.",
  shareText: "Dirijo mi negocio aquí. Empieza el tuyo con mi enlace:",
};
export type ReferralWords = typeof EN;
export const REFERRAL_WORDS_EN: ReferralWords = EN;
export const REFERRAL_WORDS_ES: ReferralWords = ES;

/** The words in a language: Spanish, else English. */
export const referralWords = (locale: string): ReferralWords => (locale === "es" ? ES : EN);

const fill = (text: string, values: Record<string, string | number>) => text.replace(/\{(\w+)\}/g, (_, k: string) => String(values[k] ?? `{${k}}`));

/** A sentence with the terms' numbers in it ({months} is the months the business brought must pay), and any other {name} filled from `extra`. */
export const say = (text: string, terms: ReferralTerms = REFERRAL_TERMS, extra: Record<string, string | number> = {}): string => fill(text, { months: terms.paidMonthsNeeded, ...extra });

/** The two status lines of the card, as a pure function so a test can read them. `earned` is null until a business has come (nothing to say yet). */
export function referralLines(card: { came: number; earned: number }, t: ReferralWords, terms: ReferralTerms = REFERRAL_TERMS): { came: string; earned: string | null } {
  const came = card.came === 0 ? t.cameNone : card.came === 1 ? t.cameOne : say(t.cameMany, terms, { n: card.came });
  const earned = card.came === 0 ? null : say(card.earned === 0 ? t.earnedNone : card.earned === 1 ? t.earnedOne : t.earnedMany, terms, { n: card.earned });
  return { came, earned };
}

/** What one business brought is told, in words: "Signed up", "Paid 1 of 2 months", "Counted: you earned a free month". */
export function statusWords(status: ReferredStatus, terms: ReferralTerms = REFERRAL_TERMS): string {
  if (status.state === "counted") return terms.monthsEarned === 1 ? "Counted: you earned a free month" : `Counted: you earned ${terms.monthsEarned} free months`;
  if (status.state === "signed-up") return `Signed up, nothing paid yet (${status.needed} months needed)`;
  return `Paid ${status.paid} of ${status.needed} months`;
}

// ---- the page a visitor lands on after following a link (ClickReserv's app/(landing)/invited, with its words made neutral: the brand is filled in, and an app puts its own words over these).

export const INVITED_WORDS_EN = {
  eyebrow: "You've been invited",
  title: "Start your business on {brand}",
  lead: "Someone who knows your neighborhood sent you here. Set up your booking page now: pick your kind of business, and it is ready to look at in minutes.",
  cta: "Start your business",
  ctaNote: "You sign in first. Then you choose your kind of business.",
  code: "Your invitation {code} is saved. It stays with the business you create.",
  stepsTitle: "What happens next",
  step1Title: "Pick your kind of business",
  step1Text: "Your services and hours come filled in, and you change what you like.",
  step2Title: "See it before you pay",
  step2Text: "Your page is private while you build it. Nobody else sees it until you choose a plan.",
  step3Title: "Open for bookings",
  step3Text: "Choose a plan, connect your payments, and share your link with your customers.",
  more: "See everything {brand} does",
} as const;
export type InvitedWords = { [K in keyof typeof INVITED_WORDS_EN]: string };
