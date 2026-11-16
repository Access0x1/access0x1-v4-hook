// THE DEMO OF THE QR CODE: a short link, the four levels of repair on the same link side by side, a long text close to the most a code can hold, a text with letters outside A to Z, and the two texts that
// cannot be made into a code (one byte too long, and none at all), each with the words it holds printed under it. Every text here is made up, and the link is on ".example", which nobody owns, so
// scanning a code on this page goes nowhere. The numbers in the sentences (bytes, characters, the most a level holds) are worked out by the same functions the codes are made with, not typed in.

import type { ReactNode } from "react";
import { QR_BYTE_CAPACITY, QR_LEVELS, QR_MAX_VERSION, qrByteLength, withScanMark } from "../../../lib/qr";
import { joinUrl } from "../../../lib/join";
import { Qr } from "../qr";
import { QrActions } from "../qr-actions";

const Cell = ({ title, children }: { title: string; children: ReactNode }) => (
  <div className="demo-cell">
    <h3>{title}</h3>
    {children}
  </div>
);

const SHORT_LINK = "go.example/q7";
const MOST_AT_M = QR_BYTE_CAPACITY.M[QR_MAX_VERSION - 1];
const WORDS = ["sample", "words", "for", "the", "demo", "fill", "the", "code", "nearly", "to", "the", "most", "it", "can", "hold"];

/** Plain ASCII words with one space between, never more than `bytes` bytes (in ASCII a letter is a byte), so the code made from it is nearly full. */
function wordsUpTo(bytes: number): string {
  let text = WORDS[0];
  for (let i = 1; ; i++) {
    const next = `${text} ${WORDS[i % WORDS.length]}`;
    if (next.length > bytes) return text;
    text = next;
  }
}

const LONG_TEXT = wordsUpTo(MOST_AT_M - 6);
const NOT_LATIN = "Café, naïve, 日本語, 한국어, 😀";
/** Made-up businesses for the take-away row. Every address ends in .example, a name that can never be a real one, so a code made from one goes nowhere. */
const SHOP = { name: "Northside Barbers", slug: "northsidebarbers", origin: "https://northside.example" } as const;
const STORE = { name: "Tienda La Esquina", slug: "laesquina", origin: "https://laesquina.example" } as const;
const BOOKING_LINK = withScanMark(`${SHOP.origin}/book?service=cut`);
const ORDER_LINK = withScanMark(`${STORE.origin}/s/${STORE.slug}`);
const JOIN_LINK = joinUrl(SHOP.origin, SHOP.slug) ?? "";
const LONG_NAME = "The Very Long Named Barbershop and Beauty Salon of the Northside Neighbourhood Association Incorporated";
const characters = (text: string): number => [...text].length;

export function QrDemo() {
  return (
    <>
      <p className="muted" role="note">
        The links and texts on this page are made up. A link here is on .example, which nobody owns, so scanning one goes nowhere.
      </p>
      <section className="panel" aria-labelledby="qr-short">
        <h2 id="qr-short">A short link</h2>
        <p className="muted">
          The smallest code that holds the text, at the usual repair level. The words it holds are printed under it, because a code is a link nobody can read, and a person who cannot scan it can still type them.
        </p>
        <Qr value={SHORT_LINK} label="Menu for table 12" />
      </section>
      <section className="panel" aria-labelledby="qr-levels">
        <h2 id="qr-levels">The same link at four levels of repair</h2>
        <p className="muted">A higher level can lose more of the code and still be read, and it costs room: the size of each code is printed under it.</p>
        <div className="qr-row">
          {QR_LEVELS.map((level) => (
            <Qr key={level} value={SHORT_LINK} label={`Same link, level ${level}`} ecc={level} />
          ))}
        </div>
      </section>
      <section className="panel" aria-labelledby="qr-long">
        <h2 id="qr-long">A long text, nearly the most a code can hold</h2>
        <p className="muted">
          This text is {qrByteLength(LONG_TEXT)} bytes and level M holds {MOST_AT_M} at the most, which takes the biggest code made here (version {QR_MAX_VERSION}). A code is never cut short to make a text fit.
        </p>
        <Qr value={LONG_TEXT} label="A long made-up text" />
      </section>
      <section className="panel" aria-labelledby="qr-letters">
        <h2 id="qr-letters">Letters that are not A to Z</h2>
        <p className="muted">
          A code is counted in bytes, and a letter with an accent, a character from another script or an emoji takes two to four. This text is {characters(NOT_LATIN)} characters and {qrByteLength(NOT_LATIN)} bytes, and the
          code holds those {qrByteLength(NOT_LATIN)} bytes exactly.
        </p>
        <Qr value={NOT_LATIN} label="Made-up text in other scripts" />
      </section>
      <section className="panel" aria-labelledby="qr-none">
        <h2 id="qr-none">When no code can be made</h2>
        <p className="muted">Nothing is drawn, and a notice says why in plain words. A text that does not fit is refused with its size and the most that fits; it is never cut.</p>
        <div className="qr-notes">
          <Cell title="One byte too long">
            <Qr value={"x".repeat(MOST_AT_M + 1)} label="A text one byte over" />
          </Cell>
          <Cell title="No text at all">
            <Qr value="" label="An empty text" />
          </Cell>
        </div>
      </section>
      <section className="panel" aria-labelledby="qr-away">
        <h2 id="qr-away">Taking a code away</h2>
        <p className="muted">
          A business needs its code on the counter, in the window and on a flier. The row under a code saves it as a file (SVG, the one to print big), saves it as a picture (PNG), shows it full screen to hold up to a
          phone, and prints a card with the name over the code. Everything is made in this browser, in black on white like the code, and nothing is sent anywhere. The link in the code carries ?ref=qr, the mark that lets the
          business count visits that began at a code; the words under the code still print exactly what it holds.
        </p>
        <div className="qr-away-grid">
          <Cell title="A booking code, in English">
            <Qr value={BOOKING_LINK} label={`Booking code for ${SHOP.name}`} detail={false} />
            <QrActions id="qr-booking" value={BOOKING_LINK} label={`Booking code for ${SHOP.name}`} name={SHOP.name} slug={SHOP.slug} kind="book" preview />
          </Cell>
          <Cell title="An order code, in Spanish">
            <Qr value={ORDER_LINK} label={`Código de pedidos de ${STORE.name}`} detail={false} />
            <QrActions id="qr-order" value={ORDER_LINK} label={`Código de pedidos de ${STORE.name}`} name={STORE.name} slug={STORE.slug} kind="order" locale="es" preview primary={false} />
          </Cell>
          <Cell title="A join code, with a name too long for the card">
            <Qr value={JOIN_LINK} label={`Join code for ${LONG_NAME}`} detail={false} />
            <QrActions id="qr-long-name" value={JOIN_LINK} label={`Join code for ${LONG_NAME}`} name={LONG_NAME} slug={SHOP.slug} kind="join" preview primary={false} />
          </Cell>
        </div>
        <h3>A text too long to be a code</h3>
        <p className="muted">It gets the refusal and no row of buttons: there is nothing to save.</p>
        <Qr value={"x".repeat(MOST_AT_M + 1)} label="A text one byte over" />
        <QrActions id="qr-away-too-long" value={"x".repeat(MOST_AT_M + 1)} label="A text one byte over" name="Nobody" slug="nobody" kind="book" primary={false} />
      </section>
    </>
  );
}
