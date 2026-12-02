// THE CARD PEOPLE SEND: the shape of a shop's offer card (a tag, one big number, what it means, a value to copy, a way to send it, the small print), filled with
// Mandate's own facts. The big number is the fee a swap pays right now, read from the chain; with no reading it says so and shows nothing invented. No hooks, so it
// renders on the server; the copy button and the share bar are the client parts inside it.

import { CopyField } from "../../components/kit/copy-field";
import { SampleTag } from "../../components/kit/sample-tag";
import { ShareBar } from "../../components/kit/share";
import { at } from "./site";
import { NetA } from "./net-link";

export type Offer = {
  /** "ETH/USDC", or "" before the pool is read (the title then names no pair). */
  pair: string;
  /** The fee a swap pays now, as a percent ("0.05%"), or null when there is no reading. */
  fee: string | null;
  /** The chain the pool lives on ("Unichain Sepolia"). */
  chainName: string;
  /** True on the test network (deployment.ts isTestChain): only then does the card say "test pool" and "test coins"; on Base, Unichain and
   *  Ethereum it says real money. */
  test: boolean;
  /** True when the numbers are the sample, not a reading. */
  sample: boolean;
  /** The link that goes out. */
  link: string;
  /** The words that go out with it. */
  text: string;
};

export function OfferCard({ offer }: { offer: Offer }) {
  const { pair, fee, chainName, test, sample, link, text } = offer;
  return (
    <section className="panel stack offer-card" aria-labelledby="offer-title">
      <p className="offer-top">
        <span className="chip" data-state="neutral">
          {test ? "Test pool" : "Real money"} · {chainName}
        </span>
        {sample && <SampleTag />}
      </p>
      <h2 id="offer-title">{pair ? `Access0x1 Hook ${pair} pool` : "Access0x1 Hook pool"}</h2>
      {fee ? (
        <p className="offer-number">
          <strong>{fee}</strong>
          <span className="muted"> a swap pays now, to the pool&apos;s members</span>
        </p>
      ) : (
        <p className="muted">The fee a swap pays shows here once the pool is read from the chain.</p>
      )}
      <ul className="offer-points">
        <li>The range follows Chainlink&apos;s price.</li>
        <li>Your money comes out whenever you ask. No price, no permission.</li>
        <li>A curator can move the range and earns only a share of gains. A curator can never take the coins.</li>
      </ul>
      <CopyField id="offer-link" label="Your link to send" value={link} copyLabel="Copy" done="Copied." />
      <ShareBar text={text} link={link} subject="Access0x1 Hook" label="Send the hook" copy={false} />
      <p className="offer-try">
        <NetA className="btn" href={at("/money/")}>
          Try the hook
        </NetA>
      </p>
      <p className="muted">
        <NetA href={at("/share/")}>Make a QR code, a printed card or an Instagram picture</NetA>, or a link that opens Put money in or Withdraw my money.
      </p>
      <p className="muted offer-small">
        {test
          ? `A test pool on ${chainName}: test coins only, nothing here has a price outside it. What you take out is worth what the two coins are worth then.`
          : `Real money on ${chainName}. What you take out is worth what the two coins are worth then.`}
      </p>
    </section>
  );
}
