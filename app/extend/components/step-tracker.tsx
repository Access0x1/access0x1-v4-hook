"use client";

// THE PATH, DRAWN: five large cards (each at least 48 px tall, extend/look.css .track), the current one marked, and one line that says which
// step this is. Done, current and next come from journey.ts, from real reads only. Where the page's one primary button does the current step
// (`primaryDoes`), the current card is not a second button: the primary below it is the press. Every other step that is not done is a card
// that leads to where it is done.

import { coinWords, type CoinLink } from "../coins";
import { EXIT_HREF } from "./frame";
import { NetA } from "./net-link";
import { at } from "./site";
import { STEPS, currentStep, stepStates, type JourneyReads, type StepNo } from "../journey";
import type { PoolView } from "../pool-view";

const WORD = { done: "Done", current: "Now", next: null } as const;

/** Where to get the pool's two coins for free (coins.ts: test coins of no value, each link opened and read): step 2's links, for the
 *  network of the record the step is drawn for (`chain`). On Base, Unichain and Ethereum the coins are real money and there are none, so
 *  step 2 leads to the money page's notes on the two coins. */
export function freeCoinLinks(view: Pick<PoolView, "key" | "token0" | "token1">, chain: { chainId: number; chainName: string }): CoinLink[] {
  return [...coinWords(view.key.currency0, view.token0.value.symbol, chain).get, ...coinWords(view.key.currency1, view.token1.value.symbol, chain).get];
}

export function StepTracker({ reads, connect, primaryDoes = [], coinLinks = [] }: { reads: JourneyReads; connect?: () => void; primaryDoes?: StepNo[]; coinLinks?: CoinLink[] }) {
  const current = currentStep(reads);
  const states = stepStates(current);
  const where = (n: StepNo): string | null => {
    if (n === 2) return current === 2 && coinLinks.length > 0 ? "#get-coins" : at("/money/#coins");
    if (n === 3 || n === 4) return at("/money/");
    if (n === 5) return EXIT_HREF;
    return null;
  };
  return (
    <nav className="track-wrap" aria-label="Your path">
      <ol className="track">
        {STEPS.map((label, i) => {
          const n = (i + 1) as StepNo;
          const state = states[i];
          const body = (
            <>
              <span className="track-no" aria-hidden="true">
                {state === "done" ? "✓" : n}
              </span>
              <span className="track-label">{label}</span>
              {WORD[state] && <span className="track-state">{WORD[state]}</span>}
            </>
          );
          const plain = state === "done" || (state === "current" && primaryDoes.includes(n));
          const href = where(n);
          return (
            <li key={label} data-state={state} aria-current={state === "current" ? "step" : undefined}>
              {plain ? (
                <span className="track-card">{body}</span>
              ) : n === 1 && connect ? (
                <button type="button" className="track-card" onClick={connect}>
                  {body}
                </button>
              ) : href ? (
                <NetA className="track-card" href={href}>
                  {body}
                </NetA>
              ) : (
                <span className="track-card">{body}</span>
              )}
            </li>
          );
        })}
      </ol>
      <p className="track-line">
        {`Step ${current} of ${STEPS.length}`}
      </p>
      {current === 2 && coinLinks.length > 0 && (
        <p id="get-coins" className="action-row">
          {coinLinks.map((l) => (
            <a key={l.href} className="btn" href={l.href} target="_blank" rel="noopener noreferrer">
              {l.label}
            </a>
          ))}
        </p>
      )}
    </nav>
  );
}
