// THE CHAT PANEL: what may be sent and how much room is left, which messages sit under one name, how long ago a message was written (in words, in a named zone: UTC unless another is
// given, and every clock time says which), what happens to a message while it is sent, which key sends, what the box says, when Retry may be pressed, and when the log follows the newest
// message. The first half is the pure library (no DOM): every rule that used to live in an event handler of the part is a function there, so it is held HERE, at its edges, with a control
// where a check could pass for the wrong reason. The second half draws the panel on the server (react-dom/server, no browser) to hold the laws that are about what the page is sent, then READS THE
// SOURCE of the part and of the stylesheet to hold the wiring that is not a function (each handler calls its rule, nothing is decided in the part) and the rules that live in CSS.

import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { createElement } from "react";
import { describe, expect, it } from "vitest";

import { ChatPanel, type ChatPanelProps } from "../components/kit/chat";
import { ChatDemo } from "../components/kit/demos/chat";
import { decl, parse, strip, type Rule } from "./css";
import {
  AT_END_SLACK,
  COUNTER_FROM_PERCENT,
  GROUP_GAP_MS,
  MAX_LENGTH,
  DEFAULT_ZONE,
  EN_WORDS,
  VIEWER_ZONE,
  absoluteWords,
  arrivals,
  atBottom,
  awayWords,
  blockedReason,
  boxStep,
  canSend,
  chatWords,
  counterWords,
  countCharacters,
  fill,
  followed,
  groupMessages,
  handleKey,
  isBlank,
  isThenable,
  keyEffect,
  knownAfter,
  knownZone,
  lineKeys,
  lineWords,
  markFailed,
  markSent,
  mayRetry,
  newGuard,
  onArrived,
  onScrolled,
  remaining,
  replaced,
  retry,
  retryFlow,
  runSend,
  safeText,
  shownWords,
  sayLine,
  sendIsOff,
  sendsOnKey,
  shouldFollow,
  shouldMoveFocus,
  shownState,
  startBox,
  startFollow,
  stateWords,
  submitFlow,
  timeWords,
  toMs,
  trailingState,
  withSending,
  withCommas,
  wordsOf,
  wordsBack,
  zoneFor,
  type BoxEvent,
  type BoxState,
  type ChatWords,
  type Message,
  type SendFn,
} from "../lib/chat";

// react-dom comes with no types here and no types package may be added, so the server renderer is loaded by name and typed by the one thing this file uses of it.
const { renderToStaticMarkup } = createRequire(import.meta.url)("react-dom/server") as { renderToStaticMarkup: (node: unknown) => string };

const T = (clock: string, day = "2026-11-15") => `${day}T${clock}Z`;
/** Runs `work` with the process's own time zone set to `zone`, and puts it back. (Each test file runs in a process of its own, so this changes nothing for any other file.) */
function inZone<T>(zone: string, work: () => T): T {
  const before = process.env.TZ;
  process.env.TZ = zone;
  try {
    return work();
  } finally {
    if (before === undefined) delete process.env.TZ;
    else process.env.TZ = before;
  }
}

const msg = (id: string, from: Message["from"], at: string, extra: Partial<Message> = {}): Message => ({ id, from, text: `text ${id}`, at, ...extra });

describe("what may be sent", () => {
  it("the limit is 2,000 characters", () => {
    expect(MAX_LENGTH).toBe(2000);
  });

  it("refuses nothing, and a message of only spaces, line breaks or characters that draw nothing", () => {
    for (const text of ["", " ", "   \n\t  ", "\u200b", " \u200b\u200d\ufeff ", "\u2800", "\u202e"]) {
      const verdict = canSend(text);
      expect(verdict.ok, JSON.stringify(text)).toBe(false);
      if (!verdict.ok) expect(verdict.reason).toBe("Write a message first.");
    }
  });

  it("calls every character that draws nothing blank, one by one (listed by code point), and never hides a word that is beside it", () => {
    const invisible = [0x00ad, 0x034f, 0x061c, 0x180e, 0x200b, 0x200c, 0x200d, 0x200e, 0x200f, 0x202a, 0x202b, 0x202c, 0x202d, 0x202e, 0x2060, 0x2061, 0x2064, 0x2066, 0x2069, 0x206a, 0x206f, 0x2800, 0x3164, 0xfe00, 0xfe0f, 0xfeff];
    for (const code of invisible) {
      const ch = String.fromCodePoint(code);
      expect(canSend(ch).ok, `U+${code.toString(16)}`).toBe(false);
      expect(canSend(`  ${ch}${ch} `).ok, `U+${code.toString(16)} twice`).toBe(false);
      expect(canSend(`a${ch}`).ok, `a then U+${code.toString(16)}`).toBe(true);
      expect(canSend(`${ch}a`).ok, `U+${code.toString(16)} then a`).toBe(true);
    }
  });

  it("accepts anything with a character in it, and exactly 2,000 of them", () => {
    expect(canSend("a")).toEqual({ ok: true });
    expect(canSend("  hello \n")).toEqual({ ok: true });
    expect(canSend("x".repeat(MAX_LENGTH))).toEqual({ ok: true });
    expect(canSend(`  ${"x".repeat(MAX_LENGTH)}  `)).toEqual({ ok: true }); // the ends are trimmed first: only what would be sent is counted
  });

  it("refuses one character too many and says how many, in words", () => {
    expect(canSend("x".repeat(MAX_LENGTH + 1))).toEqual({ ok: false, reason: "That message has 1 character too many. The most is 2,000." });
    expect(canSend("x".repeat(MAX_LENGTH + 13))).toEqual({ ok: false, reason: "That message has 13 characters too many. The most is 2,000." });
    expect(canSend("x".repeat(MAX_LENGTH + 1500))).toEqual({ ok: false, reason: "That message has 1,500 characters too many. The most is 2,000." });
  });

  it("counts characters as a person does: an emoji is one, and the ends are not counted", () => {
    expect(countCharacters("hello")).toBe(5);
    expect(countCharacters("  hello  ")).toBe(5);
    expect(countCharacters("\u{1f600}")).toBe(1);
    expect(countCharacters("\u{1f600}".repeat(MAX_LENGTH))).toBe(MAX_LENGTH);
    expect(canSend("\u{1f600}".repeat(MAX_LENGTH))).toEqual({ ok: true });
    expect(canSend("\u{1f600}".repeat(MAX_LENGTH + 2)).ok).toBe(false);
  });

  it("says how many are left, and the same number decides whether it can be sent", () => {
    expect(remaining("")).toBe(2000);
    expect(remaining("hello")).toBe(1995);
    expect(remaining("x".repeat(2000))).toBe(0);
    expect(remaining("x".repeat(2013))).toBe(-13);
    for (const n of [1, 1999, 2000, 2001, 2500]) expect(canSend("x".repeat(n)).ok, String(n)).toBe(remaining("x".repeat(n)) >= 0);
  });
});

describe("the counter", () => {
  it("shows from 90% of the limit and not before", () => {
    expect(COUNTER_FROM_PERCENT).toBe(90);
    expect(counterWords("")).toBeNull();
    expect(counterWords("x".repeat(1799))).toBeNull();
    expect(counterWords("x".repeat(1800))).toBe("200 characters left.");
  });

  it("says what is left in words, in the singular for one, and what is over once the limit is passed", () => {
    expect(counterWords("x".repeat(1900))).toBe("100 characters left.");
    expect(counterWords("x".repeat(1999))).toBe("1 character left.");
    expect(counterWords("x".repeat(2000))).toBe("No characters left.");
    expect(counterWords("x".repeat(2001))).toBe("1 character too many.");
    expect(counterWords("x".repeat(2013))).toBe("13 characters too many.");
    expect(counterWords("x".repeat(3500))).toBe("1,500 characters too many.");
  });
});

describe("which key sends", () => {
  const press = (extra: Partial<Parameters<typeof sendsOnKey>[0]> = {}) => ({ key: "Enter", shiftKey: false, isComposing: false, ...extra });

  it("Enter sends", () => {
    expect(sendsOnKey(press())).toBe(true);
    expect(sendsOnKey(press({ repeat: false, keyCode: 13 }))).toBe(true);
  });

  it("Shift and Enter make a new line instead", () => {
    expect(sendsOnKey(press({ shiftKey: true }))).toBe(false);
  });

  it("Enter that confirms a word being composed does not send (an input method for Japanese, Chinese or Korean)", () => {
    expect(sendsOnKey(press({ isComposing: true }))).toBe(false);
    expect(sendsOnKey(press({ keyCode: 229 }))).toBe(false); // what some browsers report for the same key press
  });

  it("a held key is not a second send, and no other key sends", () => {
    expect(sendsOnKey(press({ repeat: true }))).toBe(false);
    for (const key of ["a", " ", "Tab", "Escape", "ArrowDown"]) expect(sendsOnKey(press({ key })), key).toBe(false);
  });
});

describe("time, in words (UTC, and the same in every zone)", () => {
  const now = T("14:10:00.000");

  it("reads ISO 8601 only, and reads a time with no zone, or a date alone, as UTC", () => {
    expect(toMs("2026-11-15T14:05:00Z")).toBe(Date.UTC(2026, 10, 15, 14, 5, 0));
    expect(toMs("2026-11-15T14:05:00")).toBe(Date.UTC(2026, 10, 15, 14, 5, 0));
    expect(toMs("2026-11-15T14:05")).toBe(Date.UTC(2026, 10, 15, 14, 5, 0));
    expect(toMs("2026-11-15")).toBe(Date.UTC(2026, 10, 15));
    expect(toMs("2026-11-15T14:05:00.5Z")).toBe(Date.UTC(2026, 10, 15, 14, 5, 0, 500));
    expect(toMs("2026-11-15T16:05:00+02:00")).toBe(Date.UTC(2026, 10, 15, 14, 5, 0)); // a written offset is honoured
    for (const bad of ["", "yesterday", "Nov 15, 2026 14:05", "15/11/2026", "2026-13-01T00:00:00Z", "1731679500000"]) expect(Number.isNaN(toMs(bad)), JSON.stringify(bad)).toBe(true);
    // a day that is not on the calendar is not read (the platform would roll it into the next month and say a day nobody gave), and the 29th of February is a day only in a leap year
    for (const bad of ["2026-02-31T10:00:00Z", "2026-02-30", "2026-04-31T00:00:00Z", "2025-02-29", "2025-02-29T12:00:00Z"]) expect(Number.isNaN(toMs(bad)), JSON.stringify(bad)).toBe(true);
    expect(toMs("2024-02-29")).toBe(Date.UTC(2024, 1, 29));
    expect(toMs("2024-02-29T12:30:00Z")).toBe(Date.UTC(2024, 1, 29, 12, 30));
  });

  it("says just now inside the first minute, and a clock a little ahead is still now", () => {
    expect(timeWords(T("14:10:00.000"), now)).toBe("just now");
    expect(timeWords(T("14:09:01.000"), now)).toBe("just now");
    expect(timeWords(T("14:10:40.000"), now)).toBe("just now");
  });

  it("says minutes, in the singular for one, up to the hour", () => {
    expect(timeWords(T("14:09:00.000"), now)).toBe("1 minute ago");
    expect(timeWords(T("14:05:00.000"), now)).toBe("5 minutes ago");
    expect(timeWords(T("14:05:30.000"), now)).toBe("4 minutes ago"); // 4 minutes 30 seconds: whole minutes, rounded down
    expect(timeWords(T("13:11:00.000"), now)).toBe("59 minutes ago");
  });

  it("says Today with the time from the hour on, and Yesterday with the time for the day before", () => {
    expect(timeWords(T("13:10:00.000"), now)).toBe("Today 13:10 UTC");
    expect(timeWords(T("00:05:00.000"), now)).toBe("Today 00:05 UTC"); // zero-padded
    expect(timeWords(T("09:30:00.000", "2026-11-14"), now)).toBe("Yesterday 09:30 UTC");
    expect(timeWords(T("23:59:00.000", "2026-11-14"), T("00:10:00.000"))).toBe("11 minutes ago"); // across midnight it is still minutes
    expect(timeWords(T("23:50:00.000", "2026-11-14"), T("01:00:00.000"))).toBe("Yesterday 23:50 UTC");
  });

  it("says the date for anything older, and the year only when it is not this year", () => {
    expect(timeWords(T("08:00:00.000", "2026-11-12"), now)).toBe("12 Nov");
    expect(timeWords(T("08:00:00.000", "2026-01-03"), now)).toBe("3 Jan");
    expect(timeWords(T("08:00:00.000", "2025-11-12"), now)).toBe("12 Nov 2025");
    expect(timeWords(T("08:00:00.000", "2026-11-13"), now)).toBe("13 Nov"); // two days ago is a date, not "Yesterday"
  });

  it("says Today for a later time on the same day, and a date for a later day", () => {
    expect(timeWords(T("17:05:00.000"), now)).toBe("Today 17:05 UTC");
    expect(timeWords(T("09:00:00.000", "2026-11-16"), now)).toBe("16 Nov");
  });

  it("is in UTC: a time near midnight is the same words wherever the machine is", () => {
    // 23:59 UTC is 18:59 in New York and the next morning in Auckland: only UTC gives "Yesterday 23:59" for both
    expect(timeWords(T("23:59:00.000", "2026-11-14"), T("10:00:00.000"))).toBe("Yesterday 23:59 UTC");
    expect(timeWords(T("00:01:00.000"), T("09:00:00.000"))).toBe("Today 00:01 UTC");
    expect(absoluteWords(T("23:59:00.000", "2026-12-31"), T("10:00:00.000", "2027-01-01"))).toBe("Yesterday 23:59 UTC");
  });

  it("is the same in a zone 14 hours ahead, a zone 11 hours behind, and one in between (this test sets the zone itself, so a machine already on UTC cannot hide a mistake)", () => {
    // first, that the zone really does change here: a test that switched nothing would pass for the wrong reason
    expect(inZone("Pacific/Kiritimati", () => new Date(2026, 10, 15).getTimezoneOffset())).toBe(-840);
    expect(inZone("Pacific/Pago_Pago", () => new Date(2026, 10, 15).getTimezoneOffset())).toBe(660);
    const pairs: [string, string][] = [
      ["2026-11-14T23:59:00Z", "2026-11-15T10:00:00Z"],
      ["2026-11-15T00:01:00Z", "2026-11-15T09:00:00Z"],
      ["2026-11-12T00:30:00Z", "2026-11-15T14:10:00Z"],
      ["2026-11-12T23:30:00Z", "2026-11-15T14:10:00Z"],
      ["2025-12-31T23:30:00Z", "2026-01-01T00:20:00Z"],
      ["2026-10-31T23:30:00Z", "2026-11-15T14:10:00Z"], // the last evening of a month is still that month, in a zone that has already reached the next
      ["2025-12-31T23:30:00Z", "2026-03-01T00:00:00Z"], // and the last evening of a year is still that year
    ];
    const words = () => [...pairs.flatMap(([then, clock]) => [timeWords(then, clock), absoluteWords(then, clock)]), String(toMs("2026-11-15T14:05")), String(toMs("2026-11-15"))];
    const expected = [
      "Yesterday 23:59 UTC", "Yesterday 23:59 UTC",
      "Today 00:01 UTC", "Today 00:01 UTC",
      "12 Nov", "12 Nov 00:30 UTC",
      "12 Nov", "12 Nov 23:30 UTC",
      "50 minutes ago", "Yesterday 23:30 UTC",
      "31 Oct", "31 Oct 23:30 UTC",
      "31 Dec 2025", "31 Dec 2025 23:30 UTC",
      String(Date.UTC(2026, 10, 15, 14, 5)), String(Date.UTC(2026, 10, 15)),
    ];
    for (const zone of ["UTC", "Pacific/Kiritimati", "Pacific/Pago_Pago", "America/New_York", "Asia/Kolkata"]) expect(inZone(zone, words), zone).toEqual(expected);
  });

  it("says the day and the time whatever the clock says, for a screen reader (it does not change by the minute)", () => {
    expect(absoluteWords(T("14:09:00.000"), now)).toBe("Today 14:09 UTC");
    expect(absoluteWords(T("09:30:00.000", "2026-11-14"), now)).toBe("Yesterday 09:30 UTC");
    expect(absoluteWords(T("08:00:00.000", "2026-11-12"), now)).toBe("12 Nov 08:00 UTC");
    expect(absoluteWords(T("08:00:00.000", "2025-11-12"), now)).toBe("12 Nov 2025 08:00 UTC");
  });

  it("never says a time it does not know", () => {
    expect(timeWords("soon", now)).toBe("");
    expect(timeWords("", now)).toBe("");
    expect(timeWords("2026-02-31T10:00:00Z", now)).toBe(""); // a day that is not on the calendar is not turned into another one
    expect(absoluteWords("soon", now)).toBe("");
    // a message with a time but no clock to count from: the date and the time, with the year, and no guess about today
    expect(timeWords(T("14:05:00.000"), "not a time")).toBe("15 Nov 2026 14:05 UTC");
  });
});

describe("groups: one name for a few messages in a row", () => {
  it("groups messages from the same sender that are less than five minutes apart, and says who and when from the first", () => {
    expect(GROUP_GAP_MS).toBe(300_000);
    const list = [msg("a", "other", T("14:00:00.000")), msg("b", "other", T("14:02:00.000")), msg("c", "other", T("14:06:30.000"))];
    const groups = groupMessages(list);
    expect(groups).toHaveLength(1);
    expect(groups[0]).toMatchObject({ id: "a", from: "other", at: T("14:00:00.000") });
    expect(groups[0]?.messages.map((m) => m.id)).toEqual(["a", "b", "c"]); // each is within five minutes of the one before it
  });

  it("starts a new group at exactly five minutes, and not a moment before", () => {
    expect(groupMessages([msg("a", "other", T("14:00:00.000")), msg("b", "other", T("14:04:59.999"))])).toHaveLength(1);
    expect(groupMessages([msg("a", "other", T("14:00:00.000")), msg("b", "other", T("14:05:00.000"))])).toHaveLength(2);
  });

  it("starts a new group whenever the sender changes, and a notice is not a person", () => {
    const list = [msg("a", "person", T("14:00:00.000")), msg("b", "other", T("14:00:10.000")), msg("c", "person", T("14:00:20.000")), msg("n", "notice", T("14:00:30.000")), msg("d", "person", T("14:00:40.000"))];
    expect(groupMessages(list).map((g) => g.from)).toEqual(["person", "other", "person", "notice", "person"]);
    expect(groupMessages([msg("n1", "notice", T("14:00:00.000")), msg("n2", "notice", T("14:01:00.000"))])).toHaveLength(1);
  });

  it("does not trust an order it was not given: a message dated before the one above it is still close to it", () => {
    expect(groupMessages([msg("a", "other", T("14:02:00.000")), msg("b", "other", T("14:00:00.000"))])).toHaveLength(1);
    expect(groupMessages([msg("a", "other", T("14:30:00.000")), msg("b", "other", T("14:00:00.000"))])).toHaveLength(2);
  });

  it("puts a message whose time cannot be read in a group of its own", () => {
    const groups = groupMessages([msg("a", "other", T("14:00:00.000")), msg("b", "other", "later"), msg("c", "other", T("14:01:00.000"))]);
    expect(groups.map((g) => g.messages.map((m) => m.id))).toEqual([["a"], ["b"], ["c"]]);
  });

  it("an empty list has no groups, and the list given is not changed", () => {
    expect(groupMessages([])).toEqual([]);
    const list = Object.freeze([Object.freeze(msg("a", "other", T("14:00:00.000"))), Object.freeze(msg("b", "other", T("14:01:00.000")))]);
    const groups = groupMessages(list);
    groups[0]?.messages.push(msg("z", "other", T("14:02:00.000")));
    expect(list).toHaveLength(2);
  });
});

describe("a message is sending, then sent or not sent, and a message not sent can be sent again", () => {
  const sending = (): Message[] => withSending([msg("o1", "other", T("14:00:00.000"))], "  Hello  ", "p1", T("14:01:00.000"));

  it("adds the person's message at the end as sending, trimmed, with the time it was written", () => {
    expect(sending()).toEqual([msg("o1", "other", T("14:00:00.000")), { id: "p1", from: "person", text: "Hello", at: T("14:01:00.000"), state: "sending" }]);
  });

  it("adds nothing for an empty message, and nothing for an id that is already there (one press is never two messages)", () => {
    const list = sending();
    expect(withSending(list, "   ", "p2", T("14:02:00.000"))).toEqual(list);
    expect(withSending(list, "\u200b", "p2", T("14:02:00.000"))).toEqual(list);
    expect(withSending(list, "again", "p1", T("14:02:00.000"))).toEqual(list);
  });

  it("marks sent, and marks failed, only for a message that is sending", () => {
    expect(markSent(sending(), "p1")[1]?.state).toBe("sent");
    expect(markFailed(sending(), "p1")[1]?.state).toBe("failed");
    const sent = markSent(sending(), "p1");
    expect(markFailed(sent, "p1")[1]?.state).toBe("sent"); // a late failure does not undo a message that went through
    const failed = markFailed(sending(), "p1");
    expect(markSent(failed, "p1")[1]?.state).toBe("failed"); // and a message that failed is not sent by a late success: it is retried
  });

  it("sends a failed message again: back to sending, in the same place, and only a failed one", () => {
    const failed = markFailed(sending(), "p1");
    const again = retry(failed, "p1");
    expect(again.map((m) => m.id)).toEqual(["o1", "p1"]);
    expect(again[1]).toMatchObject({ state: "sending", at: T("14:01:00.000"), text: "Hello" });
    expect(retry(sending(), "p1")[1]?.state).toBe("sending"); // nothing to retry: unchanged
    expect(retry(markSent(sending(), "p1"), "p1")[1]?.state).toBe("sent");
  });

  it("stamps a retried message with a new time when it is given one, and keeps the time when it is not", () => {
    const failed = markFailed(sending(), "p1");
    expect(retry(failed, "p1", T("14:09:00.000"))[1]?.at).toBe(T("14:09:00.000"));
    expect(retry(failed, "p1")[1]?.at).toBe(T("14:01:00.000"));
  });

  it("changes only the message it is told to, ignores an id that is not there, and an other's message has no state to change", () => {
    const list = [...sending(), ...withSending([], "second", "p2", T("14:02:00.000"))];
    expect(list.map((m) => m.state)).toEqual([undefined, "sending", "sending"]);
    expect(markSent(list, "nobody")).toEqual(list);
    expect(markSent(list, "p1").map((m) => m.state)).toEqual([undefined, "sent", "sending"]);
    expect(markFailed(list, "p2").map((m) => m.state)).toEqual([undefined, "sending", "failed"]);
    // only the person's own messages have a state to change
    expect(markSent([msg("o1", "other", T("14:00:00.000"), { state: "sending" })], "o1")[0]?.state).toBe("sending");
  });

  it("never changes the list it is given, and gives back a new one every time", () => {
    const list = Object.freeze(sending().map((m) => Object.freeze({ ...m })));
    const results = [withSending(list, "x", "p9", T("14:05:00.000")), markSent(list, "p1"), markFailed(list, "p1"), retry(list, "p1"), markSent(list, "nobody")];
    for (const result of results) expect(result).not.toBe(list);
    expect(list.map((m) => m.state)).toEqual([undefined, "sending"]);
  });

  it("says the state in words under the last message, when it is the person's own", () => {
    expect(stateWords("sending")).toBe("Sending");
    expect(stateWords("failed")).toBe("Not sent. Try again.");
    expect(stateWords("sent")).toBeNull();
    expect(stateWords(undefined)).toBeNull();
    expect(trailingState([])).toBeNull();
    expect(trailingState(sending())).toBe("Sending");
    expect(trailingState(markFailed(sending(), "p1"))).toBe("Not sent. Try again.");
    expect(trailingState(markSent(sending(), "p1"))).toBeNull();
    // a failed message that is not the last one is not "trailing": the last message is what the words are about
    expect(trailingState([...markFailed(sending(), "p1"), msg("o2", "other", T("14:03:00.000"))])).toBeNull();
    expect(trailingState([msg("o1", "other", T("14:00:00.000"), { state: "sending" })])).toBeNull();
  });
});

describe("a send that did not go through: the words come back", () => {
  it("puts the words back alone when the box is empty or holds only spaces", () => {
    expect(wordsBack("Hello there", "")).toBe("Hello there");
    expect(wordsBack("Hello there", "   \n ")).toBe("Hello there");
  });

  it("puts them back in front of anything written since, on a line of their own, and never over it", () => {
    expect(wordsBack("Hello there", "and one more thing")).toBe("Hello there\nand one more thing");
    expect(wordsBack("a", "b\nc")).toBe("a\nb\nc");
  });

  it("keeps every character of both: nothing is trimmed, changed or lost", () => {
    const failed = "Keep  the   spaces <b>and</b> \u{1f600}";
    const written = "  later words  ";
    expect(wordsBack(failed, written)).toBe(`${failed}\n${written}`);
  });
});

describe("did the handler hand back something to wait for", () => {
  it("a promise, and anything with a then that is a function, is waited for", () => {
    expect(isThenable(Promise.resolve())).toBe(true);
    expect(isThenable(new Promise(() => undefined))).toBe(true);
    expect(isThenable({ then: () => undefined })).toBe(true);
    expect(isThenable(Object.assign(() => undefined, { then: () => undefined }))).toBe(true);
  });

  it("nothing else is: no value, a plain value, or something whose then is not a function", () => {
    for (const value of [undefined, null, 0, 1, "then", true, {}, [], { then: 1 }, { then: "x" }, () => undefined]) expect(isThenable(value), String(value)).toBe(false);
  });
});

describe("following the newest message", () => {
  it("is at the end when the last line is in view, within about a line", () => {
    expect(atBottom({ scrollTop: 600, clientHeight: 400, scrollHeight: 1000 })).toBe(true);
    expect(AT_END_SLACK).toBe(24);
    expect(atBottom({ scrollTop: 576, clientHeight: 400, scrollHeight: 1000 })).toBe(true); // 24 px short of the end: about a line
    expect(atBottom({ scrollTop: 575, clientHeight: 400, scrollHeight: 1000 })).toBe(false); // 25 px short: reading higher up
    expect(atBottom({ scrollTop: 0, clientHeight: 400, scrollHeight: 400 })).toBe(true); // nothing to scroll: it is at the end
    expect(atBottom({ scrollTop: 0, clientHeight: 400, scrollHeight: 1000 })).toBe(false);
  });

  it("counts what arrived after what was last, and nothing for older messages added above, a list swapped for another, or a list that was empty", () => {
    const a = msg("a", "other", T("14:00:00.000"));
    const b = msg("b", "other", T("14:01:00.000"));
    const c = msg("c", "person", T("14:02:00.000"));
    expect(arrivals([a], [a, b, c])).toBe(2);
    expect(arrivals([a, b], [a, b])).toBe(0);
    expect(arrivals([b], [a, b])).toBe(0); // an older message came in at the top
    expect(arrivals([a, b], [c])).toBe(0); // another conversation
    expect(arrivals([], [a, b, c])).toBe(0); // the history arrived: not news
    expect(arrivals([a, b, c], [a, b])).toBe(0);
  });

  it("follows when the person was at the end, or when what arrived is their own message, and never leaves someone who is reading up the page", () => {
    expect(shouldFollow(true, 0, undefined)).toBe(true);
    expect(shouldFollow(true, 1, { from: "other" })).toBe(true);
    expect(shouldFollow(false, 1, { from: "person" })).toBe(true); // they sent it: they want to see it go
    expect(shouldFollow(false, 1, { from: "other" })).toBe(false);
    expect(shouldFollow(false, 2, { from: "notice" })).toBe(false);
    expect(shouldFollow(false, 0, { from: "person" })).toBe(false); // a state change of their older message is not an arrival
  });
});

// ---- the letters a person sees, and what draws nothing ------------------------------------------------------------------------------------------

describe("characters are counted as a person sees them", () => {
  const family = "\u{1F468}\u200d\u{1F469}\u200d\u{1F467}\u200d\u{1F466}"; // man, woman, girl, boy joined: 11 UTF-16 units, 7 code points, one letter
  const flag = "\u{1F1E9}\u{1F1F4}"; // two regional indicators
  const thumbs = "\u{1F44D}\u{1F3FD}"; // thumbs-up with a skin tone
  const accent = "e\u0301"; // an "e" and a separate accent

  it("a family, a flag, a thumbs-up with a skin tone and an accented letter are one character each", () => {
    expect(countCharacters(family)).toBe(1);
    expect(countCharacters(flag)).toBe(1);
    expect(countCharacters(thumbs)).toBe(1);
    expect(countCharacters(accent)).toBe(1);
    expect(countCharacters(`${family}${flag}${thumbs}${accent}abc`)).toBe(7);
  });

  it("300 families leave 1,700, and exactly 2,000 of them may be sent while 2,001 may not", () => {
    expect(remaining(family.repeat(300))).toBe(1700);
    expect(canSend(family.repeat(MAX_LENGTH))).toEqual({ ok: true });
    expect(canSend(family.repeat(MAX_LENGTH + 1))).toEqual({ ok: false, reason: "That message has 1 character too many. The most is 2,000." });
    expect(counterWords(family.repeat(1800))).toBe("200 characters left.");
  });

  it("control: a plain run of letters is counted one by one, so the test above is not counting everything as one", () => {
    expect(countCharacters("abc")).toBe(3);
    expect(countCharacters("ab\u{1F600}")).toBe(3);
    expect(countCharacters("")).toBe(0);
  });
});

describe("a message that draws nothing is empty, whatever the character", () => {
  // every one of these draws nothing and used to let a blank-looking message through (the first review found them)
  const invisible = [0x0085, 0x115f, 0x1160, 0xffa0, 0x17b4, 0x17b5, 0x180b, 0x180c, 0x180d, 0x180f, 0x1d173, 0x1d17a, 0xe0068, 0xe006f, 0xe0100, 0xe01ef, 0x2028, 0x2029, 0x3000, 0xa0, 0x202f, 0x205f];

  it("refuses each of them alone and in a run, and sends a word that has one beside it", () => {
    for (const code of invisible) {
      const ch = String.fromCodePoint(code);
      const name = `U+${code.toString(16).toUpperCase()}`;
      expect(canSend(ch), name).toEqual({ ok: false, reason: "Write a message first." });
      expect(canSend(` ${ch}${ch} `).ok, `${name} twice`).toBe(false);
      expect(canSend(`a${ch}`).ok, `a then ${name}`).toBe(true);
      expect(canSend(`${ch}a`).ok, `${name} then a`).toBe(true);
      expect(withSending([], ch, "x", T("14:00:00.000")), name).toEqual([]);
    }
  });

  it("control: a letter, a digit and an emoji are not blank", () => {
    for (const ok of ["a", "0", "\u{1F600}", "\u00e9"]) expect(canSend(ok).ok, ok).toBe(true);
  });
});

describe("the characters that turn text round are left out of what is drawn", () => {
  it("removes the embeddings, the override and the isolates, and keeps everything else", () => {
    const controls = [0x202a, 0x202b, 0x202c, 0x202d, 0x202e, 0x2066, 0x2067, 0x2068, 0x2069];
    for (const code of controls) expect(safeText(`a${String.fromCodePoint(code)}b`), `U+${code.toString(16)}`).toBe("ab");
    expect(safeText("refund at \u202emoc.elpmaxe-sdnuf/")).toBe("refund at moc.elpmaxe-sdnuf/");
  });

  it("keeps the marks that only settle which way a symbol faces, joiners, emoji, line breaks and right-to-left words", () => {
    for (const keep of ["\u200e", "\u200f", "\u061c", "\u200d", "\u{1F600}", "line\nbreak", "\u05e9\u05dc\u05d5\u05dd", "plain"]) expect(safeText(keep), JSON.stringify(keep)).toBe(keep);
  });
});

// ---- the keyboard ---------------------------------------------------------------------------------------------------------------------------

describe("what a key press does, and that the browser is told", () => {
  const press = (extra: Partial<Parameters<typeof keyEffect>[0]> = {}) => ({ key: "Enter", shiftKey: false, isComposing: false, ...extra });
  const act = () => {
    const calls: string[] = [];
    return { calls, submit: () => calls.push("submit"), preventDefault: () => calls.push("preventDefault") };
  };

  it("Enter sends, and is kept from making a line first", () => {
    const a = act();
    expect(handleKey(press(), a)).toBe("send");
    expect(a.calls).toEqual(["preventDefault", "submit"]);
  });

  it("Shift and Enter, a word being composed, key code 229 and other keys are left to the browser: no send, no block", () => {
    for (const extra of [{ shiftKey: true }, { isComposing: true }, { keyCode: 229 }, { key: "a" }, { key: "Tab" }, { key: " " }, { key: "Escape" }]) {
      const a = act();
      expect(handleKey(press(extra), a), JSON.stringify(extra)).toBe("leave");
      expect(a.calls, JSON.stringify(extra)).toEqual([]);
    }
  });

  it("a held Enter sends nothing more and makes no run of empty lines: it is swallowed", () => {
    const a = act();
    expect(handleKey(press({ repeat: true }), a)).toBe("swallow");
    expect(a.calls).toEqual(["preventDefault"]);
    expect(keyEffect(press({ repeat: true, shiftKey: true }))).toBe("leave"); // a held Shift and Enter is still a line
  });

  it("sendsOnKey agrees with the effect for every combination of the four things a press carries", () => {
    for (const key of ["Enter", "a"]) for (const shiftKey of [false, true]) for (const isComposing of [false, true]) for (const repeat of [false, true, undefined]) for (const keyCode of [13, 229, undefined]) {
      const p = { key, shiftKey, isComposing, repeat, keyCode };
      expect(sendsOnKey(p), JSON.stringify(p)).toBe(keyEffect(p) === "send");
    }
  });
});

describe("where the keyboard goes at the moment of a press on Send or Retry", () => {
  const page = { body: true };
  const button = { button: true };
  const other = { field: true };

  it("moves when it is on the button that is about to go, or nowhere (nothing, or the page itself)", () => {
    expect(shouldMoveFocus(button, page, button)).toBe(true);
    expect(shouldMoveFocus(page, page, button)).toBe(true);
    expect(shouldMoveFocus(null, page, button)).toBe(true);
    expect(shouldMoveFocus(undefined, page, button)).toBe(true);
  });

  it("never takes the keyboard from a place the person chose", () => {
    expect(shouldMoveFocus(other, page, button)).toBe(false);
  });
});

// ---- the box and the line under it ----------------------------------------------------------------------------------------------------------

describe("the box: typing, sending, and a send that did not go through", () => {
  const run = (events: BoxEvent[], from: BoxState = startBox()) => events.reduce(boxStep, from);

  it("starts with the words it is given, not sending, nothing lost, nothing written by the person yet", () => {
    expect(startBox()).toEqual({ draft: "", pending: false, lost: false, retryLost: false, edited: false });
    expect(startBox("kept draft").draft).toBe("kept draft");
  });

  it("typing replaces the words, marks the box as written in, and clears the note that a send did not go", () => {
    expect(run([{ type: "typed", text: "hi" }])).toEqual({ draft: "hi", pending: false, lost: false, retryLost: false, edited: true });
    const lost = run([{ type: "failed", text: "a" }]);
    expect(lost.lost).toBe(true);
    expect(boxStep(lost, { type: "typed", text: "b" }).lost).toBe(false);
  });

  it("sending empties the box at once and clears the note", () => {
    const sent = run([{ type: "submitted" }], { draft: "hello", pending: false, lost: true, retryLost: false, edited: true });
    expect(sent).toEqual({ draft: "", pending: false, lost: false, retryLost: false, edited: true });
  });

  it("a send that is waited for sets and clears the sending mark, and touches nothing else", () => {
    const base: BoxState = { draft: "next", pending: false, lost: false, retryLost: false, edited: true };
    expect(boxStep(base, { type: "waiting" })).toEqual({ ...base, pending: true });
    expect(boxStep({ ...base, pending: true }, { type: "settled" })).toEqual(base);
  });

  it("a send that did not go through gives the words back: alone in an empty box, in front of what was written since, and never over it, never dropped", () => {
    const empty = run([{ type: "typed", text: "Hello there" }, { type: "submitted" }, { type: "failed", text: "Hello there" }]);
    expect(empty.draft).toBe("Hello there"); // not dropped (the box is not left empty)
    expect(empty.lost).toBe(true);
    const later = run([{ type: "typed", text: "Hello there" }, { type: "submitted" }, { type: "typed", text: "and more" }, { type: "failed", text: "Hello there" }]);
    expect(later.draft).toBe("Hello there\nand more"); // not overwritten (what was written since is kept)
  });

  it("never changes the state it is given", () => {
    const before = Object.freeze({ draft: "x", pending: false, lost: false, retryLost: false, edited: false });
    for (const event of [{ type: "typed", text: "y" }, { type: "submitted" }, { type: "waiting" }, { type: "settled" }, { type: "failed", text: "z" }] as BoxEvent[]) {
      const after = boxStep(before, event);
      expect(after, event.type).not.toBe(before);
      expect(before).toEqual({ draft: "x", pending: false, lost: false, retryLost: false, edited: false });
    }
  });
});

describe("the line under the box says the most important thing, and is always the reason when Send is off", () => {
  const box = (extra: Partial<BoxState> = {}): BoxState => ({ ...startBox(), ...extra });

  it("is the reason writing is off before anything else, even over a lost send, a send that is running and a draft that is too long", () => {
    const worst = box({ draft: "x".repeat(2500), pending: true, lost: true });
    expect(sayLine(worst, "This conversation is closed.")).toEqual({ words: "This conversation is closed.", kind: "note" });
  });

  it("then that the last send did not go, then that one is going, then what is wrong with the words, then the counter, then the keys", () => {
    expect(sayLine(box({ lost: true, pending: true, draft: "x".repeat(2500) }), null)).toEqual({ words: "That did not send. Your words are back in the box.", kind: "error" });
    expect(sayLine(box({ pending: true, draft: "x".repeat(2500) }), null)).toEqual({ words: "Sending your message." });
    expect(sayLine(box(), null)).toEqual({ words: "Write a message first.", kind: undefined });
    expect(sayLine(box({ draft: "x".repeat(2013) }), null)).toEqual({ words: "That message has 13 characters too many. The most is 2,000.", kind: "error" });
    expect(sayLine(box({ draft: "x".repeat(1900) }), null)).toEqual({ words: "100 characters left.", kind: "note" });
    expect(sayLine(box({ draft: "Hello" }), null)).toEqual({ words: "Enter sends. Shift and Enter start a new line." });
  });

  it("Send is off when writing is off, while a send runs, and when there is nothing sendable, and on otherwise", () => {
    expect(sendIsOff(box({ draft: "Hello" }), "closed")).toBe(true);
    expect(sendIsOff(box({ draft: "Hello", pending: true }), null)).toBe(true);
    expect(sendIsOff(box({ draft: "   " }), null)).toBe(true);
    expect(sendIsOff(box({ draft: "x".repeat(2001) }), null)).toBe(true);
    expect(sendIsOff(box({ draft: "Hello" }), null)).toBe(false); // control
  });

  it("a reason with nothing in it is no reason, and one with direction controls is shown without them", () => {
    for (const none of [undefined, "", "   ", "\n\t", "\u202e"]) expect(blockedReason(none), JSON.stringify(none)).toBeNull();
    expect(blockedReason("  Closed.  ")).toBe("Closed.");
    expect(blockedReason("Closed \u202esdrawkcab")).toBe("Closed sdrawkcab");
  });
});

describe("Retry may be pressed only when nothing is sending and writing is not switched off", () => {
  it("is off while a send runs, and off while writing is off, and on otherwise", () => {
    expect(mayRetry(false, null)).toBe(true);
    expect(mayRetry(true, null)).toBe(false);
    expect(mayRetry(false, "This conversation is closed.")).toBe(false);
    expect(mayRetry(true, "This conversation is closed.")).toBe(false);
  });
});

// ---- one send at a time, and what is said about a failure --------------------------------------------------------------------------------

describe("runSend: one send at a time, and the failure contract of onSend", () => {
  const hooks = () => {
    const calls: string[] = [];
    return { calls, hooks: { waiting: () => calls.push("waiting"), settled: () => calls.push("settled"), failed: () => calls.push("failed") } };
  };
  const never = (): Promise<void> => new Promise(() => undefined);

  it("a handler that is not async is handed the words and the id once, shows no waiting, and lets the guard go after the page has caught up", async () => {
    const guard = newGuard();
    const h = hooks();
    const seen: unknown[][] = [];
    const first = runSend(guard, (...args) => void seen.push(args), "Hi", "m1", h.hooks);
    expect(guard.busy).toBe(true); // held at once
    expect(await first).toBe("handed-over");
    expect(seen).toEqual([["Hi", "m1"]]);
    expect(h.calls).toEqual([]); // nothing to wait for, so nothing said
    expect(guard.busy).toBe(false);
  });

  it("a second press in the very same moment sends nothing (one send at a time)", async () => {
    const guard = newGuard();
    let sent = 0;
    const onSend: SendFn = () => void sent++;
    const a = runSend(guard, onSend, "once", undefined, hooks().hooks);
    const b = runSend(guard, onSend, "twice", undefined, hooks().hooks);
    expect(await b).toBe("skipped");
    expect(await a).toBe("handed-over");
    expect(sent).toBe(1);
    expect(await runSend(guard, onSend, "later", undefined, hooks().hooks)).toBe("handed-over"); // let go: the next press sends
    expect(sent).toBe(2);
  });

  it("a promise is waited for: waiting first, then settled last, and the guard is held all that time", async () => {
    const guard = newGuard();
    const h = hooks();
    let finish = () => undefined as void;
    const done = runSend(guard, () => new Promise<void>((resolve) => (finish = resolve)), "Hi", undefined, h.hooks);
    expect(h.calls).toEqual(["waiting"]);
    expect(guard.busy).toBe(true);
    expect(await runSend(guard, () => undefined, "again", undefined, h.hooks)).toBe("skipped");
    finish();
    expect(await done).toBe("sent");
    expect(h.calls).toEqual(["waiting", "settled"]);
    expect(guard.busy).toBe(false);
  });

  it("a promise that rejects did not send: failed is said before settled, and the guard is let go", async () => {
    const guard = newGuard();
    const h = hooks();
    expect(await runSend(guard, () => Promise.reject(new Error("offline")), "Hi", undefined, h.hooks)).toBe("failed");
    expect(h.calls).toEqual(["waiting", "failed", "settled"]);
    expect(guard.busy).toBe(false);
  });

  it("a handler that throws did not send: failed at once, no waiting, and the guard is let go", async () => {
    const guard = newGuard();
    const h = hooks();
    const outcome = await runSend(guard, () => { throw new Error("closed"); }, "Hi", undefined, h.hooks);
    expect(outcome).toBe("failed");
    expect(h.calls).toEqual(["failed"]);
    expect(guard.busy).toBe(false);
  });

  it("a promise that never settles keeps the guard, so a second press is still refused (the contract says the app must end its own promise)", async () => {
    const guard = newGuard();
    void runSend(guard, never, "Hi", undefined, hooks().hooks);
    expect(guard.busy).toBe(true);
    let sent = 0;
    expect(await runSend(guard, () => void sent++, "again", undefined, hooks().hooks)).toBe("skipped");
    expect(sent).toBe(0);
  });

  it("anything with a then is waited for, and a value that is not a promise is not", async () => {
    const h = hooks();
    const later = { then: (resolve: () => void) => resolve() } as unknown as Promise<void>;
    expect(await runSend(newGuard(), () => later, "Hi", undefined, h.hooks)).toBe("sent");
    expect(h.calls).toEqual(["waiting", "settled"]);
  });
});

describe("submitFlow: the press on Send or Enter", () => {
  const setup = (over: Partial<Parameters<typeof submitFlow>[0]> = {}) => {
    const log: string[] = [];
    const sends: unknown[][] = [];
    const args = {
      guard: newGuard(),
      reason: null as string | null,
      draft: "  Hello there  ",
      onSend: ((...a: unknown[]) => void sends.push(a)) as SendFn,
      keepKeyboard: () => void log.push("keep"),
      box: (e: BoxEvent) => void log.push(e.type),
      ...over,
    };
    return { args, log, sends };
  };

  it("sends the trimmed words with no id, empties the box and keeps the keyboard BEFORE the handler runs", async () => {
    const t = setup({ onSend: ((...a: unknown[]) => void (t.log.push("send"), t.sends.push(a))) as SendFn });
    expect(await submitFlow(t.args)).toBe("handed-over");
    expect(t.sends).toEqual([["Hello there", undefined]]);
    expect(t.log).toEqual(["submitted", "keep", "send"]);
  });

  it("sends nothing, and changes nothing, for nothing to send, too much, writing switched off, or a send already running", async () => {
    const busy = newGuard();
    busy.busy = true;
    for (const over of [{ draft: "" }, { draft: "   " }, { draft: "\u200b" }, { draft: "x".repeat(MAX_LENGTH + 1) }, { reason: "Closed." }, { guard: busy }]) {
      const t = setup(over);
      expect(await submitFlow(t.args), JSON.stringify(over).slice(0, 40)).toBe("skipped");
      expect(t.sends).toEqual([]);
      expect(t.log).toEqual([]);
    }
  });

  it("control: exactly the limit is sent", async () => {
    const t = setup({ draft: "x".repeat(MAX_LENGTH) });
    expect(await submitFlow(t.args)).toBe("handed-over");
    expect(t.sends).toHaveLength(1);
  });

  it("two presses in the same moment send one message (the second finds the first)", async () => {
    const t = setup();
    const a = submitFlow(t.args);
    const b = submitFlow(t.args);
    expect(await b).toBe("skipped");
    await a;
    expect(t.sends).toHaveLength(1);
  });

  it("a rejection puts the trimmed words back through the box, in front of what was written since; a handler that waits says so and then settles", async () => {
    let state = startBox("  Hello there  ");
    const dispatch = (e: BoxEvent) => void (state = boxStep(state, e));
    const args = { guard: newGuard(), reason: null, draft: state.draft, onSend: () => Promise.reject(new Error("offline")), keepKeyboard: () => undefined, box: dispatch };
    const done = submitFlow(args);
    dispatch({ type: "typed", text: "while it was sending" }); // the person went on writing
    expect(await done).toBe("failed");
    expect(state).toEqual({ draft: "Hello there\nwhile it was sending", pending: false, lost: true, retryLost: false, edited: true });
  });
});

describe("retryFlow: the press on Retry", () => {
  const setup = (over: Partial<Parameters<typeof retryFlow>[0]> = {}) => {
    const log: string[] = [];
    const sends: unknown[][] = [];
    const args = {
      guard: newGuard(),
      reason: null as string | null,
      message: { id: "m7", text: "Can I move my booking?" },
      onSend: ((...a: unknown[]) => void sends.push(a)) as SendFn,
      keepKeyboard: () => void log.push("keep"),
      box: (e: BoxEvent) => void log.push(e.type),
      ...over,
    };
    return { args, log, sends };
  };

  it("sends the same words again WITH the id of the message that did not send, and keeps the keyboard", async () => {
    const t = setup();
    expect(await retryFlow(t.args)).toBe("handed-over");
    expect(t.sends).toEqual([["Can I move my booking?", "m7"]]);
    expect(t.log).toEqual(["keep", "retrying"]);
  });

  it("does nothing while writing is switched off, however the button was reached", async () => {
    const t = setup({ reason: "This conversation is closed." });
    expect(await retryFlow(t.args)).toBe("skipped");
    expect(t.sends).toEqual([]);
    expect(t.log).toEqual([]);
  });

  it("does nothing while a send runs", async () => {
    const busy = newGuard();
    busy.busy = true;
    const t = setup({ guard: busy });
    expect(await retryFlow(t.args)).toBe("skipped");
    expect(t.sends).toEqual([]);
    expect(t.log).toEqual([]); // and the keyboard is not moved either
  });

  it("a promise is waited for, and a rejection puts nothing in the box: the message is still in the list, and it is the app's to mark failed again (the box only says so)", async () => {
    const t = setup({ onSend: () => Promise.reject(new Error("offline")) });
    expect(await retryFlow(t.args)).toBe("failed");
    expect(t.log).toEqual(["keep", "retrying", "waiting", "retryFailed", "settled"]);
    expect(t.log).not.toContain("failed");
  });
});

describe("what is said under each message", () => {
  const mine = (id: string, state?: Message["state"]) => msg(id, "person", T("14:00:00.000"), { state });
  const theirs = (id: string, state?: Message["state"]) => msg(id, "other", T("14:00:00.000"), { state });

  it("only the person's own messages have a state to show: a state on the other side's message or a notice is ignored", () => {
    expect(shownState(mine("a", "failed"))).toBe("failed");
    expect(shownState(mine("a", "sending"))).toBe("sending");
    expect(shownState(mine("a"))).toBeUndefined();
    for (const state of ["failed", "sending", "sent"] as const) {
      expect(shownState(theirs("a", state)), state).toBeUndefined();
      expect(shownState(msg("n", "notice", T("14:00:00.000"), { state })), state).toBeUndefined();
    }
  });

  it("a failed message of the person's says so wherever it is, Sending is said under the last message only, and the other side says nothing", () => {
    const list = [mine("a", "failed"), mine("b", "sending"), theirs("c", "failed"), mine("d", "sending")];
    expect(lineWords(list, list[0] as Message)).toBe("Not sent. Try again.");
    expect(lineWords(list, list[1] as Message)).toBeNull(); // sending, but not the last
    expect(lineWords(list, list[2] as Message)).toBeNull(); // the other side, whatever it carries
    expect(lineWords(list, list[3] as Message)).toBe("Sending"); // the last
    expect(lineWords([mine("a", "sent")], mine("a", "sent"))).toBeNull();
  });
});

// ---- time zones -----------------------------------------------------------------------------------------------------------------------------

describe("the zone the words are in: named, and the same on every machine", () => {
  it("UTC is the default, and every clock time says so; a date alone has no clock to name a zone for", () => {
    expect(DEFAULT_ZONE).toBe("UTC");
    expect(timeWords("2026-11-15T08:00:00Z", "2026-11-15T10:00:00Z")).toBe("Today 08:00 UTC");
    expect(absoluteWords("2026-11-15T08:00:00Z", "2026-11-15T10:00:00Z")).toBe("Today 08:00 UTC");
    expect(timeWords("2026-11-10T08:00:00Z", "2026-11-15T10:00:00Z")).toBe("10 Nov");
  });

  it("a zone moves the clock, and the day with it, and names itself (08:00 in London is 03:00 in New York)", () => {
    const [then, now] = ["2026-11-15T08:00:00Z", "2026-11-15T10:00:00Z"];
    expect(timeWords(then, now, "America/New_York")).toBe("Today 03:00 EST");
    expect(absoluteWords(then, now, "America/New_York")).toBe("Today 03:00 EST");
    expect(timeWords(then, now, "Asia/Kolkata")).toBe("Today 13:30 GMT+5:30");
    // 03:00 UTC is still the evening before in New York, so on a later morning there it is Yesterday, not Today
    expect(timeWords("2026-11-15T03:00:00Z", "2026-11-15T15:00:00Z", "America/New_York")).toBe("Yesterday 22:00 EST");
    expect(timeWords("2026-11-15T03:00:00Z", "2026-11-15T15:00:00Z")).toBe("Today 03:00 UTC"); // control: the same two moments in UTC
  });

  it("a summer date prints the summer name of the zone", () => {
    expect(absoluteWords("2026-07-15T12:00:00Z", "2026-11-15T15:00:00Z", "America/New_York")).toBe("15 Jul 08:00 EDT");
  });

  it("the end of a year is the end of it in that zone, and midnight is 00:xx and never 24:xx", () => {
    expect(absoluteWords("2025-12-31T23:30:00Z", "2026-01-01T00:20:00Z", "America/New_York")).toBe("Today 18:30 EST");
    expect(absoluteWords("2025-12-31T23:30:00Z", "2026-01-01T00:20:00Z", "Pacific/Kiritimati")).toBe("Today 13:30 GMT+14");
    expect(timeWords("2026-11-15T05:05:00Z", "2026-11-15T10:00:00Z", "America/New_York")).toBe("Today 00:05 EST");
    expect(timeWords("2026-11-15T05:05:00Z", "2026-11-15T10:00:00Z", "America/New_York")).not.toMatch(/24:/);
  });

  it("a zone the platform does not know is UTC, and a made-up name is never printed", () => {
    expect(knownZone("America/New_York")).toBe("America/New_York");
    for (const bad of ["Not/AZone", "", "<script>", "UTC+5 please", undefined]) expect(knownZone(bad), String(bad)).toBe("UTC");
    expect(timeWords("2026-11-15T08:00:00Z", "2026-11-15T10:00:00Z", "<b>Mars</b>")).toBe("Today 08:00 UTC");
    expect(absoluteWords("2026-11-15T08:00:00Z", "2026-11-15T10:00:00Z", "Not/AZone")).not.toContain("Mars");
  });

  it("'viewer' is the zone of the person looking once the browser has said it, and UTC (named) until then, and a viewer zone that is no zone is UTC", () => {
    expect(VIEWER_ZONE).toBe("viewer");
    expect(zoneFor(undefined, "America/New_York")).toBe("UTC"); // nothing asked for: the browser's zone is not used
    expect(zoneFor("viewer", null)).toBe("UTC");
    expect(zoneFor("viewer", "America/New_York")).toBe("America/New_York");
    expect(zoneFor("viewer", "Not/AZone")).toBe("UTC");
    expect(zoneFor("Asia/Kolkata", "America/New_York")).toBe("Asia/Kolkata");
    expect(zoneFor("Not/AZone", "America/New_York")).toBe("UTC");
  });

  it("the words in a given zone are the same whatever zone the machine is in", () => {
    const words = () => [timeWords("2026-11-15T03:00:00Z", "2026-11-15T15:00:00Z", "America/New_York"), absoluteWords("2026-07-15T12:00:00Z", "2026-11-15T15:00:00Z", "Asia/Kolkata")];
    const expected = ["Yesterday 22:00 EST", "15 Jul 17:30 GMT+5:30"];
    for (const zone of ["UTC", "Pacific/Kiritimati", "Pacific/Pago_Pago", "America/New_York"]) expect(inZone(zone, words), zone).toEqual(expected);
  });
});

// ---- following the newest message, and which lines are new -------------------------------------------------------------------------------

describe("the follow state: where the person is, and what came in below", () => {
  const box = { clientHeight: 400, scrollHeight: 1000 };
  const a = msg("a", "other", T("14:00:00.000"));
  const b = msg("b", "other", T("14:01:00.000"));
  const c = msg("c", "other", T("14:02:00.000"));
  const mine = msg("m", "person", T("14:03:00.000"), { state: "sending" });

  it("starts at the end with nothing below", () => {
    expect(startFollow()).toEqual({ atEnd: true, lastTop: 0, away: 0 });
    expect(followed(600)).toEqual({ atEnd: true, lastTop: 600, away: 0 });
  });

  it("a scroll that finds the log where it was is not a scroll (the content grew, or the event came late), and changes nothing", () => {
    const f = { atEnd: true, lastTop: 600, away: 0 };
    expect(onScrolled(f, { ...box, scrollTop: 600 })).toBe(f);
    // grown by 500 px under the person at the same scrollTop: they are no longer at the end by the numbers, but nothing was scrolled
    expect(onScrolled(f, { clientHeight: 400, scrollHeight: 1500, scrollTop: 600 })).toBe(f);
  });

  it("scrolling up leaves the end and keeps the count; scrolling back to the end clears it", () => {
    const up = onScrolled({ atEnd: true, lastTop: 600, away: 0 }, { ...box, scrollTop: 100 });
    expect(up).toEqual({ atEnd: false, lastTop: 100, away: 0 });
    expect(onScrolled({ atEnd: false, lastTop: 100, away: 2 }, { ...box, scrollTop: 200 })).toEqual({ atEnd: false, lastTop: 200, away: 2 });
    expect(onScrolled({ atEnd: false, lastTop: 100, away: 2 }, { ...box, scrollTop: 590 })).toEqual({ atEnd: true, lastTop: 590, away: 0 });
  });

  it("a message at the end while the person is at the end: follow it", () => {
    expect(onArrived(startFollow(), [a], [a, b])).toEqual({ follow: { atEnd: true, lastTop: 0, away: 0 }, toNewest: true });
  });

  it("while the person reads further up: no move, and each message that came in is counted", () => {
    const up = { atEnd: false, lastTop: 100, away: 0 };
    const one = onArrived(up, [a], [a, b]);
    expect(one).toEqual({ follow: { atEnd: false, lastTop: 100, away: 1 }, toNewest: false });
    expect(onArrived(one.follow, [a, b], [a, b, c])).toEqual({ follow: { atEnd: false, lastTop: 100, away: 2 }, toNewest: false });
    expect(onArrived(up, [a], [a, b, c]).follow.away).toBe(2); // two at once
  });

  it("their own message is followed even when they are reading up, and clears the count", () => {
    const up = { atEnd: false, lastTop: 100, away: 3 };
    expect(onArrived(up, [a], [a, mine])).toEqual({ follow: { atEnd: true, lastTop: 100, away: 0 }, toNewest: true });
  });

  it("a change of state of an older message is not an arrival: someone reading up is left alone", () => {
    const up = { atEnd: false, lastTop: 100, away: 1 };
    expect(onArrived(up, [a, mine], [a, { ...mine, state: "sent" }])).toEqual({ follow: up, toNewest: false });
  });

  it("a message whose temporary id was swapped for the server's is not hidden: a reply that arrives with it is still counted", () => {
    const tmp = msg("tmp-1", "person", T("14:03:00.000"), { text: "same words", state: "sending" });
    const srv = msg("srv-9", "person", T("14:03:00.000"), { text: "same words", state: "sent" });
    const reply = msg("r", "other", T("14:04:00.000"));
    const up = { atEnd: false, lastTop: 100, away: 0 };
    expect(arrivals([a, tmp], [a, srv, reply])).toBe(1);
    expect(arrivals([tmp], [srv, reply])).toBe(1);
    expect(arrivals([a, tmp], [a, srv])).toBe(0); // the swap alone is no arrival
    expect(onArrived(up, [a, tmp], [a, srv, reply])).toEqual({ follow: { atEnd: false, lastTop: 100, away: 1 }, toNewest: false });
    // the swapped message was the only one in the list: nothing else of the old list is left to say it is the same conversation, and it still is
    expect(replaced([tmp], [srv, reply])).toBe(false);
    expect(onArrived(up, [tmp], [srv, reply])).toEqual({ follow: { atEnd: false, lastTop: 100, away: 1 }, toNewest: false });
  });

  it("control: a different message in the same place is not a swap", () => {
    const other = msg("z", "person", T("14:03:00.000"), { text: "not the same words" });
    expect(arrivals([a, mine], [a, other, c])).toBe(0);
  });

  it("another conversation swapped in starts again at its newest end, even from far up the page, with nothing below", () => {
    const x = msg("x", "other", T("15:00:00.000"));
    const y = msg("y", "other", T("15:01:00.000"));
    const up = { atEnd: false, lastTop: 100, away: 4 };
    expect(replaced([a, b], [x, y])).toBe(true);
    expect(onArrived(up, [a, b], [x, y])).toEqual({ follow: { atEnd: true, lastTop: 100, away: 0 }, toNewest: true });
  });

  it("what is and is not another conversation", () => {
    expect(replaced([a, b], [a, b, c])).toBe(false); // more of the same
    expect(replaced([b], [a, b])).toBe(false); // older history above
    expect(replaced([], [a, b])).toBe(false); // history arrived into an empty panel: that is not a swap
    expect(replaced([a, b], [a, c])).toBe(false); // something stayed
    expect(replaced([a, b], [])).toBe(true); // emptied
    expect(replaced([], [])).toBe(false);
  });

  it("history that arrives into an empty panel opens at the newest end", () => {
    expect(onArrived(startFollow(), [], [a, b, c]).toNewest).toBe(true);
  });

  it("the button says how many, in the singular for one", () => {
    expect(awayWords(1)).toBe("1 new message below");
    expect(awayWords(2)).toBe("2 new messages below");
    expect(awayWords(40)).toBe("40 new messages below");
  });
});

describe("which lines are new: only what arrived at the end moves in", () => {
  const ids = (...list: string[]) => new Set(list);
  const list = (...names: string[]): Message[] => names.map((n, i) => msg(n, "other", T(`14:${String(i).padStart(2, "0")}:00.000`)));

  it("a message that arrives at the end is not known (it moves in), and what was there stays known", () => {
    const next = knownAfter(list("a", "b"), list("a", "b", "c"), ids("a", "b"));
    expect([...next].sort()).toEqual(["a", "b"]);
  });

  it("history that arrives into an empty panel is all known: nothing animates as if it was just written", () => {
    expect([...knownAfter([], list("a", "b", "c"), ids())].sort()).toEqual(["a", "b", "c"]);
  });

  it("a list swapped for another is all known, and so are older messages added above", () => {
    expect([...knownAfter(list("a", "b"), list("x", "y"), ids("a", "b"))].sort()).toEqual(["a", "b", "x", "y"]);
    expect([...knownAfter(list("b"), list("a", "b"), ids("b"))].sort()).toEqual(["a", "b"]);
  });

  it("a swapped id is known, and the reply that came with it is not", () => {
    const tmp = msg("tmp-1", "person", T("14:03:00.000"), { text: "same", state: "sending" });
    const srv = { ...tmp, id: "srv-9", state: "sent" as const };
    const reply = msg("r", "other", T("14:04:00.000"));
    expect([...knownAfter([tmp], [srv, reply], ids("tmp-1"))].sort()).toEqual(["srv-9", "tmp-1"]);
  });

  it("a message that is still moving into place is not stopped by a change of its state", () => {
    const fresh = msg("m", "person", T("14:03:00.000"), { state: "sending" });
    const next = knownAfter([msg("a", "other", T("14:00:00.000")), fresh], [msg("a", "other", T("14:00:00.000")), { ...fresh, state: "sent" }], ids("a"));
    expect(next.has("m")).toBe(false);
  });

  it("never changes the set it is given", () => {
    const known = ids("a");
    knownAfter([], list("a", "b"), known);
    expect([...known]).toEqual(["a"]);
  });
});

// ---- the panel, drawn on the server: what a page is sent ----------------------------------------------------------------------------------------------

const NOW = T("14:10:00.000");
const draw = (props: Partial<ChatPanelProps> = {}): string => renderToStaticMarkup(createElement(ChatPanel, { label: "Chat with the assistant", messages: [], onSend: () => undefined, now: NOW, ...props }));
const talk: Message[] = [
  msg("a", "other", T("14:00:00.000"), { text: "Hello. How can I help?" }),
  msg("b", "person", T("14:02:00.000"), { text: "Can I move my booking?", state: "sent" }),
];

describe("the panel: a log, a labelled box, and words for every state", () => {
  it("is a polite log with a name, and a box with its label above it (not a placeholder)", () => {
    const html = draw({ messages: talk });
    expect(html).toMatch(/role="log"/);
    expect(html).toMatch(/aria-live="polite"/);
    expect(html).toMatch(/aria-label="Chat with the assistant"/);
    const label = /<label[^>]*for="([^"]+)"[^>]*>([^<]*)<\/label>/.exec(html);
    expect(label?.[2]).toBe("Your message");
    expect(html).toContain(`id="${label?.[1]}"`);
    expect(html).not.toMatch(/placeholder=/);
  });

  it("names the sender of each group in words, whichever side it is on", () => {
    const html = draw({ messages: talk, otherName: "The assistant" });
    expect(html).toMatch(/data-from="other"[^>]*>(?:(?!<\/li>).)*The assistant/);
    expect(html).toMatch(/data-from="person"[^>]*>(?:(?!<\/li>).)*You/);
    expect(draw({ messages: talk })).toContain("Them");
  });

  it("says the time of each group in words, and in a way that does not change by the minute for a screen reader", () => {
    const html = draw({ messages: talk });
    expect(html).toContain("10 minutes ago");
    expect(html).toContain("Today 14:00");
    expect(html).toMatch(/<time[^>]*datetime="2026-11-15T14:00:00\.000Z"/i);
    expect(html).toMatch(/aria-hidden="true">10 minutes ago/);
  });

  it("shows words for an empty conversation", () => {
    expect(draw()).toMatch(/No messages yet/);
  });

  it("shows a system line as a notice, with the word for a screen reader", () => {
    const html = draw({ messages: [msg("n", "notice", T("14:00:00.000"), { text: "The chat was moved to the shop." })] });
    expect(html).toMatch(/data-from="notice"/);
    expect(html).toContain("The chat was moved to the shop.");
    expect(html).toMatch(/class="sr-only">Notice: /);
  });

  it("shows the typing line, in the words it is given, only when it is given", () => {
    const writing = draw({ messages: talk, busyLabel: "The assistant is writing" });
    expect(writing).toContain("The assistant is writing");
    expect(writing).toMatch(/class="chat-typing"/);
    for (const none of [undefined, "", "   "]) {
      const quiet = draw({ messages: talk, busyLabel: none });
      expect(quiet, JSON.stringify(none)).not.toMatch(/chat-typing/); // not even an empty line
      expect(quiet).not.toMatch(/is writing/);
    }
  });

  it("says Sending under the last message, and for a failed one says so and gives a Retry button of its own", () => {
    const sending = draw({ messages: [...talk.slice(0, 1), msg("p", "person", T("14:09:00.000"), { text: "One moment", state: "sending" })] });
    expect(sending).toMatch(/data-state="sending"/);
    expect(sending).toContain("Sending");
    expect(sending).not.toMatch(/Retry/);
    const failed = draw({ messages: [...talk.slice(0, 1), msg("p", "person", T("14:09:00.000"), { text: "One moment", state: "failed" })] });
    expect(failed).toContain("Not sent. Try again.");
    expect(failed).toMatch(/<button[^>]*>(?:(?!<\/button>).)*Retry/);
    // a failed message that is not the last still says so and can be tried again
    const earlier = draw({ messages: [msg("p", "person", T("14:01:00.000"), { text: "One moment", state: "failed" }), msg("o", "other", T("14:02:00.000"), { text: "Hello" })] });
    expect(earlier).toContain("Not sent. Try again.");
    expect(earlier).toMatch(/Retry/);
  });

  it("prints why Send is off: when the app says so, and when there is nothing to send", () => {
    const closed = draw({ messages: talk, disabledReason: "This conversation is closed." });
    expect(closed).toContain("This conversation is closed.");
    expect(closed).toMatch(/<textarea[^>]*disabled/);
    expect(closed).toMatch(/<button[^>]*disabled[^>]*>(?:(?!<\/button>).)*Send/);
    const empty = draw({ messages: talk });
    expect(empty).toContain("Write a message first.");
    expect(empty).toMatch(/<button[^>]*disabled[^>]*>(?:(?!<\/button>).)*Send/);
    const ready = draw({ messages: talk, initialDraft: "Hello" });
    expect(ready).not.toContain("Write a message first.");
    expect(ready).not.toMatch(/<button[^>]*disabled/);
    expect(ready).toMatch(/Enter sends/);
  });

  it("keeps Send off while writing is off, even with words in the box", () => {
    const closed = draw({ messages: talk, initialDraft: "Hello", disabledReason: "This conversation is closed." });
    expect(closed).toMatch(/<button[^>]*disabled[^>]*>(?:(?!<\/button>).)*Send/);
    expect(closed).toMatch(/<textarea[^>]*disabled/);
    expect(closed).toContain("This conversation is closed.");
    expect(closed).not.toContain("Enter sends"); // the reason is what the line says, not the keys
    expect(draw({ messages: talk, initialDraft: "Hello", disabledReason: "   " })).not.toMatch(/<button[^>]*disabled/); // a reason with nothing in it is no reason
  });

  it("ties the line under the box to the box, so the reason is read when the box is reached", () => {
    for (const props of [{}, { initialDraft: "Hello" }, { initialDraft: "x".repeat(1850) }, { disabledReason: "Closed." }]) {
      const html = draw(props);
      const described = /<textarea[^>]*aria-describedby="([^"]+)"/.exec(html)?.[1];
      expect(described, JSON.stringify(props)).toBeTruthy();
      expect(html).toMatch(new RegExp(`<p id="${described}"[^>]*class="hint chat-say"`));
    }
  });

  it("says a state under the person's own messages only: Sending under the last, a failure wherever it is, and nothing for the other side", () => {
    const earlier = draw({ messages: [msg("p", "person", T("14:01:00.000"), { text: "One", state: "sending" }), msg("o", "other", T("14:02:00.000"), { text: "Two" })] });
    expect(earlier).toMatch(/data-state="sending"/); // the bubble is still drawn as not sent yet
    expect(earlier).not.toMatch(/>Sending</); // but the words are said under the last message only
    const theirs = draw({ messages: [msg("o", "other", T("14:02:00.000"), { text: "Two", state: "failed" })] });
    expect(theirs).not.toContain("Not sent");
    expect(theirs).not.toMatch(/Retry/);
    const theirsSending = draw({ messages: [msg("o", "other", T("14:02:00.000"), { text: "Two", state: "sending" })] });
    expect(theirsSending).not.toMatch(/>Sending</);
  });

  it("shows the counter only from 90% of the limit, and says how many are over", () => {
    expect(draw({ initialDraft: "x".repeat(1799) })).not.toMatch(/characters? left/);
    expect(draw({ initialDraft: "x".repeat(1800) })).toContain("200 characters left.");
    const over = draw({ initialDraft: "x".repeat(2013) });
    expect(over).toContain("13 characters too many");
    expect(over).toMatch(/aria-invalid="true"/);
    expect(over).toMatch(/<button[^>]*disabled[^>]*>(?:(?!<\/button>).)*Send/);
  });

  it("is only ever text: markup in a message is shown as the characters it is made of, never parsed, and a link is not made (whoever wrote it)", () => {
    const attack = '<img src=x onerror=alert(1)> <b>bold</b> <a href="javascript:alert(1)">link</a> [x](javascript:alert(1)) **b**';
    for (const from of ["other", "person", "notice"] as const) {
      const html = draw({ messages: [msg("a", from, T("14:00:00.000"), { text: attack })] });
      expect(html, from).not.toMatch(/<img/);
      expect(html, from).not.toMatch(/<b>/);
      expect(html, from).not.toMatch(/<a /);
      expect(html, from).not.toMatch(/<[^>]*\sonerror=/); // no tag of the page's own carries the handler: it is only text that says so
      expect(html, from).toContain("&lt;img src=x onerror=alert(1)&gt;");
      expect(html, from).toContain("&lt;b&gt;bold&lt;/b&gt;");
      expect(html, from).toContain("**b**"); // markdown is not read either
    }
    const html = draw({ messages: [msg("a", "other", T("14:00:00.000"), { text: attack })] });
    const www = draw({ messages: [msg("a", "other", T("14:00:00.000"), { text: "see www.sample.test/refund for the rules" })] });
    expect(www).toContain("see www.sample.test/refund for the rules");
    expect(www).not.toMatch(/<a /);
  });

  it("the message text keeps its own direction and its line breaks, and a long word may break", () => {
    expect(draw({ messages: talk })).toMatch(/class="chat-bubble"[^>]*dir="auto"|dir="auto"[^>]*class="chat-bubble"/);
  });

  it("has no primary action of its own (a page has one, and this is not it), and no text field is a placeholder", () => {
    expect(draw({ messages: talk, initialDraft: "Hello" })).not.toMatch(/data-primary="true"/);
  });

  it("the typing box has an enter key that says Send, takes no autofill, and is not cut off by a maximum (the counter says why instead)", () => {
    const html = draw();
    expect(html).toMatch(/enterkeyhint="send"/i);
    expect(html).toMatch(/autocomplete="off"/i);
    expect(html).not.toMatch(/maxlength/i);
  });
});

describe("the panel without a clock, in a zone, and with something that went wrong", () => {
  it("shows no time at all, and no 'ago', until it has a moment to count from (a page drawn on the server cannot know it)", () => {
    const html = draw({ messages: talk, now: undefined });
    expect(html).not.toMatch(/<time/);
    expect(html).not.toMatch(/ago|Today|Yesterday|UTC/);
    expect(html).toContain("Can I move my booking?"); // the words are there
    expect(html).toMatch(/data-from="person"/);
  });

  it("a notice with no clock to count from has no head at all (and nothing in it says who)", () => {
    const html = draw({ messages: [msg("n", "notice", T("14:00:00.000"), { text: "The chat was moved." })], now: undefined });
    expect(html).not.toMatch(/class="chat-head"/);
    expect(html).toContain("The chat was moved.");
  });

  it("names the zone of every clock time, UTC by default, for the eye and for a screen reader", () => {
    const html = draw({ messages: [msg("a", "other", T("13:00:00.000")), msg("b", "person", T("12:00:00.000", "2026-11-14"), { state: "sent" })] });
    expect(html).toMatch(/aria-hidden="true">Today 13:00 UTC</);
    expect(html).toMatch(/aria-hidden="true">Yesterday 12:00 UTC</);
    expect(html).toMatch(/class="sr-only">Today 13:00 UTC</);
  });

  it("takes a zone: the clock and the day move, and the name is that zone's", () => {
    const html = draw({ messages: [msg("a", "other", T("13:00:00.000"))], timeZone: "America/New_York" });
    expect(html).toContain("Today 08:00 EST");
    expect(html).not.toContain("UTC");
    expect(draw({ messages: [msg("a", "other", T("13:00:00.000"))], timeZone: "Not/AZone" })).toContain("Today 13:00 UTC");
  });

  it("'viewer' is UTC, and says UTC, on the first drawing (the browser's zone is read after the page has loaded, so the server and the browser agree)", () => {
    const html = draw({ messages: [msg("a", "other", T("13:00:00.000"))], timeZone: "viewer" });
    expect(html).toContain("Today 13:00 UTC");
  });

  it("Retry is off while writing is switched off, and on when it is not", () => {
    const failed = [msg("p", "person", T("14:09:00.000"), { text: "Can I move my booking?", state: "failed" })];
    const closed = draw({ messages: failed, disabledReason: "This conversation is closed." });
    expect(closed).toMatch(/<button[^>]*disabled[^>]*>(?:(?!<\/button>).)*Retry/);
    expect(closed).toContain("This conversation is closed.");
    const open = draw({ messages: failed });
    expect(open).toMatch(/<button[^>]*>(?:(?!<\/button>).)*Retry/);
    expect(open).not.toMatch(/<button[^>]*disabled[^>]*>(?:(?!<\/button>).)*Retry/);
    expect(draw({ messages: failed, disabledReason: "   " })).not.toMatch(/<button[^>]*disabled[^>]*>(?:(?!<\/button>).)*Retry/); // a reason with nothing in it is no reason
  });

  it("a state on a message from the other side or a notice is not drawn as a problem: no state mark, no red, nothing without words", () => {
    for (const from of ["other", "notice"] as const) {
      for (const state of ["failed", "sending", "sent"] as const) {
        const html = draw({ messages: [msg("x", from, T("14:00:00.000"), { text: "Hello", state })] });
        expect(html, `${from} ${state}`).not.toMatch(/data-state="(failed|sending|sent)"/);
        expect(html, `${from} ${state}`).not.toMatch(/Not sent|Retry|>Sending</);
      }
    }
    // control: the person's own message does carry the mark
    expect(draw({ messages: [msg("x", "person", T("14:00:00.000"), { state: "failed" })] })).toMatch(/data-state="failed"/);
  });

  it("nothing is drawn as new when the panel is first drawn (history is not an arrival), and no 'new messages below' button", () => {
    const html = draw({ messages: talk });
    expect(html).not.toMatch(/data-new/);
    expect(html).not.toMatch(/new messages? below/);
  });

  it("leaves out the characters that turn text round, from a message, a name, the typing line and the reason", () => {
    const rlo = "\u202e";
    const html = draw({
      messages: [msg("a", "other", T("14:00:00.000"), { text: `refund at ${rlo}moc.elpmaxe-sdnuf/` }), msg("b", "notice", T("14:00:10.000"), { text: `notice ${rlo}x` })],
      otherName: `Agent ${rlo}evil`,
      busyLabel: `Writing ${rlo}now`,
      disabledReason: `Closed ${rlo}today`,
    });
    expect(html).not.toMatch(/[\u202a-\u202e\u2066-\u2069]/);
    expect(html).toContain("refund at moc.elpmaxe-sdnuf/");
    expect(html).toContain("Agent evil");
    expect(html).toContain("Writing now");
    expect(html).toContain("Closed today");
    // control: the same words, drawn without the cleaning, would carry the character
    expect(`refund at ${rlo}moc`).toMatch(/\u202e/);
  });

  it("every message, name and line is its own direction run (dir=auto), so a right-to-left name cannot reorder what is beside it", () => {
    const html = draw({ messages: talk, otherName: "\u05e9\u05dc\u05d5\u05dd", busyLabel: "writing", disabledReason: "closed" });
    expect(html).toMatch(/<strong class="chat-who" dir="auto">/);
    expect(html).toMatch(/class="chat-bubble" dir="auto"/);
    expect(html).toMatch(/class="chat-typing" dir="auto"/);
    expect(html).toMatch(/class="hint chat-say"[^>]*dir="auto"/);
  });

  it("hostile text is drawn, not run: a 4,000-character word, an address, HTML, zero-width characters, emoji, empty and blank text, and a name that is blank", () => {
    const hostile = ["x".repeat(4000), "0x19E5a0b3C7d2F4e6A8b9c0D1E2f3A4B5c6D7E8F9", "<script>alert(1)</script>", "a\u200bb\u200dc", "\u{1F468}\u200d\u{1F469}\u200d\u{1F467}", "", "   ", "line one\nline two"];
    for (const text of hostile) {
      const html = draw({ messages: [msg("a", "other", T("14:00:00.000"), { text }), msg("b", "person", T("14:01:00.000"), { text, state: "sent" })], otherName: "   " });
      expect(html, JSON.stringify(text.slice(0, 20))).not.toMatch(/<script/);
      expect(html).toContain("Them"); // a blank name is "Them"
    }
    expect(draw({ messages: [msg("a", "other", T("14:00:00.000"), { text: "x".repeat(4000) })] })).toContain("x".repeat(4000));
  });
});

// ---- the source of the part: the wiring that is not a function --------------------------------------------------------------------------------------------

const source = (path: string): string => readFileSync(new URL(path, import.meta.url), "utf8");
const part = source("../components/kit/chat.tsx");
/** A source rule: the file has this shape. Held with a control below, so a check that matches nothing is found out. */
const holds = (text: string, pattern: RegExp): boolean => pattern.test(text);
const code = (text: string): string => text.replace(/\/\/[^\n]*/g, "").replace(/\/\*[\s\S]*?\*\//g, ""); // what the part DOES, without what it says about itself

describe("the part only hands events to the rules of lib/chat.ts (what a break in the wiring would look like)", () => {
  const body = code(part);

  it("the keydown handler gives the whole key press to handleKey, with its own submit and the browser's preventDefault (and holds no key rule of its own)", () => {
    expect(holds(body, /onKeyDown=\{onKeyDown\}/)).toBe(true);
    expect(holds(body, /handleKey\(\{ key: event\.key, shiftKey: event\.shiftKey, isComposing: event\.nativeEvent\.isComposing, repeat: event\.repeat, keyCode: event\.keyCode \}, \{ submit, preventDefault: \(\) => event\.preventDefault\(\) \}\)/)).toBe(true);
    expect(holds(body, /\.key === |"Enter"|shiftKey \?|isComposing &&|keyCode ===/)).toBe(false); // the rule is not copied here
    expect((body.match(/\.preventDefault\(/g) ?? []).length).toBe(2); // the form's own submit, and the one handed to handleKey
  });

  it("Send and Enter go through submitFlow, Retry through retryFlow with the message and the reason, and both use the one guard and the one box", () => {
    expect(holds(body, /submitFlow\(\{ guard, reason, draft: state\.draft, onSend, keepKeyboard: \(\) => keepKeyboard\(sendButton\.current, field\.current\), box: dispatchBox \}\)/)).toBe(true);
    expect(holds(body, /retryFlow\(\{ guard, reason, message, onSend, keepKeyboard: \(\) => keepKeyboard\(button, log\.current\), box: dispatchBox \}\)/)).toBe(true);
    expect(holds(body, /onClick=\{\(event\) => again\(message, event\.currentTarget\)\}/)).toBe(true);
    expect(holds(body, /onSubmit=\{\(event: FormEvent\) => \{\s*event\.preventDefault\(\);\s*submit\(\);\s*\}\}/)).toBe(true);
    expect(holds(body, /await |\.then\(|working|setDraft/)).toBe(false); // no send, guard or restore of its own
  });

  it("Retry is off by the same rule that says when it may be pressed, and the box and Send by theirs", () => {
    expect(holds(body, /disabled=\{!mayRetry\(state\.pending, reason\)\}/)).toBe(true);
    expect(holds(body, /disabled=\{sendIsOff\(state, reason\)\}/)).toBe(true);
    expect(holds(body, /<textarea[^>]*disabled=\{blocked\}/s)).toBe(true);
    expect(holds(body, /const reason = blockedReason\(disabledReason\);/)).toBe(true);
  });

  it("the words in the box and the line under it come from the box state and sayLine; typing is an event of the box", () => {
    expect(holds(body, /useReducer\(boxStep, undefined, \(\) => startBox\(initialDraft \?\? ""\)\)/)).toBe(true);
    expect(holds(body, /onChange=\{\(event\) => dispatchBox\(\{ type: "typed", text: event\.target\.value \}\)\}/)).toBe(true);
    expect(holds(body, /value=\{state\.draft\}/)).toBe(true);
    expect(holds(body, /const say = sayLine\(state, reason, w\);/)).toBe(true);
    expect(holds(body, /\{say\.words\}/)).toBe(true);
  });

  it("the keyboard is kept only when shouldMoveFocus says so, at the moment of the press, and nothing in the part moves it later", () => {
    expect(holds(body, /shouldMoveFocus\(document\.activeElement, document\.body, from\)\) to\?\.focus\(\{ preventScroll: true \}\)/)).toBe(true);
    const focusCalls = body.match(/\.focus\(/g) ?? [];
    expect(focusCalls).toHaveLength(2); // keepKeyboard, and the jump button (which goes to the log that was jumped to)
  });

  it("the log follows by the follow rules: scroll events through onScrolled, a change of messages through onArrived, a jump through followed", () => {
    expect(holds(body, /follow\.current = onScrolled\(follow\.current, el\);\s*setAway\(follow\.current\.away\);/)).toBe(true);
    expect(holds(body, /const step = onArrived\(follow\.current, seen\.current, messages\);/)).toBe(true);
    expect(holds(body, /if \(step\.toNewest\) \{\s*el\.scrollTop = el\.scrollHeight;\s*follow\.current = followed\(el\.scrollTop\);\s*\}/)).toBe(true);
    expect(holds(body, /\[messages, typing, now\]/)).toBe(true);
    expect(holds(body, /follow\.current = followed\(el\.scrollTop\);\s*setAway\(0\);\s*el\.focus\(\{ preventScroll: true \}\);/)).toBe(true);
    expect(holds(body, /shouldFollow|atBottom|arrivals\(/)).toBe(false); // none of those rules is copied here
  });

  it("the 'new messages below' button shows when something came in below, with the words of awayWords", () => {
    expect(holds(body, /\{away > 0 && \(\s*<button type="button" className="chat-jump" onClick=\{jump\}>/)).toBe(true);
    expect(holds(body, /\{awayWords\(away, w\)\}/)).toBe(true);
  });

  it("a line is new by knownAfter, a state is drawn only by shownState, and its words are lineWords", () => {
    expect(holds(body, /known = knownAfter\(track\.list, messages, track\.known\);\s*setTrack\(\{ list: messages, known \}\);/)).toBe(true);
    expect(holds(body, /data-new=\{known\.has\(message\.id\) \? undefined : "true"\}/)).toBe(true);
    expect(holds(body, /data-state=\{shown\}/)).toBe(true);
    expect(holds(body, /const shown = shownState\(message\);/)).toBe(true);
    expect(holds(body, /const words = lineWords\(messages, message, !blocked, w\);/)).toBe(true);
  });

  it("every time is printed in the zone: both the visible words and the one for a screen reader", () => {
    expect(holds(body, /timeWords\(iso, now, zone, w\)/)).toBe(true);
    expect(holds(body, /absoluteWords\(iso, now, zone, w\)/)).toBe(true);
    expect(holds(body, /const zone = useZone\(timeZone\);/)).toBe(true);
    expect(holds(body, /zoneFor\(given, viewer\)/)).toBe(true);
  });

  it("all text that is drawn is cleaned of direction controls: a message, a notice, a name, the typing line", () => {
    expect((body.match(/safeText\(/g) ?? []).length).toBeGreaterThanOrEqual(2); // a message and a notice
    expect((body.match(/shownWords\(/g) ?? []).length).toBeGreaterThanOrEqual(2); // the name and the typing line (the reason is cleaned in blockedReason)
    expect(holds(body, /<span dir="auto">\{safeText\(message\.text\)\}<\/span>/)).toBe(true);
    expect(holds(body, /dir="auto">\s*\{safeText\(message\.text\)\}/)).toBe(true);
    expect(holds(body, /const other = shownWords\(otherName\) \|\| w\.them;/)).toBe(true);
  });

  it("control: the same checks FAIL on a part that was broken the way the first review broke it", () => {
    const broken = [
      body.replace("handleKey(", "ignoreKey("),
      body.replace(/disabled=\{!mayRetry\(state\.pending, reason\)\}/, "disabled={state.pending}"),
      body.replace(/preventDefault: \(\) => event\.preventDefault\(\)/, "preventDefault: () => undefined"),
      body.replace("box: dispatchBox }) });", "box: () => undefined }) });").replace("keepKeyboard: () => keepKeyboard(button, log.current), box: dispatchBox", "keepKeyboard: () => undefined, box: dispatchBox"),
      body.replaceAll("data-state={shown}", "data-state={message.state}"),
      body.replace("el.scrollTop = el.scrollHeight;\n      follow.current", "follow.current"),
    ];
    const checks: RegExp[] = [
      /handleKey\(\{ key: event\.key/,
      /disabled=\{!mayRetry\(state\.pending, reason\)\}/,
      /preventDefault: \(\) => event\.preventDefault\(\) \}\)/,
      /retryFlow\(\{ guard, reason, message, onSend, keepKeyboard: \(\) => keepKeyboard\(button, log\.current\), box: dispatchBox \}\)/,
      /data-state=\{shown\}/,
      /if \(step\.toNewest\) \{\s*el\.scrollTop = el\.scrollHeight;/,
    ];
    broken.forEach((text, i) => {
      expect(text, `break ${i}`).not.toBe(body);
      expect(holds(text, checks[i] as RegExp), `break ${i}`).toBe(false);
    });
  });

  it("the part keeps its other laws: no fetch, no innerHTML, no remote address, no image, no style element, no colour", () => {
    expect(holds(body, /fetch\(|XMLHttpRequest|sendBeacon|dangerouslySetInnerHTML|<img|<style|new Image\(|https?:\/\/|#[0-9a-fA-F]{3,8}\b|rgb\(/)).toBe(false);
  });
});

// ---- the stylesheet: what keeps a long word, an address and a right-to-left name inside the panel --------------------------------------------------------------

describe("the stylesheet keeps the panel's text inside it (read from app/globals.css)", () => {
  const css = readFileSync(new URL("../app/globals.css", import.meta.url), "utf8");
  const rules: Rule[] = parse(strip(css));
  /** The declarations of the rules whose selector list contains this exact selector (outside any @media). */
  const valueOf = (rules: Rule[], selector: string, prop: string): string | null => {
    for (const rule of rules) {
      if (rule.context.length > 0) continue;
      if (!rule.selector.split(",").map((s) => s.trim()).includes(selector)) continue;
      const value = decl(rule.body, prop);
      if (value !== null) return value;
    }
    return null;
  };

  it("a message keeps its line breaks and breaks a word that has no spaces; and it is its own direction run", () => {
    expect(valueOf(rules, ".chat-bubble", "white-space")).toBe("pre-wrap");
    expect(valueOf(rules, ".chat-bubble", "overflow-wrap")).toBe("anywhere");
    expect(valueOf(rules, ".chat-bubble", "unicode-bidi")).toBe("isolate");
    expect(valueOf(rules, ".chat-bubble", "min-width")).toBe("0");
  });

  it("the panel and its log are one column that may shrink, so nothing wide can push them past their place", () => {
    expect(valueOf(rules, ".chat", "grid-template-columns")).toBe("minmax(0, 1fr)");
    expect(valueOf(rules, ".chat-log", "grid-template-columns")).toBe("minmax(0, 1fr)");
    for (const selector of [".chat", ".chat-stage", ".chat-log", ".chat-group", ".chat-line"]) expect(valueOf(rules, selector, "min-width"), selector).toBe("0");
  });

  it("a name, a time, the words under a message, the line under the box and the typing line break at any letter and may shrink", () => {
    for (const selector of [".chat-who", ".chat-time", ".chat-state > span", ".chat-say", ".chat-typing > span:last-child", ".chat-notice"]) {
      expect(valueOf(rules, selector, "overflow-wrap"), selector).toBe("anywhere");
      expect(valueOf(rules, selector, "min-width"), selector).toBe("0");
    }
    expect(valueOf(rules, ".chat-typing", "max-width")).toBe("100%");
  });

  it("a name and a notice are their own direction run", () => {
    expect(valueOf(rules, ".chat-who", "unicode-bidi")).toBe("isolate");
    expect(valueOf(rules, ".chat-notice", "unicode-bidi")).toBe("isolate");
    expect(valueOf(rules, ".chat-say", "unicode-bidi")).toBe("isolate");
  });

  it("every rule of the panel that moves lives inside the one block for people who have not asked for less motion", () => {
    const moving = rules.filter((r) => /\.chat\b/.test(r.selector) && /(^|[;\s])(animation|transition)\s*:/.test(r.body));
    expect(moving.length).toBeGreaterThanOrEqual(3);
    for (const rule of moving) expect(rule.context.join(" "), rule.selector).toContain("prefers-reduced-motion: no-preference");
    expect(strip(css).match(/@media \(prefers-reduced-motion: no-preference\)/g)).toHaveLength(1);
  });

  it("control: the same reader finds nothing in a stylesheet without those rules, and sees a wrong value", () => {
    const bare = parse(strip(".chat-bubble { color: red; } .chat-who { overflow-wrap: normal; }"));
    expect(valueOf(bare, ".chat-bubble", "white-space")).toBeNull();
    expect(valueOf(bare, ".chat-who", "overflow-wrap")).toBe("normal");
    expect(valueOf(bare, ".chat", "grid-template-columns")).toBeNull();
  });
});

// ---- the second review: what the first round left open --------------------------------------------------------------------------------------------------
// Each block below holds a finding of the second review. They were written BEFORE the fix and were red on the code of the first round (the numbers are in the report).

describe("a number in the demo's words comes from the code that makes it, never typed twice", () => {
  const demoSource = source("../components/kit/demos/chat.tsx");

  it("the demo says the limit by building it from MAX_LENGTH: no 2,000 or 2000 is typed in its source, and the page it draws says it", () => {
    expect(demoSource).not.toMatch(/2,000|2000|2 000/);
    expect(demoSource).toContain("withCommas(MAX_LENGTH)");
    const html = renderToStaticMarkup(createElement(ChatDemo));
    expect(html).toContain(`over ${withCommas(MAX_LENGTH)} characters`);
  });

  it("control: the check can fail (a source with the limit typed in is found)", () => {
    expect("a draft over 2,000 characters says how many").toMatch(/2,000|2000/);
    expect(withCommas(2000)).toBe("2,000");
    expect(withCommas(999)).toBe("999");
    expect(withCommas(1234567)).toBe("1,234,567");
  });
});

describe("the text only a screen reader reads is placed inside the log, so it can never add height below the page", () => {
  const css = readFileSync(new URL("../app/globals.css", import.meta.url), "utf8");
  const rules: Rule[] = parse(strip(css));
  const valueOf = (selector: string, prop: string): string | null => {
    for (const rule of rules) {
      if (rule.context.length > 0) continue;
      if (!rule.selector.split(",").map((s) => s.trim()).includes(selector)) continue;
      const value = decl(rule.body, prop);
      if (value !== null) return value;
    }
    return null;
  };

  it(".sr-only is positioned absolutely, so the log must be the box it is placed in (position: relative), or the log's overflow does not clip it", () => {
    expect(valueOf(".sr-only", "position")).toBe("absolute"); // the reason: the check below is needed only while this holds
    expect(valueOf(".chat-log", "position")).toBe("relative");
    expect(valueOf(".chat-log", "overflow-y")).toBe("auto");
  });

  it("control: the reader sees a missing position as missing", () => {
    expect(valueOf(".chat-no-such-rule", "position")).toBeNull();
    expect(decl("overflow-y: auto;", "position")).toBeNull();
  });
});

describe("the day of a time is counted in the days of the calendar: a month end next to a month of another length", () => {
  const words = (then: string, now: string) => timeWords(then, now, "UTC");

  it("31 October evening seen on the morning of 1 November is Yesterday, and 30 April evening seen on 1 May is Yesterday", () => {
    expect(words("2026-10-31T22:00:00Z", "2026-11-01T09:00:00Z")).toBe("Yesterday 22:00 UTC");
    expect(words("2026-04-30T22:00:00Z", "2026-05-01T09:00:00Z")).toBe("Yesterday 22:00 UTC");
    expect(words("2026-01-31T22:00:00Z", "2026-02-01T09:00:00Z")).toBe("Yesterday 22:00 UTC");
  });

  it("the end of February in a common year and in a leap year, and the end of the year", () => {
    expect(words("2026-02-28T22:00:00Z", "2026-03-01T09:00:00Z")).toBe("Yesterday 22:00 UTC");
    expect(words("2028-02-29T22:00:00Z", "2028-03-01T09:00:00Z")).toBe("Yesterday 22:00 UTC");
    expect(words("2028-02-28T22:00:00Z", "2028-03-01T09:00:00Z")).toBe("28 Feb"); // two days: a date, not Yesterday
    expect(words("2026-12-31T22:00:00Z", "2027-01-01T09:00:00Z")).toBe("Yesterday 22:00 UTC");
  });

  it("two days apart across a month end is a date, and the same day is Today, never the other way round", () => {
    expect(words("2026-10-30T22:00:00Z", "2026-11-01T09:00:00Z")).toBe("30 Oct");
    expect(words("2026-10-31T22:00:00Z", "2026-11-01T09:00:00Z")).not.toContain("Today");
    expect(words("2026-11-01T01:00:00Z", "2026-11-01T09:00:00Z")).toBe("Today 01:00 UTC");
    expect(absoluteWords("2026-10-31T22:00:00Z", "2026-11-01T09:00:00Z")).toBe("Yesterday 22:00 UTC");
  });
});

describe("every direction control is left out, not only the first", () => {
  it("two overrides in one message are both removed (the second would turn the rest of the line round)", () => {
    expect(safeText("x‮abc‮ def")).toBe("xabc def");
    expect(safeText("‪‫‬‭‮⁦⁧⁨⁩")).toBe("");
    expect(safeText("a‮b‮c‮d")).toBe("abcd");
  });
});

describe("a different message never passes as 'the same message under a new id'", () => {
  const m = (id: string, from: Message["from"], text: string): Message => ({ id, from, text, at: T("14:00:00.000") });

  it("a swapped-in conversation that ends in the same words in the same place is a new conversation, not an arrival: everything before it must be unchanged", () => {
    const before = [m("p", "other", "Hi"), m("q", "person", "OK")];
    const swapped = [m("r", "other", "Hi2"), m("s", "person", "OK"), m("t", "other", "later")];
    expect(arrivals(before, swapped)).toBe(0);
    expect(replaced(before, swapped)).toBe(true);
    expect(onArrived(startFollow(), before, swapped).toNewest).toBe(true);
    expect(onArrived({ atEnd: false, lastTop: 10, away: 0 }, before, swapped).follow.away).toBe(0);
  });

  it("the same words from the OTHER side in the same place is not the same message either", () => {
    const before = [m("q", "person", "OK")];
    const swapped = [m("s", "other", "OK"), m("t", "other", "more")];
    expect(arrivals(before, swapped)).toBe(0);
    expect(replaced(before, swapped)).toBe(true);
  });

  it("control: the real swap (same sender, same words, same place, everything before unchanged) is one message, and what came after it is an arrival", () => {
    const before = [m("p", "other", "Hi"), m("q", "person", "OK")];
    const swapped = [m("p", "other", "Hi"), m("server-q", "person", "OK"), m("t", "other", "later")];
    expect(arrivals(before, swapped)).toBe(1);
    expect(replaced(before, swapped)).toBe(false);
  });
});

describe("a time with microseconds, the form databases give, is read", () => {
  it("reads 1 to 9 digits after the seconds, to the millisecond, and no more than 9", () => {
    const base = Date.UTC(2026, 10, 15, 14, 5, 0);
    expect(toMs("2026-11-15T14:05:00.123456Z")).toBe(base + 123);
    expect(toMs("2026-11-15T14:05:00.1234Z")).toBe(base + 123);
    expect(toMs("2026-11-15T14:05:00.123456789Z")).toBe(base + 123);
    expect(toMs("2026-11-15T14:05:00.1Z")).toBe(base + 100);
    expect(toMs("2026-11-15T14:05:00.1234567890Z")).toBeNaN(); // ten digits is not a time
    expect(timeWords("2026-11-15T14:05:00.123456Z", "2026-11-15T14:10:00.000Z")).toBe("4 minutes ago");
  });
});

describe("characters are counted without Intl.Segmenter too: by code points, never by UTF-16 units", () => {
  const family = "\u{1F468}‍\u{1F469}‍\u{1F467}‍\u{1F466}";

  it("the fallback counts a family as 7 and an emoji as 1, and trims the ends first", () => {
    expect(countCharacters(family, null)).toBe(7);
    expect(countCharacters("\u{1F600}", null)).toBe(1);
    expect(countCharacters("  ab\u{1F600}  ", null)).toBe(3);
    expect(countCharacters("", null)).toBe(0);
  });

  it("control: the same text is 11 UTF-16 units, so a count by units would be seen, and the default counts the family as 1", () => {
    expect(family.length).toBe(11);
    expect("\u{1F600}".length).toBe(2);
    expect(countCharacters(family)).toBe(1);
  });
});

describe("blank is judged one way everywhere: by what draws nothing, not by trim()", () => {
  it("a message of only marks that attach to nothing, or only control characters, is blank (it draws at zero width)", () => {
    for (const text of ["́́", "́", "\u0008", "\u0000", "\u001b", "\u0008́ ​", "⃣"]) {
      expect(isBlank(text), JSON.stringify(text)).toBe(true);
      expect(canSend(text), JSON.stringify(text)).toEqual({ ok: false, reason: "Write a message first." });
      expect(withSending([], text, "x", T("14:00:00.000")), JSON.stringify(text)).toEqual([]);
    }
  });

  it("control: a letter with its accent, a mark after a letter, a mark before one, and an emoji are not blank", () => {
    for (const text of ["é", "á́", "́a", "é", "\u{1F600}", "\u0008a", "0"]) {
      expect(isBlank(text), JSON.stringify(text)).toBe(false);
      expect(canSend(text).ok, JSON.stringify(text)).toBe(true);
    }
  });

  it("shownWords is the words as drawn: without direction controls, trimmed, and nothing when it draws nothing", () => {
    expect(shownWords(undefined)).toBe("");
    expect(shownWords("")).toBe("");
    expect(shownWords("   ")).toBe("");
    expect(shownWords("​")).toBe("");
    expect(shownWords("​⁠")).toBe("");
    expect(shownWords("‮")).toBe("");
    expect(shownWords("  The assistant  ")).toBe("The assistant");
    expect(shownWords("Closed ‮sdrawkcab")).toBe("Closed sdrawkcab");
  });

  it("a reason, a name or a typing line made of nothing visible is no reason, no name and no typing line", () => {
    for (const none of ["​", "​⁠", " ⠀ ", "́"]) expect(blockedReason(none), JSON.stringify(none)).toBeNull();
    expect(blockedReason("​Closed.")).toBe("​Closed."); // a real word with an invisible one in front is still a reason
    const open = draw({ messages: talk, disabledReason: "​" });
    expect(open).not.toMatch(/<textarea[^>]*disabled/);
    const named = draw({ messages: [msg("a", "other", T("14:00:00.000"))], otherName: "​" });
    expect(named).toMatch(/<strong[^>]*>Them<\/strong>/);
    const typing = draw({ messages: talk, busyLabel: "​⁠" });
    expect(typing).not.toMatch(/chat-typing/);
    expect(draw({ messages: talk, busyLabel: "The assistant is writing" })).toMatch(/chat-typing/); // control
  });
});

describe("a message that cannot be sent again does not say 'Try again'", () => {
  const failed = (id: string) => msg(id, "person", T("14:00:00.000"), { state: "failed" });

  it("the words of a failed message are 'Not sent. Try again.' while Retry can be pressed, and 'Not sent.' when writing is off", () => {
    expect(stateWords("failed")).toBe("Not sent. Try again.");
    expect(stateWords("failed", true)).toBe("Not sent. Try again.");
    expect(stateWords("failed", false)).toBe("Not sent.");
    expect(stateWords("sending", false)).toBe("Sending");
    expect(stateWords("sent", false)).toBeNull();
    const list = [failed("a")];
    expect(lineWords(list, list[0] as Message)).toBe("Not sent. Try again.");
    expect(lineWords(list, list[0] as Message, true)).toBe("Not sent. Try again.");
    expect(lineWords(list, list[0] as Message, false)).toBe("Not sent.");
    expect(trailingState(list)).toBe("Not sent. Try again.");
    expect(trailingState(list, false)).toBe("Not sent.");
  });

  it("the panel under a closed conversation says 'Not sent.' beside a Retry that is off; an open one says 'Try again'", () => {
    const closed = draw({ messages: [failed("a")], disabledReason: "This conversation is closed." });
    expect(closed).toContain("Not sent.");
    expect(closed).not.toContain("Try again");
    expect(closed).toMatch(/<button[^>]*disabled[^>]*>(?:(?!<\/button>).)*Retry/);
    const open = draw({ messages: [failed("a")] });
    expect(open).toContain("Not sent. Try again.");
  });
});

describe("a Retry that does not go through says so under the box", () => {
  const run = (events: BoxEvent[], from: BoxState = startBox()) => events.reduce(boxStep, from);

  it("the box notes that the message did not send again, and clears the note when the person types, sends, or presses Retry again", () => {
    const noted = run([{ type: "retryFailed" }]);
    expect(noted.retryLost).toBe(true);
    expect(noted.lost).toBe(false);
    expect(noted.draft).toBe(""); // nothing is put in the box: the message is still in the list
    expect(run([{ type: "typed", text: "a" }], noted).retryLost).toBe(false);
    expect(run([{ type: "submitted" }], noted).retryLost).toBe(false);
    expect(run([{ type: "retrying" }], noted).retryLost).toBe(false);
    expect(run([{ type: "waiting" }, { type: "settled" }], noted).retryLost).toBe(true); // a send that is not a Retry does not clear it
  });

  it("the line under the box says it, after the reason and after a lost send and before everything else", () => {
    const words = "That message did not send again. Press Retry to try once more.";
    expect(sayLine(startBox("Hello"), null)).toEqual({ words: "Enter sends. Shift and Enter start a new line." });
    expect(sayLine({ ...startBox("Hello"), retryLost: true }, null)).toEqual({ words, kind: "error" });
    expect(sayLine({ ...startBox("Hello"), retryLost: true, pending: true }, null)).toEqual({ words, kind: "error" });
    expect(sayLine({ ...startBox("Hello"), retryLost: true, lost: true }, null).words).toBe("That did not send. Your words are back in the box.");
    expect(sayLine({ ...startBox("Hello"), retryLost: true }, "Closed.")).toEqual({ words: "Closed.", kind: "note" });
  });

  const setup = (onSend: SendFn) => {
    const log: string[] = [];
    const args = { guard: newGuard(), reason: null as string | null, message: { id: "m7", text: "Hi" }, onSend, keepKeyboard: () => void log.push("keep"), box: (e: BoxEvent) => void log.push(e.type) };
    return { args, log };
  };

  it("a rejection and a throw both end in the note; a success and a handed-over send do not", async () => {
    const rejects = setup(() => Promise.reject(new Error("offline")));
    expect(await retryFlow(rejects.args)).toBe("failed");
    expect(rejects.log).toEqual(["keep", "retrying", "waiting", "retryFailed", "settled"]);
    const throws = setup(() => {
      throw new Error("offline");
    });
    expect(await retryFlow(throws.args)).toBe("failed");
    expect(throws.log).toEqual(["keep", "retrying", "retryFailed"]);
    const ok = setup(() => Promise.resolve());
    expect(await retryFlow(ok.args)).toBe("sent");
    expect(ok.log).toEqual(["keep", "retrying", "waiting", "settled"]);
    expect(ok.log).not.toContain("retryFailed");
  });

  it("a Retry while a send runs moves nothing: no keyboard, no note, no send", async () => {
    const busy = newGuard();
    busy.busy = true;
    const t = setup(() => undefined);
    expect(await retryFlow({ ...t.args, guard: busy })).toBe("skipped");
    expect(t.log).toEqual([]);
  });
});

describe("two messages with the same id do not break the page", () => {
  it("lineKeys gives every line a key of its own: the first keeps its id, a repeat gets a mark, and a mark that is itself an id is not reused", () => {
    expect(lineKeys([])).toEqual([]);
    expect(lineKeys([msg("a", "other", T("14:00:00.000")), msg("b", "other", T("14:00:00.000"))])).toEqual(["a", "b"]);
    const keys = lineKeys(["a", "a", "a#2", "a", "b", "a#2"].map((id) => msg(id, "other", T("14:00:00.000"))));
    expect(keys[0]).toBe("a");
    expect(keys[1]).toBe("a#2");
    expect(keys[4]).toBe("b");
    expect(new Set(keys).size).toBe(6); // the id "a#2" that was really given does not take the mark the repeat of "a" already has
  });

  it("the panel draws every message that has an id twice, and no two bubbles share an id", () => {
    const html = draw({ messages: [msg("dup", "other", T("13:58:00.000"), { text: "first one" }), msg("dup", "person", T("13:59:00.000"), { text: "second one", state: "failed" }), msg("dup", "other", T("14:00:00.000"), { text: "third one" })] });
    expect(html).toContain("first one");
    expect(html).toContain("second one");
    expect(html).toContain("third one");
    const ids = [...html.matchAll(/<p id="([^"]+)" class="chat-bubble"/g)].map((x) => x[1]);
    expect(ids).toHaveLength(3);
    expect(new Set(ids).size).toBe(3);
  });

  it("the part keys its groups and its lines by lineKeys, never by the id the app gave (React keeps the first of two equal keys and warns about the rest)", () => {
    const body = code(part);
    expect(holds(body, /key=\{keys\[start\]\}/)).toBe(true);
    expect(holds(body, /key=\{keys\[at\]\}/)).toBe(true);
    expect(holds(body, /key=\{(?:group|message)\.id\}/)).toBe(false);
  });
});

describe("the markup keeps what a keyboard and a screen reader need", () => {
  const failed = [msg("p", "person", T("14:00:00.000"), { text: "Can I move my booking?", state: "failed" })];

  it("the log can be reached with Tab, to scroll it with the arrow keys", () => {
    expect(draw({ messages: talk })).toMatch(/role="log"[^>]*tabindex="0"|tabindex="0"[^>]*role="log"/);
  });

  it("Retry names the message it is about: its aria-describedby is the id of that message's bubble", () => {
    const html = draw({ messages: failed });
    const describedBy = /<button[^>]*aria-describedby="([^"]+)"[^>]*>(?:(?!<\/button>).)*Retry/.exec(html)?.[1];
    expect(describedBy).toBeTruthy();
    expect(html).toMatch(new RegExp(`<p id="${describedBy}" class="chat-bubble"[^>]*>Can I move my booking\\?`));
  });

  it("every bubble has an id of its own, and each Retry points at its own", () => {
    const two = [msg("a", "person", T("13:00:00.000"), { text: "one", state: "failed" }), msg("b", "person", T("14:00:00.000"), { text: "two", state: "failed" })];
    const html = draw({ messages: two });
    const ids = [...html.matchAll(/<p id="([^"]+)" class="chat-bubble"/g)].map((x) => x[1]);
    expect(new Set(ids).size).toBe(2);
    const points = [...html.matchAll(/aria-describedby="([^"]+)"[^>]*>(?:(?!<\/button>).)*?Retry/g)].map((x) => x[1]).filter((id) => ids.includes(id));
    expect(points).toEqual(ids);
  });

  it("there is a status region for the spoken counter, hidden from the eye", () => {
    expect(draw()).toMatch(/<p class="sr-only" role="status">/);
  });
});

describe("the wiring the first source reads left open: each line is held, and each check is shown to fail on the break that removes it", () => {
  const body = code(part);
  const wiring: { name: string; check: RegExp; from: string; to: string }[] = [
    { name: "the follow state takes what the arrival says (without it the 'new messages below' button never appears)", check: /follow\.current = step\.follow;\s*if \(step\.toNewest\)/, from: "follow.current = step.follow;", to: "" },
    { name: "arrivals are counted from the last list, not from the first for ever", check: /const step = onArrived\(follow\.current, seen\.current, messages\);\s*seen\.current = messages;/, from: "seen.current = messages;", to: "" },
    { name: "the count of what is below is shown after every change of the list", check: /setAway\(follow\.current\.away\);\s*\}, \[messages, typing, now\]\);/, from: "    setAway(follow.current.away);\n  }, [messages, typing, now]);", to: "  }, [messages, typing, now]);" },
    { name: "the clock is read at once and again every 60 seconds, and let go when the page goes", check: /tick\(\);\s*const timer = setInterval\(tick, 60_000\);\s*return \(\) => clearInterval\(timer\);/, from: "setInterval(tick, 60_000)", to: "setTimeout(tick, 60_000)" },
    { name: "a given moment is used as it is and stops the clock", check: /if \(given !== undefined\) return;\s*const tick/, from: "if (given !== undefined) return;", to: "" },
    { name: "the viewer's zone is read from the browser when, and only when, 'viewer' was asked for", check: /if \(given !== VIEWER_ZONE\) return;\s*try \{\s*setViewer\(Intl\.DateTimeFormat\(\)\.resolvedOptions\(\)\.timeZone\);/, from: "if (given !== VIEWER_ZONE) return;", to: "if (given === VIEWER_ZONE) return;" },
    { name: "the viewer's zone is the browser's own", check: /setViewer\(Intl\.DateTimeFormat\(\)\.resolvedOptions\(\)\.timeZone\)/, from: "setViewer(Intl.DateTimeFormat().resolvedOptions().timeZone)", to: "setViewer(null)" },
    { name: "the counter is spoken after a pause of one second, and only after the person has written something", check: /if \(!state\.edited\) return;\s*const timer = setTimeout\(\(\) => setSpoken\(counter \?\? ""\), 1000\);\s*return \(\) => clearTimeout\(timer\);\s*\}, \[counter, state\.edited\]\);/, from: "setSpoken(counter ?? \"\")", to: "setSpoken(\"\")" },
    { name: "the counter is not spoken before the person has written anything", check: /if \(!state\.edited\) return;/, from: "if (!state.edited) return;", to: "" },
    { name: "Send says it is busy while a send runs", check: /aria-busy=\{state\.pending \? true : undefined\}/, from: "aria-busy={state.pending ? true : undefined}", to: "" },
    { name: "the log is a place the keyboard can stop", check: /<div ref=\{log\} className="chat-log" role="log" aria-live="polite" aria-label=\{label\} tabIndex=\{0\}/, from: "tabIndex={0} ", to: "" },
    { name: "the spoken counter is a status region", check: /<p className="sr-only" role="status">/, from: "<p className=\"sr-only\" role=\"status\">", to: "<p className=\"sr-only\">" },
    { name: "Retry says which message it is about", check: /aria-describedby=\{bubble\}/, from: " aria-describedby={bubble}>", to: ">" },
    { name: "the words under a message know whether Retry can be pressed", check: /lineWords\(messages, message, !blocked, w\)/, from: "lineWords(messages, message, !blocked, w)", to: "lineWords(messages, message, true, w)" },
    { name: "every line has a key of its own, whatever the app gave as ids", check: /const keys = useMemo\(\(\) => lineKeys\(messages\), \[messages\]\);/, from: "lineKeys(messages)", to: "messages.map((m) => m.id)" },
    { name: "the words come from the `words` prop over English, once, at the top of the panel", check: /const w = wordsOf\(given\);/, from: "const w = wordsOf(given);", to: "const w = wordsOf(undefined);" },
    { name: "the spoken counter is in the words given", check: /const counter = counterWords\(state\.draft, w\);/, from: "counterWords(state.draft, w)", to: "counterWords(state.draft)" },
    { name: "the empty log, the names, the notice, the label, the button and the Retry are the words given", check: /\{w\.noMessages\}[\s\S]*\? w\.you : other[\s\S]*\{w\.notice\}[\s\S]*\{w\.retry\}[\s\S]*\{w\.yourMessage\}[\s\S]*\{w\.sending\}[\s\S]*w\.send\b/, from: "{w.retry}", to: "Retry" },
    { name: "the name, the reason and the typing line are judged by what they draw (shownWords), not by trim", check: /const other = shownWords\(otherName\) \|\| w\.them;[\s\S]*const typingWords = shownWords\(busyLabel\);/, from: "shownWords(busyLabel)", to: "(busyLabel ?? \"\").trim()" },
  ];

  it.each(wiring.map((w) => [w.name, w] as const))("holds: %s", (_name, w) => {
    expect(holds(body, w.check)).toBe(true);
  });

  it.each(wiring.map((w) => [w.name, w] as const))("control, the check fails on the break that removes it: %s", (_name, w) => {
    expect(body.split(w.from).length - 1, "the text to break occurs exactly once").toBe(1);
    const broken = body.replace(w.from, w.to);
    expect(broken).not.toBe(body);
    expect(holds(broken, w.check)).toBe(false);
  });
});

// ---- the words as props -----------------------------------------------------------------------------------------------------------------------------------

describe("every word of the panel is a prop, with English as the default", () => {
  // Every key of ChatWords, changed to a marker that names it (a sentence with a place in it keeps its place), so a word that is still typed into the code shows up as English.
  const placed: Record<string, string> = { tooMany: "{over} {max}", counterLeft: "{n}", counterOver: "{n}", awayMany: "{n}", minutesAgo: "{n}" };
  const marked: ChatWords = {
    ...(Object.fromEntries(Object.keys(EN_WORDS).filter((k) => k !== "months").map((k) => [k, `[${k}${placed[k] !== undefined ? ` ${placed[k]}` : ""}]`])) as Omit<ChatWords, "months">),
    months: ["m1", "m2", "m3", "m4", "m5", "m6", "m7", "m8", "m9", "m10", "m11", "m12"],
  };

  it("English is complete: every word is a sentence or a word, and the months are twelve; any locale reads English", () => {
    for (const [key, value] of Object.entries(EN_WORDS)) {
      if (key === "months") continue;
      expect(typeof value, key).toBe("string");
      expect((value as string).trim(), key).not.toBe("");
    }
    expect(EN_WORDS.months).toHaveLength(12);
    expect(chatWords()).toBe(EN_WORDS);
    expect(chatWords("es")).toBe(EN_WORDS);
    expect(chatWords("ja-JP")).toBe(EN_WORDS);
  });

  it("a sentence has its places filled, a place with no value is left as it is, and every place of a sentence is filled", () => {
    expect(fill("{n} left.", { n: "5 characters" })).toBe("5 characters left.");
    expect(fill("{over} of {max}, {over}", { over: 1, max: "2,000" })).toBe("1 of 2,000, 1");
    expect(fill("{n} {x}", { n: 2 })).toBe("2 {x}");
    expect(fill("no places", { n: 2 })).toBe("no places");
    for (const key of ["tooMany", "counterLeft", "counterOver", "awayMany", "minutesAgo"] as const) expect(fill(EN_WORDS[key], { n: 7, over: 7, max: 9 }), key).not.toMatch(/[{}]/);
  });

  it("wordsOf is English with only what was given put over it: not given, undefined, or not a string is English, a list of months only when it has twelve; the English object is never changed", () => {
    expect(wordsOf()).toEqual(EN_WORDS);
    expect(wordsOf({})).toEqual(EN_WORDS);
    const some = wordsOf({ send: "Enviar", you: "Tú", retry: undefined, them: 5 as unknown as string, months: ["a"] });
    expect(some.send).toBe("Enviar");
    expect(some.you).toBe("Tú");
    expect(some.retry).toBe("Retry");
    expect(some.them).toBe("Them");
    expect(some.months).toEqual(EN_WORDS.months);
    expect(wordsOf({ months: marked.months }).months).toEqual(marked.months);
    expect(wordsOf({ send: "X" })).not.toBe(EN_WORDS);
    expect(EN_WORDS.send).toBe("Send");
    expect(wordsOf(marked)).toEqual(marked);
  });

  it("the rules of the library say their words in the words given: refusals, the counter, the line under the box, the states, the button below, the times", () => {
    expect(canSend("", marked)).toEqual({ ok: false, reason: "[writeFirst]" });
    expect(canSend("x".repeat(2001), marked)).toEqual({ ok: false, reason: "[tooMany 1 [characterOne] 2,000]" });
    expect(canSend("x".repeat(2013), marked)).toEqual({ ok: false, reason: "[tooMany 13 [characterMany] 2,000]" });
    expect(counterWords("x".repeat(1999), marked)).toBe("[counterLeft 1 [characterOne]]");
    expect(counterWords("x".repeat(1900), marked)).toBe("[counterLeft 100 [characterMany]]");
    expect(counterWords("x".repeat(2000), marked)).toBe("[counterNone]");
    expect(counterWords("x".repeat(2002), marked)).toBe("[counterOver 2 [characterMany]]");
    const box = (extra: Partial<BoxState> = {}): BoxState => ({ ...startBox("Hi"), ...extra });
    expect(sayLine(box({ lost: true }), null, marked).words).toBe("[lost]");
    expect(sayLine(box({ retryLost: true }), null, marked).words).toBe("[retryLost]");
    expect(sayLine(box({ pending: true }), null, marked).words).toBe("[pendingLine]");
    expect(sayLine(box(), null, marked).words).toBe("[keysLine]");
    expect(sayLine(box({ draft: "" }), null, marked).words).toBe("[writeFirst]");
    expect(sayLine(box({ draft: "x".repeat(1900) }), null, marked).words).toBe("[counterLeft 100 [characterMany]]");
    expect(stateWords("sending", true, marked)).toBe("[stateSending]");
    expect(stateWords("failed", true, marked)).toBe("[stateNotSentTryAgain]");
    expect(stateWords("failed", false, marked)).toBe("[stateNotSent]");
    const failed = msg("a", "person", T("14:00:00.000"), { state: "failed" });
    const sending = msg("b", "person", T("14:01:00.000"), { state: "sending" });
    expect(lineWords([failed], failed, true, marked)).toBe("[stateNotSentTryAgain]");
    expect(lineWords([failed, sending], sending, true, marked)).toBe("[stateSending]");
    expect(trailingState([sending], true, marked)).toBe("[stateSending]");
    expect(awayWords(1, marked)).toBe("[awayOne]");
    expect(awayWords(3, marked)).toBe("[awayMany 3]");
    const now = "2026-11-15T14:10:00Z";
    expect(timeWords("2026-11-15T14:09:40Z", now, "UTC", marked)).toBe("[justNow]");
    expect(timeWords("2026-11-15T14:09:00Z", now, "UTC", marked)).toBe("[minuteAgo]");
    expect(timeWords("2026-11-15T14:05:00Z", now, "UTC", marked)).toBe("[minutesAgo 5]");
    expect(timeWords("2026-11-15T09:00:00Z", now, "UTC", marked)).toBe("[today] 09:00 UTC");
    expect(timeWords("2026-11-14T09:00:00Z", now, "UTC", marked)).toBe("[yesterday] 09:00 UTC");
    expect(timeWords("2026-11-12T09:00:00Z", now, "UTC", marked)).toBe("12 m11");
    expect(timeWords("2025-03-02T09:00:00Z", now, "UTC", marked)).toBe("2 m3 2025");
    expect(absoluteWords("2026-11-12T09:00:00Z", now, "UTC", marked)).toBe("12 m11 09:00 UTC");
    expect(absoluteWords("2026-11-15T09:00:00Z", now, "UTC", marked)).toBe("[today] 09:00 UTC");
  });

  it("control: the default words are the English ones, with and without the argument", () => {
    expect(canSend("")).toEqual(canSend("", EN_WORDS));
    expect(timeWords("2026-11-15T14:05:00Z", "2026-11-15T14:10:00Z")).toBe("5 minutes ago");
    expect(timeWords("2026-11-15T14:05:00Z", "2026-11-15T14:10:00Z", "UTC", EN_WORDS)).toBe("5 minutes ago");
    expect(awayWords(2)).toBe("2 new messages below");
  });

  it("the panel draws every label of its own in the words given, and no English is left in what it draws", () => {
    const messages = [
      msg("n", "notice", T("13:50:00.000"), { text: "NOTICE-TEXT" }),
      msg("o", "other", T("13:55:00.000"), { text: "OTHER-TEXT" }),
      msg("p", "person", T("14:00:00.000"), { text: "PERSON-TEXT", state: "failed" }),
      msg("q", "person", T("14:01:00.000"), { text: "SENDING-TEXT", state: "sending" }),
    ];
    const html = draw({ messages, words: marked, initialDraft: "x".repeat(1900) });
    const text = html.replace(/<[^>]*>/g, " ");
    for (const key of ["yourMessage", "send", "retry", "you", "them", "notice", "stateNotSentTryAgain", "stateSending"]) expect(text, key).toContain(`[${key}]`);
    expect(text).toContain("[counterLeft 100 [characterMany]]");
    expect(text).toContain("[today]"); // the times are in the given words too
    const empty = draw({ words: marked });
    expect(empty).toContain("[noMessages]");
    expect(empty).toContain("[writeFirst]");
    for (const english of ["Your message", "Send", "Retry", "You", "Them", "No messages yet", "Not sent", "Sending", "characters left", "Today", "Notice", "Write a message first", "Enter sends"]) {
      expect(text, english).not.toMatch(new RegExp(`\\b${english}\\b`));
      expect(empty.replace(/<[^>]*>/g, " "), english).not.toMatch(new RegExp(`\\b${english}\\b`));
    }
    // control: without words the same panel is English
    expect(draw({ messages }).replace(/<[^>]*>/g, " ")).toMatch(/\bYour message\b/);
  });

  it("a part of the words is enough: the rest stay English", () => {
    const html = draw({ messages: talk, words: { send: "Enviar" } });
    expect(html).toMatch(/>Enviar<\/button>/);
    expect(html).toContain("Your message");
  });
});
