// BRING SOMEONE, GET A MONTH FREE: the card a business owner sees (their own link, the ways to send it, and where each business they brought stands), and the page the person they send
// it to lands on. A port of ClickReserv's Billing card and its invited page (lib/refer.ts says the rule and has the words; nothing here keeps a count or moves money: the app credits the free
// month on its own bill, and this card only says what the app's own numbers are). No hooks, so it renders on the server; the share bar and the copy button are the client parts inside it.
//
// Where a business stands is said in words and drawn as one dot for each month it needs to pay, filled for each it has: never colour alone, never a bare number.

import { REFERRAL_TERMS, fromSlug, referralCard, referralLines, referralLink, referralWords, say, statusOf, statusWords, type InvitedWords, type ReferralTerms, type Referred } from "../../lib/refer";
import { shareWords } from "../../lib/share";
import { CopyField } from "./copy-field";
import { Icon } from "../icons";
import { Banner } from "./banner";
import { ShareBar } from "./share";

export type ReferCardProps = {
  /** This card's own name on the page: two cards on one page must not share the ids their label and title hang from. */
  id?: string;
  /** The level of the card's title: 2 under a page's own title, 3 inside a section that has a second-level heading of its own. */
  headingLevel?: 2 | 3;
  /** The customer address of the app, with its scheme ("https://app.example"). */
  origin: string;
  /** The business's own slug: the link is made from it. A value that is not a slug gives no link, and says why. */
  slug: string;
  /** The businesses that came by the link, with the months each has paid (the app's own count). */
  referred: readonly Referred[];
  terms?: ReferralTerms;
  locale?: string;
};

/** One dot for each month a brought business needs to pay, filled for each it has paid. The words beside it say the same: this is the picture of them. */
function Dots({ paid, needed, label }: { paid: number; needed: number; label: string }) {
  return (
    <span className="refer-dots" role="img" aria-label={label}>
      {Array.from({ length: needed }, (_, i) => (
        <span key={i} data-on={i < paid ? "true" : undefined} />
      ))}
    </span>
  );
}

export function ReferCard({ id = "refer", headingLevel = 2, origin, slug, referred, terms = REFERRAL_TERMS, locale = "en" }: ReferCardProps) {
  const t = referralWords(locale);
  const valid = fromSlug(slug);
  const link = valid ? referralLink(origin, valid, terms) : null;
  const card = referralCard(referred, terms);
  const lines = referralLines(card, t, terms);
  const Heading = headingLevel === 2 ? "h2" : "h3";
  return (
    <section className="panel refer-card" aria-labelledby={`${id}-title`}>
      <Heading id={`${id}-title`}>{t.title}</Heading>
      <p className="muted">{say(t.text, terms)}</p>

      {link ? (
        <>
          <CopyField id={`${id}-link`} label={t.linkLabel} value={link} copyLabel={t.copy} />
          <ShareBar text={t.shareText} link={link} subject={t.title} label={t.title} copy={false} words={shareWords(locale)} />
        </>
      ) : (
        <Banner tone="info" title="Your link comes with your address">
          It is ready as soon as your business has an address of its own: 3 to 30 letters and digits, not only digits.
        </Banner>
      )}

      <p className="refer-line">
        <Icon name="user" size={16} />
        <span>{lines.came}</span>
      </p>
      {lines.earned && (
        <p className="refer-line" data-earned={card.earned > 0 ? "true" : undefined}>
          <Icon name={card.earned > 0 ? "check" : "clock"} size={16} />
          <span>{lines.earned}</span>
        </p>
      )}

      {referred.length > 0 && (
        <ul className="refer-list" aria-label="Businesses that came by your link">
          {referred.map((r) => {
            const status = statusOf(r.paidMonths, terms);
            const words = statusWords(status, terms);
            return (
              <li key={r.name} data-state={status.state}>
                <strong>{r.name}</strong>
                <span className="muted">{words}</span>
                <Dots paid={Math.min(status.paid, status.needed)} needed={status.needed} label={`${Math.min(status.paid, status.needed)} of ${status.needed} months paid`} />
              </li>
            );
          })}
        </ul>
      )}
    </section>
  );
}

/**
 * The page a visitor lands on after following a link: who it is for, what happens next in three steps, the one button, and a note that the invitation is saved. `words` are the page's
 * (lib/refer.ts INVITED_WORDS_EN with the brand filled in); `cta` is where the button goes, left to the app (it signs the visitor in first).
 */
export function InvitedLanding({ words, brand, code, href }: { words: InvitedWords; brand: string; code: string | null; href: string }) {
  const fill = (text: string) => text.replace(/\{brand\}/g, brand).replace(/\{code\}/g, code ?? "");
  const steps = [
    { title: words.step1Title, text: words.step1Text },
    { title: words.step2Title, text: words.step2Text },
    { title: words.step3Title, text: words.step3Text },
  ];
  return (
    <section className="invited" aria-labelledby="invited-title">
      <p className="invited-eyebrow">{words.eyebrow}</p>
      <h2 id="invited-title">{fill(words.title)}</h2>
      <p className="lead">{fill(words.lead)}</p>
      <p>
        <a className="btn" data-primary="true" href={href}>
          {words.cta}
          <Icon name="arrow" size={18} />
        </a>
      </p>
      <p className="hint">{words.ctaNote}</p>
      {code && (
        <p className="refer-line">
          <Icon name="check" size={16} />
          <span>{fill(words.code)}</span>
        </p>
      )}
      <h3>{words.stepsTitle}</h3>
      <ol className="invited-steps">
        {steps.map((step) => (
          <li key={step.title}>
            <strong>{step.title}</strong>
            <span className="muted">{step.text}</span>
          </li>
        ))}
      </ol>
    </section>
  );
}
