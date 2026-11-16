// A CONVERSATION, AS PURE FUNCTIONS: whether a message may be sent and how much room is left, which messages sit together under one name, how long ago a message was written
// (in words, in a named time zone), what happens to a message while it is sent (sending, then sent or not sent, then sending again), which key sends, what the box and the line
// under it say, whether Retry may be pressed, and when the log should follow the newest message. The part that shows all of it (components/kit/chat.tsx) only draws what these
// decide and hands the browser's events to them: every rule that used to live in an event handler is here, so a test can break it.
//
// There is no clock in here: the moment a message is counted from is always passed in, and the words are in a time zone that is always named: UTC unless the caller gives an IANA
// zone name ("America/New_York"), so the same input gives the same words on every machine in every zone, and every clock time says which zone it is in ("Today 14:05 UTC").
// Nothing here builds markup either: text is only ever text, so nothing in a message is read as HTML or as markdown, and a link is shown as the characters it is made of.
// (A limit checked here is the panel's courtesy to the person, never a security check: the app's server must check the length again, and it can use countCharacters below so
// that it counts the same way.)
//
// THE FAILURE CONTRACT OF onSend (the panel's one callback; see runSend below). The app owns the conversation, so the app says what became of a message:
//   - onSend returns nothing (it is not async): the panel takes the message as handed over and shows no "Sending".
//   - onSend returns a promise that RESOLVES: the message went through, or the app has put it in the list as failed (markFailed), where it shows "Not sent" and a Retry.
//   - onSend THROWS, or returns a promise that REJECTS: the message did not leave. The panel puts the person's words back in the box (in front of anything written since) and says
//     so. So the app must NOT also have added the message to the list with withSending and left it there: add it, then mark it failed and RESOLVE, or add nothing and reject.
//   - onSend returns a promise that NEVER settles: the panel waits for ever and Send stays off. It cannot know whether the words went, and giving up could send them twice, so it
//     never gives up on its own; an app that can lose an answer must end its own promise (a timeout of its own that rejects or marks the message failed).
//   - A second press while a send is running sends nothing: there is one send at a time.
//   - Retry is the same call with the id of the message as a second argument; when writing is switched off (the reason is set) Retry is off too. When a Retry throws or rejects, the
//     message stays in the list as it was, and the line under the box says that it did not send again (so an app that moved the message back to "sending" before the call must mark
//     it failed again when the call fails).
// Only the person's own messages have a state; a state on a message from the other side or a notice is ignored. An id names one message: withSending refuses an id that is already in
// the list, and markSent, markFailed and retry change the message that has the id. A list that does hold one id twice is still drawn, every line under a key of its own (lineKeys).


// ---- the words: every sentence of the panel, as props, with English as the default ------------------------------------------------------------------------

/**
 * Every word the panel says, so an app can give its own (another language, its own voice). Plain strings and one list, so an object of these can be handed from a server page to the panel.
 * A sentence with a number or a count has a place for it in braces ({n}, {over}, {max}). English is the default; no source app of the owner's has this panel in another language yet, so
 * there is no other language here, and chatWords reads English for every locale (add one by giving the panel a `words` prop, or a language here when an app has one).
 */
export type ChatWords = {
  yourMessage: string;
  send: string;
  sending: string;
  retry: string;
  you: string;
  them: string;
  noMessages: string;
  notice: string;
  writeFirst: string;
  tooMany: string;
  characterOne: string;
  characterMany: string;
  counterLeft: string;
  counterNone: string;
  counterOver: string;
  lost: string;
  retryLost: string;
  pendingLine: string;
  keysLine: string;
  stateSending: string;
  stateNotSent: string;
  stateNotSentTryAgain: string;
  awayOne: string;
  awayMany: string;
  justNow: string;
  minuteAgo: string;
  minutesAgo: string;
  today: string;
  yesterday: string;
  months: readonly string[];
};

export const EN_WORDS: ChatWords = {
  yourMessage: "Your message",
  send: "Send",
  sending: "Sending",
  retry: "Retry",
  you: "You",
  them: "Them",
  noMessages: "No messages yet. Write the first one below.",
  notice: "Notice: ",
  writeFirst: "Write a message first.",
  tooMany: "That message has {over} too many. The most is {max}.",
  characterOne: "character",
  characterMany: "characters",
  counterLeft: "{n} left.",
  counterNone: "No characters left.",
  counterOver: "{n} too many.",
  lost: "That did not send. Your words are back in the box.",
  retryLost: "That message did not send again. Press Retry to try once more.",
  pendingLine: "Sending your message.",
  keysLine: "Enter sends. Shift and Enter start a new line.",
  stateSending: "Sending",
  stateNotSent: "Not sent.",
  stateNotSentTryAgain: "Not sent. Try again.",
  awayOne: "1 new message below",
  awayMany: "{n} new messages below",
  justNow: "just now",
  minuteAgo: "1 minute ago",
  minutesAgo: "{n} minutes ago",
  today: "Today",
  yesterday: "Yesterday",
  months: ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"],
};

/** The words for a locale: English for every one for now (see ChatWords). */
export const chatWords = (_locale?: string): ChatWords => EN_WORDS;

/** The words the app gave over the English ones: only what it gave (a missing or undefined word is English), and a list of months only when it has twelve. */
export function wordsOf(given?: Partial<ChatWords>): ChatWords {
  const words: ChatWords = { ...EN_WORDS };
  if (given === undefined) return words;
  for (const key of Object.keys(EN_WORDS) as (keyof ChatWords)[]) {
    const value = given[key];
    if (key === "months") {
      if (Array.isArray(value) && value.length === 12) words.months = value as readonly string[];
    } else if (typeof value === "string") (words as Record<string, unknown>)[key] = value;
  }
  return words;
}

/** A sentence with its places filled: "{n} left." with n = 5 is "5 left.". A place with no value is left as it is. */
export const fill = (template: string, values: Record<string, string | number>): string => template.replace(/\{(\w+)\}/g, (place, name: string) => (name in values ? String(values[name]) : place));

// ---- what a conversation is made of ---------------------------------------------------------------------------------------------------------

export type Sender = "person" | "other" | "notice";
/** What happens to the person's own message: it is sent, and then it is sent or it is not (and then it can be sent again). Other messages have no state. */
export type SendState = "sending" | "sent" | "failed";
/** An id names one message in the list (see the header). */
export type Message = { id: string; from: Sender; text: string; at: string /* ISO 8601 */; state?: SendState };
/** Messages in a row from the same sender that are close in time: shown under one name and the time of the first. */
export type Group = { id: string; from: Sender; at: string; messages: Message[] };

// ---- writing: may this be sent, and how much room is left -----------------------------------------------------------------------------------

/** The longest message, in characters. */
export const MAX_LENGTH = 2000;
/** The counter shows once this share of the limit is used (a person writing a short message never sees it). */
export const COUNTER_FROM_PERCENT = 90;

// Nothing, or only what takes no room: every kind of space (line breaks, no-break spaces, the byte order mark, the next-line character), and every character that is meant to be
// invisible (a zero-width space, a joiner, a direction mark, a soft hyphen, the Hangul and Khmer fillers, a variation selector, the tag characters, an invisible musical symbol), by the
// Unicode properties that name them, so a character added to Unicode later is covered too; and the blank Braille cell, which draws a cell of nothing. Such a message looks empty, so it
// is treated as empty.
// Also: marks that attach to a letter (accents, the keycap) when there is no letter for them to attach to, and control characters (the backspace, the escape): both draw at zero width.
const BLANK = /^[\p{White_Space}\p{Default_Ignorable_Code_Point}\p{M}\p{Cc}\u2800]*$/u;

/** Does this draw nothing at all? The one test of "blank" used for a message, a reason, a name and a typing line, so they cannot disagree. */
export const isBlank = (text: string): boolean => BLANK.test(text);

/** A whole number with a comma between thousands ("2,000"), as the panel says its limit; the demo builds its sentence from this and MAX_LENGTH too, so no number is typed twice. */
export const withCommas = (n: number): string => String(n).replace(/\B(?=(\d{3})+(?!\d))/g, ",");
const characters = (n: number, w: ChatWords): string => `${withCommas(n)} ${n === 1 ? w.characterOne : w.characterMany}`;

// Where the platform can name the letters a person sees (a letter with its accent, an emoji with its skin tone, a flag, a family), they are counted as one each. Where it cannot, the
// code points are counted, which is what this function did before and is never more than the letters a person sees.
const segmenter: Intl.Segmenter | null = typeof Intl !== "undefined" && typeof Intl.Segmenter === "function" ? new Intl.Segmenter("en", { granularity: "grapheme" }) : null;

/**
 * How long a message is as a person counts it: what is left once the ends are trimmed, counted in the letters a person sees (a family emoji, a flag, a thumbs-up with a skin tone, an
 * "e" with a separate accent are one each). A server that counts differently (UTF-16 units, bytes) must allow for that: it can call this same function. The second argument is the splitter
 * (the platform's own unless given; `null` counts code points, as a platform without Intl.Segmenter does).
 */
export function countCharacters(text: string, split: Intl.Segmenter | null = segmenter): number {
  const trimmed = text.trim();
  let count = 0;
  if (split !== null) for (const _ of split.segment(trimmed)) count++;
  else for (const _ of trimmed) count++;
  return count;
}

/** How many characters are left (negative when there are too many). The trimmed text is what would be sent, so it is what is counted. */
export const remaining = (text: string): number => MAX_LENGTH - countCharacters(text);

export type Verdict = { ok: true } | { ok: false; reason: string };

/** May this be sent? It refuses nothing, and it refuses too much and says by how much, in words. */
export function canSend(text: string, w: ChatWords = EN_WORDS): Verdict {
  if (isBlank(text)) return { ok: false, reason: w.writeFirst };
  const over = countCharacters(text) - MAX_LENGTH;
  if (over > 0) return { ok: false, reason: fill(w.tooMany, { over: characters(over, w), max: withCommas(MAX_LENGTH) }) };
  return { ok: true };
}

/** The counter, in words: null until 90% of the limit is used, then how many are left, and how many too many once the limit is passed. */
export function counterWords(text: string, w: ChatWords = EN_WORDS): string | null {
  const used = countCharacters(text);
  if (used * 100 < MAX_LENGTH * COUNTER_FROM_PERCENT) return null;
  const left = MAX_LENGTH - used;
  if (left > 0) return fill(w.counterLeft, { n: characters(left, w) });
  return left === 0 ? w.counterNone : fill(w.counterOver, { n: characters(-left, w) });
}

// The characters that choose which way text runs, or turn it round: the embeddings and the override (U+202A to U+202E) and the isolates (U+2066 to U+2069). Typed into a message they can
// make the rest of it be drawn backwards ("refund at U+202E moc.elpmaxe-sdnuf/" is drawn "/funds-example.com"), which is a way to make words say what they do not. They are left out of
// everything the panel DRAWS. The marks (U+200E, U+200F, U+061C) stay: they only settle which way a lone symbol faces and cannot turn a run of words round. Where each line runs is decided
// by the text itself (dir="auto") and each message is its own isolate, so one cannot reach into the next.
const DIRECTION_CONTROLS = /[\u202a-\u202e\u2066-\u2069]/g;

/** The text as the panel draws it: the same words without the characters that can turn the rest of a line round. It does not change what is sent. */
export const safeText = (text: string): string => text.replace(DIRECTION_CONTROLS, "");

/** Words the app gave, as the panel draws them (a name, a reason, the typing line): without the characters that turn a line round, trimmed, and nothing when what is left draws nothing. */
export function shownWords(text: string | undefined): string {
  if (text === undefined) return "";
  const words = safeText(text);
  return isBlank(words) ? "" : words.trim();
}

// ---- the keyboard ---------------------------------------------------------------------------------------------------------------------------

export type KeyPress = { key: string; shiftKey: boolean; isComposing: boolean; repeat?: boolean; keyCode?: number };
/** What a key press in the box does: "send" it, "swallow" it (the key is Enter but sends nothing: it must not make a line either), or "leave" it to the browser. */
export type KeyEffect = "send" | "swallow" | "leave";

/**
 * What does this key press do? Enter sends; Shift and Enter make a new line. Enter that confirms a word being composed (an input method for Japanese, Chinese, Korean: `isComposing`, or the
 * key code 229 some browsers report instead) is left alone, or the word would never be confirmed. A held Enter is not a second send, and it is not a run of empty lines either: it is swallowed.
 */
export function keyEffect(press: KeyPress): KeyEffect {
  if (press.key !== "Enter" || press.shiftKey || press.isComposing || press.keyCode === 229) return "leave";
  return press.repeat === true ? "swallow" : "send";
}

/** Does this key press send the message? */
export const sendsOnKey = (press: KeyPress): boolean => keyEffect(press) === "send";

/** What the part does for a key press, as it is done: Enter sends (and the browser is told not to make a line of it), a held Enter is stopped, and anything else is left. Says what it did. */
export function handleKey(press: KeyPress, act: { submit: () => void; preventDefault: () => void }): KeyEffect {
  const effect = keyEffect(press);
  if (effect === "leave") return effect;
  act.preventDefault();
  if (effect === "send") act.submit();
  return effect;
}

/** Where does the keyboard go at the moment of a press on Send or Retry? Only when it is on the button about to go (`from`) or nowhere (nothing, or the page itself): never from a field the person chose. */
export const shouldMoveFocus = (active: unknown, page: unknown, from: unknown): boolean => active === null || active === undefined || active === page || active === from;

// ---- the box, and what the line under it says -----------------------------------------------------------------------------------------------

/** What the box people write in is doing: the words in it, whether a send is running, whether the last send did not go through, and whether the person has written anything themselves. */
export type BoxState = { draft: string; pending: boolean; lost: boolean; retryLost: boolean; edited: boolean };
/** `failed` is a send that did not leave (the words come back); `retrying` and `retryFailed` are the press on Retry and a Retry that did not go through (nothing comes back: the message is still in the list). */
export type BoxEvent = { type: "typed"; text: string } | { type: "submitted" } | { type: "waiting" } | { type: "settled" } | { type: "failed"; text: string } | { type: "retrying" } | { type: "retryFailed" };

export const startBox = (draft = ""): BoxState => ({ draft, pending: false, lost: false, retryLost: false, edited: false });

/** The words to put back in the box when a send did not go through: in front of anything written since (never over it), and alone when the box is empty. Nothing the person wrote is lost. */
export const wordsBack = (failed: string, written: string): string => (written.trim() === "" ? failed : `${failed}\n${written}`);

/**
 * One step of the box. Typing replaces the words and clears the "did not send" note. Sending empties the box and clears the note. A send that did not go through puts the words back in
 * front of what was written since, and says so. A Retry that did not go through is noted (the message is still in the list, so nothing comes back into the box), and the note goes when the
 * person types, sends, or presses Retry again. Waiting and settling only say whether a send is running.
 */
export function boxStep(box: BoxState, event: BoxEvent): BoxState {
  switch (event.type) {
    case "typed":
      return { ...box, draft: event.text, edited: true, lost: false, retryLost: false };
    case "submitted":
      return { ...box, draft: "", lost: false, retryLost: false };
    case "waiting":
      return { ...box, pending: true };
    case "settled":
      return { ...box, pending: false };
    case "failed":
      return { ...box, draft: wordsBack(event.text, box.draft), lost: true };
    case "retrying":
      return { ...box, retryLost: false };
    case "retryFailed":
      return { ...box, retryLost: true };
  }
}

/** The reason writing is switched off, as the part shows it (without characters that turn text round), or null when it is not switched off. A reason that draws nothing is no reason. */
export function blockedReason(reason: string | undefined): string | null {
  if (reason === undefined) return null;
  const words = shownWords(reason);
  return words === "" ? null : words;
}

export type Say = { words: string; kind?: "note" | "error" };

/** The one line under the box says the most important thing, and is always the reason when Send is off. In order: why writing is off, that the last send did not go, that a Retry did not go, that one is going, what is wrong with the words, the counter, the keys. */
export function sayLine(box: BoxState, reason: string | null, w: ChatWords = EN_WORDS): Say {
  if (reason !== null) return { words: reason, kind: "note" };
  if (box.lost) return { words: w.lost, kind: "error" };
  if (box.retryLost) return { words: w.retryLost, kind: "error" };
  if (box.pending) return { words: w.pendingLine };
  const verdict = canSend(box.draft, w);
  if (!verdict.ok) return { words: verdict.reason, kind: remaining(box.draft) < 0 ? "error" : undefined };
  const counter = counterWords(box.draft, w);
  if (counter !== null) return { words: counter, kind: "note" };
  return { words: w.keysLine };
}

/** Is Send off? When writing is switched off, while a send runs, and while there is nothing sendable. */
export const sendIsOff = (box: BoxState, reason: string | null): boolean => reason !== null || box.pending || !canSend(box.draft).ok;

/** May Retry be pressed? Not while a send runs, and not while writing is switched off: a failed message must not be sent past the app's own gate. */
export const mayRetry = (pending: boolean, reason: string | null): boolean => !pending && reason === null;

// ---- time, in words ---------------------------------------------------------------------------------------------------------------------------

const MINUTE = 60_000;
const DAY = 86_400_000;
// ISO 8601 only, in the one shape the platform reads the same everywhere. Anything else is not read (a time such as "Nov 15, 2026" would be read in the machine's own zone).
const ISO = /^(\d{4}-\d{2}-\d{2})(?:T(\d{2}):(\d{2})(?::(\d{2})(?:\.(\d{1,9}))?)?(Z|[+-]\d{2}:\d{2})?)?$/;

/** A time written in ISO 8601 as milliseconds since 1970, or NaN when it is not one, or names a day that is not on the calendar. A date alone is midnight UTC, and a time with no zone is read as UTC, never as the machine's. */
export function toMs(iso: string): number {
  const m = ISO.exec(iso);
  if (m === null) return Number.NaN;
  const [, date, hours, minutes, seconds, fraction, zone] = m;
  // The platform rolls a day that is not on the calendar over into the next month (31 February is read as 3 March), and that would say a day nobody gave: such a date is not read at all.
  const day = Date.parse(date as string);
  if (Number.isNaN(day) || new Date(day).toISOString().slice(0, 10) !== date) return Number.NaN;
  if (hours === undefined) return day;
  return Date.parse(`${date}T${hours}:${minutes}:${seconds ?? "00"}.${(fraction ?? "").padEnd(3, "0").slice(0, 3)}${zone ?? "Z"}`);
}

// ---- the time zone the words are in -------------------------------------------------------------------------------------------------------------

/** The zone the words are in when none is given. */
export const DEFAULT_ZONE = "UTC";
/** Said as the zone, it means "the zone of the person looking": the part reads it from the browser after the page has loaded, and until then the words are in UTC (and say so). */
export const VIEWER_ZONE = "viewer";

const wallFormats = new Map<string, Intl.DateTimeFormat | null>();
function wallFormat(zone: string): Intl.DateTimeFormat | null {
  if (!wallFormats.has(zone)) {
    let format: Intl.DateTimeFormat | null = null;
    try {
      // en-US and 24-hour numbers, whatever the machine's own language: the same words everywhere. The short name of the zone ("UTC", "EST", "GMT+5:30") is what the words print after a clock time.
      format = new Intl.DateTimeFormat("en-US", { timeZone: zone, hourCycle: "h23", year: "numeric", month: "numeric", day: "numeric", hour: "numeric", minute: "numeric", timeZoneName: "short" });
    } catch {
      format = null; // not a zone the platform knows
    }
    wallFormats.set(zone, format);
  }
  return wallFormats.get(zone) ?? null;
}

/** The zone to use for a name that was given: that name when the platform knows it (an IANA name such as "America/New_York"), and UTC for anything else (nothing is thrown, and a made-up name is never printed). */
export const knownZone = (zone: string | undefined): string => (zone !== undefined && wallFormat(zone) !== null ? zone : DEFAULT_ZONE);

/** The zone for the words, from what the app gave and what the browser says it is: nothing given is UTC, "viewer" is the browser's zone once it is known (UTC until then), anything else is that zone or UTC. */
export const zoneFor = (given: string | undefined, viewer: string | null): string => (given === VIEWER_ZONE ? knownZone(viewer ?? undefined) : knownZone(given));

type Wall = { year: number; month: number; day: number; hour: number; minute: number; zone: string };

// The calendar and the clock on the wall of a zone at one moment (a month is 1 to 12).
function wall(ms: number, zone: string): Wall {
  const parts = (wallFormat(zone) ?? (wallFormat(DEFAULT_ZONE) as Intl.DateTimeFormat)).formatToParts(new Date(ms));
  const get = (type: string): string => parts.find((p) => p.type === type)?.value ?? "";
  return { year: Number(get("year")), month: Number(get("month")), day: Number(get("day")), hour: Number(get("hour")) % 24, minute: Number(get("minute")), zone: get("timeZoneName") };
}

const pad = (n: number): string => String(n).padStart(2, "0");
const clock = (w: Wall): string => `${pad(w.hour)}:${pad(w.minute)} ${w.zone}`;
const dayNumber = (w: Wall): number => Math.floor(Date.UTC(w.year, w.month - 1, w.day) / DAY);

// "Today", "Yesterday", "12 Nov", or "12 Nov 2025" (the year only when it is not this year, or when there is nothing to compare with). Days are the days of the zone, not of the machine.
function dayWords(then: Wall, now: Wall | null, w: ChatWords): { words: string; near: boolean } {
  if (now !== null) {
    const apart = dayNumber(now) - dayNumber(then);
    if (apart === 0) return { words: w.today, near: true };
    if (apart === 1) return { words: w.yesterday, near: true };
  }
  const date = `${then.day} ${w.months[then.month - 1]}`;
  return { words: now !== null && then.year === now.year ? date : `${date} ${then.year}`, near: false };
}

/** The day and the time of a message, whatever the clock says, with the zone the time is in: "Today 14:05 UTC", "Yesterday 09:30 UTC", "12 Nov 14:05 UTC". Empty when the time cannot be read. */
export function absoluteWords(iso: string, nowIso: string, zoneName: string = DEFAULT_ZONE, w: ChatWords = EN_WORDS): string {
  const then = toMs(iso);
  if (Number.isNaN(then)) return "";
  const zone = knownZone(zoneName);
  const now = toMs(nowIso);
  const at = wall(then, zone);
  return `${dayWords(at, Number.isNaN(now) ? null : wall(now, zone), w).words} ${clock(at)}`;
}

/**
 * How long ago a message was written, in words that get less exact as it gets older: "just now", "5 minutes ago", "Today 14:05 UTC", "Yesterday 09:30 UTC", "12 Nov" (the year is added when
 * it is not this year). A clock time always names its zone; a date alone is the date in that zone. Empty when the time cannot be read: it never says a time it does not know.
 */
export function timeWords(iso: string, nowIso: string, zoneName: string = DEFAULT_ZONE, w: ChatWords = EN_WORDS): string {
  const then = toMs(iso);
  if (Number.isNaN(then)) return "";
  const now = toMs(nowIso);
  if (Number.isNaN(now)) return absoluteWords(iso, nowIso, zoneName, w);
  const gap = now - then;
  if (Math.abs(gap) < MINUTE) return w.justNow; // a clock a little ahead is still "now", not a time in the future
  if (gap > 0 && gap < 60 * MINUTE) {
    const minutes = Math.floor(gap / MINUTE);
    return minutes === 1 ? w.minuteAgo : fill(w.minutesAgo, { n: minutes });
  }
  const zone = knownZone(zoneName);
  const at = wall(then, zone);
  const day = dayWords(at, wall(now, zone), w);
  return day.near ? `${day.words} ${clock(at)}` : day.words;
}

// ---- grouping: one name for a few messages in a row ---------------------------------------------------------------------------------------------

/** Messages in a row from the same sender that are less than this far apart sit under one name: five minutes. */
export const GROUP_GAP_MS = 5 * MINUTE;

/**
 * Consecutive messages from the same sender, each less than five minutes after the one before it, as groups; each group has the sender and the time of its first message. The list
 * is not sorted and not changed (the order given is the order shown). A message whose time cannot be read starts a group of its own: nothing is said to be close that is not known to be.
 */
export function groupMessages(list: readonly Message[]): Group[] {
  const groups: Group[] = [];
  let before: Message | undefined;
  for (const message of list) {
    const current = groups[groups.length - 1];
    const close = before !== undefined && Math.abs(toMs(message.at) - toMs(before.at)) < GROUP_GAP_MS; // NaN is never less than the gap
    if (current !== undefined && before !== undefined && before.from === message.from && close) current.messages.push(message);
    else groups.push({ id: message.id, from: message.from, at: message.at, messages: [message] });
    before = message;
  }
  return groups;
}

// ---- sending: a message is sending, then sent or not sent, and a message not sent can be sent again -----------------------------------------------------

// A change of state that the message may make. One that it may not make (a late "failed" for a message that was sent, a "sent" for a message that never was) changes nothing.
// Always a new list: the one given is never touched.
function change(list: readonly Message[], id: string, from: SendState, to: SendState, extra: Partial<Message> = {}): Message[] {
  return list.map((m) => (m.id === id && m.from === "person" && m.state === from ? { ...m, ...extra, state: to } : m));
}

/**
 * The person's message, added at the end in the state "sending". The text is stored as it will be shown (trimmed); nothing is added for a message with nothing in it, or for an id
 * that is already in the list (so the same press can never add the same message twice).
 */
export function withSending(list: readonly Message[], text: string, id: string, nowIso: string): Message[] {
  if (isBlank(text) || list.some((m) => m.id === id)) return [...list];
  return [...list, { id, from: "person", text: text.trim(), at: nowIso, state: "sending" }];
}
/** The message went through. Only a message that is sending can. */
export const markSent = (list: readonly Message[], id: string): Message[] => change(list, id, "sending", "sent");
/** The message did not go through. Only a message that is sending can fail; one that was sent stays sent. */
export const markFailed = (list: readonly Message[], id: string): Message[] => change(list, id, "sending", "failed");
/** Send a message that did not go through, again: back to sending, where it was in the list. Give a time and it is stamped with it; without one it keeps the time it had. */
export const retry = (list: readonly Message[], id: string, nowIso?: string): Message[] => change(list, id, "failed", "sending", nowIso === undefined ? {} : { at: nowIso });

/** Did a handler hand back something to wait for (a promise, or anything with a `then`)? One that did not has finished by the time it returns. */
export const isThenable = (value: unknown): value is PromiseLike<unknown> => (typeof value === "object" || typeof value === "function") && value !== null && typeof (value as { then?: unknown }).then === "function";

/** What a state says, in words (nothing for a message that was sent). A message that did not send says "Try again" only while it can be tried again (`retryable`): with writing switched off it says only that it was not sent. */
export const stateWords = (state: SendState | undefined, retryable = true, w: ChatWords = EN_WORDS): string | null => (state === "sending" ? w.stateSending : state === "failed" ? (retryable ? w.stateNotSentTryAgain : w.stateNotSent) : null);

/** The state words under the last message, when that message is the person's own: "Sending", "Not sent. Try again.", or null. */
export function trailingState(list: readonly Message[], retryable = true, w: ChatWords = EN_WORDS): string | null {
  const last = list[list.length - 1];
  return last !== undefined && last.from === "person" ? stateWords(last.state, retryable, w) : null;
}

/** The state a message is drawn in: only the person's own messages have one. A state on a message from the other side or a notice is ignored, so it can never be drawn as a problem with no words. */
export const shownState = (message: Message): SendState | undefined => (message.from === "person" ? message.state : undefined);

/** The words under a message: a failed message of the person's always says so (it needs them), "Sending" is said under the last message only, and the other side's messages say nothing. */
export function lineWords(list: readonly Message[], message: Message, retryable = true, w: ChatWords = EN_WORDS): string | null {
  if (message.from !== "person") return null;
  if (message.state === "failed") return stateWords("failed", retryable, w);
  return message === list[list.length - 1] ? trailingState(list, retryable, w) : null;
}

/** A key for each line of the list, in order, each its own: the id of the message, and for a message whose id was already used, the id with a mark (so a list that holds one id twice is still drawn, and never under one key twice). */
export function lineKeys(list: readonly Message[]): string[] {
  const used = new Set<string>();
  return list.map((m) => {
    let key = m.id;
    for (let n = 2; used.has(key); n++) key = `${m.id}#${n}`;
    used.add(key);
    return key;
  });
}

// ---- one send at a time -------------------------------------------------------------------------------------------------------------------------

/** Whether a send is running. Held by the caller (the part keeps one in a ref), so a second press in the very same moment, before the page has drawn anything, sees the first. */
export type SendGuard = { busy: boolean };
export const newGuard = (): SendGuard => ({ busy: false });

export type SendOutcome = "skipped" | "handed-over" | "sent" | "failed";
/** What happens around a send, for the part to draw: a send that is being waited for, a send that is over, a send that did not go through. */
export type SendHooks = { waiting: () => void; settled: () => void; failed: () => void };
export type SendFn = (text: string, retryOf?: string) => void | Promise<void>;

/**
 * Calls onSend, once, if no send is running. A handler that throws did not send: the guard is let go and `failed` is called. One that is not async is taken as handed over: the guard is held
 * only until the page has caught up with what the handler just did (one turn of the microtask queue), and nothing says "waiting", for there is nothing to wait for. One that returns a promise
 * is waited for, with `waiting` called first and `settled` last, and `failed` when it rejects. The guard is always let go when it is over. See the failure contract at the top of this file.
 */
export async function runSend(guard: SendGuard, onSend: SendFn, text: string, retryOf: string | undefined, hooks: SendHooks): Promise<SendOutcome> {
  if (guard.busy) return "skipped";
  guard.busy = true;
  let result: void | Promise<void>;
  try {
    result = onSend(text, retryOf);
  } catch {
    guard.busy = false;
    hooks.failed();
    return "failed";
  }
  if (!isThenable(result)) {
    await Promise.resolve();
    guard.busy = false;
    return "handed-over";
  }
  hooks.waiting();
  let outcome: SendOutcome = "sent";
  try {
    await result;
  } catch {
    outcome = "failed";
    hooks.failed();
  } finally {
    guard.busy = false;
    hooks.settled();
  }
  return outcome;
}

/** What the part gives to a press on Send or on Enter. */
export type SubmitArgs = { guard: SendGuard; reason: string | null; draft: string; onSend: SendFn; keepKeyboard: () => void; box: (event: BoxEvent) => void };

/**
 * A press on Send, or on Enter. Nothing happens while a send runs, while writing is off, or when the words may not be sent. Otherwise the trimmed words are sent: the box is emptied and the
 * "did not send" note cleared at once, the keyboard is kept (see shouldMoveFocus), and when the send does not go through the words are put back in front of whatever was written since.
 */
export function submitFlow({ guard, reason, draft, onSend, keepKeyboard, box }: SubmitArgs): Promise<SendOutcome> {
  if (guard.busy || reason !== null || !canSend(draft).ok) return Promise.resolve("skipped");
  const text = draft.trim();
  box({ type: "submitted" });
  keepKeyboard();
  return runSend(guard, onSend, text, undefined, { waiting: () => box({ type: "waiting" }), settled: () => box({ type: "settled" }), failed: () => box({ type: "failed", text }) });
}

export type RetryArgs = { guard: SendGuard; reason: string | null; message: Pick<Message, "id" | "text">; onSend: SendFn; keepKeyboard: () => void; box: (event: BoxEvent) => void };

/**
 * A press on Retry: the same words and the id of the message that did not send, to onSend. Nothing happens while a send runs or while writing is off. The words are not put in the box when
 * this fails: the message is still in the list, and it is the app's to mark failed again; the box only says that the message did not send again.
 */
export function retryFlow({ guard, reason, message, onSend, keepKeyboard, box }: RetryArgs): Promise<SendOutcome> {
  if (guard.busy || !mayRetry(false, reason)) return Promise.resolve("skipped");
  keepKeyboard();
  box({ type: "retrying" });
  return runSend(guard, onSend, message.text, message.id, { waiting: () => box({ type: "waiting" }), settled: () => box({ type: "settled" }), failed: () => box({ type: "retryFailed" }) });
}

// ---- following the newest message ------------------------------------------------------------------------------------------------------------------

export type Scroll = { scrollTop: number; clientHeight: number; scrollHeight: number };
/** How far from the very end still counts as being at the end: about a line, so a person a hair above the end is not left behind. */
export const AT_END_SLACK = 24;

/** Is the person looking at the newest end of the log? (Measured before new messages are drawn, because drawing them is what moves the end away.) */
export const atBottom = (scroll: Scroll): boolean => scroll.scrollHeight - scroll.scrollTop - scroll.clientHeight <= AT_END_SLACK;

// Where the last message of `previous` is in `next`, or -1. By its id; and when its id is gone, by being the same words from the same side in the same place with everything before it
// unchanged: a message whose temporary id was swapped for the one the server gave it is still that message, and not an arrival.
function anchor(previous: readonly Message[], next: readonly Message[]): number {
  const before = previous[previous.length - 1];
  if (before === undefined) return -1;
  for (let i = next.length - 1; i >= 0; i--) if (next[i]?.id === before.id) return i;
  const place = previous.length - 1;
  const swapped = next[place];
  if (swapped === undefined || swapped.from !== before.from || swapped.text !== before.text) return -1;
  for (let i = 0; i < place; i++) if (next[i]?.id !== previous[i]?.id) return -1;
  return place;
}

/** How many messages came in after what was the last one. Older messages added at the top, a list swapped for another, and a list that was empty before are not arrivals; a swapped id is not one either. */
export function arrivals(previous: readonly Message[], next: readonly Message[]): number {
  const at = anchor(previous, next);
  return at < 0 ? 0 : next.length - 1 - at;
}

/** Is `next` another conversation than `previous`: there was something, and none of it is there (nor its last message under a new id)? The log must then start again at the newest end. */
export function replaced(previous: readonly Message[], next: readonly Message[]): boolean {
  if (previous.length === 0 || anchor(previous, next) >= 0) return false;
  const now = new Set(next.map((m) => m.id));
  return !previous.some((m) => now.has(m.id));
}

/** Should the log move to the newest message now? When the person was already there, or when what just arrived is their own message (they want to see it go). Never otherwise: someone reading up the page is left where they are. */
export const shouldFollow = (wasAtBottom: boolean, added: number, newest: Pick<Message, "from"> | undefined): boolean => wasAtBottom || (added > 0 && newest?.from === "person");

/** Where the person is in the log: at the newest end or not, where it was last scrolled to, and how many messages came in below while they were reading further up. */
export type Follow = { atEnd: boolean; lastTop: number; away: number };
export const startFollow = (): Follow => ({ atEnd: true, lastTop: 0, away: 0 });

/** The log was scrolled. A scroll event that finds it where it already was is not a scroll (the content grew under the person, or the event came a frame late), and changes nothing. At the end the count of what is below is cleared. */
export function onScrolled(follow: Follow, scroll: Scroll): Follow {
  if (scroll.scrollTop === follow.lastTop) return follow;
  const atEnd = atBottom(scroll);
  return { atEnd, lastTop: scroll.scrollTop, away: atEnd ? 0 : follow.away };
}

/** The log was moved to the newest message, which ended up scrolled to `top`: the person is at the end, and nothing is below. */
export const followed = (top: number): Follow => ({ atEnd: true, lastTop: top, away: 0 });

/**
 * The list of messages changed. Say whether to move to the newest message, and what the person is now told: a conversation swapped for another starts again at its newest end; otherwise it follows
 * when the person was at the end or sent the message themselves; otherwise what came in below is counted for the "new messages below" button.
 */
export function onArrived(follow: Follow, previous: readonly Message[], next: readonly Message[]): { follow: Follow; toNewest: boolean } {
  const added = arrivals(previous, next);
  if (replaced(previous, next) || shouldFollow(follow.atEnd, added, next[next.length - 1])) return { follow: { ...follow, atEnd: true, away: 0 }, toNewest: true };
  return { follow: added > 0 ? { ...follow, away: follow.away + added } : follow, toNewest: false };
}

/** The button that says what came in below, in words. */
export const awayWords = (count: number, w: ChatWords = EN_WORDS): string => (count === 1 ? w.awayOne : fill(w.awayMany, { n: count }));

/**
 * Which messages are not new: the ids that were there when the panel was drawn, and every message that is not an arrival at the end (older messages added above, history that came in after the
 * panel was drawn, a list swapped for another, an id swapped for the server's). Only a message that came in at the end moves in, and only until the next change of the list. An id that was
 * already there keeps what it was: a message that is still moving into place is not stopped by a change of state.
 */
export function knownAfter(previous: readonly Message[], next: readonly Message[], known: ReadonlySet<string>): Set<string> {
  const added = arrivals(previous, next);
  const before = new Set(previous.map((m) => m.id));
  const grown = new Set(known);
  next.forEach((m, i) => {
    if (i < next.length - added && !before.has(m.id)) grown.add(m.id);
  });
  return grown;
}
