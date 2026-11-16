"use client";

// THE DEMO OF SENDING A LINK: the ways people already send one (WhatsApp first), a chat with one number with the first message ready, and which web address may be shared. It is shown in the states that
// are easiest to get wrong (a number that is not a number, an address that may not be shared). The business is made up: its addresses end in .example, a name that can never be a real one, so nothing
// here goes anywhere. A share link opens another site only when the person presses it.

import { useState } from "react";
import { SAMPLE_POST_PARTS } from "../../../lib/sample";
import { LINK_PROBLEM_WORDS, internationalDigits, linkProblem, shareableLink, whatsappChatLink } from "../../../lib/share";
import { ShareBar } from "../share";

/** A chat with one WhatsApp number, with the first message ready: what Colmado does for ordering by message. Try a number that is not one. */
function ChatTry() {
  const [phone, setPhone] = useState("+1 555 010 0123");
  const [message, setMessage] = useState("Hi! I'd like 2 lb of rice and a 6-pack, please.");
  const typed = phone.trim() !== "";
  const digits = internationalDigits(phone);
  const href = digits ? whatsappChatLink(phone, message) : null;
  const wrongNumber = typed && !digits;
  const tooLong = digits !== null && href === null;
  return (
    <>
      <div className="field">
        <label htmlFor="chat-phone">WhatsApp number</label>
        <input id="chat-phone" type="tel" inputMode="tel" autoComplete="off" value={phone} aria-invalid={wrongNumber ? "true" : undefined} aria-describedby="chat-phone-hint" onChange={(e) => setPhone(e.target.value)} />
        <p id="chat-phone-hint" className="hint" data-kind={wrongNumber ? "error" : undefined}>
          {!typed ? "With the country code, for example +1 555 010 0123." : digits ? `Opens a chat with +${digits}.` : "That is not an international number: 7 to 15 digits, the first not a zero, and a plus only at the start."}
        </p>
      </div>
      <div className="field">
        <label htmlFor="chat-message">First message</label>
        <textarea id="chat-message" rows={3} value={message} aria-describedby="chat-message-hint" onChange={(e) => setMessage(e.target.value)} />
        <p id="chat-message-hint" className="hint" data-kind={tooLong ? "error" : undefined}>
          {tooLong ? "That message is too long to put in a link." : "It is ready in the chat. The person only presses send."}
        </p>
      </div>
      <p>
        {href ? (
          <a className="btn" href={href} target="_blank" rel="noopener noreferrer">
            Message on WhatsApp
            <span className="sr-only"> (opens WhatsApp in a new tab)</span>
          </a>
        ) : (
          <button type="button" disabled>
            Message on WhatsApp
          </button>
        )}
      </p>
    </>
  );
}

/** A web address a business may put on a post or in a message: the whole address, https, and each reason it is not said in words. */
function LinkTry() {
  const [text, setText] = useState("https://samplebarbers.example/book");
  const problem = linkProblem(text);
  const shared = shareableLink(text);
  return (
    <div className="field">
      <label htmlFor="link-try">Address to share</label>
      <input id="link-try" type="text" inputMode="url" autoComplete="off" spellCheck={false} value={text} aria-invalid={problem && problem !== "empty" ? "true" : undefined} aria-describedby="link-try-hint" onChange={(e) => setText(e.target.value)} />
      <p id="link-try-hint" className="hint" data-kind={problem === null ? "ok" : problem === "empty" ? undefined : "error"}>
        {problem === null ? `This address may be shared: ${shared}` : LINK_PROBLEM_WORDS[problem]}
      </p>
    </div>
  );
}

export function ShareDemo() {
  return (
    <>
      <section className="panel" aria-labelledby="sh-send">
        <h2 id="sh-send">Send a link the way people already do</h2>
        <p className="muted">
          WhatsApp, a text message, an email, the phone&apos;s own share sheet where it has one, and a link to copy: four in view and the rest one press further in. Each is a plain link the person presses. This page sends nothing and
          loads nothing from any of them.
        </p>
        <ShareBar text="Book your visit at Sample Barbers" link={SAMPLE_POST_PARTS.link} subject="Sample Barbers" label="Send the booking link" />
      </section>

      <section className="panel" aria-labelledby="sh-chat">
        <h2 id="sh-chat">A chat with one number, with the first message ready</h2>
        <p className="muted">For a business that takes orders by message: the customer presses one button and lands in a WhatsApp chat with your number and the words already typed. The number is checked first, so a wrong one never makes a link.</p>
        <ChatTry />
      </section>

      <section className="panel" aria-labelledby="sh-link">
        <h2 id="sh-link">Which addresses may be shared</h2>
        <p className="muted">Only a whole https address with a real website name, no name and password in it. Anything else is not shared, and the reason is said in words.</p>
        <LinkTry />
      </section>
    </>
  );
}
