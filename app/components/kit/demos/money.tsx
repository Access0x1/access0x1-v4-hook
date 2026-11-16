// THE DEMOS OF MONEY AND DATA: the receipt, with every way a lookup can end. The sample payment is marked as read from no chain; the page that shows
// a real one (app/receipt/page.tsx) reads it from the network.

import { LOOKUP_WORDS } from "../../../lib/receipt";
import { SAMPLE_RECEIPT } from "../../../lib/sample";
import { Icon } from "../../icons";
import { ReceiptCard } from "../receipt-card";

const TITLES: Record<keyof typeof LOOKUP_WORDS, string> = {
  failed: "The transaction failed",
  "not-a-payment": "Not a payment through this router",
  "not-found": "No such transaction",
  unreadable: "The network did not answer",
};

export function ReceiptDemo() {
  return (
    <>
      <section aria-labelledby="rc-ok">
        <h2 id="rc-ok">A payment, as the chain says it</h2>
        <p className="muted">
          The amount, who paid, what the router kept and what the merchant received (they add up to what was paid), when, on which network, and the transaction. Download makes a file in
          your browser, Share uses your phone&apos;s share sheet, and Print leaves only the receipt on the page.
        </p>
        <ReceiptCard receipt={SAMPLE_RECEIPT} />
      </section>
      <section className="panel" aria-labelledby="rc-no">
        <h2 id="rc-no">When it is not a payment</h2>
        <p className="muted">Each way a lookup can end has its own words, and none of them says &ldquo;paid&rdquo;. A receipt is true, or it says it is not.</p>
        <div className="demo-grid">
          {(Object.keys(LOOKUP_WORDS) as (keyof typeof LOOKUP_WORDS)[]).map((kind) => (
            <div key={kind} className="demo-cell">
              <h3>{TITLES[kind]}</h3>
              <div className="empty">
                <span className="tile">
                  <Icon name="alert" size={22} />
                </span>
                <p>
                  <strong>{LOOKUP_WORDS[kind].title}</strong>
                </p>
                <p className="muted">{LOOKUP_WORDS[kind].detail}</p>
              </div>
            </div>
          ))}
        </div>
      </section>
    </>
  );
}
