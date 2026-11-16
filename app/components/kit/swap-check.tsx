// WHAT PAYING IN ANOTHER TOKEN WOULD COST, said the way it is true. One card for a price check (lib/uniswap.ts): it says first, in a line of its own, that this is a price and
// not a payment; then what the check found in one sentence; then a line for EVERY pool that was asked, with a word as well as a mark (never colour alone), because a pool that was
// left out of a summary is a pool nobody can argue with; then what the price was checked against. A pool that disagrees with Chainlink is said to be not used, with its number.
// No hooks, so it renders on the server. The data comes in by props; the app reads it.

import { describePriceCheck, oracleWords, venueWords, type PriceCheck, type SwapVenue, type Verdict } from "../../lib/uniswap";
import { Icon } from "../icons";

const VERDICT_WORDS: Record<Verdict, string> = { agrees: "Agrees", disagrees: "Far apart", "no-pool": "No pool", "no-oracle": "Unchecked", unread: "Not read" };
const TONE_MARK = { ok: "check", unknown: "alert", muted: "clock" } as const;

export function PriceCheckCard({ check, venue, symbol = "ETH", title = "Pay with another token" }: { check: PriceCheck; venue?: SwapVenue; symbol?: string; title?: string }) {
  const described = describePriceCheck(check, symbol);
  const good = check.verdict === "agrees";
  return (
    <article className="panel pricecheck" data-verdict={check.verdict} aria-label={title}>
      <header>
        <h3>{title}</h3>
        <span className="chip" data-state={good ? "ok" : "unknown"}>
          <Icon name={good ? "check" : "alert"} size={14} />
          {VERDICT_WORDS[check.verdict]}
        </span>
      </header>
      <p className="pricecheck-note">
        <strong>A price, not a payment.</strong> {venue ? venueWords(venue) : "Nothing here sends a transaction."}
      </p>
      <p className="pricecheck-headline">{described.headline}</p>
      <ul className="pool-lines" aria-label="Each pool that was asked">
        {described.rows.map((row) => (
          <li key={row.fee}>
            <span className="chip" data-state={row.tone}>
              <Icon name={TONE_MARK[row.tone]} size={14} />
              {row.tag}
            </span>
            <span>{row.text}</span>
          </li>
        ))}
      </ul>
      <p className="hint">Checked against {oracleWords(check.oracle)}.</p>
    </article>
  );
}
