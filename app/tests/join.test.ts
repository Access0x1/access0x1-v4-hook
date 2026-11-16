// JOIN BY QR: the rules of lib/join.ts (the link, who counts as a person, which state is shown, the words in two languages, the mark in the owner's list), the card that shows them
// (components/kit/join-card.tsx), the page (app/join/page.tsx) and the demo. The rules are held on the cases at both ends of their ranges; the card is held by reading what it renders for every
// state and for names that try to break it, and by reading its source for the things it must never do (sign anyone in, keep a state of its own, say a person is saved).
//
// Characters that are invisible or reorder text are written as String.fromCodePoint, never as themselves.

import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { createElement } from "react";
import { describe, expect, it } from "vitest";

import { JoinDemo, JoinSample, SAMPLE_JOIN_BUSINESS, SAMPLE_JOIN_CUSTOMERS } from "../components/kit/demos/join";
import { JoinCard, JoinedBadge } from "../components/kit/join-card";
import { areaOf } from "../lib/areas";
import {
  JOIN_BUSINESS_PARAM,
  JOIN_PATH,
  JOIN_STATES,
  JOIN_WORDS_EN,
  JOIN_WORDS_ES,
  PRIMARY_OF,
  cameByCode,
  cleanJoinName,
  isJoinSlug,
  isRtlLocale,
  joinStateOf,
  joinUrl,
  joinWords,
  joinedByQr,
  joinedDate,
  joinedMarkWords,
  joinPersonOf,
  originOf,
  say,
  splitAtBusiness,
  splitAtPlaceholder,
  type JoinAnswer,
  type JoinState,
} from "../lib/join";
import { hasScanMark } from "../lib/qr";

const { renderToStaticMarkup } = createRequire(import.meta.url)("react-dom/server") as { renderToStaticMarkup: (node: unknown) => string };
const read = (path: string) => readFileSync(new URL(`../${path}`, import.meta.url), "utf8");
const code = (text: string) => text.replace(/\/\*[\s\S]*?\*\//g, "").replace(/(^|\s)\/\/.*$/gm, "$1");
const ch = (point: number) => String.fromCodePoint(point);

const ORIGIN = "https://northside.example";
const PERSON = { email: "alex@northside.example", name: "Alex Example" };

describe("the join link: the business's join page, marked as reached by the code, and never the booking link", () => {
  it("is the join page of the business with ?ref=qr on the end", () => {
    expect(joinUrl(ORIGIN, "northsidebarbers")).toBe("https://northside.example/join?business=northsidebarbers&ref=qr");
    expect(joinUrl(`${ORIGIN}/`, "northsidebarbers")).toBe("https://northside.example/join?business=northsidebarbers&ref=qr"); // a closing slash is not part of an origin
    expect(JOIN_PATH).toBe("/join");
    expect(JOIN_BUSINESS_PARAM).toBe("business");
  });

  it("carries the mark once and is not the booking link, whose path is /book", () => {
    const link = joinUrl(ORIGIN, "northsidebarbers") as string;
    expect(hasScanMark(link)).toBe(true);
    expect((link.match(/ref=/g) ?? []).length).toBe(1);
    const url = new URL(link);
    expect(url.pathname).toBe("/join");
    expect(url.pathname).not.toBe("/book");
    expect(url.searchParams.get("business")).toBe("northsidebarbers");
    expect(url.searchParams.get("ref")).toBe("qr");
    expect(link).not.toBe(`${ORIGIN}/book?ref=qr`);
    // two businesses never get the same link
    expect(joinUrl(ORIGIN, "northsidebarbers")).not.toBe(joinUrl(ORIGIN, "southsidebarbers"));
  });

  it("is not made for an origin nobody can reach or a slug no business can have", () => {
    for (const bad of ["http://northside.example", "northside.example", "https://northside", "https://.example", "https://user:pw@northside.example", "https://northside.example/path", "https://northside.example/?x=1", "https://northside.example/#a", "", "ftp://northside.example", "https://north side.example", "javascript:alert(1)"]) {
      expect(joinUrl(bad, "northsidebarbers"), bad).toBeNull();
    }
    for (const bad of ["", "ab", "a".repeat(31), "UPPER", "with-hyphen", "with space", "1234", "../x", "a?b=c", "cafés", "a&ref=x"]) {
      expect(joinUrl(ORIGIN, bad), bad).toBeNull();
    }
  });

  it("knows a slug the way ClickReserv does: 3 to 30 lower-case letters and digits, and not only digits", () => {
    expect(isJoinSlug("abc")).toBe(true);
    expect(isJoinSlug("a".repeat(30))).toBe(true);
    expect(isJoinSlug("abc123")).toBe(true);
    expect(isJoinSlug("ab")).toBe(false);
    expect(isJoinSlug("a".repeat(31))).toBe(false);
    expect(isJoinSlug("123")).toBe(false);
    expect(isJoinSlug("a-b")).toBe(false);
    expect(isJoinSlug("ABC")).toBe(false);
  });

  it("reduces an origin to its plain form or refuses it", () => {
    expect(originOf("https://northside.example")).toBe("https://northside.example");
    expect(originOf(" https://northside.example/ ")).toBe("https://northside.example");
    expect(originOf("https://NORTHSIDE.example:8443")).toBe("https://northside.example:8443");
    expect(originOf("https://northside.example\n")).toBe("https://northside.example"); // trimmed
    expect(originOf("https://north\nside.example")).toBeNull();
  });

  it("refuses an origin with a name or a password in it, and anything that is not text, without throwing", () => {
    for (const bad of ["https://user@northside.example", "https://user:pw@northside.example", "https://:pw@northside.example", "https://northside.example/x", "https://northside.example?a=1", "https://northside.example#x", "http://northside.example", "https://localhost", "https://.example", "https://a.example."]) {
      expect(originOf(bad), bad).toBeNull();
    }
    for (const notText of [null, undefined, 5, {}, [], true]) {
      expect(originOf(notText as unknown as string), String(notText)).toBeNull();
      expect(joinUrl(notText as unknown as string, "northsidebarbers"), String(notText)).toBeNull();
    }
    expect(joinUrl(ORIGIN, null as unknown as string)).toBeNull();
    expect(joinUrl(ORIGIN, 7 as unknown as string)).toBeNull();
    expect(isJoinSlug(null as unknown as string)).toBe(false);
  });

  it("knows a visit that began at the code: the query's ref is qr, as one value or the first of several", () => {
    expect(cameByCode({ ref: "qr" })).toBe(true);
    expect(cameByCode({ ref: ["qr", "x"] })).toBe(true);
    expect(cameByCode({ ref: ["x", "qr"] })).toBe(false);
    expect(cameByCode({ ref: "QR" })).toBe(false);
    expect(cameByCode({ ref: "rep7" })).toBe(false);
    expect(cameByCode({})).toBe(false);
    expect(cameByCode({ ref: undefined })).toBe(false);
  });
});

describe("who joins: the account's email, kept as the account has it, and a wallet alone is not a person", () => {
  it("is the email in lower case and the name on one line", () => {
    expect(joinPersonOf({ email: " Alex.Example@Northside.Example ", name: "  Alex   Example " })).toEqual({ email: "alex.example@northside.example", name: "Alex Example" });
    expect(joinPersonOf({ email: "a@b.co" })).toEqual({ email: "a@b.co", name: null });
  });

  it("is nobody when the account has no email anyone can write to", () => {
    for (const email of [null, undefined, "", "   ", "no-at-sign", "a@b", "a@.co", "@b.co", "a@b.", "a b@c.co", "a@b@c.co", "a@b..co"]) {
      expect(joinPersonOf({ email, name: "Someone" }), String(email)).toBeNull();
    }
    expect(joinPersonOf({ email: `${"a".repeat(250)}@b.co` })).toBeNull(); // over 254 letters
    expect(joinPersonOf({ email: `${"a".repeat(248)}@b.co` })).not.toBeNull(); // exactly 254
  });

  it("is nobody when the email has a character in it that reorders or hides (an override, an isolate, a zero-width space, a control): what is shown as the address is the address", () => {
    // the three that JavaScript counts as white space (U+FEFF, U+2028, U+2029) are trimmed from the two ends like a space, so they are tried inside the address only
    const trimmed = new Set([0xfeff, 0x2028, 0x2029]);
    for (const point of [0x202a, 0x202b, 0x202c, 0x202d, 0x202e, 0x2066, 0x2067, 0x2068, 0x2069, 0x200b, 0x200c, 0x200d, 0x200e, 0x200f, 0x2060, 0xfeff, 0x061c, 0x00ad, 0x0085, 0x007f, 0x0001, 0x2028, 0x2029]) {
      const forms = [`a${ch(point)}b@b.co`, `a@b${ch(point)}.co`, `a@b.c${ch(point)}o`];
      if (!trimmed.has(point)) forms.push(`a@b.c${ch(point)}`, `${ch(point)}a@b.co`);
      for (const email of forms) {
        expect(joinPersonOf({ email }), `U+${point.toString(16)} in ${JSON.stringify(email)}`).toBeNull();
      }
    }
    expect(joinPersonOf({ email: `${ch(0x202e)}moc.elpmaxe@a.co` })).toBeNull();
    // an ordinary address with a letter outside A to Z is still an address
    expect(joinPersonOf({ email: "josé@ejemplo.example" })).toEqual({ email: "josé@ejemplo.example", name: null });
    // plain spaces round an address are only trimmed
    expect(joinPersonOf({ email: ` a@b.co ` })).toEqual({ email: "a@b.co", name: null });
  });

  it("puts an account whose address hides an override in the 'wallet with no email' state, so the card asks for an email instead of printing a reversed one", () => {
    expect(joinStateOf({ open: true, signedIn: true, account: { email: `${ch(0x202e)}moc.elpmaxe@a.co` } })).toBe("wallet-no-email");
    expect(joinStateOf({ open: true, signedIn: true, account: { email: "a@b.co" } })).toBe("signed-in");
  });

  it("never throws on an account value that is not text: a number or an object where an email should be is nobody, not an error", () => {
    for (const email of [5, {}, [], true, Symbol.iterator] as unknown[]) {
      expect(() => joinPersonOf({ email: email as unknown as string }), String(typeof email)).not.toThrow();
      expect(joinPersonOf({ email: email as unknown as string })).toBeNull();
    }
    expect(() => joinPersonOf(null as unknown as { email: string })).not.toThrow();
    expect(joinPersonOf(null as unknown as { email: string })).toBeNull();
  });

  it("keeps a name free of anything that reorders or hides: overrides, embeddings, isolates, zero-width characters and marks go, the joiners real scripts need stay", () => {
    // what draws nothing leaves no gap; what reorders becomes a space, like a control (lib/qr.ts printable)
    for (const point of [0x200b, 0x200e, 0x200f, 0x2060, 0xfeff, 0x061c, 0x00ad]) expect(cleanJoinName(`Al${ch(point)}ex`), `U+${point.toString(16)}`).toBe("Alex");
    for (const point of [0x202a, 0x202b, 0x202c, 0x202d, 0x202e, 0x2066, 0x2067, 0x2068, 0x2069, 0x0085]) expect(cleanJoinName(`Al${ch(point)}ex`), `U+${point.toString(16)}`).toBe("Al ex");
    expect(cleanJoinName(`a${ch(0x202e)}b`)).toBe("a b");
    expect(cleanJoinName(`${ch(0x202e)}${ch(0x2066)}`)).toBeNull(); // nothing is left
    const persian = "می" + ch(0x200c) + "خواهم";
    expect(cleanJoinName(persian)).toBe(persian);
    const family = "\u{1F468}" + ch(0x200d) + "\u{1F469}";
    expect(cleanJoinName(family)).toBe(family);
  });

  it("keeps a name on one line, without control characters, at most 120 letters, and 'Guest' is nobody's name", () => {
    expect(cleanJoinName("  Ana\u0000 \n María  ")).toBe("Ana María");
    expect(cleanJoinName("Guest")).toBeNull();
    expect(cleanJoinName(" gUEST ")).toBeNull();
    expect(cleanJoinName("Guest House")).toBe("Guest House");
    expect(cleanJoinName("")).toBeNull();
    expect(cleanJoinName(null)).toBeNull();
    expect(cleanJoinName(undefined)).toBeNull();
    expect(cleanJoinName("   ")).toBeNull();
    expect(cleanJoinName("x".repeat(120))).toBe("x".repeat(120));
    expect(cleanJoinName("x".repeat(121))).toBe("x".repeat(120));
    expect(cleanJoinName("\u{1F600}".repeat(130))).toBe("\u{1F600}".repeat(120)); // counted in letters, cut at a whole one
    expect(cleanJoinName("one" + ch(0x2028) + "two" + ch(0x2029) + "three")).toBe("one two three");
  });
});

describe("which state is shown: one at a time, and 'joined' only from the app's answer", () => {
  const states = (open: boolean, signedIn: boolean, account: { email: string | null } | null, answer?: JoinAnswer): JoinState => joinStateOf({ open, signedIn, account, answer });

  it("covers every case of who is looking and what the app said", () => {
    const wallet = { email: null };
    expect(states(true, false, null)).toBe("signed-out");
    expect(states(true, true, null)).toBe("signed-out"); // signed in but nobody to say who: not shown as signed in
    expect(states(true, true, PERSON)).toBe("signed-in");
    expect(states(true, true, wallet)).toBe("wallet-no-email");
    expect(states(true, true, PERSON, "joining")).toBe("joining");
    expect(states(true, true, PERSON, "joined")).toBe("joined");
    expect(states(true, true, PERSON, "failed")).toBe("signed-in"); // put back on the button, to try again
    expect(states(true, true, PERSON, "none")).toBe("signed-in");
    expect(states(true, true, wallet, "joining")).toBe("wallet-no-email"); // a wallet cannot be joining: no email to record
    expect(states(true, false, null, "joining")).toBe("signed-out");
  });

  it("never says joined without the app saying so, and says it whoever is looking once the app has", () => {
    for (const answer of [undefined, "none", "joining", "failed"] as (JoinAnswer | undefined)[]) {
      for (const signedIn of [true, false]) expect(states(true, signedIn, signedIn ? PERSON : null, answer)).not.toBe("joined");
    }
    expect(states(true, true, PERSON, "joined")).toBe("joined");
    expect(states(true, false, null, "joined")).toBe("joined");
  });

  it("gives a business that is not open one answer, whoever looks and whatever the app said", () => {
    for (const signedIn of [true, false]) {
      for (const account of [null, PERSON, { email: null }]) {
        for (const answer of ["none", "joining", "joined", "failed"] as JoinAnswer[]) expect(states(false, signedIn, account, answer)).toBe("not-open");
      }
    }
  });

  it("gives each state at most one thing to press, and a business that is not open none", () => {
    expect(JOIN_STATES).toEqual(["signed-out", "signed-in", "wallet-no-email", "joining", "joined", "not-open"]);
    expect(PRIMARY_OF).toEqual({ "signed-out": "sign-in", "signed-in": "join", "wallet-no-email": "add-email", joining: "join", joined: "book", "not-open": null });
    expect(Object.keys(PRIMARY_OF).sort()).toEqual([...JOIN_STATES].sort());
    expect(Object.isFrozen(PRIMARY_OF)).toBe(true);
  });
});

describe("the words: English and Spanish, with the same blanks, a business's name never read twice", () => {
  const keys = Object.keys(JOIN_WORDS_EN) as (keyof typeof JOIN_WORDS_EN)[];
  const blanks = (text: string) => [...text.matchAll(/\{(\w+)\}/g)].map((m) => m[1]).sort();

  it("have every key in both languages, in plain text, with the same blanks, and the Spanish is Spanish", () => {
    expect(Object.keys(JOIN_WORDS_ES).sort()).toEqual([...keys].sort());
    for (const key of keys) {
      expect(JOIN_WORDS_EN[key].trim().length, key).toBeGreaterThan(0);
      expect(JOIN_WORDS_ES[key].trim().length, key).toBeGreaterThan(0);
      expect(blanks(JOIN_WORDS_ES[key]), key).toEqual(blanks(JOIN_WORDS_EN[key]));
      for (const b of blanks(JOIN_WORDS_EN[key])) expect(["business", "email", "date"], key).toContain(b);
      expect(/<|>/.test(JOIN_WORDS_EN[key] + JOIN_WORDS_ES[key]), key).toBe(false);
    }
    expect(JOIN_WORDS_ES.heading).toBe("Únete a {business}");
    expect(JOIN_WORDS_ES.inHeading).toBe("Ya estás dentro");
    expect(JOIN_WORDS_ES.joinedMark).toBe("Se unió por QR");
    expect(JOIN_WORDS_EN.joinedMark).toBe("Joined by QR");
    expect(JOIN_WORDS_EN.inHeading).toBe("You are in");
    expect(joinWords("es")).toBe(JOIN_WORDS_ES);
    expect(joinWords("en")).toBe(JOIN_WORDS_EN);
    expect(joinWords("fr")).toBe(JOIN_WORDS_EN);
    expect(joinWords("")).toBe(JOIN_WORDS_EN);
  });

  it("keeps ClickReserv's own sentence for a wallet with no email, naming the business", () => {
    expect(JOIN_WORDS_EN.noEmail).toContain("a wallet has no email address");
    expect(JOIN_WORDS_EN.noEmail).toContain("{business}");
    expect(JOIN_WORDS_EN.inBody).toContain("You do not need to book anything.");
  });

  it("fills each blank once from the values given, and never reads what it filled in", () => {
    expect(say("Join {business}", { business: "Northside" })).toBe("Join Northside");
    expect(say("Join {business}", { business: "{email}", email: "x@y.co" })).toBe("Join {email}");
    expect(say("{business} and {business}", { business: "A" })).toBe("A and A");
    expect(say("Hello {nobody}", { business: "A" })).toBe("Hello {nobody}"); // a blank with no value stays as it is
    expect(say("no blanks", {})).toBe("no blanks");
  });

  it("cuts a sentence at the business's name so the name can be wrapped alone", () => {
    expect(splitAtBusiness("Join {business} today")).toEqual({ before: "Join ", after: " today" });
    expect(splitAtBusiness("{business}")).toEqual({ before: "", after: "" });
    expect(splitAtBusiness("no name here")).toBeNull();
    expect(splitAtPlaceholder("Signed in as {email}.", "email")).toEqual({ before: "Signed in as ", after: "." });
    expect(splitAtPlaceholder("{business} and {email}", "email")).toEqual({ before: "{business} and ", after: "" });
    expect(splitAtPlaceholder("no placeholder", "email")).toBeNull();
    expect(splitAtPlaceholder("{email}{email}", "email")).toEqual({ before: "", after: "{email}" }); // cut at the first
  });

  it("knows the languages written right to left", () => {
    for (const l of ["ar", "he", "fa", "ur", "ar-EG", "he-IL"]) expect(isRtlLocale(l), l).toBe(true);
    for (const l of ["en", "es", "fr", "ja", "", "are", "ara"]) expect(isRtlLocale(l), l).toBe(false);
  });
});

describe("the mark in the owner's list", () => {
  it("shows only the people who joined at the code, in the order given, and none when nobody did", () => {
    const list = [
      { name: "A", joinedByQrAt: "2026-11-03T15:20:00Z" },
      { name: "B", joinedByQrAt: null },
      { name: "C", joinedByQrAt: "2026-11-09T09:05:00Z" },
    ];
    expect(joinedByQr(list).map((c) => c.name)).toEqual(["A", "C"]);
    expect(joinedByQr([{ name: "B", joinedByQrAt: null }])).toEqual([]);
    expect(joinedByQr([])).toEqual([]);
    expect(joinedByQr(SAMPLE_JOIN_CUSTOMERS).map((c) => c.name)).toEqual(["Alex Example", "Jo Example"]);
  });

  it("does not count a blank time as a join at a code, and counts any other text the app wrote (it says when it can, and says so without a date when it cannot)", () => {
    const list = [
      { name: "empty", joinedByQrAt: "" },
      { name: "blank", joinedByQrAt: "   " },
      { name: "none", joinedByQrAt: null },
      { name: "garbled", joinedByQrAt: "nonsense" },
      { name: "real", joinedByQrAt: "2026-11-03T15:20:00Z" },
    ];
    expect(joinedByQr(list).map((c) => c.name)).toEqual(["garbled", "real"]);
    const badge = (at: string | null) => renderToStaticMarkup(createElement(JoinedBadge, { joinedByQrAt: at }));
    expect(badge("")).toBe("");
    expect(badge("  ")).toBe("");
    expect(badge("nonsense")).toContain("Joined by QR");
    expect(joinedMarkWords("", JOIN_WORDS_EN)).toBeNull();
    expect(joinedMarkWords("  ", JOIN_WORDS_EN)).toBeNull();
  });

  it("says nothing of a day that does not exist: an impossible date is not rolled forward into the next month", () => {
    for (const bad of ["2026-02-30", "2026-02-29", "2026-04-31", "2026-11-31T10:00:00Z", "2026-00-10", "2026-13-01", "2026-01-00", "2026-01-32T00:00:00Z"]) {
      expect(joinedDate(bad), bad).toBeNull();
    }
    expect(joinedDate("2028-02-29")).toBe("Feb 29, 2028"); // a real leap day
    expect(joinedDate("2026-11-03")).toBe("Nov 3, 2026"); // a day alone
    expect(joinedDate("2026-11-03T23:30:00-05:00")).toBe("Nov 4, 2026"); // the same moment, in UTC
    expect(joinedMarkWords("2026-02-30", JOIN_WORDS_EN)).toBe("Joined by QR");
    expect(joinedDate(5 as unknown as string)).toBeNull();
    expect(joinedDate({} as unknown as string)).toBeNull();
  });

  it("reads the day in UTC so the same time reads the same everywhere, and says nothing of a time that is not one", () => {
    expect(joinedDate("2026-11-03T15:20:00Z")).toBe("Nov 3, 2026");
    expect(joinedDate("2026-11-03T23:59:59Z")).toBe("Nov 3, 2026"); // not the next day in a time zone ahead
    expect(joinedDate("2026-11-03T00:00:00Z")).toBe("Nov 3, 2026"); // not the day before in a time zone behind
    expect(joinedDate("2026-11-03T15:20:00Z", "es")).toBe("3 nov 2026");
    expect(joinedDate(null)).toBeNull();
    for (const bad of ["", "not a time", "2026-13-45", "yesterday"]) expect(joinedDate(bad), bad).toBeNull();
  });

  it("says 'Joined by QR on <day>' with a day, 'Joined by QR' without one, and nothing for a person who did not", () => {
    expect(joinedMarkWords("2026-11-03T15:20:00Z", JOIN_WORDS_EN)).toBe("Joined by QR on Nov 3, 2026");
    expect(joinedMarkWords("2026-11-03T15:20:00Z", JOIN_WORDS_ES, "es")).toBe("Se unió por QR el 3 nov 2026");
    expect(joinedMarkWords("garbled", JOIN_WORDS_EN)).toBe("Joined by QR");
    expect(joinedMarkWords(null, JOIN_WORDS_EN)).toBeNull();
    const badge = (at: string | null) => renderToStaticMarkup(createElement(JoinedBadge, { joinedByQrAt: at }));
    expect(badge(null)).toBe("");
    expect(badge("2026-11-03T15:20:00Z")).toContain("Joined by QR on Nov 3, 2026");
    expect(badge("2026-11-03T15:20:00Z")).toContain('class="chip"');
  });
});

describe("the join card, in every state", () => {
  const card = (state: JoinState, extra: Record<string, unknown> = {}) =>
    renderToStaticMarkup(createElement(JoinCard, { id: "j", business: "Northside Barbers", state, account: state === "signed-out" || state === "not-open" ? null : state === "wallet-no-email" ? { email: null } : PERSON, ...extra }));
  const count = (html: string, pattern: RegExp) => (html.match(pattern) ?? []).length;

  it("has one heading, and at most one primary action: exactly one in every state but the business not open", () => {
    for (const state of JOIN_STATES) {
      const html = card(state, state === "signed-out" ? { onSignIn: () => {} } : {});
      expect(count(html, /<h1\b/g), state).toBe(1);
      expect(count(html, /<h[2-6]\b/g), state).toBe(0);
      expect(count(html, /data-primary="true"/g), state).toBe(PRIMARY_OF[state] === null ? 0 : 1);
    }
  });

  it("gives up its primary action to a page that has another (a demo's other cards), and sits under a lower heading when asked", () => {
    expect(count(card("signed-in", { primary: false }), /data-primary="true"/g)).toBe(0);
    expect(count(card("joined", { primary: false }), /data-primary="true"/g)).toBe(0);
    expect(count(card("signed-in", { as: "h3" }), /<h3\b/g)).toBe(1);
    expect(count(card("signed-in", { as: "h3" }), /<h1\b/g)).toBe(0);
  });

  it("a card that gave up its primary action does not dress its sign-in as one either", () => {
    const slot = createElement("button", { type: "button", className: "slot" }, "Sign in with your wallet");
    const noPrimary = card("signed-out", { signIn: slot, primary: false });
    expect(noPrimary).not.toContain('class="pay"');
    expect(noPrimary).not.toContain('data-primary="true"');
    expect(card("signed-out", { signIn: slot })).toContain('class="pay" data-primary="true"');
    expect(card("signed-in", { primary: false })).toContain('data-primary="false"');
  });

  it("does not tell a person who is signed in to sign in: the sentence under the heading says what the business will receive", () => {
    for (const state of ["signed-in", "joining"] as const) {
      const html = card(state);
      expect(html, state).not.toContain("Sign in to join");
      expect(html, state).toContain("will receive your name and email so they can reach you about bookings.");
      expect(card(state, { locale: "es" }), state).not.toContain("Inicia sesión para unirte");
    }
    expect(card("signed-out")).toContain("Sign in to join");
    expect(JOIN_WORDS_EN.receives).toContain("{business}");
    expect(JOIN_WORDS_ES.receives).toContain("{business}");
    expect(Object.keys(JOIN_WORDS_ES).sort()).toEqual(Object.keys(JOIN_WORDS_EN).sort());
  });

  it("tells a wallet with no email what to do on this page and nothing it cannot do: add an email to the account, never 'sign in another way'", () => {
    for (const words of [JOIN_WORDS_EN, JOIN_WORDS_ES]) {
      expect(words.noEmail).toContain("{business}");
      expect(words.noEmail).not.toMatch(/another way|de otra forma/i);
    }
    expect(card("wallet-no-email")).toContain("Add an email to your account");
    expect(card("wallet-no-email")).toContain(JOIN_WORDS_EN.openAccount);
  });

  it("isolates the address it says the person signed in with, so an address with an override cannot reorder the sentence", () => {
    const html = card("signed-in");
    expect(html).toContain("You are signed in as <bdi>alex@northside.example</bdi>.");
    expect(html).toContain('class="muted join-who" dir="auto"');
    expect(card("signed-in", { locale: "es" })).toContain("Has iniciado sesión como <bdi>alex@northside.example</bdi>.");
    // an account whose address hides an override is nobody: no address is printed, no join is offered by the card
    const bad = card("signed-in", { account: { email: `${ch(0x202e)}moc.elpmaxe@a.co` } });
    expect(bad.includes(ch(0x202e))).toBe(false);
    expect(bad).not.toContain("You are signed in as");
  });

  it("says in the heading who to join, in the business's name, and names the business only inside <bdi>", () => {
    const html = card("signed-in");
    expect(html).toContain("Join <bdi>Northside Barbers</bdi>");
    expect(html).toContain("will receive your name and email so they can reach you about bookings.");
    expect(html).toContain(JOIN_WORDS_EN.privacy);
    expect(html).toContain(`aria-labelledby="j-title"`);
    expect(html).toContain(`id="j-title"`);
  });

  it("shows the round plate of the initials when there is no logo, and the logo when there is one", () => {
    expect(card("signed-in")).toContain('class="join-plate" aria-hidden="true">NB<');
    expect(card("signed-in", { logo: createElement("span", { className: "my-logo" }, "L") })).toContain('class="my-logo"');
    expect(card("signed-in", { logo: createElement("span", { className: "my-logo" }, "L") })).not.toContain("join-plate");
    expect(card("signed-in", { business: "   " })).toContain("•");
    expect(card("not-open")).not.toContain("join-plate");
  });

  it("signed out: shows the app's own sign-in where the button goes and does not sign anyone in itself", () => {
    const withSlot = card("signed-out", { signIn: createElement("button", { type: "button", className: "slot" }, "Sign in with your wallet") });
    expect(withSlot).toContain('<div class="pay" data-primary="true"><button type="button" class="slot">Sign in with your wallet</button></div>');
    expect(count(withSlot, /data-primary="true"/g)).toBe(1);
    const plain = card("signed-out", { onSignIn: () => {} });
    expect(plain).toContain(JOIN_WORDS_EN.signIn);
    expect(card("signed-out")).not.toContain("data-primary"); // no sign-in connected: nothing to press, and nothing pretended
    expect(card("signed-out", { signIn: createElement("i"), primary: false })).not.toContain('data-primary="true"');
  });

  it("signed in: says who joins, offers the one button, and puts a person whose join failed back on it with a sentence that nothing was saved", () => {
    const html = card("signed-in");
    expect(html).toContain("You are signed in as <bdi>alex@northside.example</bdi>.");
    expect(html).toContain("Join <bdi>Northside Barbers</bdi></span>");
    expect(html).not.toContain("role=\"alert\"");
    const failed = card("signed-in", { failed: true });
    expect(failed).toContain('role="alert"');
    expect(failed).toContain("nothing was saved");
    expect(failed).toContain("Try again");
    expect(failed).toContain('data-state="error"');
    expect(card("joining", { failed: true })).not.toContain('role="alert"');
  });

  it("joining: the button is busy and cannot be pressed twice", () => {
    const html = card("joining");
    expect(html).toContain('data-state="busy"');
    expect(html).toContain("disabled");
    expect(html).toContain("Joining…");
    expect(html).toContain('aria-busy="true"');
  });

  it("a wallet with no email: says so in the business's name, shows no email line and offers to open the account", () => {
    const html = card("wallet-no-email");
    expect(html).toContain("a wallet has no email address");
    expect(html).toContain("<bdi>Northside Barbers</bdi> needs an email");
    expect(html).not.toContain("You are signed in as");
    expect(html).toContain(JOIN_WORDS_EN.openAccount);
    expect(html).not.toContain(JOIN_WORDS_EN.privacy);
  });

  it("joined: only when told so, says 'You are in', and has the one primary, a link to book", () => {
    const html = card("joined", { bookHref: "/book" });
    expect(html).toContain("You are in");
    expect(html).toContain('role="status"');
    expect(html).toContain("You do not need to book anything.");
    expect(html).toMatch(/<a class="btn" data-primary="true" href="\/book">Book now<\/a>/);
    expect(html).not.toContain("Join <bdi>");
    expect(html).not.toContain("<button");
  });

  it("not open: one answer with no name, no logo and nothing to press", () => {
    const html = card("not-open");
    expect(html).toContain(JOIN_WORDS_EN.notOpenHeading);
    expect(html).toContain(JOIN_WORDS_EN.notOpenBody);
    expect(html).not.toContain("Northside");
    expect(html).not.toContain("<button");
    expect(html).not.toContain("<a ");
  });

  it("reads Spanish and sets the language of its words", () => {
    const html = card("signed-in", { locale: "es" });
    expect(html).toContain('lang="es"');
    expect(html).toContain("Únete a <bdi>Northside Barbers</bdi>");
    expect(html).toContain("Unirme a <bdi>Northside Barbers</bdi>");
    expect(html).toContain("Has iniciado sesión como <bdi>alex@northside.example</bdi>.");
    expect(card("joined", { locale: "es" })).toContain("Ya estás dentro");
    expect(card("joined", { locale: "es" })).toContain("Reservar ahora");
  });

  it("shows a name as text in its own place: markup, an override, a very long word and a right-to-left name change nothing round them", () => {
    const hostile = card("signed-in", { business: `<img src=x onerror=alert(1)>${ch(0x202e)}${ch(0x200b)}"Co" & <b>` });
    expect(hostile.includes("<img")).toBe(false);
    expect(hostile.includes("<b>")).toBe(false);
    expect(hostile).toContain("&lt;img src=x onerror=alert(1)&gt;");
    expect(hostile).toContain("<bdi>"); // the name is isolated: its own direction cannot reorder the sentence
    // the round plate of initials is made from what is left once what reorders is taken out, so an override cannot start the plate
    const plate = /class="join-plate" aria-hidden="true">([^<]*)</.exec(hostile)?.[1] ?? "";
    expect(plate.length).toBeGreaterThan(0);
    expect(plate.includes(ch(0x202e))).toBe(false);
    const long = card("signed-in", { business: "W".repeat(4000) });
    expect(long).toContain("W".repeat(4000));
    expect(count(long, /<bdi>/g)).toBeGreaterThanOrEqual(2);
    const arabic = card("signed-in", { business: "حلاقة الحي" });
    expect(arabic).toContain("<bdi>حلاقة الحي</bdi>");
    expect(arabic).toContain("حا"); // the plate holds the first letter of each of the two words
    const empty = card("signed-in", { business: "" });
    expect(empty).toContain("<bdi></bdi>"); // nothing is invented for a business without a name
  });

  it("links to the privacy policy only when the app gives one", () => {
    expect(card("signed-in")).not.toContain("Privacy policy");
    expect(card("signed-in", { privacyHref: "/privacy" })).toContain('<a href="/privacy">Privacy policy</a>');
  });
});

describe("the page and the demo", () => {
  it("the join page is in no area (it is reached by a code only), and the customer area still lists its five", () => {
    expect(areaOf("/join")).toBeNull();
    expect(areaOf("/join?business=northsidebarbers")).toBeNull();
    expect(areaOf("/book")).toBe("customer");
  });

  it("the page has the Sample data tag, one JoinSample, the join page's meta is not indexed, and the page never signs anyone in", () => {
    const page = read("app/join/page.tsx");
    expect(page).toContain("<SampleTag />");
    expect(page).toMatch(/robots: \{ index: false, follow: false \}/);
    expect(page).toContain("<JoinSample");
    expect(page).not.toMatch(/signMessage|fetch\(|dangerouslySetInnerHTML|<img\b/);
    // a business that is not the sample, or whose slug cannot be one, is the one 'not open' answer
    expect(page).toMatch(/unknownBusiness = slug !== undefined/);
  });

  it("the demo page has exactly one primary action, so the page's gate (one primary a page) passes", () => {
    const html = renderToStaticMarkup(createElement(JoinDemo));
    expect((html.match(/data-primary="true"/g) ?? []).length).toBe(1);
    // the join page itself, as a visitor sees it, has the one primary of its state
    const page = renderToStaticMarkup(createElement(JoinSample, { state: "signed-in" }));
    expect((page.match(/data-primary="true"/g) ?? []).length).toBe(1);
    expect((renderToStaticMarkup(createElement(JoinSample, { state: "signed-in", primary: false })).match(/data-primary="true"/g) ?? []).length).toBe(0);
  });

  it("the stylesheet lets an unbroken name and its button wrap: the join action is a single column that may shrink, and its button may too", () => {
    const css = read("app/globals.css").replace(/\/\*[\s\S]*?\*\//g, "");
    // every rule whose selector list holds this selector, its bodies put together (a selector may sit in a list, and a rule may be split in two)
    const rules = (selector: string) =>
      css
        .split("}")
        .map((block) => block.split("{"))
        .filter((pair) => pair.length === 2 && pair[0]!.split(",").some((sel) => sel.trim() === selector))
        .map((pair) => pair[1]!)
        .join(";");
    expect(rules(".join-action")).toMatch(/grid-template-columns:\s*minmax\(0,\s*1fr\)/);
    const button = rules(".join-action > button");
    expect(button).toMatch(/min-width:\s*0/);
    expect(button).toMatch(/max-width:\s*100%/);
    expect(rules(".join-action > button > span")).toMatch(/overflow-wrap:\s*anywhere/);
    expect(rules(".join-action > .pay > button > span")).toMatch(/overflow-wrap:\s*anywhere/);
    // the control: the helper finds nothing for a selector that is not in the sheet
    expect(rules(".join-action > nothing-like-this")).toBe("");
  });

  it("the demo shows every state, in Spanish and with hostile names, the code with its row, and the owner's list with the mark", () => {
    const html = renderToStaticMarkup(createElement(JoinDemo));
    for (const heading of ["Signed out", "Signed in", "A wallet with no email", "Joining, the app is working", "Joined, the app recorded it", "The business is not open", "The app could not save it", "Spanish", "A name written right to left", "A name with an override and HTML in it"]) {
      expect(html, heading).toContain(heading);
    }
    expect(html).toContain("northside.example/join?business=northsidebarbers&amp;ref=qr");
    expect(html).toContain("Scan to join");
    expect(html).toContain("Joined by QR on Nov 3, 2026");
    expect(html).toContain("Joined by QR on Nov 9, 2026");
    expect((html.match(/Joined by QR/g) ?? []).length).toBeGreaterThanOrEqual(2);
    expect(html).toContain("Nobody has joined by QR yet.");
    // the override in the hostile name is kept inside the name's own <bdi> (an isolate ends every override in it), and appears nowhere outside one
    expect(html.replace(/<bdi>[\s\S]*?<\/bdi>/g, "").includes(ch(0x202e))).toBe(false);
    expect(html.includes(ch(0x202e))).toBe(true);
    expect(html.includes("<b>Evil")).toBe(false);
    expect(SAMPLE_JOIN_BUSINESS.origin.endsWith(".example")).toBe(true);
    for (const c of SAMPLE_JOIN_CUSTOMERS) expect(c.email.endsWith(".example")).toBe(true);
    expect(SAMPLE_JOIN_CUSTOMERS.length).toBeLessThanOrEqual(5);
  });
});

describe("how the card is written (read from the source)", () => {
  const card = code(read("components/kit/join-card.tsx"));
  it("keeps no state of its own and decides nothing: the app says which state it is in", () => {
    expect(card).not.toMatch(/\buse(State|Reducer|Effect|SyncExternalStore)\b/);
  });
  it("never signs, requests, loads or injects anything, and states no sign-in of its own", () => {
    expect(card).not.toMatch(/signMessage|createSiweMessage|requestAddresses|\bfetch\s*\(|XMLHttpRequest|sendBeacon|new\s+Image|<img\b|<iframe|<script|dangerouslySetInnerHTML|\beval\s*\(|localStorage|document\.cookie/);
    expect(card).not.toMatch(/https?:\/\//);
  });
  it("shows 'joined' only for the state the app set, and reads its one action from the table in lib/join.ts", () => {
    expect(card).toContain("PRIMARY_OF[state]");
    expect(card).not.toMatch(/state\s*=\s*["']joined["']/);
    expect(card).not.toMatch(/set[A-Z]\w*\(/);
  });
  it("wraps the business's name in <bdi> and names no colour", () => {
    expect(card).toContain("<bdi>{name}</bdi>");
    expect(/#[0-9a-fA-F]{3,8}\b|\brgba?\(/.test(card)).toBe(false);
  });
  it("the lib/join.ts source has no clock, no randomness and no import from a component", () => {
    const lib = code(read("lib/join.ts"));
    expect(lib).not.toMatch(/Date\.now|new Date\(\)|Math\.random|crypto\./);
    expect(lib).not.toMatch(/from "\.\.\/components|from "react"/);
  });
});
