"use client";

// A CHAT PANEL: a conversation with an assistant or with a business. The messages are a polite log (a screen reader reads each new one when it arrives), grouped under the name of
// whoever wrote them and the time of the first: the person's own on the right, the other side's on the left, and each group says who in WORDS, so the side and the colour are never
// the only signal. A system line is a notice, in the middle. Under the box a person writes in (its label ABOVE it, never a placeholder): Enter sends, Shift and Enter make a new
// line, and the line under the box says why Send is off whenever it is.
//
// WHY THIS FILE IS SMALL: every rule is a pure function in lib/chat.ts, with tests that break it on purpose: which key sends and which is only swallowed, the one send at a time, what
// happens to the box when a send fails (the words come back, in front of anything written since), when Retry may be pressed, what the line under the box says, when the log follows the
// newest message and when it counts what came in below, which lines are new. This part holds the React state, hands the browser's events to those functions, and draws what they decide.
// tests/chat.test.ts reads this file's source to hold that wiring (each handler calls its function, and nothing here decides by itself).
//
// THE APP OWNS THE CONVERSATION (lib/chat.ts has the small steps: withSending, markSent, markFailed, retry); this part only draws it and says what the person did. THE FAILURE
// CONTRACT OF onSend is written out at the top of lib/chat.ts; in short: not async means handed over; a promise that resolves means it went through or the app marked it failed (it
// then shows "Not sent" and a Retry of its own, which calls onSend again with the same words and the id of that message); a throw or a rejection means it did not leave, and the person's
// words are put back in the box (so the app must not also leave the message in the list as sending); a promise that never settles keeps Send off for ever, because the panel cannot know
// whether the words went. The keyboard is never left on a button that is about to go (Send, Retry) and never taken from a place the person chose: it moves at the moment of the press,
// and not again when a slow send is over.
//
// Text is only ever text: a message is drawn as a text child, so nothing in it is read as HTML or as markdown and a link is just the characters it is written with. The characters that
// turn the rest of a line round (U+202A to U+202E, U+2066 to U+2069) are left out of what is drawn, and every message and name is its own bidi isolate. The log follows the newest
// message, unless the person has scrolled up to read: then it stays where they are and a button says how many came in below. If the list is swapped for another conversation, or older
// history arrives after the panel is drawn, the log starts again at its newest end and nothing animates as if it had just been written; the words in the box are the person's and stay
// (give the panel a `key` for each conversation to start the box fresh too). The part keeps only its own small state and needs nothing from the app but its props; nothing here fetches anything.
//
// WORDS: every sentence this part says (the labels, the states, the counter, the times) is a plain string of ChatWords (lib/chat.ts), English unless the app gives its own in the `words` prop.
//
// TIME: every time is printed with the zone it is in. By default that is UTC ("Today 14:05 UTC", the same words on every machine); give an IANA name (timeZone="America/New_York") for
// another zone, or "viewer" for the zone of the person looking (read from the browser after the page has loaded; until then the words are in UTC and say UTC).

import { useEffect, useId, useMemo, useReducer, useRef, useState, type FormEvent, type KeyboardEvent } from "react";
import {
  VIEWER_ZONE,
  wordsOf,
  absoluteWords,
  awayWords,
  blockedReason,
  boxStep,
  counterWords,
  followed,
  groupMessages,
  handleKey,
  knownAfter,
  lineKeys,
  lineWords,
  mayRetry,
  newGuard,
  onArrived,
  onScrolled,
  retryFlow,
  safeText,
  sayLine,
  sendIsOff,
  shouldMoveFocus,
  shownState,
  shownWords,
  startBox,
  startFollow,
  submitFlow,
  remaining,
  timeWords,
  zoneFor,
  type ChatWords,
  type Message,
  type SendFn,
} from "../../lib/chat";
import { Icon } from "../icons";

export type ChatPanelProps = {
  /** What this conversation is, for a screen reader: "Chat with the assistant". */
  label: string;
  messages: readonly Message[];
  /** Called with the trimmed words, and, when a message that did not send is sent again, with the id of that message. May be async. The failure contract is at the top of lib/chat.ts. */
  onSend: SendFn;
  /** The typing line, in words ("The assistant is writing"). Shown while it is set. */
  busyLabel?: string;
  /** Why the person cannot write now ("This conversation is closed."). Printed under the box, and the box, Send and every Retry are off while it is set. */
  disabledReason?: string;
  /** The name of the other side, said at the head of each group of its messages. */
  otherName?: string;
  /** Words already in the box when the panel is first drawn (a draft kept from before). */
  initialDraft?: string;
  /** The moment the times are counted from (ISO). Without it the panel uses the clock of the machine it is on, after it has loaded. */
  now?: string;
  /** The zone the times are in: an IANA name ("America/New_York"), or "viewer" for the zone of the person looking. UTC when it is not given, or not a zone the platform knows. Every clock time names its zone. */
  timeZone?: string;
  /** Every word the panel says, by the names of ChatWords in lib/chat.ts: only the ones given are changed, the rest are English. Plain strings, so a server page can hand them over. */
  words?: Partial<ChatWords>;
};

// The moment "5 minutes ago" is counted from. Given, it is used as it is (a page that must look the same every time it is drawn). Not given, it is the person's own clock, read after the page has
// loaded and again every minute, so a server and a browser can never disagree about it: until then no time is shown.
function useNow(given: string | undefined): string | null {
  const [clock, setClock] = useState<string | null>(null);
  useEffect(() => {
    if (given !== undefined) return;
    const tick = () => setClock(new Date().toISOString());
    tick();
    const timer = setInterval(tick, 60_000);
    return () => clearInterval(timer);
  }, [given]);
  return given ?? clock;
}

// The zone the times are printed in. "viewer" is read from the browser after the page has loaded (the server cannot know it), so the first drawing, on the server and in the browser, is the same.
function useZone(given: string | undefined): string {
  const [viewer, setViewer] = useState<string | null>(null);
  useEffect(() => {
    if (given !== VIEWER_ZONE) return;
    try {
      setViewer(Intl.DateTimeFormat().resolvedOptions().timeZone);
    } catch {
      setViewer(null);
    }
  }, [given]);
  return zoneFor(given, viewer);
}

// A press on Send or Retry leaves the keyboard on a button that is about to be switched off or taken away. So at the moment of the press, and only then, it goes to where the conversation
// carries on, when it is on that button or nowhere (lib/chat.ts shouldMoveFocus decides). It is never moved later (a send can take seconds), and never from a place the person chose.
function keepKeyboard(from: Element | null, to: HTMLElement | null) {
  if (shouldMoveFocus(document.activeElement, document.body, from)) to?.focus({ preventScroll: true });
}

export function ChatPanel({ label, messages, onSend, busyLabel, disabledReason, otherName, initialDraft, now: nowGiven, timeZone, words: given }: ChatPanelProps) {
  const w = wordsOf(given);
  const base = useId();
  const inputId = `${base}-box`;
  const sayId = `${base}-say`;
  const now = useNow(nowGiven);
  const zone = useZone(timeZone);
  const other = shownWords(otherName) || w.them;

  // ---- what is drawn: the groups, and which lines are new (only those arrive with a move) ----
  const groups = useMemo(() => groupMessages(messages), [messages]);
  const keys = useMemo(() => lineKeys(messages), [messages]); // a key for every line, whatever ids the app gave (one id twice is still drawn)
  const starts = useMemo(() => groups.map((_, i) => groups.slice(0, i).reduce((n, g) => n + g.messages.length, 0)), [groups]); // where each group starts in the list: it gives each bubble an id of its own, so Retry can point at the words it is about
  // Which ids are not new is worked out while drawing (lib/chat.ts knownAfter), so a line that arrives is drawn as new from its first frame, and history that comes in later is not.
  const [track, setTrack] = useState(() => ({ list: messages, known: new Set(messages.map((m) => m.id)) as ReadonlySet<string> }));
  let known = track.known;
  if (track.list !== messages) {
    known = knownAfter(track.list, messages, track.known);
    setTrack({ list: messages, known });
  }
  const typingWords = shownWords(busyLabel);
  const typing = typingWords !== "";

  // ---- the box ----
  const [state, dispatchBox] = useReducer(boxStep, undefined, () => startBox(initialDraft ?? ""));
  const [guard] = useState(newGuard); // one send at a time, held outside the render so a second press in the very same moment sees the first
  const field = useRef<HTMLTextAreaElement>(null);
  const sendButton = useRef<HTMLButtonElement>(null);
  const log = useRef<HTMLDivElement>(null); // the log, and where the person is in it (kept from the scroll events: the end is measured before new lines are drawn)
  const follow = useRef(startFollow());
  const seen = useRef<readonly Message[]>(messages);
  const [away, setAway] = useState(0); // how many came in below while they were reading further up
  const [spoken, setSpoken] = useState("");

  const reason = blockedReason(disabledReason);
  const blocked = reason !== null;
  const tooLong = remaining(state.draft) < 0;
  const counter = counterWords(state.draft, w);
  const say = sayLine(state, reason, w);

  // The counter is spoken once the person pauses (not at every key), and only after they have written something themselves.
  useEffect(() => {
    if (!state.edited) return;
    const timer = setTimeout(() => setSpoken(counter ?? ""), 1000);
    return () => clearTimeout(timer);
  }, [counter, state.edited]);

  function submit() {
    void submitFlow({ guard, reason, draft: state.draft, onSend, keepKeyboard: () => keepKeyboard(sendButton.current, field.current), box: dispatchBox });
  }

  function onKeyDown(event: KeyboardEvent<HTMLTextAreaElement>) {
    handleKey({ key: event.key, shiftKey: event.shiftKey, isComposing: event.nativeEvent.isComposing, repeat: event.repeat, keyCode: event.keyCode }, { submit, preventDefault: () => event.preventDefault() });
  }

  function again(message: Message, button: Element) {
    // the Retry button goes as soon as the message is sending again: keep the keyboard where the conversation is
    void retryFlow({ guard, reason, message, onSend, keepKeyboard: () => keepKeyboard(button, log.current), box: dispatchBox });
  }

  // ---- following the newest message ----
  function onScroll() {
    const el = log.current;
    if (!el) return;
    follow.current = onScrolled(follow.current, el);
    setAway(follow.current.away);
  }

  useEffect(() => {
    const el = log.current;
    const step = onArrived(follow.current, seen.current, messages);
    seen.current = messages;
    if (!el) return;
    follow.current = step.follow;
    if (step.toNewest) {
      el.scrollTop = el.scrollHeight;
      follow.current = followed(el.scrollTop);
    }
    setAway(follow.current.away);
  }, [messages, typing, now]); // `now` too: when the times appear (or change by the minute) a line can wrap and add height, and a person at the end should still be at the end

  function jump() {
    const el = log.current;
    if (!el) return;
    el.scrollTop = el.scrollHeight;
    follow.current = followed(el.scrollTop);
    setAway(0);
    el.focus({ preventScroll: true });
  }

  const stamp = (iso: string) => {
    if (now === null) return null;
    const words = timeWords(iso, now, zone, w);
    return words === "" ? null : { words, absolute: absoluteWords(iso, now, zone, w) };
  };

  return (
    <div className="chat">
      <div className="chat-stage">
        <div ref={log} className="chat-log" role="log" aria-live="polite" aria-label={label} tabIndex={0} data-empty={messages.length === 0 ? "true" : undefined} onScroll={onScroll}>
          {messages.length === 0 && <p className="chat-empty">{w.noMessages}</p>}
          {groups.length > 0 && (
            <ol className="chat-groups">
              {groups.map((group, g) => {
                const when = stamp(group.at);
                const start = starts[g] as number;
                return (
                  <li key={keys[start]} className="chat-group" data-from={group.from}>
                    {(group.from !== "notice" || when !== null) && (
                      <p className="chat-head">
                        {group.from !== "notice" && (
                          <strong className="chat-who" dir="auto">
                            {group.from === "person" ? w.you : other}
                          </strong>
                        )}
                        {when !== null && (
                          <time className="chat-time" dateTime={group.at}>
                            <span aria-hidden="true">{when.words}</span>
                            <span className="sr-only">{when.absolute}</span>
                          </time>
                        )}
                      </p>
                    )}
                    {group.messages.map((message, i) => {
                      const at = start + i;
                      const bubble = `${base}-m${at}`;
                      const words = lineWords(messages, message, !blocked, w);
                      const shown = shownState(message);
                      return (
                        <div key={keys[at]} className="chat-line" data-state={shown} data-new={known.has(message.id) ? undefined : "true"}>
                          {message.from === "notice" ? (
                            <p id={bubble} className="chat-notice">
                              <Icon name="info" size={16} />
                              <span className="sr-only">{w.notice}</span>
                              <span dir="auto">{safeText(message.text)}</span>
                            </p>
                          ) : (
                            <p id={bubble} className="chat-bubble" dir="auto">
                              {safeText(message.text)}
                            </p>
                          )}
                          {words !== null && (
                            <p className="chat-state" data-state={shown}>
                              {shown === "failed" && <Icon name="alert" size={16} />}
                              <span>{words}</span>
                              {shown === "failed" && (
                                <button type="button" onClick={(event) => again(message, event.currentTarget)} disabled={!mayRetry(state.pending, reason)} aria-describedby={bubble}>
                                  {w.retry}
                                </button>
                              )}
                            </p>
                          )}
                        </div>
                      );
                    })}
                  </li>
                );
              })}
            </ol>
          )}
          {typing && (
            <p className="chat-typing" dir="auto">
              <span className="spinner" aria-hidden="true" />
              <span>{typingWords}</span>
            </p>
          )}
        </div>
        {away > 0 && (
          <button type="button" className="chat-jump" onClick={jump}>
            <Icon name="down" size={16} />
            {awayWords(away, w)}
          </button>
        )}
      </div>

      <form
        className="chat-composer"
        onSubmit={(event: FormEvent) => {
          event.preventDefault();
          submit();
        }}
      >
        <label htmlFor={inputId}>{w.yourMessage}</label>
        <textarea
          id={inputId}
          ref={field}
          className="chat-input"
          rows={2}
          value={state.draft}
          disabled={blocked}
          enterKeyHint="send"
          autoComplete="off"
          aria-invalid={tooLong ? true : undefined}
          aria-describedby={sayId}
          onChange={(event) => dispatchBox({ type: "typed", text: event.target.value })}
          onKeyDown={onKeyDown}
        />
        <div className="chat-foot">
          <p id={sayId} className="hint chat-say" data-kind={say.kind} dir="auto">
            {say.words}
          </p>
          <button ref={sendButton} type="submit" disabled={sendIsOff(state, reason)} aria-busy={state.pending ? true : undefined}>
            {state.pending ? (
              <>
                <span className="spinner" aria-hidden="true" />
                {w.sending}
              </>
            ) : (
              w.send
            )}
          </button>
        </div>
        <p className="sr-only" role="status">
          {spoken}
        </p>
      </form>
    </div>
  );
}
