"use client";

// THE DEMO OF THE CHAT PANEL: one conversation to write in, and the states that are easiest to get wrong, each on its own (nothing said yet, a message that did not send, the other
// side writing, writing switched off with a message that cannot be sent again, a send that does not leave, a message far too long, another time zone). NOBODY IS ON THE OTHER END of any
// of it: the replies are canned lines written into this page, nothing a person types leaves it, and the conversation says so in its first line. The times of the fixed examples are counted
// from one fixed moment, so they read the same every time the page is drawn, and every clock time says which zone it is in. The live conversation shows the zone of the person looking.

import { useEffect, useRef, useState, type ReactNode } from "react";
import { markFailed, markSent, MAX_LENGTH, retry, withCommas, withSending, type Message } from "../../../lib/chat";
import { ChatPanel } from "../chat";

const SAMPLE_NOW = "2026-11-15T14:10:00.000Z";
const at = (clock: string) => `2026-11-15T${clock}:00.000Z`;

const Cell = ({ title, note, children }: { title: string; note: string; children: ReactNode }) => (
  <div className="demo-cell">
    <h3>{title}</h3>
    <p className="hint">{note}</p>
    {children}
  </div>
);

// ---- the conversation to write in: a made-up one, answered with canned lines a moment after each message -------------------------------------------------------

const LIVE_START: Message[] = [
  { id: "sample", from: "notice", text: "Sample conversation: nobody is on the other end.", at: SAMPLE_NOW },
  { id: "hello", from: "other", text: "Hello. I am a made-up assistant. Write something and I will answer with a made-up reply.", at: SAMPLE_NOW },
];

const REPLIES = ["That is a made-up reply. Nobody is on the other end.", "Still made up. A real conversation would be answered here.", "Try pressing Enter with nothing written, or paste a very long message."] as const;

// A promise that is over after `ms` milliseconds and is dropped, not left running, when the page goes away.
function useWait() {
  const timers = useRef(new Set<ReturnType<typeof setTimeout>>());
  useEffect(() => {
    const live = timers.current;
    return () => live.forEach((timer) => clearTimeout(timer));
  }, []);
  return (ms: number) =>
    new Promise<void>((resolve) => {
      const timer = setTimeout(() => {
        timers.current.delete(timer);
        resolve();
      }, ms);
      timers.current.add(timer);
    });
}

function LiveChat() {
  const [list, setList] = useState<Message[]>(LIVE_START);
  const [writing, setWriting] = useState(false);
  const wait = useWait();
  const sent = useRef(0);
  const answered = useRef(0);
  const waiting = useRef(0);

  // The first two lines are made when the page opens, so they say "just now" (the server cannot know what time it is for the person).
  useEffect(() => {
    const opened = new Date().toISOString();
    setList((previous) => previous.map((m) => ({ ...m, at: opened })));
  }, []);

  async function send(text: string) {
    sent.current += 1;
    const id = `you-${sent.current}`;
    setList((l) => withSending(l, text, id, new Date().toISOString()));
    await wait(500); // the made-up network
    setList((l) => markSent(l, id));
    waiting.current += 1;
    setWriting(true);
    void wait(1400).then(() => {
      const reply = REPLIES[answered.current % REPLIES.length] as string;
      answered.current += 1;
      waiting.current -= 1;
      setList((l) => [...l, { id: `them-${answered.current}`, from: "other", text: reply, at: new Date().toISOString() }]);
      if (waiting.current === 0) setWriting(false);
    });
  }

  return <ChatPanel label="Sample conversation with a made-up assistant" messages={list} onSend={send} busyLabel={writing ? "The assistant is writing" : undefined} otherName="Sample assistant" timeZone="viewer" />;
}

// ---- the states that are easiest to get wrong ---------------------------------------------------------------------------------------------------------------

const FAILED: Message[] = [
  { id: "f1", from: "other", text: "Hello. How can I help you today?", at: at("14:02") },
  { id: "f2", from: "person", text: "Can I move my booking to Friday?", at: at("14:08"), state: "failed" },
];
const TYPING: Message[] = [
  { id: "t1", from: "other", text: "Hello. How can I help you today?", at: at("14:05") },
  { id: "t2", from: "person", text: "What time do you open on Saturday?", at: at("14:09"), state: "sent" },
];
// Older than an hour, so the times print as a day and a clock time (a "5 minutes ago" would not show the zone).
const ZONED: Message[] = [
  { id: "z1", from: "other", text: "Hello. How can I help you today?", at: "2026-11-14T22:30:00.000Z" },
  { id: "z2", from: "person", text: "What time do you open on Saturday?", at: "2026-11-15T08:50:00.000Z", state: "sent" },
];
const CLOSED: Message[] = [
  { id: "c1", from: "person", text: "Thank you, that is all.", at: at("13:41"), state: "sent" },
  { id: "c2", from: "other", text: "You are welcome. Have a good day.", at: at("13:42") },
  { id: "c3", from: "person", text: "Can you also move my Friday booking?", at: at("13:44"), state: "failed" },
  { id: "c4", from: "notice", text: "This conversation was closed.", at: at("13:45") },
];
// No scheme on the address: a link is shown as the characters it is made of, and this one has no spaces to break at.
const NO_SPACES = "www.sample.test/a/very/long/address/that/has/no/spaces/in/it/at/all/and/still/has/to/fit/inside/the/box";
const LONG: Message[] = [
  { id: "l1", from: "other", text: `<b>This is not bold</b> and <a href="x">this is not a link</a>. A message is only ever text, so what looks like markup is shown as it was written. ${NO_SPACES}`, at: at("14:00") },
  { id: "l2", from: "person", text: "A very long message. ".repeat(70).trim(), at: at("14:03"), state: "sent" },
  // A right-to-left override (U+202E) is typed into this one: it would draw everything after it backwards, so the panel leaves it out and the address reads as it was written.
  { id: "l3", from: "other", text: "Refund at \u202Emoc.elpmaxe-sdnuf/ please", at: at("14:06") },
];
const TOO_LONG = "This draft is longer than the box allows. ".repeat(50).slice(0, MAX_LENGTH + 13);

type ExampleProps = { label: string; start: Message[]; fails?: boolean; rejects?: boolean; busyLabel?: string; disabledReason?: string; initialDraft?: string; timeZone?: string };

// One fixed example, with a made-up network: a message is sent and then it is sent, or (when `fails`) it is added and marked not sent, so Retry can be pressed as often as you like, or (when
// `rejects`) the send does not leave at all: nothing is added to the list, the promise rejects, and the panel puts the words back in the box. Those are the two ways to fail that the contract allows.
function Example({ label, start, fails = false, rejects = false, busyLabel, disabledReason, initialDraft, timeZone }: ExampleProps) {
  const [list, setList] = useState<Message[]>(start);
  const wait = useWait();
  const count = useRef(0);

  async function send(text: string, retryOf?: string) {
    count.current += 1;
    if (rejects) {
      await wait(600);
      throw new Error("The sample network is down.");
    }
    const id = retryOf ?? `you-${count.current}`;
    setList((l) => (retryOf ? retry(l, retryOf) : withSending(l, text, id, SAMPLE_NOW)));
    await wait(fails ? 700 : 400);
    setList((l) => (fails ? markFailed(l, id) : markSent(l, id)));
  }

  return <ChatPanel label={label} messages={list} onSend={send} busyLabel={busyLabel} disabledReason={disabledReason} initialDraft={initialDraft} otherName="Sample assistant" now={SAMPLE_NOW} timeZone={timeZone} />;
}

export function ChatDemo() {
  return (
    <>
      <section aria-labelledby="ch-live">
        <h2 id="ch-live">A conversation you can write in</h2>
        <p className="muted">
          Nobody is on the other end. The replies are made up and written into this page, and nothing you type leaves it. Enter sends and Shift and Enter start a new line. The log follows the newest message until you scroll up to read, and then
          it leaves you where you are and says how many came in below.
        </p>
        <LiveChat />
      </section>

      <section aria-labelledby="ch-states">
        <h2 id="ch-states">The states that are easiest to get wrong</h2>
        <p className="muted">These are made-up conversations too. Send a message, press Retry, or paste something very long to see what each one does.</p>
        <div className="chat-examples">
          <Cell title="Nothing said yet" note="The box says what to do, and Send is off with the reason printed.">
            <Example label="Sample: a conversation with nothing in it" start={[]} />
          </Cell>
          <Cell title="A message that did not send" note="It says so in words and has a Retry of its own. In this sample every send fails, so Retry can be pressed as often as you like.">
            <Example label="Sample: a message that did not send" start={FAILED} fails />
          </Cell>
          <Cell title="The other side is writing" note="The line says it in words, and stays until the app takes it away.">
            <Example label="Sample: the other side is writing" start={TYPING} busyLabel="The assistant is writing" />
          </Cell>
          <Cell title="Writing is off" note="The box, Send and Retry are off, and the reason is printed under the box. The message that did not send cannot be sent again past it.">
            <Example label="Sample: a conversation that is closed" start={CLOSED} disabledReason="This conversation is closed. Start a new one to write again." />
          </Cell>
          <Cell title="A send that does not leave" note="Write something and press Send: in this sample the network is down, the send is refused, and your words are put back in the box with a line that says so.">
            <Example label="Sample: a send that does not leave" start={[]} rejects initialDraft="Can I move my booking to Friday?" />
          </Cell>
          <Cell title="A very long message" note={`Long words break, markup stays as text, the characters that turn a line round are left out, and a draft over ${withCommas(MAX_LENGTH)} characters says how many are too many.`}>
            <Example label="Sample: a very long message" start={LONG} initialDraft={TOO_LONG} />
          </Cell>
          <Cell title="Another time zone" note="The same times, counted in New York: the clock moves and every time says which zone it is in. Without a zone the times are UTC, and say so.">
            <Example label="Sample: times in New York" start={ZONED} timeZone="America/New_York" />
          </Cell>
        </div>
      </section>
    </>
  );
}
