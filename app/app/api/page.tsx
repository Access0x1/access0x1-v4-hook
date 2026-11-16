import { CopyButton } from "../../components/copy-button";
import { CARD_PRICE, SEBASTN_API, paidRoute } from "../../lib/kit/api";

export const dynamic = "force-dynamic";

// API: the two routes that take payment with no wallet in the page. Nothing here is pressed but Copy: this page explains, and a page with
// nothing to decide has no primary action.
export default function ApiDoor() {
  const route = paidRoute();
  const cardReady = Boolean(process.env.NEXT_PUBLIC_SEBASTN_MERCHANT);
  const curl = `curl -i http://localhost:3000${route.path}`;
  return (
    <>
      <h1>API</h1>
      <p className="lead">Two routes take payment without a wallet in the page. Each route&apos;s price and payee are fixed in configuration; a request cannot change them.</p>

      <section className="panel">
        <h2>Pay per call (x402)</h2>
        <dl className="facts">
          <dt>Route</dt>
          <dd>
            <span className="method">GET</span>
            <code>{route.path}</code>
          </dd>
          <dt>Price</dt>
          <dd>{route.price} in USDC per request</dd>
          <dt>Network</dt>
          <dd>
            <code>{route.network}</code> (a test network unless X402_NETWORK says otherwise)
          </dd>
          <dt>Paid to</dt>
          <dd>{route.payTo ? <code>{route.payTo}</code> : "not set yet: put your wallet's public address in X402_PAY_TO (never a private key)"}</dd>
        </dl>
        <p>
          Without payment the route answers 402 and says what to pay. An x402 client pays and asks again, and the payment is settled only after the route has
          answered, so a call that fails is never charged.
        </p>
        <div className="copyline">
          <pre>{curl}</pre>
          <CopyButton text={curl} />
        </div>
        <p>
          To pay it from a script on a local fork: <code>npm run pay -- --local</code> (README, "Prove it").
        </p>
      </section>

      <section className="panel">
        <h2>Card checkout (through SebasTN)</h2>
        <dl className="facts">
          <dt>Route</dt>
          <dd>
            <span className="method">POST</span>
            <code>/api/card</code>
          </dd>
          <dt>Price</dt>
          <dd>${CARD_PRICE}, fixed in lib/kit/api.ts</dd>
          <dt>Answer</dt>
          <dd>
            <code>{`{ "url": "<a hosted checkout page>" }`}</code>
          </dd>
          <dt>Set up</dt>
          <dd>{cardReady ? "your SebasTN merchant id is set" : "not set yet: connect Stripe at sebastn.com and put your merchant id in NEXT_PUBLIC_SEBASTN_MERCHANT"}</dd>
        </dl>
        <p>
          The route asks SebasTN ({SEBASTN_API}) for a hosted checkout and returns its link. Creating the link charges nothing; the person pays on the hosted page, to
          your own Stripe account.
        </p>
      </section>
    </>
  );
}
