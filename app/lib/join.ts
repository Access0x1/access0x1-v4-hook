// JOIN BY QR: THE RULES. A business shows a second code at the counter; a walk-in scans it, signs in, and is on the business's list of customers without booking anything, and the owner's customers
// list marks who came that way. A port of ClickReserv's join pages (app/(booking)/book/[slug]/join, lib/customer-join.ts, lib/customer-join-url.ts and the words in lib/i18n/dash/join.ts) with the
// rules kept as they are there:
//
//   1. THE LINK. What the code holds is the business's join page, marked as reached by the code (?ref=qr, lib/qr.ts withScanMark), so the business can count scans. It names the business by its slug
//      (the only thing in the address that is believed, and only after it is looked up) and it is never the booking link: a different path, so neither can be mistaken for the other.
//   2. WHO JOINS. The person is the signed-in account's, never anything in the address. A join is an EMAIL: an account with no email anyone can write to (a wallet on its own) is told so in the
//      business's name and asked for one (joinPersonOf). A name is kept on one line, without control characters, at most 120 letters, and "Guest" is nobody's name.
//   3. WHAT IS SHOWN. One state at a time (joinStateOf): signed out, signed in, a wallet with no email, joining, joined, or the business not open. A business that is missing, mistyped or not open to
//      the public gets ONE answer, so a stranger learns nothing about which it was. "Joined" is shown only when the APP says it recorded the join: this file never decides that a person was saved.
//   4. THE MARK. "Joined by QR" goes next to a customer who joined that way, with the date when it is known, and the owner can show only those (joinedByQr).
//
// What it is NOT: no sign-in, no store and no clock. The page asks the app to sign the person in and to record the join (components/kit/join-card.tsx has the two seams), and the date of a join
// comes in with the customer. Client-safe, tested in tests/join.test.ts.

import { SCAN_MARK, printable, withScanMark } from "./qr";

// ---- the link ---------------------------------------------------------------------------------------------------------------------------------------------------------------------

/** A business's slug as ClickReserv keeps it: 3 to 30 lower-case letters and digits, and not only digits (a slug is typed on a phone and is part of an address). */
export function isJoinSlug(slug: string): boolean {
  return typeof slug === "string" && /^[a-z0-9]{3,30}$/.test(slug) && !/^\d+$/.test(slug);
}

/** Where the join page is, under the app's own address. It is not the booking page (`/book`). */
export const JOIN_PATH = "/join";
/** The query name that carries the business's slug on the join page. */
export const JOIN_BUSINESS_PARAM = "business";

/** An address that is only an origin: https, a host with a dot, no name and password, no path, query or fragment. Its normal form (no closing slash), or null. */
export function originOf(origin: string): string | null {
  if (typeof origin !== "string") return null;
  const text = origin.trim();
  if (text === "" || /[\s\u0000-\u001f\u007f]/.test(text)) return null;
  let url: URL;
  try {
    url = new URL(text);
  } catch {
    return null;
  }
  if (url.protocol !== "https:" || url.username !== "" || url.password !== "") return null;
  if (!url.hostname.includes(".") || url.hostname.startsWith(".") || url.hostname.endsWith(".")) return null;
  if ((url.pathname !== "/" && url.pathname !== "") || url.search !== "" || url.hash !== "" || text.includes("?") || text.includes("#")) return null;
  return url.origin;
}

/**
 * What a business's join code holds: the join page of the business at `origin`, marked ?ref=qr. Null when the origin is not a plain https origin or the slug is not one a business can have: a code
 * for an address nobody can reach is not made.
 */
export function joinUrl(origin: string, slug: string): string | null {
  const base = originOf(origin);
  if (!base || !isJoinSlug(slug)) return null;
  return withScanMark(`${base}${JOIN_PATH}?${JOIN_BUSINESS_PARAM}=${slug}`);
}

/** Whether a visit to the join page began at the code: its `ref` is "qr" (a query as a page reads it, one value or several). */
export function cameByCode(query: Record<string, string | string[] | undefined>): boolean {
  const ref = query[SCAN_MARK.key];
  return (Array.isArray(ref) ? ref[0] : ref) === SCAN_MARK.value;
}

// ---- who joins --------------------------------------------------------------------------------------------------------------------------------------------------------------------

/** What the signed-in account says about the person. `email` is null for an account nobody can write to (a wallet on its own). */
export type JoinAccount = { email: string | null | undefined; name?: string | null | undefined };
export type JoinPerson = { email: string; name: string | null };

/**
 * A name as it is kept: one line, at most 120 letters, with every character that reorders or hides taken out (the controls, the line and paragraph separators, the embeddings, overrides and isolates,
 * the zero-width characters and the direction marks: lib/qr.ts printable, the one list of them), and the placeholder "Guest" is nobody's name. The joiners real scripts and emoji need stay.
 */
export function cleanJoinName(raw: string | null | undefined): string | null {
  const text = typeof raw === "string" ? raw : "";
  const name = [...printable(text)].slice(0, 120).join("").trim();
  return name !== "" && name.toLowerCase() !== "guest" ? name : null;
}

/**
 * An address somebody can write to: one "@", something either side, a dot in the host, no space; no character of the kinds that reorder, hide or break a line (any control, format or separator
 * character: an override, an isolate, a zero-width space), which an address never needs and which would let one address be shown as another; at most 254 letters (the longest an address can be).
 */
const EMAIL = /^[^\s@\p{C}\p{Z}]+@[^\s@.\p{C}\p{Z}]+(?:\.[^\s@.\p{C}\p{Z}]+)+$/u;

/** The person an account is, for a join: its email in lower case and the name it has. Null when the account has no email anybody can write to. */
export function joinPersonOf(account: JoinAccount): JoinPerson | null {
  if (account === null || typeof account !== "object") return null;
  const raw = account.email;
  if (typeof raw !== "string") return null;
  const email = raw.trim().toLowerCase();
  if (email === "" || email.length > 254 || !EMAIL.test(email)) return null;
  return { email, name: cleanJoinName(account.name) };
}

// ---- what is shown ----------------------------------------------------------------------------------------------------------------------------------------------------------------

export const JOIN_STATES = ["signed-out", "signed-in", "wallet-no-email", "joining", "joined", "not-open"] as const;
export type JoinState = (typeof JOIN_STATES)[number];

/** What the APP last said about the join: nothing yet, that it is working, that it recorded it, or that it could not. Only the app knows. */
export type JoinAnswer = "none" | "joining" | "joined" | "failed";

/**
 * Which state the card is in. A business that is not open is "not-open" whoever is looking (one answer for missing, private and mistyped). Otherwise: "joined" only when the app answered that it recorded
 * the join, "joining" while it works, then by who is looking: nobody signed in, a person with an email, or an account with none. A failed answer leaves the person where they were (signed in), to try again.
 */
export function joinStateOf(input: { open: boolean; signedIn: boolean; account: JoinAccount | null; answer?: JoinAnswer }): JoinState {
  if (!input.open) return "not-open";
  const answer = input.answer ?? "none";
  if (answer === "joined") return "joined";
  if (!input.signedIn || !input.account) return "signed-out";
  if (!joinPersonOf(input.account)) return "wallet-no-email";
  return answer === "joining" ? "joining" : "signed-in";
}

/** The one thing the person can press in each state: sign in, join, add an email, book, or nothing. At most one, and it is the page's primary action. */
export const PRIMARY_OF: Readonly<Record<JoinState, "sign-in" | "join" | "add-email" | "book" | null>> = Object.freeze({
  "signed-out": "sign-in",
  "signed-in": "join",
  "wallet-no-email": "add-email",
  joining: "join",
  joined: "book",
  "not-open": null,
});

// ---- words ------------------------------------------------------------------------------------------------------------------------------------------------------------------------

/** The words of the join page, the card and the mark, with {business}, {email} and {date} where a name goes. English and Spanish (ClickReserv's words); another language reads the English. */
export type JoinWords = {
  heading: string;
  what: string;
  receives: string;
  privacy: string;
  privacyLink: string;
  signIn: string;
  signedInAs: string;
  signInHint: string;
  joinButton: string;
  joining: string;
  tryAgain: string;
  failed: string;
  noEmail: string;
  openAccount: string;
  inHeading: string;
  inBody: string;
  bookNow: string;
  notOpenHeading: string;
  notOpenBody: string;
  joinedMark: string;
  joinedOn: string;
  filterLabel: string;
  filterNote: string;
  noJoinedYet: string;
  noJoinedHint: string;
};

export const JOIN_WORDS_EN: JoinWords = {
  heading: "Join {business}",
  what: "Sign in to join {business}. They will receive your name and email so they can reach you about bookings.",
  receives: "{business} will receive your name and email so they can reach you about bookings.",
  privacy: "Nothing is shared until you press the button.",
  privacyLink: "Privacy policy",
  signIn: "Sign in to join",
  signedInAs: "You are signed in as {email}.",
  signInHint: "Signing in costs nothing and does not book anything.",
  joinButton: "Join {business}",
  joining: "Joining…",
  tryAgain: "Try again",
  failed: "That did not work, and nothing was saved. Try again.",
  noEmail: "This sign-in is a wallet, and a wallet has no email address. {business} needs an email to reach you. Add an email to your account to join.",
  openAccount: "Open your account",
  inHeading: "You are in",
  inBody: "{business} now has your name and email, so they can reach you about bookings. You do not need to book anything.",
  bookNow: "Book now",
  notOpenHeading: "This page is not available",
  notOpenBody: "It may have moved, or the business is not open to customers yet. Ask for its code again.",
  joinedMark: "Joined by QR",
  joinedOn: "Joined by QR on {date}",
  filterLabel: "Show only people who joined by QR",
  filterNote: "Showing only people who joined by QR.",
  noJoinedYet: "Nobody has joined by QR yet.",
  noJoinedHint: "Show your join code to customers.",
};

export const JOIN_WORDS_ES: JoinWords = {
  heading: "Únete a {business}",
  what: "Inicia sesión para unirte a {business}. Recibirán tu nombre y tu correo para poder contactarte sobre tus reservas.",
  receives: "{business} recibirá tu nombre y tu correo para poder contactarte sobre tus reservas.",
  privacy: "No se comparte nada hasta que pulses el botón.",
  privacyLink: "Política de privacidad",
  signIn: "Iniciar sesión para unirte",
  signedInAs: "Has iniciado sesión como {email}.",
  signInHint: "Iniciar sesión no cuesta nada y no reserva nada.",
  joinButton: "Unirme a {business}",
  joining: "Uniéndote…",
  tryAgain: "Inténtalo de nuevo",
  failed: "No funcionó, y no se guardó nada. Inténtalo de nuevo.",
  noEmail: "Esta sesión es de una wallet, y una wallet no tiene correo electrónico. {business} necesita un correo para contactarte. Añade un correo a tu cuenta para unirte.",
  openAccount: "Abrir tu cuenta",
  inHeading: "Ya estás dentro",
  inBody: "{business} ya tiene tu nombre y tu correo, así que pueden contactarte sobre tus reservas. No tienes que reservar nada.",
  bookNow: "Reservar ahora",
  notOpenHeading: "Esta página no está disponible",
  notOpenBody: "Puede que se haya movido, o que el negocio todavía no esté abierto a clientes. Pide su código de nuevo.",
  joinedMark: "Se unió por QR",
  joinedOn: "Se unió por QR el {date}",
  filterLabel: "Mostrar solo las personas que se unieron por QR",
  filterNote: "Se muestran solo las personas que se unieron por QR.",
  noJoinedYet: "Todavía nadie se ha unido por QR.",
  noJoinedHint: "Enseña tu código para unirse a tus clientes.",
};

/** The words in a language: Spanish, else English. */
export const joinWords = (locale: string): JoinWords => (locale === "es" ? JOIN_WORDS_ES : JOIN_WORDS_EN);

/** Whether a language is written right to left (the card then reads from the right). Arabic, Hebrew, Persian and Urdu, the ones ClickReserv serves. */
export const isRtlLocale = (locale: string): boolean => /^(ar|he|fa|ur)(-|$)/i.test(locale);

const fill = (text: string, values: Record<string, string>) => text.replace(/\{(\w+)\}/g, (whole, key: string) => values[key] ?? whole);

/** A sentence with {business}, {email} or {date} filled in. A name that holds "{email}" is not read again: each placeholder is filled once, from the values given. */
export const say = (text: string, values: Record<string, string>): string => fill(text, values);

/** A template cut at the first of one of its placeholders ({business}, {email}), so a part can wrap what was put there alone (in <bdi>) and keep the words round it as they are. */
export function splitAtPlaceholder(template: string, key: "business" | "email"): { before: string; after: string } | null {
  const mark = `{${key}}`;
  const at = template.indexOf(mark);
  return at === -1 ? null : { before: template.slice(0, at), after: template.slice(at + mark.length) };
}

/** A template cut at its {business}, so a part can wrap the name alone (in <bdi>) and keep the words round it as they are. */
export const splitAtBusiness = (template: string): { before: string; after: string } | null => splitAtPlaceholder(template, "business");

// ---- the mark in the owner's list --------------------------------------------------------------------------------------------------------------------------------------------------

/** A customer as the owner's list holds one, as far as the mark needs: `joinedByQrAt` is when they joined at a code (an ISO time), or null. */
export type JoinListed = { name: string; joinedByQrAt: string | null };

/** Whether a customer's `joinedByQrAt` says they joined at a code: the app wrote a time (or any text for one), not nothing and not blank. A text that is not a real time still counts, and is shown without a date. */
const joinedAtCode = (at: string | null): boolean => typeof at === "string" && at.trim() !== "";

/** The customers who joined by QR, in the order given. */
export const joinedByQr = <T extends JoinListed>(customers: readonly T[]): T[] => customers.filter((c) => joinedAtCode(c.joinedByQrAt));

/**
 * The day of a join as a person reads it ("Nov 3, 2026"), from the ISO time, in UTC so the same time reads the same everywhere; null when it is not a real time. A day that does not exist
 * ("2026-02-30") is not a time: it is never rolled forward into the next month.
 */
export function joinedDate(iso: string | null, locale = "en"): string | null {
  if (typeof iso !== "string") return null;
  const at = Date.parse(iso);
  if (!Number.isFinite(at)) return null;
  const day = /^(\d{4})-(\d{2})-(\d{2})/.exec(iso.trim());
  if (day) {
    const [, y, m, d] = day.map(Number) as [number, number, number, number];
    const written = new Date(Date.UTC(y, m - 1, d));
    if (written.getUTCFullYear() !== y || written.getUTCMonth() !== m - 1 || written.getUTCDate() !== d) return null;
  }
  return new Intl.DateTimeFormat(locale === "es" ? "es" : "en", { dateStyle: "medium", timeZone: "UTC" }).format(at);
}

/** What the mark says: "Joined by QR on Nov 3, 2026" with a date, "Joined by QR" without; null for a customer who did not join at a code (no time, or a blank one). */
export function joinedMarkWords(joinedByQrAt: string | null, words: JoinWords, locale = "en"): string | null {
  if (!joinedAtCode(joinedByQrAt)) return null;
  const date = joinedDate(joinedByQrAt, locale);
  return date ? say(words.joinedOn, { date }) : words.joinedMark;
}
