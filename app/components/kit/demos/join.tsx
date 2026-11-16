"use client";

// THE DEMO OF JOIN BY QR: the page a walk-in lands on after scanning a business's join code, in every state it can be in (signed out, signed in, a wallet with no email, joining, could not join,
// joined, the business not open), in English and Spanish and with a name that tries to break the page; the join code the business itself shows, with the row that lets it take the code away; and
// the owner's list with the "Joined by QR" mark and the filter that shows only those people.
//
// The business and its customers are made up, and every address ends in .example, a name that can never be a real one, so nothing here goes anywhere. Nothing is saved by anything on this page:
// the card never says a person is in until the app tells it so, and the sample plays the app's part with two plain buttons so the three answers (working, saved, could not) can be seen.

import { useState } from "react";
import { WalletSignIn } from "../../wallet-sign-in";
import { JOIN_STATES, joinUrl, joinWords, joinedByQr, type JoinAccount, type JoinAnswer, type JoinListed, type JoinState } from "../../../lib/join";
import { qrCardLine } from "../../../lib/qr";
import { Icon } from "../../icons";
import { JoinCard, JoinedBadge } from "../join-card";
import { Qr } from "../qr";
import { QrActions } from "../qr-actions";
import { Switch } from "../switch";
import { Banner } from "../banner";

/** A made-up business. Its address ends in .example, so a code made from it goes nowhere. */
export const SAMPLE_JOIN_BUSINESS = { name: "Northside Barbers", slug: "northsidebarbers", origin: "https://northside.example" } as const;

/** Where the business's own booking page is: the join code must not point here. */
const BOOKING_PATH = "/book";

const SAMPLE_ACCOUNT: JoinAccount = { email: "Alex.Example@northside.example", name: "Alex Example" };
const WALLET_ACCOUNT: JoinAccount = { email: null };

/** Four made-up customers of the sample business, two of whom joined at the code (the day is when the app recorded it). */
export const SAMPLE_JOIN_CUSTOMERS: readonly (JoinListed & { email: string })[] = [
  { name: "Alex Example", email: "alex@northside.example", joinedByQrAt: "2026-11-03T15:20:00Z" },
  { name: "Sam Example", email: "sam@northside.example", joinedByQrAt: null },
  { name: "Jo Example", email: "jo@northside.example", joinedByQrAt: "2026-11-09T09:05:00Z" },
  { name: "Kim Example", email: "kim@northside.example", joinedByQrAt: null },
];

/** A name written right to left (a barbershop's), and a name that tries to reorder, hide and inject: the card must show both as plain text in their own place. */
const ARABIC_NAME = "حلاقة الحي";
const HOSTILE_NAME = "\u202EsrebraB\u200B <b>Evil</b> & \"Co\" ".concat("X".repeat(60));

const STATE_TITLES: Record<JoinState, string> = {
  "signed-out": "Signed out",
  "signed-in": "Signed in",
  "wallet-no-email": "A wallet with no email",
  joining: "Joining, the app is working",
  joined: "Joined, the app recorded it",
  "not-open": "The business is not open",
};

const Cell = ({ title, children }: { title: string; children: React.ReactNode }) => (
  <div className="demo-cell">
    <h3>{title}</h3>
    {children}
  </div>
);

/**
 * One card of the sample page. `answer` is what the pretend app last said; the buttons under a card that is working are the app's part, played by hand, so that "joined" can only appear after the
 * app said it. The page is the card's parent, so the card itself keeps no state.
 */
export function JoinSample({ state: first, business = SAMPLE_JOIN_BUSINESS.name, locale = "en", as = "h1", id = "join-sample", primary = true }: { state: JoinState; business?: string; locale?: string; as?: "h1" | "h2" | "h3"; id?: string; primary?: boolean }) {
  const [answer, setAnswer] = useState<JoinAnswer>("none");
  const [pressed, setPressed] = useState(false);
  const base: JoinState = first;
  const state: JoinState = base === "signed-in" ? (answer === "joined" ? "joined" : answer === "joining" ? "joining" : "signed-in") : base;
  const account = state === "wallet-no-email" ? WALLET_ACCOUNT : SAMPLE_ACCOUNT;
  const working = base === "signed-in" && answer === "joining";
  return (
    <>
      <JoinCard
        id={id}
        as={as}
        business={business}
        state={state}
        account={state === "signed-out" || state === "not-open" ? null : account}
        failed={answer === "failed"}
        primary={primary}
        locale={locale}
        signIn={state === "signed-out" ? <WalletSignIn /> : undefined}
        onJoin={() => {
          setPressed(true);
          setAnswer("joining");
        }}
        onAddEmail={() => setPressed(true)}
      />
      {working && (
        <p className="join-sample-app" role="group" aria-label="The sample plays the app">
          <span className="muted">In your app, this answer comes from the app. Here you give it:</span>
          <button type="button" onClick={() => setAnswer("joined")}>
            It recorded the join
          </button>
          <button type="button" onClick={() => setAnswer("failed")}>
            It could not
          </button>
        </p>
      )}
      {pressed && !working && base !== "joined" && (
        <p className="hint" role="status">
          The button was pressed. In your app, onJoin or onAddEmail records the person or opens the account page; this sample saves nothing.
        </p>
      )}
    </>
  );
}

function OwnersList() {
  const [onlyQr, setOnlyQr] = useState(false);
  const rows = onlyQr ? joinedByQr(SAMPLE_JOIN_CUSTOMERS) : SAMPLE_JOIN_CUSTOMERS;
  const words = joinWords("en");
  return (
    <>
      <div className="field">
        <Switch checked={onlyQr} onChange={setOnlyQr}>
          {words.filterLabel}
        </Switch>
        {onlyQr && (
          <p className="hint" role="status">
            {words.filterNote}
          </p>
        )}
      </div>
      <ul className="join-list" aria-label="Customers">
        {rows.map((c) => (
          <li key={c.email}>
            <span className="join-list-name" dir="auto">
              {c.name}
            </span>
            <span className="muted join-list-email" dir="ltr">
              {c.email}
            </span>
            <JoinedBadge joinedByQrAt={c.joinedByQrAt} />
          </li>
        ))}
      </ul>
    </>
  );
}

export function JoinDemo() {
  const code = joinUrl(SAMPLE_JOIN_BUSINESS.origin, SAMPLE_JOIN_BUSINESS.slug) ?? "";
  const none = joinWords("en");
  return (
    <>
      <p className="muted" role="note">
        The business, its customers and its addresses are made up. An address here ends in .example, which nobody owns, so scanning a code on this page goes nowhere. Nothing on this page is saved.
      </p>

      <section className="panel" aria-labelledby="join-states">
        <h2 id="join-states">What a walk-in sees, in every state</h2>
        <p className="muted">
          One heading, one sentence on what the business will receive, a line on privacy, and one button. The card says a person is in only when the app tells it so, and a business that is missing, private or mistyped
          gets one answer, so a stranger learns nothing.
        </p>
        <div className="demo-grid" data-wide>
          {JOIN_STATES.filter((s) => s !== "joining").map((s, i) => (
            <Cell key={s} title={STATE_TITLES[s]}>
              <JoinSample state={s} as="h3" id={`join-${s}`} primary={i === 0} />
            </Cell>
          ))}
          <Cell title={STATE_TITLES.joining}>
            <JoinCard id="join-working" as="h3" business={SAMPLE_JOIN_BUSINESS.name} state="joining" account={SAMPLE_ACCOUNT} primary={false} />
          </Cell>
          <Cell title="The app could not save it">
            <JoinCard id="join-failed" as="h3" business={SAMPLE_JOIN_BUSINESS.name} state="signed-in" account={SAMPLE_ACCOUNT} failed primary={false} />
          </Cell>
        </div>
      </section>

      <section className="panel" aria-labelledby="join-words">
        <h2 id="join-words">Other languages and hostile names</h2>
        <p className="muted">The words come as props, in English and Spanish where ClickReserv has them. A name is shown as text in its own place: written right to left, or trying to reorder and inject, it changes nothing round it.</p>
        <div className="demo-grid" data-wide>
          <Cell title="Spanish">
            <JoinCard id="join-es" as="h3" business="Barbería del Norte" state="signed-in" account={SAMPLE_ACCOUNT} locale="es" primary={false} />
          </Cell>
          <Cell title="A name written right to left">
            <JoinCard id="join-ar" as="h3" business={ARABIC_NAME} state="signed-in" account={SAMPLE_ACCOUNT} primary={false} />
          </Cell>
          <Cell title="A name with an override and HTML in it">
            <JoinCard id="join-hostile" as="h3" business={HOSTILE_NAME} state="joined" primary={false} />
          </Cell>
        </div>
      </section>

      <section className="panel" aria-labelledby="join-code">
        <h2 id="join-code">The code the business shows at the counter</h2>
        <p className="muted">
          It holds the join page of the business, marked ?ref=qr so the business can count scans, and it is never the booking link ({BOOKING_PATH}, which carries the same mark but sits at another path). The row under it
          saves the code, shows it full screen to hold up, and prints the card with &ldquo;{qrCardLine("join", "en")}&rdquo; under the code.
        </p>
        <Qr value={code} label={`Join code for ${SAMPLE_JOIN_BUSINESS.name}`} detail={false} />
        <QrActions id="join-code-row" value={code} label={`Join code for ${SAMPLE_JOIN_BUSINESS.name}`} name={SAMPLE_JOIN_BUSINESS.name} slug={SAMPLE_JOIN_BUSINESS.slug} kind="join" preview primary={false} />
      </section>

      <section className="panel" aria-labelledby="join-list">
        <h2 id="join-list">The owner's customers, with the mark</h2>
        <p className="muted">
          <Icon name="qr" size={14} /> A person who joined at the code wears &ldquo;Joined by QR&rdquo;, with the day the app recorded. The owner can show only those people.
        </p>
        <OwnersList />
        <h3>When nobody has joined yet</h3>
        <Banner tone="info" title={none.noJoinedYet}>
          {none.noJoinedHint}
        </Banner>
      </section>
    </>
  );
}
