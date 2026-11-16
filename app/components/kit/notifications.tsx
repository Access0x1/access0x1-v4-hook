"use client";

// THE BELL: a button with the number of new notes on it, and under it, on the browser's own popover (the platform closes it on Escape and on a press outside), the five
// notes that matter most: the new ones first, then the read ones, each group newest first. So a note the number on the bell counts is a note the list shows, up to five; past five
// the list says how many more there are and how many of those are new. Each note says what happened (a title, a detail, how long ago in words), whether it is new (a mark with a
// shape and the word New, never colour alone), what kind it is (a mark and a word for each of the four tones), where it leads when it leads anywhere, and has a Mark read button
// on the new ones. Mark all read is there while anything is new; See all when there is a page for it. An empty list says so in words.
//
// The keys: the first thing to press in the list has the focus when it opens, the arrow keys (and Home and End) move between the links and buttons, and Escape closes it and
// puts the focus back on the bell. Whatever has the focus and then goes (a note read, a newer note that pushes it out of the five, the app taking a note away) hands the focus to
// the control that took its place, so it is never dropped on the page behind the open list. The list is the app's: it gives the notes and is told when one is read, when one is
// followed and when all are read (lib/notify.ts has markRead and markAllRead for its state). A note whose id appears twice is one note. What a note says is made plain before it is
// drawn (nothing that reverses text, nothing that draws nothing, no title longer than a few lines). The logic is lib/notify.ts.
//
// It is drawn with no landmark of its own: it sits in a page's header, and a header or a footer inside it would be a second banner and a second footer for a screen reader.

import Link from "next/link";
import { useEffect, useId, useMemo, useRef, useState, type FocusEvent, type KeyboardEvent, type MouseEvent } from "react";
import { badgeText, bellLabel, endWords, focusAfterChange, followEffect, isNew, isoOf, noteWords, NOTE_TONES, placement, safeHref, stepFocus, strayPress, toneOf, visible, whenWords, type FocusMemory, type Note, type Press } from "../../lib/notify";
import { Icon } from "../icons";

/** Everything in the panel that is pressed, in the order it is on the page: the arrow keys move between these. */
const PRESSED = "[data-nav]";

/** The key of a pressed thing (set by the part that draws it), or null for anything else. */
const keyOf = (element: Element | null): string | null => (element instanceof HTMLElement ? (element.dataset.key ?? null) : null);

type Props = {
  notes: readonly Note[];
  onMarkRead: (id: string) => void;
  onMarkAllRead: () => void;
  /** Told when a note's link is followed and the note was new. Without it the bell calls onMarkRead (a note that was followed has been read). */
  onFollow?: (id: string) => void;
  /** Where See all goes. Without it there is no See all, only the words that say how many are not shown. */
  seeAllHref?: string;
  /** The name of the list, and its heading. */
  label?: string;
  /** What time it is, as an ISO moment, for the words about how long ago. Left out, the bell reads the clock itself once the page is in the browser; given, the words are the same on the server and in a test. */
  now?: string;
};

export function NotificationBell({ notes, onMarkRead, onMarkAllRead, onFollow, seeAllHref, label = "Notifications", now }: Props) {
  const id = useId();
  const heading = `${id}-title`;
  const trigger = useRef<HTMLButtonElement>(null);
  const panel = useRef<HTMLDivElement>(null);
  /** What had the focus last, inside the list: so that when it goes, the focus can go to what took its place (see the effect). Null when the list itself, or nothing in it, had it. */
  const memory = useRef<FocusMemory | null>(null);
  /** The last press inside the list that was let through, so the second half of a double click can be told from a press of its own. */
  const lastPress = useRef<Press | null>(null);
  const [open, setOpen] = useState(false);
  const [clock, setClock] = useState<string | null>(null);

  const { shown, more, moreUnread, unread } = useMemo(() => visible(notes), [notes]);
  const badge = badgeText(unread);
  const toAll = safeHref(seeAllHref);
  const end = endWords(more, toAll !== undefined, moreUnread);
  const time = now ?? clock;

  /** What has the focus now, as the list remembers it: its key and its place among the things to press. Null for the list itself and for anything that is not pressed. */
  function remember(element: Element | null): FocusMemory | null {
    const key = keyOf(element);
    const at = element ? Array.from(panel.current?.querySelectorAll(PRESSED) ?? []).indexOf(element) : -1;
    return key === null || at < 0 ? null : { key, index: at };
  }

  /** The panel by the bell: where it goes is lib/notify.ts's placement; this measures the bell, the panel and the window, sets what it says, and shows it (it is hidden from the moment it opens until it is placed). */
  function place() {
    const pop = panel.current;
    const from = trigger.current;
    if (!pop || !from) return;
    // measured at the height the stylesheet gives it; the notes are scrolled back to where they were (a list that grows to be measured forgets where it was scrolled to)
    const list = pop.querySelector<HTMLElement>(".notify-list");
    const scrolled = list?.scrollTop ?? 0;
    pop.style.maxHeight = "";
    const at = placement(from.getBoundingClientRect(), { width: pop.offsetWidth, height: pop.offsetHeight }, { width: document.documentElement.clientWidth, height: window.innerHeight });
    if (at.maxHeight !== null) pop.style.maxHeight = `${at.maxHeight}px`;
    if (list) list.scrollTop = scrolled;
    pop.style.left = `${at.left}px`;
    pop.style.top = `${at.top}px`;
    pop.style.visibility = "";
  }

  function hide() {
    try {
      panel.current?.hidePopover();
    } catch {
      // it was closed already
    }
  }

  function toggled(isOpen: boolean) {
    setOpen(isOpen);
    memory.current = null;
    lastPress.current = null;
    if (!isOpen) return;
    if (now === undefined) setClock(new Date().toISOString());
    place();
    (panel.current?.querySelector<HTMLElement>('[data-nav="note"]') ?? panel.current)?.focus();
  }

  // The visitor's own moment, read once the page is in the browser: the server does not know it, and a clock read while rendering would not match the page it sent.
  useEffect(() => {
    if (now === undefined) setClock(new Date().toISOString());
  }, [now]);

  // While it is open, it stays under the bell when the window changes shape or the page moves under it.
  useEffect(() => {
    if (!open) return;
    const again = (event: Event) => {
      if (event.target instanceof Node && panel.current?.contains(event.target)) return;
      place();
    };
    window.addEventListener("resize", again);
    window.addEventListener("scroll", again, true);
    return () => {
      window.removeEventListener("resize", again);
      window.removeEventListener("scroll", again, true);
    };
  }, [open]);

  // After every change while it is open: the list may be shorter now (so it is placed again), and what had the focus may have gone with it (a note read, a newer note pushing
  // it out, the app taking it away: the focus then falls on the page behind), in which case it goes to the same control if it is still there and otherwise to what took its place.
  useEffect(() => {
    const pop = panel.current;
    if (!open || !pop) return;
    place();
    const before = memory.current;
    const active = document.activeElement;
    if (before === null || (active !== null && active !== document.body)) return;
    const pressed = Array.from(pop.querySelectorAll<HTMLElement>(PRESSED));
    const to = focusAfterChange(before, pressed.map((element) => element.dataset.key ?? ""));
    (to < 0 ? pop : pressed[to])?.focus();
  });

  function onKeyDown(event: KeyboardEvent<HTMLDivElement>) {
    if (event.key === "Escape") {
      // the platform closes the popover on Escape; the focus goes to the bell first, because a press on a button does not put the focus there in every browser
      trigger.current?.focus();
      return;
    }
    const pressed = Array.from(panel.current?.querySelectorAll<HTMLElement>(PRESSED) ?? []);
    const to = stepFocus(pressed.findIndex((element) => element === document.activeElement), event.key, pressed.length);
    if (to === null) return;
    event.preventDefault();
    pressed[to]?.focus();
  }

  // The focus leaving for somewhere else on the page (a Tab past the last button) closes it, as it would a menu; a press on the bell itself is the bell's to answer. A control that
  // is taken away from under the focus sends no blur with a place to go to, so it does not close it.
  function onBlur(event: FocusEvent<HTMLDivElement>) {
    const to = event.relatedTarget;
    if (to instanceof Node && !event.currentTarget.contains(to) && to !== trigger.current) hide();
  }

  // Pressing Mark read (or Mark all read) takes the button away and something else slides under the finger: the second click of a double click would follow that link or read
  // that note. It is stopped here, before anything in the list sees it (lib/notify.ts strayPress says which presses).
  function onPress(event: MouseEvent<HTMLDivElement>) {
    const press: Press = { at: event.timeStamp, x: event.clientX, y: event.clientY, detail: event.detail };
    if (strayPress(lastPress.current, press)) {
      event.preventDefault();
      event.stopPropagation();
      return;
    }
    lastPress.current = press;
  }

  function read(event: MouseEvent<HTMLButtonElement>, noteId: string) {
    // a press on a button does not give it the focus in every browser, so what is read is remembered from the button itself
    memory.current = remember(event.currentTarget);
    onMarkRead(noteId);
  }

  // A link that is followed reads the note, and closes the list (the bell stays on the page when the page changes) unless it is opened somewhere else with a modifier key.
  function followed(event: MouseEvent<HTMLAnchorElement>, note: Pick<Note, "id" | "read">) {
    const what = followEffect(!isNew(note), event, onFollow !== undefined);
    if (what.call === "onFollow") onFollow?.(note.id);
    else if (what.call === "onMarkRead") onMarkRead(note.id);
    if (what.close) hide();
  }

  return (
    <div className="notify">
      <button ref={trigger} type="button" className="notify-bell" popoverTarget={id} aria-haspopup="dialog" aria-expanded={open} aria-controls={id} aria-label={bellLabel(unread)}>
        <Icon name="bell" size={20} />
        {badge && (
          <span className="notify-badge" aria-hidden="true">
            {badge}
          </span>
        )}
      </button>
      <span className="sr-only" role="status">
        {bellLabel(unread)}
      </span>
      <div
        ref={panel}
        id={id}
        className="notify-panel"
        popover="auto"
        role="dialog"
        aria-labelledby={heading}
        tabIndex={-1}
        onKeyDown={onKeyDown}
        onBlur={onBlur}
        onClickCapture={onPress}
        onFocus={(event) => {
          memory.current = remember(event.target);
        }}
        onBeforeToggle={(event) => {
          // closed it is not drawn; open, it is drawn where the platform puts a popover until it has been placed, so it is kept out of sight for that moment
          if (event.newState === "open" && panel.current) panel.current.style.visibility = "hidden";
        }}
        onToggle={(event) => toggled(event.newState === "open")}
      >
        <div className="notify-head">
          <h2 id={heading}>{label}</h2>
          <div className="notify-head-actions">
            {unread > 0 && (
              <button
                type="button"
                className="ghost"
                data-nav="bar"
                data-key="bar:all"
                onClick={(event) => {
                  memory.current = remember(event.currentTarget);
                  onMarkAllRead();
                }}
              >
                Mark all read
              </button>
            )}
            <button
              type="button"
              className="ghost"
              data-nav="bar"
              data-key="bar:close"
              aria-label="Close"
              onClick={() => {
                hide();
                trigger.current?.focus();
              }}
            >
              <Icon name="close" size={18} />
            </button>
          </div>
        </div>
        {shown.length === 0 ? (
          <div className="notify-empty">
            <Icon name="check" size={20} />
            <strong>Nothing new</strong>
            <span>New notifications show up here.</span>
          </div>
        ) : (
          <ul className="notify-list" role="list">
            {shown.map((note) => (
              <NoteItem key={String(note.id)} note={note} time={time} onRead={(event) => read(event, note.id)} onFollow={(event) => followed(event, note)} />
            ))}
          </ul>
        )}
        {end && (
          <div className="notify-foot">
            {toAll ? (
              <Link className="btn ghost" href={toAll} data-nav="bar" data-key="bar:all-notes" onClick={(event) => followed(event, { id: "", read: true })}>
                {end}
              </Link>
            ) : (
              <p className="hint">{end}</p>
            )}
          </div>
        )}
      </div>
    </div>
  );
}

/** One note: what kind it is (a mark and a word), what happened, when, whether it is new (a shape and a word), where it leads, and the button that reads it. */
function NoteItem({ note, time, onRead, onFollow }: { note: Note; time: string | null; onRead: (event: MouseEvent<HTMLButtonElement>) => void; onFollow: (event: MouseEvent<HTMLAnchorElement>) => void }) {
  const tone = toneOf(note);
  const { mark, word } = NOTE_TONES[tone];
  const to = safeHref(note.href);
  const { title, fullTitle, detail, readLabel } = noteWords(note);
  // before the page knows what time it is, the whole moment; after, how long ago
  const when = whenWords(note.at, time);
  const key = String(note.id);
  const fresh = isNew(note);
  const body = (
    <>
      <span className="notify-mark" data-tone={tone} aria-hidden="true">
        <Icon name={mark} size={16} />
      </span>
      <span className="notify-text">
        <strong className="notify-title" dir="auto" title={fullTitle ?? undefined}>
          {title}
        </strong>
        {detail && (
          <span className="notify-detail" dir="auto">
            {detail}
          </span>
        )}
        <span className="notify-meta">
          {fresh && (
            <span className="notify-new">
              <span className="notify-dot" aria-hidden="true" />
              New
            </span>
          )}
          <span>{word}</span>
          {when && (
            <time dateTime={isoOf(note.at)} title={whenWords(note.at, null)}>
              {when}
            </time>
          )}
        </span>
      </span>
    </>
  );
  return (
    <li className="notify-item" data-read={fresh ? "false" : "true"}>
      {to ? (
        <Link className="notify-body" href={to} data-nav="note" data-key={`${key}:link`} onClick={onFollow}>
          {body}
        </Link>
      ) : (
        <div className="notify-body">{body}</div>
      )}
      {fresh && (
        <button type="button" className="ghost notify-read" data-nav="note" data-key={`${key}:read`} aria-label={readLabel} onClick={onRead}>
          Mark read
        </button>
      )}
    </li>
  );
}
