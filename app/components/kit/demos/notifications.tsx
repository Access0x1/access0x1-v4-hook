"use client";

// THE DEMO OF THE BELL: the bell in the states that are easiest to get wrong. Six notes of the four tones that can be read one by one, followed or read all at once, none at all, a
// hundred and twenty (the badge says 99+ and the list still shows five), a title far too long for the box, older notes that are new while the newest five are read (the list shows
// the new ones first, so the bell never counts a note the list hides), one note sent twice, and text written to cause trouble (a word turned backwards, a title with nothing in it,
// a word of four thousand letters, a name written right to left, text that looks like a page). They work: Mark read, following a link and Mark all read change what the bell says.
// Every note here is made up, and so is the clock: the times are counted from one fixed sample moment, so the page reads the same whenever it is opened and the same on the
// server and in the browser. The addresses the notes lead to are pages of this kit, taken from lib/areas.ts and never typed here, so a page that moves cannot leave a dead link. There is no See all: nothing in the kit lists notifications yet, so the list says how many are not shown instead of leading to a page that is not there.

import { useState } from "react";
import { AREAS, pagesOf } from "../../../lib/areas";
import { bellLabel, markAllRead, markRead, visible, type Note, type NoteTone } from "../../../lib/notify";
import { NotificationBell } from "../notifications";

const Cell = ({ title, children }: { title: string; children: React.ReactNode }) => (
  <div className="demo-cell">
    <h3>{title}</h3>
    {children}
  </div>
);

/** The made-up moment every time on this page is counted from. */
export const SAMPLE_NOW = "2026-11-15T12:00:00.000Z";
const MINUTE = 60_000;
const HOUR = 60 * MINUTE;
const DAY = 24 * HOUR;
const ago = (ms: number): string => new Date(Date.parse(SAMPLE_NOW) - ms).toISOString();

/** The merchant area and the address of one tab of one of its hubs (or the hub's own address when the tab is not there: the hub opens its first tab). */
const MERCHANT = AREAS.find((area) => area.id === "merchant");
const tabOf = (hub: string, tab: string): string => {
  const page = MERCHANT ? pagesOf(MERCHANT).find((one) => one.label === hub) : undefined;
  return page?.tabs?.find((one) => one.label === tab)?.href ?? page?.href ?? MERCHANT?.home ?? "/";
};
export const SAMPLE_LINKS = {
  orders: tabOf("Desk", "Orders"),
  sales: tabOf("Money", "Sales"),
  payouts: tabOf("Money", "Payouts"),
  connections: tabOf("Settings", "Connections"),
} as const;

/** Six notes, the four tones among them, four of them new, one for each way of saying how long ago (just now, minutes, hours, Yesterday, a date). */
export const SAMPLE_SIX: readonly Note[] = [
  { id: "s1", tone: "ok", read: false, at: ago(30_000), title: "Sample payment received", detail: "A sample customer paid $24.00.", href: SAMPLE_LINKS.sales },
  { id: "s2", tone: "info", read: false, at: ago(18 * MINUTE), title: "Sample order placed", detail: "Two items, to be collected.", href: SAMPLE_LINKS.orders },
  { id: "s3", tone: "warn", read: false, at: ago(3 * HOUR + 10 * MINUTE), title: "Sample price is late", detail: "It is shown with its age until a fresh one arrives.", href: SAMPLE_LINKS.connections },
  { id: "s4", tone: "bad", read: false, at: ago(26 * HOUR), title: "Sample payment did not go through", detail: "Nothing was charged." },
  { id: "s5", tone: "ok", read: true, at: ago(3 * DAY), title: "Sample payout sent", detail: "To the payout address on file.", href: SAMPLE_LINKS.payouts },
  { id: "s6", tone: "info", read: true, at: ago(9 * DAY), title: "Sample opening hours changed" },
];

const TONES: readonly NoteTone[] = ["info", "ok", "warn", "bad"];

/** A hundred and twenty notes, every one new, a little older each than the one before. */
export const SAMPLE_MANY: readonly Note[] = Array.from({ length: 120 }, (_, i) => ({
  id: `m${String(i + 1).padStart(3, "0")}`,
  tone: TONES[i % TONES.length],
  read: false,
  at: ago((i + 1) * 7 * MINUTE),
  title: `Sample note ${i + 1}`,
  detail: "One of 120 made-up notes.",
}));

/** A title far too long for the box, with a word in it that has no place to break, and a short note under it. */
export const SAMPLE_LONG: readonly Note[] = [
  {
    id: "l1",
    tone: "warn",
    read: false,
    at: ago(5 * MINUTE),
    title: "Supercalifragilisticexpialidocious-Supercalifragilisticexpialidocious: a sample title far too long for the box, so it wraps and is cut short with an ellipsis",
    detail: "The detail is long as well, for the same reason: it wraps, and the Mark read button stays where it is.",
    href: SAMPLE_LINKS.orders,
  },
  { id: "l2", tone: "info", read: true, at: ago(2 * DAY), title: "Sample short note" },
];

/** The five newest notes are read, and two older ones are new: the bell says 2, so the list shows those two first and says that two read ones are not shown. */
export const SAMPLE_OLDER: readonly Note[] = [
  ...Array.from({ length: 5 }, (_, i): Note => ({ id: `r${i + 1}`, tone: "ok", read: true, at: ago((i + 1) * 4 * MINUTE), title: `Sample read note ${i + 1}` })),
  { id: "u1", tone: "warn", read: false, at: ago(60 * MINUTE), title: "Sample older note, not read yet", href: SAMPLE_LINKS.connections },
  { id: "u2", tone: "bad", read: false, at: ago(90 * MINUTE), title: "Sample second older note, not read yet" },
];

/** One note sent twice with the same id (and a third, apart): it is one note on the bell, and reading it reads it. */
export const SAMPLE_TWICE: readonly Note[] = [
  { id: "d1", tone: "info", read: false, at: ago(8 * MINUTE), title: "Sample note that arrived twice", href: SAMPLE_LINKS.orders },
  { id: "d1", tone: "info", read: false, at: ago(8 * MINUTE + 5_000), title: "Sample note that arrived twice (the first copy)" },
  { id: "d2", tone: "ok", read: false, at: ago(40 * MINUTE), title: "Sample note, only once" },
];

/** Text written to cause trouble, all of it inert: a word turned backwards, a title with nothing in it, a word of four thousand letters, a name written right to left, and text that looks like a page. */
export const SAMPLE_ODD: readonly Note[] = [
  { id: "o1", tone: "warn", read: false, at: ago(1 * MINUTE), title: "\u202eSample note with a word turned backwards\u202c", detail: "Nothing in a note can turn the words round." },
  { id: "o2", tone: "info", read: false, at: ago(2 * MINUTE), title: "  \u200b\u200b  ", detail: "A note with no title is still a note." },
  { id: "o3", tone: "bad", read: false, at: ago(3 * MINUTE), title: `Sample ${"W".repeat(4000)}`, detail: "A word of four thousand letters is cut short." },
  { id: "o4", tone: "ok", read: false, at: ago(4 * MINUTE), title: "\u0639\u064a\u0646\u0629: \u062a\u0645 \u0627\u0633\u062a\u0644\u0627\u0645 \u0627\u0644\u062f\u0641\u0639", detail: "A sample name written right to left." },
  { id: "o5", tone: "info", read: false, at: ago(5 * MINUTE), title: "<b>Sample</b> <u>looks like a page</u> &amp; {not code}", detail: "Text that looks like a page is only text." },
];

const NONE: readonly Note[] = [];
const nothing = () => {};

/** A bell with its own list: Mark read, following a link and Mark all read change it, and Start over puts it back as it was. What a screen reader hears for the bell is said in words under it, and so is how many the list does not show. */
function Bell({ initial }: { initial: readonly Note[] }) {
  const [notes, setNotes] = useState<readonly Note[]>(initial);
  const { shown, unread } = visible(notes);
  return (
    <>
      <NotificationBell
        notes={notes}
        now={SAMPLE_NOW}
        label="Sample notifications"
        onMarkRead={(id) => setNotes((list) => markRead(list, id))}
        onMarkAllRead={() => setNotes((list) => markAllRead(list))}
      />
      <p className="hint">
        A screen reader hears: {bellLabel(unread)}. The list holds {shown.length}.
      </p>
      <div className="demo-actions">
        <button type="button" className="ghost" disabled={notes === initial} onClick={() => setNotes(initial)}>
          Start over
        </button>
      </div>
    </>
  );
}

export function NotificationsDemo() {
  return (
    <>
      <section className="panel" aria-labelledby="nt-live">
        <h2 id="nt-live">A bell with the number of new notes on it</h2>
        <p className="muted">
          Press the bell. The new notes are first in the list and the ones not read yet have a New mark. Mark read, following a link and Mark all read change the number on the bell. The arrow keys move between the
          links and the buttons. Escape closes the list and puts you back on the bell, and a press anywhere outside closes it too. Every note here is made up, and the times are counted from a made-up moment.
        </p>
        <Cell title="Six notes, four of them new">
          <Bell initial={SAMPLE_SIX} />
        </Cell>
      </section>
      <section className="panel" aria-labelledby="nt-more">
        <h2 id="nt-more">Three states that are easy to get wrong</h2>
        <p className="muted">
          With nothing new it says so in words. With a hundred and twenty the bell shows 99+ and a screen reader is told the real number, and the list still holds five, with how many more there are and how many of
          those are new. A title that is far too long wraps inside the list, is cut short, and never pushes the buttons out of it.
        </p>
        <div className="demo-grid">
          <Cell title="No notes">
            <NotificationBell notes={NONE} now={SAMPLE_NOW} label="Sample notifications" onMarkRead={nothing} onMarkAllRead={nothing} />
            <p className="hint">A screen reader hears: {bellLabel(0)}.</p>
          </Cell>
          <Cell title="120 new notes">
            <Bell initial={SAMPLE_MANY} />
          </Cell>
          <Cell title="A very long title">
            <Bell initial={SAMPLE_LONG} />
          </Cell>
        </div>
      </section>
      <section className="panel" aria-labelledby="nt-odd">
        <h2 id="nt-odd">Three states the app can get wrong</h2>
        <p className="muted">
          The bell counts what is new and shows what is new first, so it never says two when the list shows none of them. A note sent twice is one note. Text written to cause trouble is drawn as plain text: nothing
          in it turns the words round, hides them, or runs.
        </p>
        <div className="demo-grid">
          <Cell title="New notes older than the newest five">
            <Bell initial={SAMPLE_OLDER} />
          </Cell>
          <Cell title="One note sent twice">
            <Bell initial={SAMPLE_TWICE} />
          </Cell>
          <Cell title="Text written to cause trouble">
            <Bell initial={SAMPLE_ODD} />
          </Cell>
        </div>
      </section>
    </>
  );
}
