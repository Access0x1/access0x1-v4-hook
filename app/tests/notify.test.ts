// THE BELL: how many notes are new and how that is said, which come first (the new ones, so the bell never counts a note the list does not show), what reading one or all or following
// one changes, how a moment is read and how long ago it was in words that are the same on every machine and in every browser, what a note may say and where it may lead, where the
// list goes on the screen, the end of the list, the keys inside it, where the focus goes when what had it is gone, and which presses are the second half of a double click. All of it
// is a pure function (lib/notify.ts). The second half of the file draws the bell on the server (react-dom/server, no browser) to hold the laws that are about what the page is sent:
// no landmark of its own, one key for one note, plain text, and the same words in every time zone (which is what lets a browser take over a server's page without a mismatch).
// What needs a browser (the focus itself, a real double click, the reduced-motion first frame) cannot be held here: the pure rules behind each are tested above, the source rules at the end
// hold that the part uses them, and the browser run is in the builder's report.

import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { createElement } from "react";
import { describe, expect, it, vi } from "vitest";

import { NotificationsDemo, SAMPLE_LINKS, SAMPLE_MANY, SAMPLE_NOW, SAMPLE_ODD, SAMPLE_OLDER, SAMPLE_SIX, SAMPLE_TWICE } from "../components/kit/demos/notifications";
import type { BannerTone } from "../components/kit/banner";
import { NotificationBell } from "../components/kit/notifications";
import { AREAS, pagesOf } from "../lib/areas";
import { LIMITS } from "../lib/design";
import { ageWords as feedAge } from "../lib/feeds";
import {
  BADGE_MAX,
  DETAIL_MAX,
  NOTE_TONES,
  STRAY_MS,
  STRAY_PX,
  TITLE_MAX,
  UNTITLED,
  ageWords,
  agoWords,
  badgeText,
  bellLabel,
  clip,
  endWords,
  focusAfterChange,
  focusAfterRemoval,
  followEffect,
  isNew,
  isoOf,
  markAllRead,
  markRead,
  merged,
  momentWords,
  newestFirst,
  noteWords,
  parseMoment,
  placement,
  plainText,
  safeHref,
  stepFocus,
  strayPress,
  toneOf,
  unreadCount,
  visible,
  whenWords,
  type Box,
  type Note,
  type NoteTone,
  type Press,
} from "../lib/notify";

// react-dom comes with no types here and no types package may be added, so the server renderer is loaded by name and typed by the one thing this file uses of it.
const { renderToStaticMarkup } = createRequire(import.meta.url)("react-dom/server") as { renderToStaticMarkup: (node: unknown) => string };

const NOW = "2026-11-15T12:00:00.000Z";
const T = "2026-11-15T10:00:00.000Z";
const S = 1000;
const M = 60 * S;
const H = 60 * M;
const D = 24 * H;
/** The moment `ms` before NOW. */
const ago = (ms: number): string => new Date(Date.parse(NOW) - ms).toISOString();
const n = (id: string, at: string, over: Partial<Note> = {}): Note => ({ id, title: `Note ${id}`, at, read: false, ...over });
/** A list that cannot be changed in place: a function that tries to is stopped with an error, not trusted to behave. */
const frozen = (list: Note[]): readonly Note[] => Object.freeze(list.map((note) => Object.freeze(note)));
const ids = (list: readonly { id: string }[]): string[] => list.map((x) => x.id);

/** Runs `run` once in each of these time zones (the machine's own zone is set for the moment) and gives back what it said in each. */
const ZONES = ["UTC", "America/New_York", "America/Los_Angeles", "Asia/Kolkata", "Pacific/Kiritimati", "Pacific/Chatham"] as const;
function inEveryZone<T>(run: () => T): T[] {
  const was = process.env.TZ;
  try {
    return ZONES.map((zone) => {
      process.env.TZ = zone;
      return run();
    });
  } finally {
    if (was === undefined) delete process.env.TZ;
    else process.env.TZ = was;
  }
}

describe("how many are new, and how that is said", () => {
  it("counts the notes that have not been read", () => {
    expect(unreadCount([])).toBe(0);
    expect(unreadCount([n("a", T, { read: true }), n("b", T), n("c", T)])).toBe(2);
    expect(unreadCount([n("a", T, { read: true })])).toBe(0);
  });

  it("does not stop at a slot with no note in it, and does not count one", () => {
    const hole = null as unknown as Note;
    expect(unreadCount([hole])).toBe(0);
    expect(unreadCount([hole, n("a", T), undefined as unknown as Note, n("b", T, { read: true })])).toBe(1);
  });

  it("puts nothing on the badge for none, the number up to 99, and 99+ above", () => {
    expect(BADGE_MAX).toBe(99);
    expect([0, 1, 9, 10, 98, 99, 100, 120, 1_000_000].map((count) => badgeText(count))).toEqual(["", "1", "9", "10", "98", "99", "99+", "99+", "99+"]);
  });

  it("says nothing for what is not a count, a whole number for a fraction, and 99+ for a count too big to be a number", () => {
    expect(badgeText(-3)).toBe("");
    expect(badgeText(Number.NaN)).toBe("");
    expect(badgeText(Number.NEGATIVE_INFINITY)).toBe("");
    expect(badgeText(2.9)).toBe("2");
    expect(badgeText(99.9)).toBe("99");
    expect(badgeText(100.2)).toBe("99+");
    expect(badgeText(Number.POSITIVE_INFINITY)).toBe("99+");
    expect(bellLabel(Number.NaN)).toBe("No new notifications");
    expect(bellLabel(-1)).toBe("No new notifications");
    expect(bellLabel(Number.NEGATIVE_INFINITY)).toBe("No new notifications");
    expect(bellLabel(Number.POSITIVE_INFINITY)).toBe("More than 99 new notifications, shown as 99+");
  });

  it("tells a screen reader the real number, with the right singular and plural, and the same words everywhere (a comma between thousands)", () => {
    expect(bellLabel(0)).toBe("No new notifications");
    expect(bellLabel(1)).toBe("1 new notification");
    expect(bellLabel(7)).toBe("7 new notifications");
    expect(bellLabel(99)).toBe("99 new notifications");
    expect(bellLabel(1234)).toBe("1,234 new notifications, shown as 99+");
    expect(bellLabel(1_234_567)).toBe("1,234,567 new notifications, shown as 99+");
    expect(bellLabel(1000)).toBe("1,000 new notifications, shown as 99+");
    expect(bellLabel(100)).toBe("100 new notifications, shown as 99+");
  });

  it("names the bell with the words written on it: whenever the badge says 99+, the name contains 99+ (and the real number first)", () => {
    for (const count of [1, 50, 99, 100, 120, 5000, Number.POSITIVE_INFINITY]) {
      const badge = badgeText(count);
      expect(bellLabel(count), String(count)).toContain(badge);
    }
    expect(bellLabel(120).startsWith("120 ")).toBe(true);
    expect(bellLabel(120)).toBe("120 new notifications, shown as 99+");
  });
});

describe("tones: never colour alone", () => {
  it("has the banner's four tones, no more and no fewer (the type fails to compile when the two drift apart)", () => {
    type Same<A, B> = [A] extends [B] ? ([B] extends [A] ? true : never) : never;
    const same: Same<NoteTone, BannerTone> = true;
    expect(same).toBe(true);
    expect(Object.keys(NOTE_TONES)).toEqual(["info", "ok", "warn", "bad"]);
  });

  it("gives every tone a mark and a word, and every tone a word of its own", () => {
    for (const [tone, { mark, word }] of Object.entries(NOTE_TONES)) {
      expect(mark.length, `${tone} mark`).toBeGreaterThan(0);
      expect(word.length, `${tone} word`).toBeGreaterThan(0);
    }
    expect(new Set(Object.values(NOTE_TONES).map((t) => t.word)).size).toBe(4);
  });

  it("uses the banner's marks: a tick, a triangle for a warning and for a problem, and an i", () => {
    expect(NOTE_TONES.info.mark).toBe("info");
    expect(NOTE_TONES.ok.mark).toBe("check");
    expect(NOTE_TONES.warn.mark).toBe("alert");
    expect(NOTE_TONES.bad.mark).toBe("alert");
  });

  it("takes a note with no tone, or with one that is not a tone, as plain information", () => {
    expect(toneOf({})).toBe("info");
    expect(toneOf({ tone: "bad" })).toBe("bad");
    expect(toneOf({ tone: "warn" })).toBe("warn");
    expect(toneOf({ tone: "ok" })).toBe("ok");
    expect(toneOf({ tone: "loud" as NoteTone })).toBe("info");
  });
});

describe("a moment is read by this file's own reader, the same on every machine", () => {
  const noon = Date.UTC(2026, 10, 15, 12, 0, 0);

  it("reads every form of the same noon as the same moment: T or a space or a lower-case t, no zone (UTC), Z, +00, and zones with a colon, without one, and with the hours only", () => {
    const forms = [
      "2026-11-15T12:00:00Z",
      "2026-11-15T12:00:00.000Z",
      "2026-11-15T12:00:00",
      "2026-11-15T12:00",
      "2026-11-15 12:00:00",
      "2026-11-15 12:00",
      "2026-11-15 12:00:00Z",
      "2026-11-15t12:00:00z",
      "2026-11-15 12:00:00+00",
      "2026-11-15 12:00:00+00:00",
      "2026-11-15 14:00:00+02:00",
      "2026-11-15 14:00:00+0200",
      "2026-11-15 14:00:00+02",
      "2026-11-15 07:00:00-05:00",
      "2026-11-15 17:30:00+05:30",
      "  2026-11-15 12:00:00  ",
      "2026-11-15 12:00:00,0",
    ];
    for (const form of forms) expect(parseMoment(form), JSON.stringify(form)).toBe(noon);
  });

  it("reads a date alone as midnight in UTC, and cuts the fraction of a second to thousandths (never rounding it up)", () => {
    expect(parseMoment("2026-11-15")).toBe(Date.UTC(2026, 10, 15));
    expect(parseMoment("2026-11-15 12:00:00.5")).toBe(noon + 500);
    expect(parseMoment("2026-11-15 12:00:00.05")).toBe(noon + 50);
    expect(parseMoment("2026-11-15 12:00:00.123456789")).toBe(noon + 123);
    expect(parseMoment("2026-11-15 12:00:00,25")).toBe(noon + 250);
    expect(parseMoment("2026-11-15 12:00:00.9999")).toBe(noon + 999);
  });

  it("counts a zone as the zone it is, in both directions, and to the minute", () => {
    expect(parseMoment("2026-11-15T14:55:00+03:00")).toBe(Date.UTC(2026, 10, 15, 11, 55));
    expect(parseMoment("2026-11-15T07:00:00-05:00")).toBe(noon);
    expect(parseMoment("2026-11-15T00:00:00-23:59")).toBe(Date.UTC(2026, 10, 15, 23, 59));
    expect(parseMoment("2026-11-15T12:00:00+23:59")).toBe(Date.UTC(2026, 10, 14, 12, 1));
    expect(parseMoment("2026-11-15T12:30:00-00:30")).toBe(noon + H);
  });

  it("reads the edges of the calendar: leap days, the last second of a year, the first and last years, the years before 100 as themselves", () => {
    expect(parseMoment("2024-02-29")).toBe(Date.UTC(2024, 1, 29));
    expect(parseMoment("2000-02-29")).toBe(Date.UTC(2000, 1, 29));
    expect(parseMoment("2026-12-31T23:59:59.999Z")).toBe(Date.UTC(2026, 11, 31, 23, 59, 59, 999));
    expect(parseMoment("9999-12-31T23:59:59.999Z")).toBe(253_402_300_799_999);
    expect(parseMoment("1970-01-01T00:00:00Z")).toBe(0);
    expect(parseMoment("0000-01-01")).toBe(-62_167_219_200_000);
    expect(new Date(parseMoment("0050-06-15")).getUTCFullYear()).toBe(50);
    expect(parseMoment("2026-01-31")).toBe(Date.UTC(2026, 0, 31));
    expect(parseMoment("2026-04-30")).toBe(Date.UTC(2026, 3, 30));
    expect(parseMoment("2026-12-01T00:00:00")).toBe(Date.UTC(2026, 11, 1));
    expect(parseMoment("2026-11-15T23:59:59")).toBe(Date.UTC(2026, 10, 15, 23, 59, 59));
  });

  it("is not a moment: a day that is not in that month, an hour of 24, a minute or second of 60, a zone of a day or more", () => {
    for (const bad of ["2026-02-29", "2026-02-30", "2100-02-29", "2026-04-31", "2026-06-31", "2026-09-31", "2026-11-31", "2026-01-32", "2026-13-01", "2026-00-10", "2026-01-00"]) expect(parseMoment(bad), bad).toBeNaN();
    for (const bad of ["2026-11-15T24:00", "2026-11-15T23:60", "2026-11-15T12:00:60", "2026-11-15T12:00+24:00", "2026-11-15T12:00+02:60", "2026-11-15T12:00-24:00"]) expect(parseMoment(bad), bad).toBeNaN();
  });

  it("is not a moment: junk, a part of one, other layouts, a zone with no time, a space before the zone, other digits, and what is not a text", () => {
    const junk = ["", "   ", "1", "now", "2026", "2026-11", "2026-1-5", "20261115", "20261115T120000Z", "2026-11-15T12", "2026-11-15T12:00:00 +02:00", "2026-11-15Z", "2026-11-15+02:00", "2026-11-15T12:00:00ZZ", "2026-11-15T12:00:00.Z", "2026-11-15T12:00:00.", "11/15/2026", "Nov 15 2026", "15 Nov 2026 12:00", "+002026-11-15", "\uff12\uff10\uff12\uff16-11-15", "2026-11-15T12:00:00\u200b", "2026-11-15\u200b 12:00", "2026-11-15T12:00:00+2", "2026-11-15T12:00:00+02:0", "2026-11-15  12:00", "2026-11-15T12:00:00.1234567890"];
    for (const bad of junk) expect(parseMoment(bad), JSON.stringify(bad)).toBeNaN();
    for (const bad of [20_261_115, null, undefined, {}, [], true]) expect(parseMoment(bad as unknown as string)).toBeNaN();
  });

  it("reads the same moment in every time zone, however it is written (the engine's own reader does not: it reads a space form in the machine's zone)", () => {
    const forms = ["2026-11-15 11:55:00", "2026-11-15T11:55:00", "2026-11-15 11:55", "2026-11-15", "2026-11-15 11:55:00.5", "2026-03-29 01:30:00", "2026-11-01 01:30:00"];
    const seen = inEveryZone(() => forms.map((form) => [parseMoment(form), ageWords(form, NOW), momentWords(form), isoOf(form)]));
    for (const one of seen) expect(one).toEqual(seen[0]);
    expect(seen[0]?.[0]).toEqual([Date.UTC(2026, 10, 15, 11, 55), "5 minutes ago", "15 Nov 2026 11:55 UTC", "2026-11-15T11:55:00.000Z"]);
  });

  it("is the one reader of every moment in the file: no word of the bell is made with the engine's own date reader", () => {
    const source = readFileSync("lib/notify.ts", "utf8").replace(/\/\/.*$/gm, "").replace(/\/\*[\s\S]*?\*\//g, "");
    expect(source).not.toMatch(/Date\.parse\s*\(/);
    expect(source).not.toMatch(/new Date\(\s*[a-z]+\s*\)\.(getFullYear|getMonth|getDate|getHours|getMinutes|toLocale)/);
    expect(source).not.toMatch(/toLocale(String|DateString|TimeString)|Intl\./);
    expect("const t = Date.parse(x);").toMatch(/Date\.parse\s*\(/); // the pattern can match (a control)
  });

  it("writes a moment as one ISO text for the <time> tag, in UTC, and nothing for what is not a moment", () => {
    expect(isoOf("2026-11-15 11:55:00")).toBe("2026-11-15T11:55:00.000Z");
    expect(isoOf("2026-11-15T14:55:00+03:00")).toBe("2026-11-15T11:55:00.000Z");
    expect(isoOf("2026-11-15")).toBe("2026-11-15T00:00:00.000Z");
    expect(isoOf("junk")).toBe("");
    expect(isoOf("")).toBe("");
  });
});

describe("newest first", () => {
  it("puts the newest note first and does not change the list it was given", () => {
    const list = frozen([n("a", "2026-11-15T10:00:00Z"), n("b", "2026-11-15T12:00:00Z"), n("c", "2026-11-15T11:00:00Z")]);
    expect(ids(newestFirst(list))).toEqual(["b", "c", "a"]);
    expect(ids(list)).toEqual(["a", "b", "c"]);
  });

  it("breaks a tie in time by id, so the order does not depend on how they arrived", () => {
    const list = [n("z", T), n("m", T), n("a", T)];
    expect(ids(newestFirst(list))).toEqual(["a", "m", "z"]);
    expect(ids(newestFirst([...list].reverse()))).toEqual(["a", "m", "z"]);
  });

  it("is stable: two notes alike in time and id keep the order they came in", () => {
    const list = [n("x", T, { title: "first" }), n("x", T, { title: "second" })];
    expect(newestFirst(list).map((x) => x.title)).toEqual(["first", "second"]);
  });

  it("puts a note whose time cannot be read last, and orders by the real moment when the zones differ", () => {
    const list = [n("bad", "not a time"), n("old", "2020-01-01T00:00:00Z"), n("mid", "2026-11-15T12:00:00+02:00"), n("new", "2026-11-15T11:00:00Z")];
    expect(ids(newestFirst(list))).toEqual(["new", "mid", "old", "bad"]);
    expect(ids(newestFirst([n("b", "x"), n("a", "y")]))).toEqual(["a", "b"]);
  });

  it("puts a space-form moment where it belongs against a Z one, in every zone", () => {
    const seen = inEveryZone(() => ids(newestFirst([n("a", "2026-11-15 11:55:00"), n("b", "2026-11-15T11:56:00Z"), n("c", "2026-11-15T11:54:00Z")])));
    for (const one of seen) expect(one).toEqual(["b", "a", "c"]);
  });

  it("reads each note's time once, not at every comparison (ten thousand notes in a fraction of a second, not 48 ms of parsing)", () => {
    const many = Array.from({ length: 10_000 }, (_, i) => n(`n${i}`, new Date(Date.parse(NOW) - ((i * 7919) % 100_000) * M).toISOString()));
    const spy = vi.spyOn(String.prototype, "trim");
    const sorted = newestFirst(many);
    const reads = spy.mock.calls.length;
    spy.mockRestore();
    expect(sorted).toHaveLength(10_000);
    expect(reads).toBeLessThan(20_000); // one reading per note (10,000): sorting 10,000 notes compares them about 130,000 times
  });
});

describe("one note for one id", () => {
  it("leaves a list with no twins as it is: the very same notes, in the order they came", () => {
    const list = frozen([n("b", T), n("a", T)]);
    const out = merged(list);
    expect(out).toEqual([...list]);
    expect(out[0]).toBe(list[0]);
    expect(out[1]).toBe(list[1]);
  });

  it("shows two notes with one id as the newest of them, and does not change the list it was given", () => {
    const list = frozen([n("x", "2026-11-15T10:00:00Z", { title: "old copy" }), n("x", "2026-11-15T11:00:00Z", { title: "new copy" }), n("y", T)]);
    const out = merged(list);
    expect(out.map((x) => x.title)).toEqual(["new copy", "Note y"]);
    expect(list).toHaveLength(3);
  });

  it("takes the one with the smaller title when the times are alike, whichever came first (and the first when the titles are alike too)", () => {
    expect(merged([n("x", T, { title: "b" }), n("x", T, { title: "a" })]).map((x) => x.title)).toEqual(["a"]);
    expect(merged([n("x", T, { title: "a" }), n("x", T, { title: "b" })]).map((x) => x.title)).toEqual(["a"]);
    const first = n("x", T, { title: "same", detail: "first" });
    expect(merged([first, n("x", T, { title: "same", detail: "second" })])[0]).toBe(first);
  });

  it("is new unless every copy has been read (the app keeps one state for one id)", () => {
    expect(merged([n("x", T, { read: true }), n("x", T)])[0]?.read).toBe(false);
    expect(merged([n("x", T), n("x", T, { read: true })])[0]?.read).toBe(false);
    expect(merged([n("x", T, { read: true }), n("x", T, { read: true })])[0]?.read).toBe(true);
    expect(merged([n("x", "2026-11-15T11:00:00Z", { read: true }), n("x", "2026-11-15T10:00:00Z")])[0]?.read).toBe(false);
  });

  it("counts an id once whatever its type, and leaves out what is not a note", () => {
    const odd = [{ id: 1 as unknown as string, at: T, title: "number", read: false }, { id: "1", at: T, title: "text", read: false }, null as unknown as Note, undefined as unknown as Note];
    expect(merged(odd)).toHaveLength(1);
  });

  it("keeps a count and a Mark read honest for the same id twice: x, x, y is two new notes, and reading x leaves one", () => {
    const list = [n("x", T), n("x", T), n("y", T)];
    expect(unreadCount(merged(list))).toBe(2);
    expect(unreadCount(merged(markRead(list, "x")))).toBe(1);
    expect(visible(list).unread).toBe(2);
    expect(ids(visible(list).shown)).toEqual(["x", "y"]);
  });
});

describe("how many are shown, and which: the new ones first", () => {
  const eight = Array.from({ length: 8 }, (_, i) => n(`n${i}`, `2026-11-15T0${i}:00:00Z`));

  it("shows the newest five, and says how many more there are", () => {
    expect(LIMITS.group).toBe(5);
    const { shown, more, moreUnread, unread } = visible(eight);
    expect(ids(shown)).toEqual(["n7", "n6", "n5", "n4", "n3"]);
    expect(shown).toHaveLength(LIMITS.group);
    expect([more, moreUnread, unread]).toEqual([3, 3, 8]);
  });

  it("takes any maximum, and a list shorter than the maximum has nothing more", () => {
    expect(visible(eight, 2)).toEqual({ shown: [eight[7], eight[6]], more: 6, moreUnread: 6, unread: 8 });
    expect(visible(eight.slice(0, 3))).toEqual({ shown: [eight[2], eight[1], eight[0]], more: 0, moreUnread: 0, unread: 3 });
    expect(visible(eight, 99).more).toBe(0);
    expect(visible(eight, Number.POSITIVE_INFINITY).more).toBe(0);
    expect(visible(eight, 4.9).shown).toHaveLength(4);
    expect(visible([])).toEqual({ shown: [], more: 0, moreUnread: 0, unread: 0 });
  });

  it("shows none for a maximum of none, and the usual five for a maximum that is not a number", () => {
    expect(visible(eight, 0)).toEqual({ shown: [], more: 8, moreUnread: 8, unread: 8 });
    expect(visible(eight, -4)).toEqual({ shown: [], more: 8, moreUnread: 8, unread: 8 });
    expect(visible(eight, Number.NaN).shown).toHaveLength(LIMITS.group);
  });

  it("puts the new ones first, newest first within each group, so five read notes newer than two new ones do not hide the new ones", () => {
    const list = [...Array.from({ length: 5 }, (_, i) => n(`r${i}`, ago((i + 1) * M), { read: true })), n("u1", ago(60 * M)), n("u2", ago(90 * M))];
    const { shown, more, moreUnread, unread } = visible(list);
    expect(ids(shown)).toEqual(["u1", "u2", "r0", "r1", "r2"]);
    expect([more, moreUnread, unread]).toEqual([2, 0, 2]);
  });

  it("says how many of the notes not shown are new when there are more than five new ones", () => {
    const many = Array.from({ length: 120 }, (_, i) => n(`m${i}`, ago((i + 1) * M)));
    expect(visible(many)).toMatchObject({ more: 115, moreUnread: 115, unread: 120 });
    const mix = [...Array.from({ length: 6 }, (_, i) => n(`u${i}`, ago((i + 1) * M))), ...Array.from({ length: 4 }, (_, i) => n(`r${i}`, ago((i + 1) * H), { read: true }))];
    expect(visible(mix)).toMatchObject({ more: 5, moreUnread: 1, unread: 6 });
  });

  it("never counts a note the list hides when there is room for all of them: with five or fewer new, every new note is shown, whatever else is there", () => {
    let seed = 7;
    const next = (): number => {
      seed = (seed * 48_271) % 2_147_483_647;
      return seed;
    };
    for (let round = 0; round < 300; round++) {
      const size = next() % 14;
      const list = Array.from({ length: size }, (_, i) => n(`k${i}`, ago((next() % 5000) * M), { read: next() % 3 === 0 }));
      const { shown, more, moreUnread, unread } = visible(list);
      const shownUnread = shown.filter((x) => !x.read).length;
      expect(more + shown.length, `round ${round}`).toBe(size);
      expect(shown.length, `round ${round}`).toBe(Math.min(size, LIMITS.group));
      expect(unread, `round ${round}`).toBe(unreadCount(list));
      expect(moreUnread, `round ${round}`).toBe(unread - shownUnread);
      if (unread <= LIMITS.group) expect(moreUnread, `round ${round}`).toBe(0);
      // a read note is never shown while a new one is not
      if (shown.some((x) => x.read)) expect(moreUnread, `round ${round}`).toBe(0);
    }
  });

  it("does not depend on the order the notes arrived in, and does not change the list it was given", () => {
    const list = frozen([n("c", T, { read: true }), n("a", T), n("b", T), n("d", ago(5 * D), { read: true })]);
    const forward = visible(list);
    expect(ids(forward.shown)).toEqual(["a", "b", "c", "d"]);
    expect(ids(visible([...list].reverse()).shown)).toEqual(["a", "b", "c", "d"]);
    expect(ids(list)).toEqual(["c", "a", "b", "d"]);
  });

  it("leaves a note with no read flag as new (it has not been read)", () => {
    const bare = { id: "q", at: T };
    expect(visible([bare, n("r", T, { read: true })]).unread).toBe(1);
    expect(ids(visible([n("r", T, { read: true }), bare]).shown)).toEqual(["q", "r"]);
  });
});

describe("reading one, reading all, following one", () => {
  const list = frozen([n("a", T), n("b", T), n("c", T, { read: true })]);

  it("reads one note and leaves the others the very same objects, and the list it was given untouched", () => {
    const after = markRead(list, "a");
    expect(after.map((x) => x.read)).toEqual([true, false, true]);
    expect(after[1]).toBe(list[1]);
    expect(after[2]).toBe(list[2]);
    expect(list[0]?.read).toBe(false);
    expect(unreadCount(after)).toBe(1);
  });

  it("changes nothing for an id that is not there, and for a note that was read already (it is the very same object)", () => {
    expect(markRead(list, "nope")).toEqual(list);
    expect(markRead(list, "c")).toEqual(list);
    expect(markRead(list, "c")[2]).toBe(list[2]);
    expect(markRead(list, "nope").every((x, i) => x === list[i])).toBe(true);
    expect(markRead([], "a")).toEqual([]);
  });

  it("reads every note, keeps the ones already read as they were, and leaves the list it was given untouched", () => {
    const after = markAllRead(list);
    expect(after.every((x) => x.read)).toBe(true);
    expect(after[2]).toBe(list[2]);
    expect(unreadCount(list)).toBe(2);
    expect(unreadCount(after)).toBe(0);
    expect(markAllRead([])).toEqual([]);
  });

  it("reads a note that is followed if it was new, and closes the list, unless it was opened somewhere else with a modifier key", () => {
    expect(followEffect(false, {})).toEqual({ markRead: true, close: true, call: "onMarkRead" });
    expect(followEffect(true, {})).toEqual({ markRead: false, close: true, call: null });
    for (const key of ["metaKey", "ctrlKey", "shiftKey", "altKey"] as const) expect(followEffect(false, { [key]: true }), key).toEqual({ markRead: true, close: false, call: "onMarkRead" });
    expect(followEffect(true, { ctrlKey: true, shiftKey: true })).toEqual({ markRead: false, close: false, call: null });
    expect(followEffect(false, { metaKey: false, ctrlKey: false, shiftKey: false, altKey: false })).toEqual({ markRead: true, close: true, call: "onMarkRead" });
  });

  it("tells the app's own onFollow when it gave one and otherwise tells onMarkRead (a note that was followed has been read), and tells nobody about a note that was read already", () => {
    expect(followEffect(false, {}, true).call).toBe("onFollow");
    expect(followEffect(false, {}, false).call).toBe("onMarkRead");
    expect(followEffect(false, {}).call).toBe("onMarkRead");
    expect(followEffect(true, {}, true).call).toBeNull();
    expect(followEffect(true, {}, false).call).toBeNull();
  });
});

describe("how long ago, in words", () => {
  it("is the same answer lib/feeds.ts gives for an age, for every second of the first day (one kit, one answer: the age of a note and the age of a price)", () => {
    const differ = (say: (seconds: number) => string): string[] => {
      const found: string[] = [];
      for (let s = 0; s < 86_400 && found.length < 5; s++) if (say(s) !== feedAge(s)) found.push(`${s} s: ${say(s)} against ${feedAge(s)}`);
      return found;
    };
    expect(differ((s) => ageWords(ago(s * S), NOW))).toEqual([]);
    expect(differ((s) => ageWords(ago(s * S + 999), NOW))).toEqual([]); // the part of a second is cut off
    expect(differ((s) => agoWords(s))).toEqual([]);
    // the comparison can fail: a rule that floors where the other rounds is found
    expect(differ((s) => agoWords(s).replace(/^\d+/, String(Math.floor(s / 60))))).not.toEqual([]);
  });

  it("says the words of the shared rule: just now under 45 seconds, then minutes, then hours, each to the nearest", () => {
    const cases: [number, string][] = [
      [0, "just now"],
      [44 * S, "just now"],
      [45 * S, "1 minute ago"],
      [89 * S, "1 minute ago"],
      [90 * S, "2 minutes ago"],
      [50 * M, "50 minutes ago"],
      [59 * M + 29 * S, "59 minutes ago"],
      [59 * M + 30 * S, "60 minutes ago"], // the shared rule rounds: lib/feeds.ts says the same for the age of a price
      [H, "1 hour ago"],
      [90 * M, "2 hours ago"],
      [6 * H, "6 hours ago"],
      [23 * H + 29 * M, "23 hours ago"],
      [23 * H + 30 * M, "24 hours ago"],
    ];
    for (const [ms, words] of cases) expect(ageWords(ago(ms), NOW), `${ms} ms`).toBe(words);
  });

  it("then goes by the calendar day in UTC: Yesterday, and after that the date", () => {
    expect(ageWords(ago(D), NOW)).toBe("Yesterday");
    expect(ageWords(ago(36 * H), NOW)).toBe("Yesterday"); // 00:00 on the 14th
    expect(ageWords(ago(36 * H + 1), NOW)).toBe("13 Nov"); // one millisecond into the 13th
    expect(ageWords(ago(47 * H), NOW)).toBe("13 Nov");
    expect(ageWords(ago(10 * D), NOW)).toBe("5 Nov");
    expect(ageWords("2026-01-05T00:00:00Z", NOW)).toBe("5 Jan");
  });

  it("keeps the day boundary honest: a note from last night is hours old, not Yesterday, until a whole day has passed", () => {
    const night = "2026-11-15T00:30:00Z";
    expect(ageWords("2026-11-14T23:50:00Z", night)).toBe("40 minutes ago");
    expect(ageWords("2026-11-14T00:10:00Z", night)).toBe("Yesterday");
    expect(ageWords("2026-11-13T23:59:00Z", night)).toBe("13 Nov");
    expect(ageWords("2026-11-30T09:00:00Z", "2026-12-01T09:00:00Z")).toBe("Yesterday"); // across a month
  });

  it("adds the year when it is not this year, so an old note is never read as a recent one", () => {
    expect(ageWords("2025-12-31T23:00:00Z", NOW)).toBe("31 Dec 2025");
    expect(ageWords("2025-11-15T12:00:00Z", NOW)).toBe("15 Nov 2025");
    expect(ageWords("2026-12-31T23:00:00Z", "2026-01-01T00:00:00Z")).toBe("31 Dec");
  });

  it("does not call a moment that has not happened just now: a little ahead (clocks differ) is, a lot ahead is its date", () => {
    expect(ageWords(ago(-4 * M), NOW)).toBe("just now");
    expect(ageWords(ago(-5 * M), NOW)).toBe("just now");
    expect(ageWords(ago(-5 * M - 1), NOW)).toBe("15 Nov");
    expect(ageWords(ago(-6 * M), NOW)).toBe("15 Nov");
    expect(ageWords("2026-11-20T08:00:00Z", NOW)).toBe("20 Nov");
  });

  it("says nothing when either moment cannot be read, and nothing for an age that is not a number", () => {
    expect(ageWords("not a time", NOW)).toBe("");
    expect(ageWords(NOW, "not a time")).toBe("");
    expect(ageWords("", NOW)).toBe("");
    expect(ageWords("1", NOW)).toBe("");
    expect(ageWords("2026-02-30", NOW)).toBe("");
    expect(agoWords(Number.NaN)).toBe("just now");
    expect(agoWords(Number.POSITIVE_INFINITY)).toBe("just now");
    expect(agoWords(-90)).toBe("just now");
  });

  it("counts a zone as the zone it is: seven in the morning at UTC-5 is noon in UTC", () => {
    expect(ageWords("2026-11-15T07:00:00-05:00", NOW)).toBe("just now");
    expect(ageWords("2026-11-15T14:55:00+03:00", NOW)).toBe("5 minutes ago");
  });

  it("reads a moment with no zone as UTC in the space form too, so the words and the order are the same in every time zone", () => {
    const seen = inEveryZone(() =>
      ["2026-11-15T11:55:00", "2026-11-15 11:55:00", "2026-11-15 11:55"].map((at) => [ageWords(at, NOW), newestFirst([n("a", at), n("b", "2026-11-15T11:56:00Z")]).map((x) => x.id).join(), momentWords(at)]),
    );
    for (const zone of seen) for (const one of zone) expect(one).toEqual(["5 minutes ago", "b,a", "15 Nov 2026 11:55 UTC"]);
  });

  it("says a date and the whole moment in UTC in every time zone, for moments close to midnight where a local clock would say another day, minute or year", () => {
    const cases = [
      () => ageWords("2026-11-13T23:30:00Z", NOW), // 14 Nov in Kiritimati, 13 Nov in Los Angeles
      () => ageWords("2025-12-31T23:30:00Z", NOW),
      () => ageWords("2026-11-01T00:30:00Z", NOW),
      () => momentWords("2026-12-31T23:59:59Z"),
      () => momentWords("2026-01-01T00:00:00Z"),
      () => momentWords("2026-11-15T11:07:00Z"), // 12:52 in Chatham, 16:37 in Kolkata
    ];
    const seen = inEveryZone(() => cases.map((say) => say()));
    for (const one of seen) expect(one).toEqual(["13 Nov", "31 Dec 2025", "1 Nov", "31 Dec 2026 23:59 UTC", "1 Jan 2026 00:00 UTC", "15 Nov 2026 11:07 UTC"]);
  });

  it("says the whole moment in UTC, with the zone named", () => {
    expect(momentWords("2026-11-15T11:55:00Z")).toBe("15 Nov 2026 11:55 UTC");
    expect(momentWords("2026-01-05T03:04:05+00:00")).toBe("5 Jan 2026 03:04 UTC");
    expect(momentWords("2026-12-31T23:59:59.999Z")).toBe("31 Dec 2026 23:59 UTC");
    expect(momentWords("2026-11-15T11:05:00Z")).toBe("15 Nov 2026 11:05 UTC");
    expect(momentWords("not a time")).toBe("");
    expect(momentWords("1")).toBe("");
  });

  it("says the whole moment before the page knows what time it is, and how long ago after", () => {
    expect(whenWords("2026-11-15T11:55:00Z", null)).toBe("15 Nov 2026 11:55 UTC");
    expect(whenWords("2026-11-15T11:55:00Z", NOW)).toBe("5 minutes ago");
    expect(whenWords("junk", null)).toBe("");
    expect(whenWords("junk", NOW)).toBe("");
  });
});

describe("what a note may say", () => {
  it("takes out what reverses text and what draws nothing: the overrides, embeddings and isolates, the zero-width space, word joiner, byte order mark, fillers and control characters", () => {
    const gone = [0x0000, 0x0001, 0x0008, 0x000b, 0x000c, 0x000e, 0x001f, 0x007f, 0x0085, 0x009f, 0x00ad, 0x115f, 0x1160, 0x17b4, 0x17b5, 0x180e, 0x200b, 0x202a, 0x202b, 0x202c, 0x202d, 0x202e, 0x2060, 0x2066, 0x2067, 0x2068, 0x2069, 0x3164, 0xfeff, 0xffa0];
    for (const code of gone) expect(plainText(`ab${String.fromCodePoint(code)}cd`), code.toString(16)).toBe("abcd");
    expect(plainText("\u202eevil\u202c")).toBe("evil");
  });

  it("keeps what real text needs: the joiners of emoji and of some scripts, the left and right marks, and every letter", () => {
    const family = "\u{1F468}\u200d\u{1F469}\u200d\u{1F467}";
    expect(plainText(family)).toBe(family);
    expect(plainText("a\u200cb")).toBe("a\u200cb");
    expect(plainText("a\u200eb\u200fc")).toBe("a\u200eb\u200fc");
    expect(plainText("\u0639\u064a\u0646\u0629")).toBe("\u0639\u064a\u0646\u0629");
    expect(plainText("caf\u00e9 \u2615")).toBe("caf\u00e9 \u2615");
    expect(plainText("<b>x</b> & <script>")).toBe("<b>x</b> & <script>"); // it is text; the page draws it as text
  });

  it("makes white space one space, trims it, and has nothing for what is not a text", () => {
    expect(plainText("  a \t b\n\n c \u00a0 d\u2028e  ")).toBe("a b c d e");
    expect(plainText("a\u0009b")).toBe("a b");
    expect(plainText("")).toBe("");
    for (const bad of [undefined, null, 42, {}, ["a"], true]) expect(plainText(bad)).toBe("");
  });

  it("cuts a text to a number of whole letters with an ellipsis, and leaves one that fits exactly as it is", () => {
    expect(clip("abcdef", 6)).toBe("abcdef");
    expect(clip("abcdefg", 6)).toBe("abcde\u2026");
    expect(clip("abcdefg", 7)).toBe("abcdefg");
    expect(clip("", 5)).toBe("");
    expect(clip("abc", 0)).toBe("\u2026");
    expect(clip("abc", -3)).toBe("\u2026");
    expect(clip("abcdef", Number.NaN)).toBe("abcdef");
    expect(clip("abcdef", Number.POSITIVE_INFINITY)).toBe("abcdef");
    expect(clip("abcdef", 2.9)).toBe("a\u2026");
  });

  it("never cuts a letter made of two halves, and never leaves a space before the ellipsis", () => {
    const faces = "\u{1F600}".repeat(200);
    const cut = clip(faces, 120);
    expect(Array.from(cut)).toHaveLength(120);
    expect(cut.endsWith("\u2026")).toBe(true);
    expect(/[\ud800-\udbff](?![\udc00-\udfff])|(?<![\ud800-\udbff])[\udc00-\udfff]/.test(cut)).toBe(false);
    expect(clip("ab cd ef gh", 6)).toBe("ab cd\u2026");
    expect(clip("a ".repeat(100), 11)).toBe("a a a a a\u2026"); // the cut falls just after a space
  });

  it("draws a title and a detail made plain and cut, with the whole title kept for the tooltip only when it was cut", () => {
    const fits = noteWords({ title: "x".repeat(TITLE_MAX), detail: "y".repeat(DETAIL_MAX) });
    expect(fits.title).toBe("x".repeat(TITLE_MAX));
    expect(fits.fullTitle).toBeNull();
    expect(fits.detail).toBe("y".repeat(DETAIL_MAX));
    const cut = noteWords({ title: "x".repeat(TITLE_MAX + 1), detail: "y".repeat(DETAIL_MAX + 1) });
    expect(Array.from(cut.title)).toHaveLength(TITLE_MAX);
    expect(cut.title.endsWith("\u2026")).toBe(true);
    expect(cut.fullTitle).toBe("x".repeat(TITLE_MAX + 1));
    expect(Array.from(cut.detail ?? "")).toHaveLength(DETAIL_MAX);
    expect([TITLE_MAX, DETAIL_MAX]).toEqual([120, 200]);
  });

  it("gives a note with a blank title, or one of nothing that draws, a title of words, and names its button with it", () => {
    for (const blank of ["", "   ", "\u200b\u200b", " \u202e\u202c ", "\u3164", undefined as unknown as string, null as unknown as string]) {
      const words = noteWords({ title: blank });
      expect(words.title, JSON.stringify(blank)).toBe(UNTITLED);
      expect(words.readLabel).toBe(`Mark read: ${UNTITLED}`);
      expect(words.fullTitle).toBeNull();
    }
    expect(noteWords({ title: "Paid" }).readLabel).toBe("Mark read: Paid");
  });

  it("names the button with the title as it is drawn: a title of 4,000 letters does not make a name of 4,000 letters", () => {
    const words = noteWords({ title: "A".repeat(4000) });
    expect(Array.from(words.title)).toHaveLength(TITLE_MAX);
    expect(words.readLabel).toBe(`Mark read: ${words.title}`);
    expect(words.readLabel.length).toBeLessThan(TITLE_MAX + 20);
  });

  it("has no detail for a detail that is blank or missing", () => {
    expect(noteWords({ title: "a" }).detail).toBeNull();
    expect(noteWords({ title: "a", detail: "   \u200b " }).detail).toBeNull();
    expect(noteWords({ title: "a", detail: " b " }).detail).toBe("b");
  });
});

describe("where a note may lead", () => {
  it("follows a path on this site, a query or a place on this page, and a secure address with a host (and trims it)", () => {
    for (const href of ["/", "/merchant/desk/orders", "/a?b=1#c", "?page=2", "#top", "https://example.com/x", "HTTPS://EXAMPLE.COM/x"]) expect(safeHref(href), href).toBe(href);
    expect(safeHref("  /merchant/money/sales  ")).toBe("/merchant/money/sales");
  });

  it("drops a script address in any spelling, including one with a tab or a line break hidden in it", () => {
    for (const href of ["javascript:alert(1)", "JaVaScRiPt:alert(1)", " javascript:alert(1)", "java\tscript:alert(1)", "java\nscript:alert(1)", "jav&#x09;ascript:alert(1)", "vbscript:x"]) expect(safeHref(href), JSON.stringify(href)).toBeUndefined();
  });

  it("drops a data address, a plain http one, other schemes, and an address that has no host", () => {
    for (const href of ["data:text/html,hi", "http://example.com/", "mailto:a@example.com", "tel:+15550100", "ftp://example.com/", "https://", "https:", "https://[::1"]) expect(safeHref(href), href).toBeUndefined();
  });

  it("drops what names another host without saying so, what has a space or a backslash, what is not an address, and nothing", () => {
    for (const href of ["//evil.example/x", "///evil.example", "/\\evil.example", "\\\\evil.example", "/path with space", "orders", "merchant/orders", "", "   ", undefined]) expect(safeHref(href), String(href)).toBeUndefined();
    expect(safeHref(42 as unknown as string)).toBeUndefined();
  });

  it("drops every control character and every kind of space anywhere in it (the first, the last and the next after each end of the range)", () => {
    for (let code = 0; code <= 0x20; code++) {
      const ch = String.fromCharCode(code);
      expect(safeHref(`/a${ch}b`), `U+${code.toString(16)}`).toBeUndefined();
      expect(safeHref(`https://example.com/a${ch}b`), `https U+${code.toString(16)}`).toBeUndefined();
    }
    for (const code of [0x7f, 0xa0, 0x2028, 0x2029, 0x3000, 0xfeff]) expect(safeHref(`/a${String.fromCharCode(code)}b`), `U+${code.toString(16)}`).toBeUndefined();
    expect(safeHref("/a\u0080b")).toBe("/a\u0080b"); // not a control character an address is read through
    expect(safeHref("/a~b_c-d.e")).toBe("/a~b_c-d.e");
  });
});

describe("where the list goes", () => {
  const view = { width: 1280, height: 900 };
  const list = { width: 416, height: 400 };
  const bell = (top: number, left = 1024): Box => ({ top, bottom: top + 48, left, right: left + 48 });

  it("puts it 6 px under the bell, its right edge on the bell's, when all of it fits there", () => {
    expect(placement(bell(8), list, view)).toEqual({ left: 1072 - 416, top: 8 + 48 + 6, maxHeight: null });
  });

  it("puts it above the bell, 6 px over it, when it does not fit below and does fit above", () => {
    const at = placement(bell(760), list, view); // 78 px below, 746 above
    expect(at).toEqual({ left: 1072 - 416, top: 760 - 6 - 400, maxHeight: null });
    expect(at.top + list.height).toBe(754); // its bottom edge is 6 px over the bell's top
  });

  it("keeps it under the bell when it fits there exactly, and does not move it above for a tie", () => {
    const exact = view.height - 56 - 14; // the room below a bell at the top: 830
    expect(placement(bell(8), { width: 416, height: exact }, view)).toMatchObject({ top: 62, maxHeight: null });
    expect(placement(bell(8), { width: 416, height: exact + 1 }, view).maxHeight).toBe(exact); // one pixel too tall, with nothing above to move to: it is cut to the room
    const tie = placement({ top: 440, bottom: 488, left: 0, right: 48 }, { width: 416, height: 900 }, { width: 1280, height: 928 });
    expect(tie.top).toBe(488 + 6); // 426 above and 426 below
  });

  it("when it fits on neither side, takes the side with more room and is as tall as that room (the notes scroll inside it)", () => {
    expect(placement(bell(760), { width: 416, height: 783 }, view)).toEqual({ left: 656, top: 8, maxHeight: 746 }); // above: 746 against 78
    expect(placement(bell(300), { width: 416, height: 900 }, view)).toEqual({ left: 656, top: 354, maxHeight: 538 }); // below: 538 against 286
  });

  it("is never taller than the window less its two margins, whatever room it finds", () => {
    expect(placement(bell(8), { width: 416, height: 5000 }, view).maxHeight).toBe(830);
    expect(placement(bell(-400), { width: 416, height: 5000 }, view).maxHeight).toBe(884);
    expect(placement(bell(2000), { width: 416, height: 5000 }, view).maxHeight).toBe(884);
    expect(placement(bell(300), { width: 416, height: 884 }, view).maxHeight).toBe(538);
  });

  it("never runs off the window: its top is never above 8 px, and its bottom never below the window's edge less 8 px", () => {
    for (const top of [0, 50, 200, 420, 500, 760, 850]) {
      for (const height of [100, 400, 783, 2000]) {
        const at = placement(bell(top), { width: 416, height }, view);
        const tall = at.maxHeight ?? height;
        expect(at.top, `bell ${top}, list ${height}`).toBeGreaterThanOrEqual(8 - 1e-9);
        expect(at.top + tall, `bell ${top}, list ${height}`).toBeLessThanOrEqual(view.height - 8 + 1e-9);
      }
    }
  });

  it("stays inside the window when the bell itself has scrolled off it, above or below, and stays by the edge nearest the bell", () => {
    for (const top of [-5000, -900, -300, -49, 899, 950, 2000, 8000]) {
      for (const height of [100, 400, 783, 2000]) {
        const at = placement(bell(top), { width: 416, height }, view);
        const tall = at.maxHeight ?? height;
        expect(at.top, `bell ${top}, list ${height}`).toBeGreaterThanOrEqual(8 - 1e-9);
        expect(at.top + tall, `bell ${top}, list ${height}`).toBeLessThanOrEqual(view.height - 8 + 1e-9);
      }
    }
    expect(placement(bell(-300), list, view).top).toBe(8); // the bell is above the window: the list is at its top
    expect(placement(bell(2000), list, view).top).toBe(900 - 8 - 400); // the bell is below it: the list is at its bottom
  });

  it("never covers the bell: it is wholly above the bell or wholly below it", () => {
    for (const top of [0, 50, 200, 420, 500, 760, 850]) {
      for (const height of [100, 400, 783, 2000]) {
        const b = bell(top);
        const at = placement(b, { width: 416, height }, view);
        const tall = at.maxHeight ?? height;
        expect(at.top >= b.bottom || at.top + tall <= b.top, `bell ${top}, list ${height}`).toBe(true);
      }
    }
  });

  it("keeps it 8 px inside the window on the left and on the right, and puts it at 8 px when the window is no wider than it", () => {
    expect(placement(bell(8, 0), list, view).left).toBe(8); // a bell at the left edge: the list would start off the screen
    expect(placement(bell(8, 1232), list, view).left).toBe(1280 - 416 - 8); // a bell at the right edge: the list ends 8 px inside
    expect(placement({ top: 8, bottom: 56, left: 334, right: 382 }, { width: 374, height: 300 }, { width: 390, height: 800 }).left).toBe(8);
  });

  it("has no negative room: a window too short for anything cuts it to nothing, not to a negative height", () => {
    expect(placement({ top: 0, bottom: 48, left: 0, right: 48 }, list, { width: 1280, height: 50 }).maxHeight).toBe(0);
    expect(placement({ top: 0, bottom: 48, left: 0, right: 48 }, list, { width: 1280, height: 10 }).top).toBeGreaterThanOrEqual(8);
  });
});

describe("the end of the list", () => {
  it("says See all with a page to go to, and how many more when some are not shown, and how many of them are new", () => {
    expect(endWords(0, true)).toBe("See all");
    expect(endWords(1, true)).toBe("See all (1 more)");
    expect(endWords(115, true)).toBe("See all (115 more)");
    expect(endWords(1200, true)).toBe("See all (1,200 more)");
    expect(endWords(115, true, 115)).toBe("See all (115 more, 115 new)");
    expect(endWords(1200, true, 1000)).toBe("See all (1,200 more, 1,000 new)");
    expect(endWords(3, true, 0)).toBe("See all (3 more)");
    expect(endWords(0, true, 4)).toBe("See all");
  });

  it("with no page to go to says only the plain fact, and nothing when all are shown (a link to nowhere is never offered)", () => {
    expect(endWords(1, false)).toBe("1 more is not shown");
    expect(endWords(3, false)).toBe("3 more are not shown");
    expect(endWords(0, false)).toBe("");
    expect(endWords(3, false, 1)).toBe("3 more are not shown (1 new)");
    expect(endWords(1, false, 1)).toBe("1 more is not shown (1 new)");
    expect(endWords(2000, false, 1500)).toBe("2,000 more are not shown (1,500 new)");
    expect(endWords(0, false, 5)).toBe("");
  });

  it("never says more are new than are not shown, and says nothing odd for a count that is not a number", () => {
    expect(endWords(2, false, 9)).toBe("2 more are not shown (2 new)");
    expect(endWords(Number.NaN, true)).toBe("See all");
    expect(endWords(-3, false)).toBe("");
    expect(endWords(Number.POSITIVE_INFINITY, true)).toBe("See all (many more)");
    expect(endWords(2.9, false)).toBe("2 more are not shown");
  });
});

describe("the arrow keys inside the list", () => {
  it("move forward with Down and Right and back with Up and Left, round the ends", () => {
    expect(stepFocus(0, "ArrowDown", 4)).toBe(1);
    expect(stepFocus(3, "ArrowDown", 4)).toBe(0);
    expect(stepFocus(1, "ArrowRight", 4)).toBe(2);
    expect(stepFocus(0, "ArrowUp", 4)).toBe(3);
    expect(stepFocus(2, "ArrowLeft", 4)).toBe(1);
  });

  it("go to the ends with Home and End", () => {
    expect(stepFocus(2, "Home", 4)).toBe(0);
    expect(stepFocus(1, "End", 4)).toBe(3);
  });

  it("start from the right end when the focus is on none of them (the panel itself has it): Down the first, Up the last", () => {
    expect(stepFocus(-1, "ArrowDown", 4)).toBe(0);
    expect(stepFocus(-1, "ArrowRight", 4)).toBe(0);
    expect(stepFocus(-1, "ArrowUp", 4)).toBe(3);
    expect(stepFocus(-1, "ArrowLeft", 4)).toBe(3);
    expect(stepFocus(-1, "Home", 4)).toBe(0);
    expect(stepFocus(-1, "End", 4)).toBe(3);
    expect(stepFocus(9, "ArrowDown", 4)).toBe(0);
  });

  it("count a place as outside the list when it is the number of things there are (there is no place number four among four)", () => {
    expect(stepFocus(4, "ArrowDown", 4)).toBe(0);
    expect(stepFocus(4, "ArrowUp", 4)).toBe(3);
    expect(stepFocus(3, "ArrowDown", 4)).toBe(0);
    expect(stepFocus(1, "ArrowDown", 1)).toBe(0);
  });

  it("leave every other key alone (null: it goes through), and have nowhere to go with nothing to press", () => {
    for (const key of ["Enter", " ", "Tab", "a", "PageDown", "Escape"]) expect(stepFocus(1, key, 4), key).toBeNull();
    expect(stepFocus(-1, "ArrowDown", 0)).toBeNull();
    expect(stepFocus(0, "Home", 0)).toBeNull();
    expect(stepFocus(0, "ArrowDown", 1)).toBe(0);
  });
});

describe("where the focus goes when what had it is gone", () => {
  it("puts the focus on the one that took the place of the one that went, the last if it was the last, and nowhere when none is left", () => {
    expect(focusAfterRemoval(2, 5)).toBe(2);
    expect(focusAfterRemoval(4, 4)).toBe(3);
    expect(focusAfterRemoval(3, 4)).toBe(3);
    expect(focusAfterRemoval(0, 1)).toBe(0);
    expect(focusAfterRemoval(0, 0)).toBe(-1);
    expect(focusAfterRemoval(3, 0)).toBe(-1);
    expect(focusAfterRemoval(-1, 3)).toBe(0);
    expect(focusAfterRemoval(1.9, 3)).toBe(1);
    expect(focusAfterRemoval(9, 3)).toBe(2);
  });

  it("is never not a number: an index that is not one is the first, a count that is not one is nothing", () => {
    expect(focusAfterRemoval(Number.NaN, 3)).toBe(0);
    expect(focusAfterRemoval(Number.POSITIVE_INFINITY, 3)).toBe(0);
    expect(focusAfterRemoval(Number.NEGATIVE_INFINITY, 3)).toBe(0);
    expect(focusAfterRemoval(1, Number.NaN)).toBe(-1);
    expect(focusAfterRemoval(1, -2)).toBe(-1);
    expect(focusAfterRemoval(1, 0.5)).toBe(-1);
  });

  it("goes back to the very same control when it is still there, wherever it went (a note that moved down the list keeps the focus)", () => {
    expect(focusAfterChange({ key: "b:read", index: 1 }, ["a:link", "b:read", "c:link"])).toBe(1);
    expect(focusAfterChange({ key: "b:read", index: 1 }, ["a:link", "c:link", "b:read"])).toBe(2);
    expect(focusAfterChange({ key: "b:read", index: 5 }, ["b:read"])).toBe(0);
  });

  it("goes to what took the place of a control that is gone, whatever took it away: read, pushed out by a newer note, or taken away by the app", () => {
    // read: the button is gone and the next control is at its place
    expect(focusAfterChange({ key: "b:read", index: 2 }, ["a:link", "bar:close", "c:link", "c:read"])).toBe(2);
    // pushed out of the five by newer notes: the last control is what is left of the place
    expect(focusAfterChange({ key: "e:read", index: 9 }, ["bar:close", "n1:link", "n2:link"])).toBe(2);
    // the app took every note away: the first control
    expect(focusAfterChange({ key: "a:link", index: 1 }, ["bar:close"])).toBe(0);
    // nothing at all is left to press: the panel itself
    expect(focusAfterChange({ key: "a:link", index: 1 }, [])).toBe(-1);
  });
});

describe("the second half of a double click", () => {
  const first: Press = { at: 1000, x: 300, y: 200, detail: 1 };
  const again = (over: Partial<Press>): Press => ({ ...first, at: first.at + 100, detail: 2, ...over });

  it("is a press within half a second and a finger's width of the one before", () => {
    expect([STRAY_MS, STRAY_PX]).toEqual([500, 24]);
    expect(strayPress(first, again({}))).toBe(true);
    expect(strayPress(first, again({ at: first.at }))).toBe(true);
    expect(strayPress(first, again({ at: first.at + STRAY_MS - 1 }))).toBe(true);
    expect(strayPress(first, again({ x: first.x + STRAY_PX - 1 }))).toBe(true);
    expect(strayPress(first, again({ x: first.x - 10, y: first.y + 10 }))).toBe(true);
  });

  it("is not a press that comes later, or somewhere else, or before (the clock went back), or one with nothing before it", () => {
    expect(strayPress(first, again({ at: first.at + STRAY_MS }))).toBe(false);
    expect(strayPress(first, again({ at: first.at + 5000 }))).toBe(false);
    expect(strayPress(first, again({ x: first.x + STRAY_PX }))).toBe(false);
    expect(strayPress(first, again({ y: first.y - STRAY_PX }))).toBe(false);
    expect(strayPress(first, again({ x: first.x + 20, y: first.y + 20 }))).toBe(false); // 28 px away, though each is under 24
    expect(strayPress(first, again({ at: first.at - 1 }))).toBe(false);
    expect(strayPress(null, again({}))).toBe(false);
  });

  it("is never a key (a key has no place, and a held key is the platform's to repeat), only a press of the mouse or a finger", () => {
    expect(strayPress(first, again({ detail: 0 }))).toBe(false);
    expect(strayPress({ ...first, detail: 0 }, again({ detail: 1 }))).toBe(true);
    expect(strayPress(first, again({ detail: 1 }))).toBe(true);
    expect(strayPress(first, again({ detail: 3 }))).toBe(true);
  });
});

// ---- the part, drawn on the server --------------------------------------------------------------------------------------------------------

type BellProps = { notes: readonly Note[]; now?: string; seeAllHref?: string; label?: string };
const draw = ({ notes, ...rest }: BellProps): string => renderToStaticMarkup(createElement(NotificationBell, { notes, onMarkRead() {}, onMarkAllRead() {}, ...rest }));
/** Every value of an attribute in some markup, in order. */
const attrs = (html: string, name: string): string[] => [...html.matchAll(new RegExp(`\\s${name}="([^"]*)"`, "gi"))].map((m) => m[1] ?? "");
const text = (html: string): string => html.replace(/<[^>]*>/g, " ").replace(/\s+/g, " ");
/** A page for See all to lead to, in the tests only: the demo has none (nothing in the kit lists notifications), so it has no See all link. */
const SEE_ALL = SAMPLE_LINKS.sales;

describe("the part has no landmark of its own", () => {
  const html = draw({ notes: SAMPLE_SIX, now: SAMPLE_NOW, seeAllHref: SEE_ALL });

  it("has no header, footer, main, nav, aside or section in it, because a bell in a page's header would add a second banner and a second footer for a screen reader", () => {
    expect(html).not.toMatch(/<(header|footer|main|nav|aside|section|article|form)\b/);
    expect(html).not.toMatch(/role="(banner|contentinfo|main|navigation|complementary|region|search|form)"/);
    expect(html.startsWith('<div class="notify">')).toBe(true);
    expect(html).not.toMatch(/<span class="notify"/);
  });

  it("is a dialog with the name of its heading, a heading, a list, and a button that says it will open it", () => {
    expect(html).toContain('role="dialog"');
    expect(html).toMatch(/aria-labelledby="([^"]+)-title"/);
    expect(attrs(html, "id")).toContain(`${/aria-labelledby="([^"]+)"/.exec(html)?.[1]}`);
    expect(html.match(/<h2\b/g)).toHaveLength(1);
    expect(html).toContain('aria-haspopup="dialog"');
    expect(html).toContain('aria-label="4 new notifications"');
  });

  it("the check can fail: a landmark inside the list is found by the same pattern", () => {
    const planted = html.replace('<div class="notify-head">', '<header class="notify-head">');
    expect(planted).toMatch(/<(header|footer)\b/);
  });
});

describe("one note, one key, whatever the app sends", () => {
  it("draws two notes with one id once, with one key for each thing pressed and no warning from the renderer about a repeated key", () => {
    const errors = vi.spyOn(console, "error").mockImplementation(() => {});
    const html = draw({ notes: [n("x", T), n("x", T, { href: "/merchant" }), n("y", T, { href: "/merchant" })], now: NOW });
    const warned = errors.mock.calls.map((call) => String(call[0]));
    errors.mockRestore();
    expect(warned.filter((line) => /key/i.test(line))).toEqual([]);
    const keys = attrs(html, "data-key");
    expect(new Set(keys).size).toBe(keys.length);
    expect(keys.filter((k) => k.startsWith("x:"))).toEqual(["x:read"]);
    expect(html.match(/class="notify-item"/g)).toHaveLength(2);
    expect(attrs(html, "aria-label")).toContain("2 new notifications");
  });

  it("gives every pressed thing in the list a key that is its own (the bar's three and each note's two)", () => {
    const html = draw({ notes: SAMPLE_SIX, now: SAMPLE_NOW, seeAllHref: SEE_ALL });
    const keys = attrs(html, "data-key");
    expect(new Set(keys).size).toBe(keys.length);
    expect(keys.slice(0, 2)).toEqual(["bar:all", "bar:close"]);
    expect(keys.at(-1)).toBe("bar:all-notes");
    expect(attrs(html, "data-nav")).toHaveLength(keys.length);
    expect(keys).toContain("s2:link");
    expect(keys).toContain("s2:read");
    expect(keys).not.toContain("s4:link"); // a note that leads nowhere has no link to press
  });
});

describe("the bell does not promise what the list cannot show", () => {
  it("shows the new notes first when the five newest are read and two older ones are new, and says how many are not shown", () => {
    const html = draw({ notes: SAMPLE_OLDER, now: SAMPLE_NOW });
    const items = html.split('<li class="notify-item"').slice(1);
    expect(items).toHaveLength(5);
    expect(items[0]).toContain("Sample older note, not read yet");
    expect(items[1]).toContain("Sample second older note, not read yet");
    expect(items.filter((item) => item.includes("notify-new"))).toHaveLength(2);
    expect(attrs(html, "aria-label")).toContain("2 new notifications");
    expect(text(html)).toContain("2 more are not shown");
    expect(html).not.toContain("<a class=\"btn"); // no page to go to, so no link to nowhere
  });

  it("with a page to go to, says how many are not shown and how many of them are new, and links to it", () => {
    const html = draw({ notes: SAMPLE_MANY, now: SAMPLE_NOW, seeAllHref: SEE_ALL });
    expect(text(html)).toContain("See all (115 more, 115 new)");
    expect(attrs(html, "aria-label")).toContain("120 new notifications, shown as 99+");
    expect(html).toContain(`href="${SEE_ALL}"`);
    expect(html.match(/class="notify-item"/g)).toHaveLength(5);
  });

  it("puts the number on the bell and in its name: 99+ is written on it, and its name has 99+ and the real number", () => {
    const html = draw({ notes: SAMPLE_MANY, now: SAMPLE_NOW });
    expect(html).toContain('<span class="notify-badge" aria-hidden="true">99+</span>');
    expect(html).toContain('aria-label="120 new notifications, shown as 99+"');
    expect(draw({ notes: [], now: SAMPLE_NOW })).not.toContain("notify-badge");
  });
});

describe("what a note says is plain text", () => {
  const html = draw({ notes: SAMPLE_ODD, now: SAMPLE_NOW });

  it("draws nothing that turns the words round or hides them", () => {
    expect(html).not.toMatch(/[\u202a-\u202e\u2066-\u2069\u200b\u2060\ufeff]/);
    expect(html).toContain("Sample note with a word turned backwards");
  });

  it("gives a note with no title words, and names its button with them", () => {
    expect(html).toContain(UNTITLED);
    expect(attrs(html, "aria-label")).toContain(`Mark read: ${UNTITLED}`);
    expect(attrs(html, "aria-label").filter((l) => /^Mark read: $/.test(l))).toEqual([]);
  });

  it("cuts a word of four thousand letters, keeping the whole for the tooltip", () => {
    expect(html.replace(/\stitle="[^"]*"/g, "")).not.toContain("W".repeat(TITLE_MAX + 1)); // drawn: cut; only the tooltip has the whole of it
    expect(html.length).toBeLessThan(20_000);
    expect(attrs(html, "title").some((t) => t.includes("W".repeat(4000)))).toBe(true);
  });

  it("draws text that looks like a page as text, and each title and detail takes its own direction", () => {
    expect(html).toContain("&lt;b&gt;Sample&lt;/b&gt; &lt;u&gt;looks like a page&lt;/u&gt; &amp;amp; {not code}");
    expect(html).not.toMatch(/<script|<img|<b>|<u>/);
    // and the worst of it, written here (the parts never carry such text in their own source)
    const worst = draw({ notes: [n("w", T, { title: "<script>alert(1)</script><img src=x onerror=alert(1)>", detail: "<iframe src=x></iframe>" })], now: NOW });
    expect(worst).not.toMatch(/<script|<img|<iframe/);
    expect(worst).toContain("&lt;script&gt;alert(1)&lt;/script&gt;&lt;img src=x onerror=alert(1)&gt;");
    expect("<img src=x>").toMatch(/<img/); // the pattern can match (a control)
    expect(html).toContain('<strong class="notify-title" dir="auto"');
    expect(html).toContain('<span class="notify-detail" dir="auto">');
    expect(html).toContain("\u0639\u064a\u0646\u0629");
  });

  it("takes a link only when it is one a note may have", () => {
    const evil = draw({ notes: [n("e", T, { href: "javascript:alert(1)" }), n("f", T, { href: "//evil.example/x" }), n("g", T, { href: "/merchant/money/sales" })], now: NOW });
    expect(attrs(evil, "href")).toEqual(["/merchant/money/sales"]);
  });
});

describe("the page the server sends is the page the browser makes, in every time zone", () => {
  const SPACE: Note[] = [n("a", "2026-11-15 11:55:00"), n("b", "2026-11-15 06:55:00-05:00", { read: true }), n("c", "2026-11-14 23:50", { title: "Late" })];

  it("is the same markup with no clock given (the whole moment, before the page knows what time it is), whatever zone the machine is in", () => {
    const pages = inEveryZone(() => draw({ notes: SPACE }));
    for (const page of pages) expect(page).toBe(pages[0]);
    expect(text(pages[0] ?? "")).toContain("15 Nov 2026 11:55 UTC");
  });

  it("is the same markup with a clock given, whatever zone the machine is in, with a zoneless note reading as the UTC moment it is", () => {
    const pages = inEveryZone(() => draw({ notes: SPACE, now: NOW }));
    for (const page of pages) expect(page).toBe(pages[0]);
    expect(text(pages[0] ?? "")).toContain("5 minutes ago");
    expect(attrs(pages[0] ?? "", "datetime")).toContain("2026-11-15T11:55:00.000Z");
    expect(attrs(pages[0] ?? "", "datetime")).toContain("2026-11-15T11:55:00.000Z");
  });

  it("writes the time of a note the way a <time> tag wants it, and draws no <time> for a moment that is not one", () => {
    const html = draw({ notes: [n("a", "2026-11-15 11:55:00"), n("b", "junk")], now: NOW });
    expect(attrs(html, "datetime")).toEqual(["2026-11-15T11:55:00.000Z"]);
  });
});

describe("the demo", () => {
  const pages = new Set<string>([...AREAS.flatMap((area) => [area.home, ...pagesOf(area).flatMap((page) => [page.href, ...(page.tabs ?? []).map((tab) => tab.href)])])]);
  const html = renderToStaticMarkup(createElement(NotificationsDemo));

  it("leads every note to a page that is in lib/areas.ts, never to a route that was typed and has since moved", () => {
    const hrefs = attrs(html, "href");
    expect(hrefs.length).toBeGreaterThan(5);
    for (const href of hrefs) expect(pages.has(href), href).toBe(true);
    for (const old of ["/merchant/sales", "/merchant/orders", "/merchant/payouts", "/merchant/services", "/merchant/connections"]) expect(hrefs, old).not.toContain(old);
    expect(SAMPLE_LINKS).toEqual({ orders: "/merchant/desk/orders", sales: "/merchant/money/sales", payouts: "/merchant/money/payouts", connections: "/merchant/settings/connections" });
  });

  it("has no See all link, because no page of the kit lists notifications (a link to the Overview would promise a list that is not there), and says plainly how many are not shown", () => {
    expect(text(html)).not.toContain("See all");
    expect(text(html)).toContain("115 more are not shown (115 new)");
    expect(readFileSync("components/kit/demos/notifications.tsx", "utf8")).not.toMatch(/seeAllHref=\{/);
  });

  it("types no address of its own: the source names no /merchant path", () => {
    const source = readFileSync("components/kit/demos/notifications.tsx", "utf8").replace(/\/\/.*$/gm, "");
    expect(source).not.toMatch(/["'`]\/merchant/);
  });

  it("shows the states: a bell with each of the fixed faults in it, all of it labelled as made up", () => {
    expect(text(html)).toContain("Every note here is made up");
    expect(html.match(/class="notify"/g)).toHaveLength(7);
    expect(SAMPLE_TWICE.filter((x) => x.id === "d1")).toHaveLength(2);
    expect(Array.from(SAMPLE_ODD.map((x) => x.title).join(""))).toContain("\u202e");
  });
});

describe("the rules of the part's source", () => {
  const code = (path: string): string => readFileSync(path, "utf8").replace(/\/\*[\s\S]*?\*\//g, "").replace(/(^|\s)\/\/.*$/gm, "$1");
  const part = code("components/kit/notifications.tsx");

  it("is hidden from the moment it opens until it is placed, so it is never seen at the corner of the window first (with reduced motion there is no fade to hide it)", () => {
    expect(part).toMatch(/onBeforeToggle=\{[\s\S]*?style\.visibility = "hidden"/);
    expect(part).toMatch(/pop\.style\.top = [^;]+;\s*pop\.style\.visibility = ""/);
    // the check can fail: the same pattern does not find it in a part that never hides it
    expect(part.replace('style.visibility = "hidden"', "")).not.toMatch(/style\.visibility = "hidden"/);
  });

  it("has no header or footer element and no span for a root, in its source", () => {
    expect(part).not.toMatch(/<(header|footer)\b/);
    expect(part).not.toMatch(/<span className="notify"/);
    expect("<footer>").toMatch(/<(header|footer)\b/);
  });

  it("asks the library for every rule: no clock of its own, no date reader, no number formatting, no network, no address typed in it", () => {
    expect(part).not.toMatch(/Date\.parse|toLocale|Intl\.|fetch\s*\(|XMLHttpRequest|sendBeacon|new Image|dangerouslySetInnerHTML|<img|<style/);
    expect(part).not.toMatch(/https?:\/\//);
    expect(part).toMatch(/strayPress\(/);
    expect(part).toMatch(/focusAfterChange\(/);
    expect(part).toMatch(/followEffect\(/);
  });

  it("holds a press that is the second half of a double click before anything in the list sees it", () => {
    expect(part).toMatch(/onClickCapture=\{onPress\}/);
    expect(part).toMatch(/strayPress\(lastPress\.current, press\)\) \{\s*event\.preventDefault\(\);\s*event\.stopPropagation\(\);/);
  });
});

// ---- the second review ---------------------------------------------------------------------------------------------------------------------

describe("one rule for what is new: a note is new unless its read is exactly true", () => {
  // what a list read from JSON, a form or a database can hold in place of a boolean
  const ODD: unknown[] = ["false", "0", "", 1, 0, null, undefined, "true", {}, []];

  it("says a note is new for every value of read but true, and the bell, the list and the buttons all use that one rule", () => {
    expect(isNew({ read: true })).toBe(false);
    expect(isNew({ read: false })).toBe(true);
    for (const odd of ODD) {
      const note = n("a", T, { read: odd as never });
      const label = JSON.stringify(odd) ?? "undefined";
      expect(isNew(note), label).toBe(true);
      expect(unreadCount([note]), label).toBe(1);
      expect(visible([note]).unread, label).toBe(1);
      expect(markRead([note], "a")[0]?.read, label).toBe(true);
      expect(markAllRead([note])[0]?.read, label).toBe(true);
      expect(unreadCount(markAllRead([note])), label).toBe(0);
      expect(visible(markAllRead([note])).unread, label).toBe(0);
      const html = draw({ notes: [note], now: NOW });
      expect(html, label).toContain("notify-new");
      expect(html, label).toContain('data-read="false"');
      expect(html, label).toContain("Mark read");
      expect(html, label).toContain("Mark all read");
      expect(attrs(html, "aria-label"), label).toContain("1 new notification");
      const after = draw({ notes: markAllRead([note]), now: NOW });
      expect(after, label).not.toContain("notify-new");
      expect(after, label).not.toContain("Mark all read");
      expect(attrs(after, "aria-label"), label).toContain("No new notifications");
    }
  });

  it("puts a note whose read is not a boolean among the new ones first, as the badge counts it", () => {
    const list = [n("old", ago(5 * D), { read: "false" as never }), ...["a", "b", "c", "d", "e"].map((id) => n(id, ago(M), { read: true }))];
    const { shown, unread, moreUnread } = visible(list);
    expect(unread).toBe(1);
    expect(ids(shown)[0]).toBe("old");
    expect(moreUnread).toBe(0);
    expect(newestFirst(list)).toHaveLength(6);
  });

  it("keeps no second rule in the source: nothing asks !read, only isNew", () => {
    for (const path of ["lib/notify.ts", "components/kit/notifications.tsx"]) {
      const source = readFileSync(path, "utf8").replace(/\/\*[\s\S]*?\*\//g, "").replace(/(^|\s)\/\/.*$/gm, "$1");
      expect(source, path).not.toMatch(/!\s*\w+\.read\b/);
      expect(source, path).not.toMatch(/\.read\s*\?/);
    }
    expect(readFileSync("components/kit/notifications.tsx", "utf8")).toMatch(/isNew\(/);
    expect("if (!note.read)").toMatch(/!\s*\w+\.read\b/); // the pattern can match (a control)
  });
});

describe("what the part draws that the library does not decide (markup)", () => {
  const html = draw({ notes: SAMPLE_SIX, now: SAMPLE_NOW, seeAllHref: SEE_ALL });

  it("offers Mark all read only while something is new, and Mark read only on a note that is new", () => {
    expect(text(html)).toContain("Mark all read");
    expect(html.match(/class="ghost notify-read"/g)).toHaveLength(4); // four of the six are new
    const allRead = draw({ notes: SAMPLE_SIX.map((x) => ({ ...x, read: true })), now: SAMPLE_NOW });
    expect(allRead).not.toContain("Mark all read");
    expect(allRead).not.toContain("notify-read");
    expect(allRead).not.toContain("Mark read");
    expect(allRead).toContain('data-key="bar:close"'); // the list can still be closed
    const none = draw({ notes: [], now: SAMPLE_NOW });
    expect(none).not.toContain("Mark all read");
    expect(text(none)).toContain("Nothing new");
    const one = draw({ notes: [n("a", T), n("b", T, { read: true })], now: NOW });
    expect(one.match(/class="ghost notify-read"/g)).toHaveLength(1);
    expect(attrs(one, "data-key")).toContain("a:read");
    expect(attrs(one, "data-key")).not.toContain("b:read");
  });

  it("says that the bell opens a list and whether it is open, and which list: expanded false, controls the id of the list, popover auto so the platform closes it on Escape and a press outside", () => {
    expect(html).toMatch(/<button[^>]*\saria-expanded="false"/);
    const controls = /<button[^>]*\saria-controls="([^"]+)"/.exec(html)?.[1];
    expect(controls).toBeTruthy();
    expect(html).toContain(`id="${controls}"`);
    expect(html).toMatch(/<button[^>]*\spopovertarget="([^"]+)"/i);
    expect(/\spopovertarget="([^"]+)"/i.exec(html)?.[1]).toBe(controls);
    expect(html).toMatch(/<div[^>]*\spopover="auto"/);
    expect(html).not.toContain('popover="manual"');
  });

  it("announces the count in a status that a screen reader reads when it changes, with the same words as the bell's name", () => {
    expect(html).toContain('<span class="sr-only" role="status">4 new notifications</span>');
    expect(draw({ notes: [], now: NOW })).toContain('role="status">No new notifications</span>');
  });

  it("leads See all only to an address a note may have: a script, a data address, a plain http one and a protocol-relative one lead nowhere, and a path or a secure address does", () => {
    for (const bad of ["javascript:alert(1)", "data:text/html,x", "http://host.example/x", "//host.example/x", " java\tscript:alert(1)", "/a b"]) {
      const bell = draw({ notes: SAMPLE_MANY, now: SAMPLE_NOW, seeAllHref: bad });
      expect(bell, bad).not.toContain("bar:all-notes");
      expect(attrs(bell, "href").filter((h) => h === bad), bad).toEqual([]);
      expect(text(bell), bad).toContain("115 more are not shown (115 new)");
    }
    for (const good of ["/merchant/money/sales", "https://host.example/all", "?all=1"]) {
      const bell = draw({ notes: SAMPLE_MANY, now: SAMPLE_NOW, seeAllHref: good });
      expect(attrs(bell, "href"), good).toContain(good);
      expect(text(bell), good).toContain("See all (115 more, 115 new)");
    }
  });
});

describe("one id of two kinds is one note, and reading it reads it", () => {
  it("reads the note whether the id is a number or a text: 1 and '1' are one note, and Mark read for the one shown clears the badge", () => {
    const list = [n("1", T), { ...n("1", T), id: 1 as never }, n("2", T)];
    expect(visible(list).shown).toHaveLength(2);
    const after = markRead(list, 1 as never);
    expect(visible(after).unread).toBe(1);
    expect(unreadCount(markRead(list, "1"))).toBe(1);
    expect(unreadCount(markRead(markRead(list, "1"), "2"))).toBe(0);
    expect(markRead(list, "3").every((note, i) => note === list[i])).toBe(true);
  });

  it("puts two notes in the same moment in one order whatever kind their ids are and whatever order they came in", () => {
    const a = { ...n("x", T), id: 2 as never };
    const b = n("10", T);
    const c = n("a", T);
    expect(ids(newestFirst([a, b, c]) as Note[]).map(String)).toEqual(ids(newestFirst([c, b, a]) as Note[]).map(String));
    expect(ids(newestFirst([b, a, c]) as Note[]).map(String)).toEqual(["10", "2", "a"]);
  });
});

describe("what draws nothing is not drawn, so a title of it is the untitled one", () => {
  const FILLERS: [string, number[]][] = [
    ["invisible operators", [0x2061, 0x2062, 0x2063, 0x2064]],
    ["the grapheme joiner", [0x034f]],
    ["the inhibit and activate marks", [0x206a, 0x206b, 0x206c, 0x206d, 0x206e, 0x206f]],
    ["the annotation marks", [0xfff9, 0xfffa, 0xfffb]],
    ["the musical formatting marks", [0x1d173, 0x1d174, 0x1d179, 0x1d17a]],
    ["the tag characters", [0xe0020, 0xe0041, 0xe007f]],
    ["the Arabic letter mark", [0x061c]],
    ["the Mongolian free variation selectors", [0x180b, 0x180c, 0x180d]],
    ["the blank braille pattern", [0x2800]],
    ["variation selectors on their own", [0xfe00, 0xfe0e, 0xfe0f]],
    ["the joiners and the left and right marks on their own", [0x200c, 0x200d, 0x200e, 0x200f]],
  ];

  it("gives a title made only of each kind the untitled words, and names its button with them", () => {
    for (const [name, codes] of FILLERS) {
      for (const code of codes) {
        const filler = String.fromCodePoint(code);
        for (const title of [filler, filler.repeat(3), ` ${filler} ${filler}`]) {
          const words = noteWords({ title });
          expect(words.title, `${name} ${code.toString(16)}`).toBe(UNTITLED);
          expect(words.readLabel, `${name} ${code.toString(16)}`).toBe(`Mark read: ${UNTITLED}`);
        }
      }
    }
  });

  it("takes them out of a text that has letters, leaving the letters", () => {
    for (const [name, codes] of FILLERS.filter(([name]) => !/braille|joiners|variation selectors on/.test(name))) {
      for (const code of codes) expect(plainText(`ab${String.fromCodePoint(code)}cd`), `${name} ${code.toString(16)}`).toBe("abcd");
    }
    expect(plainText("ab\u2800cd")).toBe("ab cd"); // a blank braille cell is a blank
  });

  it("keeps a variation selector that follows a letter or a mark (an emoji needs it) and drops one that follows nothing", () => {
    expect(plainText("\u2764\ufe0f ok")).toBe("\u2764\ufe0f ok");
    expect(plainText("\ufe0f ok")).toBe("ok");
    expect(plainText("a \ufe0f b")).toBe("a b");
    expect(plainText("\u200d\u200d x")).toBe("x");
    expect(plainText("a\u200db")).toBe("a\u200db"); // a joiner between letters is kept
  });

  it("the check can fail: the old list let a title of invisible operators through (the same rule, without them, finds it)", () => {
    const old = /[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f\u00ad\u115f\u1160\u17b4\u17b5\u180e\u200b\u202a-\u202e\u2060\u2066-\u2069\u3164\ufeff\uffa0]/g;
    expect("\u2063\u2063".replace(old, "")).not.toBe("");
  });
});

describe("a letter is cut whole, as it is drawn: never in the middle of a flag, a family, a letter with marks, a skin tone or a keycap", () => {
  const FLAG = "\u{1F1FA}\u{1F1F8}";
  const FAMILY = "\u{1F468}\u200d\u{1F469}\u200d\u{1F467}\u200d\u{1F466}";
  const MARKED = "e\u0301\u0323";
  const TONE = "\u{1F44D}\u{1F3FD}";
  const KEYCAP = "1\ufe0f\u20e3";
  const HEART = "\u2764\ufe0f";

  it("cuts a run of each of them into whole ones with an ellipsis, and never leaves half of one", () => {
    for (const [name, unit] of [["flag", FLAG], ["family", FAMILY], ["marks", MARKED], ["skin tone", TONE], ["keycap", KEYCAP], ["heart", HEART]] as const) {
      for (const room of [2, 3, 4, 10]) {
        const cut = clip(unit.repeat(30), room);
        expect(cut, `${name} ${room}`).toBe(`${unit.repeat(room - 1)}\u2026`);
      }
      expect(clip(unit.repeat(3), 3), name).toBe(unit.repeat(3)); // fits exactly: nothing cut
      expect(clip(unit.repeat(4), 3), name).toBe(`${unit.repeat(2)}\u2026`);
    }
    const title = noteWords({ title: FAMILY.repeat(200) }).title;
    expect(title.endsWith(`${FAMILY}\u2026`)).toBe(true);
    expect(title).not.toMatch(/\u200d\u2026$/);
  });

  it("counts a flag as one letter and a pair that is a flag and a lone regional letter as two", () => {
    expect(clip(`${FLAG}${FLAG}${FLAG}`, 3)).toBe(`${FLAG}${FLAG}${FLAG}`);
    expect(clip(`${FLAG}\u{1F1FA}abc`, 3)).toBe(`${FLAG}\u{1F1FA}\u2026`);
  });

  it("does not let a stack of two thousand marks over one letter draw over the notes around it: eight are kept, so a letter and its marks is at most nine characters and the title stays short", () => {
    const zalgo = `a${"\u0301".repeat(2000)}`;
    expect(Array.from(plainText(zalgo))).toHaveLength(9);
    expect(plainText(`a${"\u0301".repeat(8)}`)).toBe(`a${"\u0301".repeat(8)}`); // eight are kept as they are
    expect(plainText("\u0639\u064e\u0651\u064f\u0646")).toBe("\u0639\u064e\u0651\u064f\u0646"); // real text with three marks on a letter is not touched
    const title = noteWords({ title: zalgo.repeat(500) }).title;
    expect(Array.from(title).length).toBeLessThanOrEqual(TITLE_MAX * 9);
    expect(Array.from(title.match(/\u0301+/g)?.[0] ?? "").length).toBeLessThanOrEqual(8);
    expect(title.endsWith("\u2026")).toBe(true);
    // and the cutting itself never makes one letter of a stack: a letter and eight marks is nine characters, so two of them and the ellipsis are nineteen
    expect(Array.from(clip(zalgo, 3))).toHaveLength(19);
  });

  it("the check can fail: cutting by code point leaves half a flag (the same assertion finds it)", () => {
    const naive = `${Array.from(FLAG.repeat(10)).slice(0, 3).join("")}\u2026`;
    expect(naive).not.toBe(`${FLAG.repeat(1)}\u2026`);
  });
});

describe("the months and the counts", () => {
  const NAMES = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
  const two = (m: number): string => String(m).padStart(2, "0");

  it("names every month of the year, in the whole moment and in an older date", () => {
    NAMES.forEach((name, i) => {
      expect(momentWords(`2026-${two(i + 1)}-05T07:08:00Z`), name).toBe(`5 ${name} 2026 07:08 UTC`);
      expect(ageWords(`2026-${two(i + 1)}-05T07:08:00Z`, "2026-12-31T12:00:00Z"), name).toBe(`5 ${name}`);
      expect(ageWords(`2025-${two(i + 1)}-05T07:08:00Z`, "2026-12-31T12:00:00Z"), name).toBe(`5 ${name} 2025`);
    });
  });

  it("says 'more than 99' for a count that is not a number a person could have (past the largest whole number a machine keeps exactly), and never writes it as 1e+21 or as a number that is not the count", () => {
    const most = Number.MAX_SAFE_INTEGER;
    expect(bellLabel(most)).toBe("9,007,199,254,740,991 new notifications, shown as 99+");
    for (const huge of [most + 1, 1e21, 1e300, Number.POSITIVE_INFINITY]) {
      expect(bellLabel(huge), String(huge)).toBe("More than 99 new notifications, shown as 99+");
      expect(badgeText(huge), String(huge)).toBe("99+");
      expect(endWords(huge, true), String(huge)).toBe("See all (many more)");
      expect(endWords(huge, false), String(huge)).toBe("many more are not shown");
    }
    expect(endWords(most, true)).toBe("See all (9,007,199,254,740,991 more)");
    expect(bellLabel(1e21)).not.toMatch(/e\+|9,007/);
  });
});
