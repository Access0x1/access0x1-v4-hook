// THE SMALL LOGIC OF THE BELL, AS PURE FUNCTIONS: which notes are new (one rule, isNew, for the badge, the list and the buttons), how many are new and how that is said (on the badge, and to a screen reader), which come first (the new ones, so the
// bell never promises a note the list does not show), how many are shown and how many are not, what reading one or all of them changes, how long ago one came in words that read
// the same on every machine, which links a note may carry, what a note may say (hostile text made safe to draw), where the list goes on the screen, where the keyboard goes inside it,
// where the focus goes when what had it is gone, which presses are the second half of a double click, and what following a link does. The part that shows them (components/kit/notifications.tsx) only draws
// what these decide and tells the app what happened.
//
// Rules this file keeps: no clock and no randomness (the moment is passed in), nothing changed in place, and nothing that reads the machine's own time zone, language or
// locale: the same note reads the same word for word on the server and in the browser, which is what lets a page that was rendered on a server be taken over by the browser
// without a mismatch. It is not a store of notes (the app owns them) and it sends nothing.

import { LIMITS, type IconName } from "./design";
import { moveIndex } from "./roving";

// ---- a note, and what its tone says --------------------------------------------------------------------------------------------------------

export type NoteTone = "info" | "ok" | "warn" | "bad";

export type Note = {
  /** One note, one id. Two notes with the same id are the same note sent twice: the bell shows it once (see merged). */
  id: string;
  title: string;
  detail?: string;
  /** When it happened, as an ISO moment (see parseMoment for the forms that are read). One with no zone is taken as UTC, so it reads the same on every machine. */
  at: string;
  read: boolean;
  /** Where the note leads, if anywhere: see safeHref for what is followed. */
  href?: string;
  tone?: NoteTone;
};

/** The mark and the word of each tone, so a tone is never colour alone. The marks are the banner's (components/kit/banner.tsx), and each tone has a word of its own, so the two tones that share a mark still read differently. */
export const NOTE_TONES: Record<NoteTone, { mark: IconName; word: string }> = {
  info: { mark: "info", word: "Info" },
  ok: { mark: "check", word: "Done" },
  warn: { mark: "alert", word: "Warning" },
  bad: { mark: "alert", word: "Problem" },
};

/** The tone of a note: the one it names, and plain information when it names none (or one that is not a tone). */
export function toneOf(note: Pick<Note, "tone">): NoteTone {
  const tone = note.tone;
  return tone === "ok" || tone === "warn" || tone === "bad" ? tone : "info";
}

// ---- how many are new, and how that is said ------------------------------------------------------------------------------------------------

/**
 * A count made safe to say: a whole number, never below zero, nothing for what is not a number, and "very many" (Infinity) for a count that is past the largest whole number a machine
 * keeps exactly (a number that big is not a count of anything, and written out it would be 1e+21 or a number that is not the count).
 */
const whole = (count: number): number => (typeof count !== "number" || Number.isNaN(count) ? 0 : count > Number.MAX_SAFE_INTEGER ? Number.POSITIVE_INFINITY : Math.max(0, Math.floor(count)));

/** A whole number with a comma between thousands, the same on every machine (the browser's own number formatting is not, and a server must say what the browser will). */
const group = (n: number): string => (n === Number.POSITIVE_INFINITY ? "many" : String(n).replace(/\B(?=(\d{3})+(?!\d))/g, ","));

/**
 * Whether a note is new: it is, unless its read is exactly true. This is the one rule: the badge, the order of the list, the New mark, the Mark read button, Mark all read and
 * the words at the end of the list all ask it, so a note that is counted is a note that is shown as new and can be read. (A list read from JSON, a form or a database can hold
 * "false" or 1 where a boolean was meant; a rule that said "not read" in one place and "not true" in another would count such a note on the bell and then show it as read.)
 */
export const isNew = (note: { read?: unknown }): boolean => note.read !== true;

/** How many notes have not been read. Anything in the list that is not a note (an empty slot) is not counted. */
export const unreadCount = (list: readonly Pick<Note, "read">[]): number => list.reduce((sum, note) => (typeof note === "object" && note !== null && isNew(note) ? sum + 1 : sum), 0);

/** The most the badge says exactly: above it the badge says "99+", because a number wider than the bell is not read at a glance. */
export const BADGE_MAX = 99;

/** What the badge shows: nothing for zero, the number up to 99, and "99+" above (and for a count too big to be a number). */
export function badgeText(count: number): string {
  const n = whole(count);
  return n === 0 ? "" : n > BADGE_MAX ? `${BADGE_MAX}+` : String(n);
}

/**
 * What a screen reader hears for the bell, which is also its name for a person who speaks to their screen: the real number first, and above 99 the words of the badge as well
 * ("120 new notifications, shown as 99+"), because the name of a button has to contain what is written on it.
 */
export function bellLabel(count: number): string {
  const n = whole(count);
  if (n === 0) return "No new notifications";
  const said = n === Number.POSITIVE_INFINITY ? `More than ${BADGE_MAX}` : group(n);
  return `${said} new notification${n === 1 ? "" : "s"}${n > BADGE_MAX ? `, shown as ${BADGE_MAX}+` : ""}`;
}

// ---- when: a moment, read the same on every machine ----------------------------------------------------------------------------------------

const MINUTE = 60_000;
const HOUR = 60 * MINUTE;
const DAY = 24 * HOUR;
const MONTH_SHORT = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"] as const;

/** date, then (a T, a t or one space) the time, then a zone. A zone belongs to a time: a date alone is a day in UTC. */
const MOMENT = /^(\d{4})-(\d{2})-(\d{2})(?:[Tt ](\d{2}):(\d{2})(?::(\d{2})(?:[.,](\d{1,9}))?)?(?:([Zz])|([+-])(\d{2})(?::?(\d{2}))?)?)?$/;

const isLeap = (year: number): boolean => year % 4 === 0 && (year % 100 !== 0 || year % 400 === 0);
const daysIn = (year: number, month: number): number => [31, isLeap(year) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1] ?? 0;

/**
 * An ISO moment as milliseconds since 1970, or NaN when it is not one. This is a reader of its own and never hands the text to Date.parse, because Date.parse reads what it was
 * not given a zone for in the machine's own zone, reads junk ("1" is a date in 2001), and does not agree between browsers. The forms read are: 2026-11-15, and
 * 2026-11-15T11:55, :00, .123 with a T or (as databases write it) one space, with no zone (UTC), Z, +02:00, +0200 or +02. A day that is not in that month (the 30th of
 * February), an hour of 24, a second of 60 or a zone beyond a day are not moments. Only a text is: anything else is NaN. Digits past the third of a second are cut off.
 */
export function parseMoment(iso: string): number {
  const found = MOMENT.exec(typeof iso === "string" ? iso.trim() : "");
  if (!found) return Number.NaN;
  const num = (part: string | undefined): number => (part === undefined ? 0 : Number(part));
  const [year, month, day, hour, minute, second] = [found[1], found[2], found[3], found[4], found[5], found[6]].map(num) as [number, number, number, number, number, number];
  const milli = Number(`${found[7] ?? ""}00`.slice(0, 3));
  if (month < 1 || month > 12 || day < 1 || day > daysIn(year, month) || hour > 23 || minute > 59 || second > 59) return Number.NaN;
  const offsetHours = num(found[10]);
  const offsetMinutes = num(found[11]);
  if (offsetHours > 23 || offsetMinutes > 59) return Number.NaN;
  const sign = found[9] === "-" ? -1 : 1;
  // setUTCFullYear, not Date.UTC: Date.UTC reads the years 0 to 99 as 1900 to 1999
  const at = new Date(0);
  at.setUTCFullYear(year, month - 1, day);
  at.setUTCHours(hour, minute, second, milli);
  return at.getTime() - sign * (offsetHours * 60 + offsetMinutes) * MINUTE;
}

/** "12 Nov", and "12 Nov 2025" when the year is not the year of `now`, so an old note is never read as a recent one. In UTC. */
function dateWords(at: number, now: number): string {
  const day = new Date(at);
  const year = day.getUTCFullYear();
  const base = `${day.getUTCDate()} ${MONTH_SHORT[day.getUTCMonth()]}`;
  return year === new Date(now).getUTCFullYear() ? base : `${base} ${year}`;
}

const plural = (n: number, unit: string): string => `${n} ${unit}${n === 1 ? "" : "s"}`;
const two = (n: number): string => String(n).padStart(2, "0");

/**
 * How long ago, under a day, in the words the whole kit uses for an age: "just now" (under 45 seconds), "5 minutes ago", "3 hours ago". This is the same rule as ageWords in
 * lib/feeds.ts (the age of a price), on purpose and not by luck: one kit says one thing for one age, and tests/notify.test.ts holds the two together for every second of a day
 * (a copy of the rule rather than an import, because that file brings in the chain library and a bell is on every page). Rounded to the nearest, as that one is.
 */
export function agoWords(seconds: number): string {
  const s = Math.max(0, Math.floor(Number.isFinite(seconds) ? seconds : 0));
  if (s < 45) return "just now";
  if (s < 3600) return `${plural(Math.max(1, Math.round(s / 60)), "minute")} ago`;
  return `${plural(Math.round(s / 3600), "hour")} ago`;
}

/**
 * How long ago a moment was, for a person: agoWords for the first day, then by the calendar day in UTC, "Yesterday" and after that the date, "12 Nov". Empty when either
 * moment cannot be read. A moment more than five minutes ahead of `now` is not "just now" (it has not happened): it is shown as its date.
 */
export function ageWords(iso: string, nowIso: string): string {
  const at = parseMoment(iso);
  const now = parseMoment(nowIso);
  if (Number.isNaN(at) || Number.isNaN(now)) return "";
  const age = now - at;
  if (age < -5 * MINUTE) return dateWords(at, now);
  if (age < DAY) return agoWords(age / 1000);
  return Math.floor(now / DAY) - Math.floor(at / DAY) === 1 ? "Yesterday" : dateWords(at, now);
}

/** The whole moment, in UTC: "15 Nov 2026 11:55 UTC". For a tooltip, and for the words before the page knows what time it is. Empty when it is not a moment. */
export function momentWords(iso: string): string {
  const at = parseMoment(iso);
  if (Number.isNaN(at)) return "";
  const day = new Date(at);
  return `${day.getUTCDate()} ${MONTH_SHORT[day.getUTCMonth()]} ${day.getUTCFullYear()} ${two(day.getUTCHours())}:${two(day.getUTCMinutes())} UTC`;
}

/** The moment as one text the page's own <time> tag can carry, whatever form it was written in: "2026-11-15T11:55:00.000Z". Empty when it is not a moment. */
export function isoOf(iso: string): string {
  const at = parseMoment(iso);
  return Number.isNaN(at) ? "" : new Date(at).toISOString();
}

/** What a note says about when: the whole moment until the page knows what time it is (`now` is null), then how long ago. */
export const whenWords = (iso: string, now: string | null): string => (now === null ? momentWords(iso) : ageWords(iso, now));

// ---- which come first, and how many are shown ----------------------------------------------------------------------------------------------

type Orderable = Pick<Note, "id" | "at"> & { read?: boolean; title?: string };

/** The time of a note for putting in order: a note whose time cannot be read is the oldest there is. */
const timeOf = (note: Pick<Note, "at">): number => {
  const at = parseMoment(note.at);
  return Number.isNaN(at) ? Number.NEGATIVE_INFINITY : at;
};

/** Notes in order. The time of each is read once (not again at every comparison, which made ten thousand notes take 48 ms), and the sort is stable. */
function sorted<T extends Orderable>(list: readonly T[], unreadFirst: boolean): T[] {
  return list
    .map((note) => ({ note, time: timeOf(note), unread: isNew(note) }))
    .sort((a, b) => {
      if (unreadFirst && a.unread !== b.unread) return a.unread ? -1 : 1;
      if (a.time !== b.time) return a.time > b.time ? -1 : 1;
      const x = String(a.note.id);
      const y = String(b.note.id);
      return x < y ? -1 : x > y ? 1 : 0;
    })
    .map((entry) => entry.note);
}

/** Newest first. A tie in time goes by id, so the order never depends on the order the notes arrived in; a note whose time cannot be read goes last. The list it is given is not changed. */
export const newestFirst = <T extends Pick<Note, "id" | "at">>(list: readonly T[]): T[] => sorted(list, false);

/**
 * One note for one id. Two notes with the same id are the same note sent twice (the app keeps one state per id: reading the id reads both), so the bell shows it once, as the
 * newest of them, and it is new unless every copy has been read. The first of two alike in time (and in title) stays. Anything that is not a note is left out. The list it is
 * given is not changed, and a note that has no twin is the very same object.
 */
export function merged<T extends Orderable>(list: readonly T[]): T[] {
  const byId = new Map<string, { best: T; time: number; read: boolean }>();
  for (const note of list) {
    if (typeof note !== "object" || note === null) continue;
    const key = String(note.id);
    const time = timeOf(note);
    const seen = byId.get(key);
    if (!seen) {
      byId.set(key, { best: note, time, read: note.read === true });
      continue;
    }
    seen.read = seen.read && note.read === true;
    if (time > seen.time || (time === seen.time && String(note.title ?? "") < String(seen.best.title ?? ""))) [seen.best, seen.time] = [note, time];
  }
  return [...byId.values()].map(({ best, read }) => (read === (best.read === true) ? best : { ...best, read }));
}

/**
 * What the list shows, from every note the app has: the new ones first (so a note the badge counts is a note the list shows, up to five), newest first within each, then the read
 * ones. At most `max` (five: a group is at most five, Miller). It says how many more there are, how many of those are new, and how many are new in all (the number on the bell).
 */
export function visible<T extends Orderable>(list: readonly T[], max: number = LIMITS.group): { shown: T[]; more: number; moreUnread: number; unread: number } {
  const all = sorted(merged(list), true);
  const shown = all.slice(0, Number.isNaN(max) ? LIMITS.group : Math.max(0, Math.floor(max)));
  const unread = all.filter(isNew).length;
  return { shown, more: all.length - shown.length, moreUnread: unread - shown.filter(isNew).length, unread };
}

// ---- reading one, reading all --------------------------------------------------------------------------------------------------------------

/** The list with one note read (every note that has that id, as merged says: 1 and "1" are one id). Nothing is changed in place; a note that is not the one (or is not there at all) is the very same object. */
export const markRead = (list: readonly Note[], id: string): Note[] => list.map((note) => (String(note.id) === String(id) && isNew(note) ? { ...note, read: true } : note));

/** The list with every note read. Nothing is changed in place. */
export const markAllRead = (list: readonly Note[]): Note[] => list.map((note) => (isNew(note) ? { ...note, read: true } : note));

/**
 * What following a note's link does: it reads the note if it was new (the person went to it), and the list closes unless the link was opened somewhere else with a modifier
 * key (the person is still here, with the list as it was). `call` says which of the app's callbacks is told: the app's own onFollow when it gave one, and otherwise onMarkRead (a
 * note that was followed has been read), and none when the note was read already.
 */
export function followEffect(
  read: boolean,
  keys: { metaKey?: boolean; ctrlKey?: boolean; shiftKey?: boolean; altKey?: boolean },
  hasOnFollow = false,
): { markRead: boolean; close: boolean; call: "onFollow" | "onMarkRead" | null } {
  return { markRead: !read, close: !keys.metaKey && !keys.ctrlKey && !keys.shiftKey && !keys.altKey, call: read ? null : hasOnFollow ? "onFollow" : "onMarkRead" };
}

// ---- what a note may say -------------------------------------------------------------------------------------------------------------------

/** The most of a title that is drawn: more is cut with an ellipsis (a title of 4,000 letters is not read, and made one note taller than the screen). The whole of it stays in the tooltip. */
export const TITLE_MAX = 120;
/** The most of a detail that is drawn. */
export const DETAIL_MAX = 200;
/** What a note with nothing to say for a title is called. */
export const UNTITLED = "Untitled notification";

/**
 * What draws nothing, or draws other text backwards: the marks that make the text after them run the other way (the overrides, embeddings and isolates, U+202A to U+202E and
 * U+2066 to U+2069, and the Arabic letter mark U+061C: one in a title turns "evil" into "live" on the screen), the control characters, the zero-width space, the word joiner, the
 * invisible operators and the inhibit and activate marks (U+2060 to U+206F), the byte order mark, the grapheme joiner, the Mongolian variation selectors, the annotation marks,
 * the musical formatting marks, the tag characters (a way to hide a message inside a title), and the fillers that are blank on the screen. What real text needs is kept: the
 * joiners of emoji and some scripts (U+200C, U+200D), the plain left and right marks (U+200E, U+200F) and the variation selectors (U+FE00 to U+FE0F, which make a heart red) are
 * kept between letters and dropped where they follow nothing (see plainText), and a blank braille cell is a space.
 */
const DRAWS_NOTHING = /[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f\u00ad\u034f\u061c\u115f\u1160\u17b4\u17b5\u180b-\u180e\u200b\u202a-\u202e\u2060-\u206f\u3164\ufeff\uffa0\ufff9-\ufffb\u{1d173}-\u{1d17a}\u{e0020}-\u{e007f}]/gu;

/** What draws nothing alone: joiners, the left and right marks and variation selectors. A text of only these, and spaces, is blank. */
const BLANK = /^[\u200c-\u200f\ufe00-\ufe0f ]*$/;

/** More than eight marks on one letter: no language needs them, a stack of two thousand is a way to draw over the lines above and below a note (zalgo), and the first eight are kept. */
const MARK_STACK = /(\p{M}{8})\p{M}+/gu;

/**
 * A text as it is drawn: only a text (anything else is empty), without what draws nothing or reorders, white space made one space and trimmed, a joiner or variation selector
 * that follows nothing dropped (it has nothing to join), a stack of more than eight marks on one letter cut to eight, and empty when nothing is left that draws anything (so a title of invisible characters is the untitled one).
 */
export function plainText(text: unknown): string {
  if (typeof text !== "string") return "";
  const plain = text
    .replace(DRAWS_NOTHING, "")
    .replace(MARK_STACK, "$1")
    .replace(/[\s\u2800]+/g, " ")
    .replace(/(^| )[\u200c\u200d\ufe00-\ufe0f]+/g, "$1")
    .replace(/ +/g, " ")
    .trim();
  return BLANK.test(plain) ? "" : plain;
}

/**
 * One letter as it is drawn: a flag (two regional letters), or one character with what is joined to it (the marks over it, a skin tone, a variation selector (they are marks), and each character
 * a joiner ties on: a family is one letter). The marks and joined characters are at most eight, so a stack of two thousand marks is not one letter that is never cut.
 */
const LETTER = /(?:\p{Regional_Indicator}{2}|[\s\S])(?:[\p{M}\u{1f3fb}-\u{1f3ff}]|\u200d(?:\p{Regional_Indicator}{2}|[\s\S])){0,8}/gu;

/** A text cut to at most `max` letters (whole letters as they are drawn: a flag, a family or a letter with its marks is never cut in the middle), ending in an ellipsis when it was cut. */
export function clip(text: string, max: number): string {
  const letters = text.match(LETTER) ?? [];
  const room = Number.isFinite(max) ? Math.max(1, Math.floor(max)) : letters.length;
  return letters.length <= room ? text : `${letters.slice(0, room - 1).join("").trimEnd()}\u2026`;
}

/** What is drawn for a note: its title and detail made plain and cut, the whole title when it was cut (null when it was not), and the name of its Mark read button. */
export function noteWords(note: Pick<Note, "title" | "detail">): { title: string; fullTitle: string | null; detail: string | null; readLabel: string } {
  const full = plainText(note.title) || UNTITLED;
  const title = clip(full, TITLE_MAX);
  const detail = plainText(note.detail);
  return { title, fullTitle: title === full ? null : full, detail: detail === "" ? null : clip(detail, DETAIL_MAX), readLabel: `Mark read: ${title}` };
}

// ---- where a note may lead -----------------------------------------------------------------------------------------------------------------

/**
 * The address a note's link may have, or undefined. A note comes from the app's data, and some of that data is written by other people, so what is followed is
 * narrow: a path on this site (it starts with a slash: /merchant/desk/orders), a ?query or a #place on this page, or a secure (https) address with a host. Everything
 * else is dropped: a script address (javascript:), a data address, a plain http one, a protocol-relative one (//host names some other host without saying so),
 * anything with a space or a control character (browsers ignore a tab or a line break inside an address, which is how a script address hides), and a backslash
 * (some browsers read it as a slash).
 */
export function safeHref(href: string | undefined): string | undefined {
  if (typeof href !== "string") return undefined;
  const text = href.trim();
  if (text === "" || /[\s\u0000-\u001f\u007f\\]/.test(text)) return undefined;
  if (text.startsWith("?") || text.startsWith("#")) return text;
  if (text.startsWith("/")) return text.startsWith("//") ? undefined : text;
  try {
    // a secure address with no host does not parse (https:// throws), so a parsed one has a host
    return new URL(text).protocol === "https:" ? text : undefined;
  } catch {
    return undefined;
  }
}

// ---- where the list goes -------------------------------------------------------------------------------------------------------------------

/** A box on the screen, in pixels from the top left of the window (what getBoundingClientRect gives). */
export type Box = { top: number; right: number; bottom: number; left: number };

const GAP = 6;
const MARGIN = 8;

/**
 * Where the list goes, from the bell's box, the size the list would like to be (`size`, as the stylesheet makes it) and the size of the window: its left and top, and
 * the tallest it may be when it does not all fit (null when it does). Its right edge is the bell's, kept 8 px inside the window on either side. It is 6 px under the
 * bell unless all of it does not fit there and there is more room above, and when it fits on neither side it is made as tall as the room it has (the notes scroll
 * inside it). It is never taller than the window less its margins and never outside them, even when the bell itself is scrolled off the screen (then the list stays at
 * the edge of the window nearest the bell, where it can be read), and it never covers a bell that can be seen.
 */
export function placement(bell: Box, size: { width: number; height: number }, view: { width: number; height: number }): { left: number; top: number; maxHeight: number | null } {
  const below = view.height - bell.bottom - GAP - MARGIN;
  const above = bell.top - GAP - MARGIN;
  const up = size.height > below && above > below;
  const room = Math.min(Math.max(0, up ? above : below), Math.max(0, view.height - 2 * MARGIN));
  const tall = Math.min(size.height, room);
  const top = up ? bell.top - GAP - tall : bell.bottom + GAP;
  return {
    left: Math.max(MARGIN, Math.min(bell.right - size.width, view.width - size.width - MARGIN)),
    top: Math.min(Math.max(top, MARGIN), Math.max(MARGIN, view.height - MARGIN - tall)),
    maxHeight: size.height > room ? room : null,
  };
}

// ---- the end of the list -------------------------------------------------------------------------------------------------------------------

/**
 * The words at the end of the list. With a page to go to: "See all", and "See all (3 more)" when some are not shown, "See all (3 more, 1 new)" when some of those are new.
 * With no page to go to, a link would lead nowhere, so it is only the plain fact, "3 more are not shown (1 new)". Empty when there is nothing to say.
 */
export function endWords(more: number, hasPage: boolean, moreUnread = 0): string {
  const n = whole(more);
  const fresh = Math.min(whole(moreUnread), n);
  if (hasPage) return n > 0 ? `See all (${group(n)} more${fresh > 0 ? `, ${group(fresh)} new` : ""})` : "See all";
  return n > 0 ? `${group(n)} more ${n === 1 ? "is" : "are"} not shown${fresh > 0 ? ` (${group(fresh)} new)` : ""}` : "";
}

// ---- the keyboard inside the list ----------------------------------------------------------------------------------------------------------

/**
 * Where the arrow keys take the focus among `count` things to press, in the order they are on the page, when it is on number `from` (-1 when it is on none of
 * them, as when the panel itself has it). Down and Right go forward, Up and Left go back, round the ends; Home and End go to the ends. Null for any other key
 * (it goes through) and for nothing to press. The wrapping is lib/roving.ts's, the same as the tabs and the menu.
 */
export function stepFocus(from: number, key: string, count: number): number | null {
  if (count <= 0) return null;
  const inside = from >= 0 && from < count;
  const start = inside ? from : key === "ArrowUp" || key === "ArrowLeft" ? 0 : count - 1;
  return moveIndex(start, key, count, "y") ?? moveIndex(start, key, count, "x");
}

/** Which of `count` things to press gets the focus when the one at `index` has gone: the one that took its place, the last if it was the last, none (-1) when nothing is left (or the count is not one). */
export function focusAfterRemoval(index: number, count: number): number {
  if (!(count > 0)) return -1;
  const at = Number.isFinite(index) ? Math.floor(index) : 0;
  return Math.min(Math.max(0, at), Math.floor(count) - 1);
}

/** What had the focus: its key (the same control keeps its key from one drawing to the next) and its place among the things to press. */
export type FocusMemory = { key: string; index: number };

/**
 * Where the focus goes after the list changed and what had it is gone: to the same control if it is still there (it may have moved), otherwise to the one that took its place
 * (or the last, if it was the last), and -1 when nothing is left to press (the panel itself has it then). It does not matter why the control went (it was read, a newer note
 * pushed it out, the app took the note away): the focus is never left on the page behind the list with the list still open.
 */
export function focusAfterChange(before: FocusMemory, keys: readonly string[]): number {
  const same = keys.indexOf(before.key);
  return same >= 0 ? same : focusAfterRemoval(before.index, keys.length);
}

// ---- a press that is the second half of a double click -------------------------------------------------------------------------------------

/** A press inside the list: when (the event's own time in milliseconds), where on the screen, and how many presses in a row the browser counts it as (0 for a key). */
export type Press = { at: number; x: number; y: number; detail: number };

/** A second press this soon after the first, in milliseconds, is part of the first one. */
export const STRAY_MS = 500;
/** and this close to it, in pixels. */
export const STRAY_PX = 24;

/**
 * Whether a press is the second half of a double click that was meant for something else. Pressing Mark read takes the button away and the note under it (a link, or the next
 * Mark read, or Close) slides under the finger, so the second click of a double click would follow a link or read another note. A press with the mouse or a finger that comes
 * within half a second and a finger's width of the one before is ignored. A key is never held back by place (keys have none), and a press with no earlier press is never stray.
 */
export function strayPress(before: Press | null, now: Press): boolean {
  if (before === null || now.detail < 1) return false;
  const since = now.at - before.at;
  return since >= 0 && since < STRAY_MS && Math.hypot(now.x - before.x, now.y - before.y) < STRAY_PX;
}
