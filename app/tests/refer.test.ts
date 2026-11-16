import { describe, expect, it } from "vitest";
import {
  INVITED_WORDS_EN,
  REFERRAL_TERMS,
  REFERRAL_WORDS_EN,
  REFERRAL_WORDS_ES,
  fromCapture,
  fromSlug,
  monthValueCents,
  monthsPaid,
  referralCard,
  referralLines,
  referralLink,
  referralWords,
  say,
  statusOf,
  statusWords,
} from "../lib/refer";

// Bringing someone, and the free month it earns: ClickReserv's rules (lib/business-referral.ts, lib/referral-month.ts and the words of its Billing page) held as they are there.

describe("the terms", () => {
  it("are ClickReserv's today: the link is ?from=<slug>, a month is earned when the business brought has paid two, and it earns one", () => {
    expect(REFERRAL_TERMS).toEqual({ param: "from", linkDays: 30, paidMonthsNeeded: 2, monthsEarned: 1 });
  });
});

describe("the link and where a business came from", () => {
  it("is the business's slug on the customer address", () => {
    expect(referralLink("https://northside.example", "marias")).toBe("https://northside.example/?from=marias");
    expect(referralLink("https://northside.example/", "marias")).toBe("https://northside.example/?from=marias");
    expect(referralLink("https://northside.example///", "marias")).toBe("https://northside.example/?from=marias");
  });

  it("carries the parameter an app chooses", () => {
    expect(referralLink("https://tienda.example", "lamarina", { ...REFERRAL_TERMS, param: "ref" })).toBe("https://tienda.example/?ref=lamarina");
  });

  it("accepts a slug and nothing else", () => {
    expect(fromSlug(" Marias ")).toBe("marias");
    for (const bad of ["", "ab", "a_b", "x".repeat(31), "12345", "a b", "../x", null, undefined]) expect(fromSlug(bad as string), String(bad)).toBeNull();
    expect(fromSlug("abc")).toBe("abc");
    expect(fromSlug("x".repeat(30))).toBe("x".repeat(30));
    expect(fromSlug("a1b2c3")).toBe("a1b2c3");
  });

  it("is kept once from the address and the first business's link wins", () => {
    expect(fromCapture(new URLSearchParams("utm=flyer"), undefined)).toBeNull();
    expect(fromCapture(new URLSearchParams("from=marias&utm=flyer"), undefined)).toEqual({ search: "?utm=flyer", keep: "marias" });
    expect(fromCapture(new URLSearchParams("from=jose"), "marias")).toEqual({ search: "", keep: null });
    expect(fromCapture(new URLSearchParams("from=!!"), undefined)).toEqual({ search: "", keep: null });
    // a slug that is kept already is not replaced even by a good one; a kept value that is not a slug is replaced
    expect(fromCapture(new URLSearchParams("from=jose"), "!!")).toEqual({ search: "", keep: "jose" });
  });

  it("is looked for under the app's own parameter, and ignores the usual one", () => {
    const terms = { ...REFERRAL_TERMS, param: "ref" };
    expect(fromCapture(new URLSearchParams("from=marias"), undefined, terms)).toBeNull();
    expect(fromCapture(new URLSearchParams("ref=marias"), undefined, terms)).toEqual({ search: "", keep: "marias" });
  });
});

describe("months paid, and what a month is worth", () => {
  it("counts a paid invoice as a month, a yearly one as twelve, and a free or unpaid one as none", () => {
    expect(monthsPaid([{ status: "paid", amount_paid: 100 }], "month")).toBe(1);
    expect(monthsPaid([{ status: "paid", amount_paid: 100 }, { status: "paid", amount_paid: 100 }], "month")).toBe(2);
    expect(monthsPaid([{ status: "paid", amount_paid: 0 }, { status: "open", amount_paid: 100 }], "month")).toBe(0);
    expect(monthsPaid([{ status: "paid", amount_paid: 100 }], "year")).toBe(12);
    expect(monthsPaid([{ status: "paid" }], "month")).toBe(0);
    expect(monthsPaid([], "year")).toBe(0);
  });

  it("is one month of the plan in cents: the plan's price, or a yearly plan's twelfth, and nothing when there is no paid plan", () => {
    expect(monthValueCents({ status: "active", interval: "month", amountCents: 7_900 })).toBe(7_900);
    expect(monthValueCents({ status: "active", interval: "year", amountCents: 79_000 })).toBe(6_583);
    expect(monthValueCents({ status: "trialing", interval: "month", amountCents: 1_900 })).toBe(1_900);
    expect(monthValueCents({ status: "past_due", interval: "month", amountCents: 1_900 })).toBe(1_900);
    expect(monthValueCents({ status: "canceled", interval: "month", amountCents: 7_900 })).toBeNull();
    expect(monthValueCents({ status: "active", interval: "month", amountCents: 0 })).toBeNull();
    expect(monthValueCents(null)).toBeNull();
  });
});

describe("where a business that was brought stands", () => {
  it("has signed up and paid nothing, is on the way, or counts at the months the terms need", () => {
    expect(statusOf(0)).toEqual({ state: "signed-up", paid: 0, needed: 2, left: 2 });
    expect(statusOf(1)).toEqual({ state: "on-the-way", paid: 1, needed: 2, left: 1 });
    expect(statusOf(2)).toEqual({ state: "counted", paid: 2, needed: 2, left: 0 });
    expect(statusOf(12)).toEqual({ state: "counted", paid: 12, needed: 2, left: 0 });
  });

  it("is never made better by a number that is not a count", () => {
    for (const bad of [-3, Number.NaN, Number.POSITIVE_INFINITY * 0]) expect(statusOf(bad).state, String(bad)).toBe("signed-up");
    expect(statusOf(1.9).paid).toBe(1);
  });

  it("follows the terms an app chooses", () => {
    const three = { ...REFERRAL_TERMS, paidMonthsNeeded: 3 };
    expect(statusOf(2, three)).toEqual({ state: "on-the-way", paid: 2, needed: 3, left: 1 });
    expect(statusOf(3, three).state).toBe("counted");
  });

  it("is told in words that say how far it is, never by colour alone", () => {
    expect(statusWords(statusOf(0))).toBe("Signed up, nothing paid yet (2 months needed)");
    expect(statusWords(statusOf(1))).toBe("Paid 1 of 2 months");
    expect(statusWords(statusOf(2))).toBe("Counted: you earned a free month");
    expect(statusWords(statusOf(2, { ...REFERRAL_TERMS, monthsEarned: 2 }), { ...REFERRAL_TERMS, monthsEarned: 2 })).toBe("Counted: you earned 2 free months");
  });
});

describe("what the card shows", () => {
  const people = [
    { name: "Ana's Place", paidMonths: 0 },
    { name: "Bruno & Sons", paidMonths: 1 },
    { name: "Carla's Studio", paidMonths: 2 },
    { name: "Dario Cuts", paidMonths: 7 },
  ];

  it("counts how many came, how many counted, and the free months: one for each that counted", () => {
    expect(referralCard([])).toEqual({ came: 0, counted: 0, earned: 0 });
    expect(referralCard(people)).toEqual({ came: 4, counted: 2, earned: 2 });
    expect(referralCard(people, { ...REFERRAL_TERMS, monthsEarned: 3 })).toEqual({ came: 4, counted: 2, earned: 6 });
    expect(referralCard(people, { ...REFERRAL_TERMS, paidMonthsNeeded: 5 })).toEqual({ came: 4, counted: 1, earned: 1 });
  });

  it("says it in English and Spanish: businesses that came, and free months earned (never days)", () => {
    expect(referralLines({ came: 2, earned: 1 }, referralWords("en"))).toEqual({ came: "2 businesses signed up with your link.", earned: "You earned 1 free month of your plan." });
    expect(referralLines({ came: 3, earned: 0 }, referralWords("en")).earned).toBe("None has paid for 2 months yet. Your free month comes when one does.");
    expect(referralLines({ came: 1, earned: 3 }, referralWords("en"))).toEqual({ came: "1 business signed up with your link.", earned: "You earned 3 free months of your plan." });
    expect(referralLines({ came: 0, earned: 0 }, referralWords("es"))).toEqual({ came: "Todavía ningún negocio se ha registrado con tu enlace.", earned: null });
    expect(referralLines({ came: 5, earned: 2 }, referralWords("es"))).toEqual({ came: "5 negocios se registraron con tu enlace.", earned: "Ganaste 2 meses gratis de tu plan." });
    for (const w of [REFERRAL_WORDS_EN, REFERRAL_WORDS_ES]) expect(JSON.stringify(w)).not.toMatch(/\b(days?|días?|fee-free|sin comisión)\b/i);
  });

  it("puts the terms' numbers into the sentences, so a change of terms changes the words and nothing is typed twice", () => {
    expect(say(REFERRAL_WORDS_EN.text)).toContain("paid for 2 months of its plan");
    expect(say(REFERRAL_WORDS_EN.text, { ...REFERRAL_TERMS, paidMonthsNeeded: 6 })).toContain("paid for 6 months of its plan");
    expect(referralLines({ came: 2, earned: 0 }, REFERRAL_WORDS_EN, { ...REFERRAL_TERMS, paidMonthsNeeded: 4 }).earned).toBe("None has paid for 4 months yet. Your free month comes when one does.");
    expect(say("{unknown} and {n}", REFERRAL_TERMS, { n: 7 })).toBe("{unknown} and 7");
  });

  it("falls back to English for a language it has no words in", () => {
    expect(referralWords("fr")).toBe(REFERRAL_WORDS_EN);
    expect(referralWords("es")).toBe(REFERRAL_WORDS_ES);
    expect(Object.keys(REFERRAL_WORDS_ES)).toEqual(Object.keys(REFERRAL_WORDS_EN));
  });
});

describe("the page a visitor lands on", () => {
  it("names the brand in a few places the app fills in, and promises nothing about days, fees or prices", () => {
    expect(INVITED_WORDS_EN.title).toContain("{brand}");
    expect(INVITED_WORDS_EN.more).toContain("{brand}");
    expect(INVITED_WORDS_EN.code).toContain("{code}");
    expect(JSON.stringify(INVITED_WORDS_EN)).not.toMatch(/\b(days?|free|fee|\$|%)\b/i);
  });
});
