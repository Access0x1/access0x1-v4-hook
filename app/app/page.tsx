import Link from "next/link";
import { createPublicClient, http } from "viem";
import { Access0x1Pay } from "../components/access0x1-pay";
import { Icon } from "../components/icons";
import { PayQuote } from "../components/pay-quote";
import { chain, merchantId, record, rpcUrl } from "../lib/chain";
import { payNote } from "../lib/copy";
import { platformFeeBps } from "../lib/kit/code";
import type { ReadClient } from "../lib/record";

export const dynamic = "force-dynamic";

const PRICE_USD = 1;

/** The router's platform fee as it reads now, or null when it cannot be read in time (the note then says no number rather than a wrong one). */
async function readFee(): Promise<number | null> {
  try {
    const reader = createPublicClient({ chain, transport: http(rpcUrl, { timeout: 1500, retryCount: 0 }) });
    return await platformFeeBps(reader as unknown as ReadClient, record);
  } catch {
    return null;
  }
}

// PAY: a price in dollars, paid in USDC through the router, one transaction. The most used page, so it is the first one, and its single
// primary action is the biggest thing on it. One narrow card, laid out the way a swap card is (a header, what you pay, an arrow, what the
// merchant receives, one line of rate that opens into the working and the exact calls, and the one thing to press), in the order a payment is
// read. What happens to the money is said under the button from what the record and the router say (lib/copy.ts), never from memory:
// whether it waits in a lane for the merchant to claim, and the fee it takes first.
export default async function Pay() {
  const id = merchantId();
  const feeBps = id ? await readFee() : null;
  const note = id ? payNote({ lanes: Boolean(record.lanes?.address), feeBps }) : "";
  return (
    <div className="narrow">
      <h1>Pay</h1>
      <p className="lead">A price in dollars, paid in USDC. Exactly what your wallet will be asked is shown before it is asked.</p>
      {id ? (
        <section className="panel checkout" data-focus="true" aria-label="Checkout">
          <header className="swap-head">
            <span className="tile" aria-hidden="true">
              <Icon name="store" size={20} />
            </span>
            <span className="swap-who">
              <strong>
                Merchant <span className="num">{id.toString()}</span>
              </strong>
              <span className="muted">Pays in USDC</span>
            </span>
            <span className="chip" data-state="neutral">
              {record.name} · a test network
            </span>
          </header>
          <PayQuote merchantId={id.toString()} usd={PRICE_USD} feeBps={feeBps} />
          <Access0x1Pay usd={PRICE_USD} label={`Pay $${PRICE_USD} in USDC`} note={note} />
        </section>
      ) : (
        <div className="empty">
          <span className="tile">
            <Icon name="store" size={26} />
          </span>
          <p>
            <strong>No merchant is set yet.</strong>
          </p>
          <p className="muted">Register one on the Merchant page, then set NEXT_PUBLIC_ACCESS0X1_MERCHANT (or merchantId in deployment.json).</p>
          <Link className="btn" data-primary="true" href="/merchant">
            Register a merchant
            <Icon name="arrow" size={18} />
          </Link>
        </div>
      )}
    </div>
  );
}
