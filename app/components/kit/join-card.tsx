"use client";

// THE CARD A WALK-IN LANDS ON AFTER SCANNING A BUSINESS'S JOIN CODE, and the small mark the owner's list wears for those who came that way. A port of ClickReserv's join pages
// (app/(booking)/book/[slug]/join and its "You are in" page): the business's logo or the round plate of its initials, the one heading "Join {business}", one sentence on what the business will receive,
// a line on privacy, and ONE primary button. lib/join.ts decides every rule (which state, who counts as a person, the words in English and Spanish); this file only shows what it is told.
//
// It is a client part because it holds the two buttons' handlers; it keeps no state of its own and never decides anything:
//   - It never signs anyone in. The signed-out state shows `signIn`, the app's own sign-in (the kit's is components/wallet-sign-in.tsx, the one place a signature is asked for), or a button for
//     `onSignIn`. This file has no key, no wallet and no request.
//   - It never says a person was saved. "You are in" is shown only when the APP says so (`state="joined"`, which the app sets after it recorded the join); pressing Join calls `onJoin` and nothing
//     else. While the app works it passes "joining", and if it could not, `failed` puts the person back on the button with a sentence saying nothing was saved.
//   - A business that is not open (missing, private and mistyped alike) gets one answer, whoever looks.
//   - The business's name is the visitor's to read but not to trust: it sits in <bdi>, so a name written the other way round, or with an override in it, cannot reorder the words around it.
//
// What it is not: not a page (app/join/page.tsx is) and not the list of customers (the app's; `JoinedBadge` is the one piece of it kept here).

import Link from "next/link";
import type { ReactNode } from "react";
import { PRIMARY_OF, joinPersonOf, joinWords, joinedMarkWords, splitAtPlaceholder, type JoinAccount, type JoinState, type JoinWords } from "../../lib/join";
import { printable } from "../../lib/qr";
import { initialsOf } from "../../lib/share";
import { ActionButton } from "../action-button";
import { Icon } from "../icons";

/** A template with a name in it (the business's, or the address the person signed in with), the name wrapped in <bdi> so what is round it keeps its order, whatever the name holds. */
function WithName({ template, name, slot = "business" }: { template: string; name: string; slot?: "business" | "email" }) {
  const parts = splitAtPlaceholder(template, slot);
  if (!parts) return <>{template}</>;
  return (
    <>
      {parts.before}
      <bdi>{name}</bdi>
      {parts.after}
    </>
  );
}

export type JoinCardProps = {
  /** This card's own name on the page: two cards on one page must not share an id. */
  id: string;
  business: string;
  state: JoinState;
  /** The signed-in account, for the line that says who joins (state "signed-in" and "joining"). */
  account?: JoinAccount | null;
  /** The business's logo (a Picture, or any drawn content). Without one, the round plate of its initials. */
  logo?: ReactNode;
  /** The app's sign-in, shown in "signed-out" (the kit's sample passes components/wallet-sign-in.tsx). */
  signIn?: ReactNode;
  /** Or a plain sign-in button: pressed, the app signs the person in. */
  onSignIn?: () => void;
  /** Pressing "Join {business}": the app records the person as a customer, then sets the state to "joined". */
  onJoin?: () => void;
  /** Pressing "Open your account" (a wallet with no email): the app takes the person to where an email is added. */
  onAddEmail?: () => void;
  /** True when the app tried to record the join and could not: nothing was saved. */
  failed?: boolean;
  /** Where "Book now" goes after joining. */
  bookHref?: string;
  /** The business's privacy policy, if the app has one: shown as a link. */
  privacyHref?: string;
  /** Whether this card has the page's one primary action. Default yes; a page that shows several cards (a demo) gives it to one. */
  primary?: boolean;
  /** The heading level: 1 on the join page itself, lower where the card sits inside a page that has its own. */
  as?: "h1" | "h2" | "h3";
  locale?: string;
  words?: JoinWords;
};

export function JoinCard({
  id,
  business,
  state,
  account = null,
  logo,
  signIn,
  onSignIn,
  onJoin,
  onAddEmail,
  failed = false,
  bookHref = "/book",
  privacyHref,
  primary = true,
  as: Heading = "h1",
  locale = "en",
  words = joinWords(locale),
}: JoinCardProps) {
  const titleId = `${id}-title`;
  const person = account ? joinPersonOf(account) : null;
  const plate = logo ?? (
    <span className="join-plate" aria-hidden="true">
      {initialsOf(printable(business)) || "•"}
    </span>
  );
  const wants = PRIMARY_OF[state];
  const heading = state === "joined" ? words.inHeading : state === "not-open" ? words.notOpenHeading : words.heading;

  return (
    <section className="panel join-card" aria-labelledby={titleId} data-state={state} lang={locale}>
      <header className="join-head">
        {state !== "not-open" && <div className="join-logo">{plate}</div>}
        <Heading id={titleId}>{state === "joined" || state === "not-open" ? heading : <WithName template={heading} name={business} />}</Heading>
      </header>

      {state === "not-open" && <p className="lead">{words.notOpenBody}</p>}

      {state === "joined" && (
        <p role="status">
          <WithName template={words.inBody} name={business} />
        </p>
      )}
      {wants === "book" && (
        <p>
          <Link className="btn" data-primary={primary ? "true" : undefined} href={bookHref}>
            {words.bookNow}
          </Link>
        </p>
      )}

      {state !== "joined" && state !== "not-open" && (
        <>
          <p>
            <WithName template={state === "wallet-no-email" ? words.noEmail : state === "signed-out" ? words.what : words.receives} name={business} />
          </p>
          {state !== "wallet-no-email" && (
            <p className="hint">
              {words.privacy}
              {privacyHref && (
                <>
                  {" "}
                  <a href={privacyHref}>{words.privacyLink}</a>
                </>
              )}
            </p>
          )}
        </>
      )}

      {wants === "sign-in" && (
        <div className="join-action">
          {signIn ? (
            <div className={primary ? "pay" : undefined} data-primary={primary ? "true" : undefined}>
              {signIn}
            </div>
          ) : onSignIn ? (
            <ActionButton state="idle" primary={primary} idle={words.signIn} onClick={onSignIn} />
          ) : null}
          <p className="hint">{words.signInHint}</p>
        </div>
      )}

      {wants === "join" && (
        <div className="join-action">
          {person && (
            <p className="muted join-who" dir="auto">
              <WithName template={words.signedInAs} name={person.email} slot="email" />
            </p>
          )}
          <ActionButton
            state={state === "joining" ? "busy" : failed ? "error" : "idle"}
            primary={primary}
            idle={<WithName template={words.joinButton} name={business} />}
            busy={words.joining}
            error={words.tryAgain}
            disabled={state === "joining"}
            onClick={onJoin}
          />
          {failed && state === "signed-in" && (
            <p className="hint" data-kind="error" role="alert">
              {words.failed}
            </p>
          )}
        </div>
      )}

      {wants === "add-email" && (
        <div className="join-action">
          <ActionButton state="idle" primary={primary} idle={words.openAccount} onClick={onAddEmail} />
        </div>
      )}
    </section>
  );
}

/** The mark an owner's customers list wears beside a person who joined at a code: "Joined by QR", with the day when the app knows it. Nothing for a person who did not. */
export function JoinedBadge({ joinedByQrAt, locale = "en", words = joinWords(locale) }: { joinedByQrAt: string | null; locale?: string; words?: JoinWords }) {
  const text = joinedMarkWords(joinedByQrAt, words, locale);
  if (text === null) return null;
  return (
    <span className="chip" data-state="neutral">
      <Icon name="qr" size={14} />
      {text}
    </span>
  );
}
