"use client";

// THE QUOTE, AND THE EXACT CALLS. The payment is set out the way a swap card sets out its two legs: what you pay, an arrow, what the merchant receives. Under them goes one line of
// rate that opens into how every number is worked out and the exact calls the wallet will be asked for, so the card is short and nothing in it is hidden: the two steps the wallet
// will ask for are said in plain words under the legs, and the call behind each one (and the same calls as Foundry commands) is one press away. The price is read from the router
// ONCE, and every number on the card comes from that one reading (lib/pay.ts is the arithmetic). While it is being read the card shows the shape of what is coming, so nothing on
// the page jumps when it arrives. It renders INTO the checkout card (app/page.tsx), not as a card of its own.

import { useEffect, useState } from "react";
import { createPublicClient, http } from "viem";
import { buildApprove, buildPayToken, castLine, describe, orderIdHex, usdToAmount8 } from "../lib/calls";
import { chain, record, rpcUrl } from "../lib/chain";
import { percentOf } from "../lib/copy";
import { stagger } from "../lib/design";
import { quote } from "../lib/kit/code";
import { legsText, payLegs, unitPrice } from "../lib/pay";
import { amountText } from "../lib/receipt";
import type { ReadClient } from "../lib/record";
import { Icon } from "./icons";
import { LegsSkeleton } from "./skeletons";

const SYMBOL = "USDC";

type Step = { title: string; call: string };
type Shown = { gross: bigint; steps: Step[]; casts: string[] } | { error: string } | null;

/** One side of the payment: what it is, the amount, the coin, and a line that says where the number comes from. */
function Leg({ side, label, amount, note }: { side: "pay" | "receive"; label: string; amount: string; note: string }) {
  return (
    <div className="leg" data-leg={side}>
      <span className="leg-label">{label}</span>
      <span className="leg-amount num">{amount}</span>
      <span className="leg-token">
        <span className="leg-mark" aria-hidden="true">
          <Icon name="coin" size={16} />
        </span>
        {SYMBOL}
      </span>
      <span className="leg-note">{note}</span>
    </div>
  );
}

export function PayQuote({ merchantId, usd, feeBps, orderId }: { merchantId: string; usd: number; feeBps: number | null; orderId?: string }) {
  const [shown, setShown] = useState<Shown>(null);

  useEffect(() => {
    let live = true;
    (async () => {
      const reader = createPublicClient({ chain, transport: http(rpcUrl) }) as unknown as ReadClient;
      const usdAmount8 = usdToAmount8(usd);
      const gross = await quote(reader, record, BigInt(merchantId), usdAmount8);
      const approve = buildApprove(record, gross);
      const pay = buildPayToken(record, { merchantId: BigInt(merchantId), usdAmount8, orderId: orderIdHex(orderId) });
      if (live) {
        setShown({
          gross,
          steps: [
            { title: `Let the router take exactly ${amountText(gross, record.usdc.decimals)} ${SYMBOL}`, call: describe(record, approve) },
            { title: `Pay $${usd.toFixed(2)} to merchant ${merchantId}`, call: describe(record, pay) },
          ],
          casts: [castLine(record, approve), castLine(record, pay)],
        });
      }
    })().catch((e: unknown) => live && setShown({ error: e instanceof Error ? e.message : "The price could not be read." }));
    return () => {
      live = false;
    };
  }, [merchantId, usd, orderId]);

  if (!shown) return <LegsSkeleton label="Reading the price from the router" />;
  if ("error" in shown) {
    return (
      <div role="alert">
        <p className="warn">The price could not be read, so no call is shown and none will be sent. {shown.error}</p>
      </div>
    );
  }

  const decimals = record.usdc.decimals;
  const pay = amountText(shown.gross, decimals);
  // the router's fee is read by the page; when it could not be read in time no number is said for it, rather than a wrong one
  const text = feeBps === null ? null : legsText(payLegs(shown.gross, feeBps), decimals);
  const rate = unitPrice(usdToAmount8(usd), shown.gross, decimals);
  const price = `$${usd.toFixed(2)}`;

  return (
    <>
      <div className="legs" role="group" aria-label="What you pay and what the merchant receives">
        <Leg side="pay" label="You pay" amount={pay} note={`${price} at the router's price`} />
        <span className="leg-join" aria-hidden="true">
          <Icon name="down" size={18} />
        </span>
        <Leg
          side="receive"
          label={`Merchant ${merchantId} receives`}
          amount={text?.receive ?? "—"}
          note={feeBps === null ? "The router's fee could not be read, so no number is said." : `after the router's ${percentOf(feeBps)} fee`}
        />
      </div>
      <p className="swap-steps muted">
        Your wallet will be asked for two things, in this order: <strong>let the router take exactly {pay} {SYMBOL}</strong>, then <strong>pay {price} to merchant {merchantId}</strong>. The
        first is skipped if you have already approved enough.
      </p>
      <details className="swap-details">
        <summary>
          <span className="rate num">{rate === null ? "Price" : `1 ${SYMBOL} = $${rate}`}</span>
          {text && <span className="swap-fee num">Fee {text.fee} {SYMBOL}</span>}
        </summary>
        <dl className="facts">
          <dt>You pay</dt>
          <dd>
            {price} costs {pay} {SYMBOL} at the router&apos;s quote, read just now.
          </dd>
          <dt>The router&apos;s fee</dt>
          <dd>{text && feeBps !== null ? `${percentOf(feeBps)} of what you pay, rounded down: ${text.fee} ${SYMBOL}, taken first.` : "Not read, so no number is said."}</dd>
          <dt>The merchant receives</dt>
          <dd>{text ? `What you pay less the fee: ${text.receive} ${SYMBOL}, unless a rule of its own applies to this merchant.` : "Not said without the fee."}</dd>
        </dl>
        <p className="muted">The exact calls, as the wallet will be asked for them:</p>
        <ol className="steps stagger" aria-label="The exact calls">
          {shown.steps.map((step, i) => (
            <li key={step.title} style={stagger(i) as React.CSSProperties}>
              <span className="step-title">{step.title}</span>
              <code className="step-call">{step.call}</code>
            </li>
          ))}
        </ol>
        <details>
          <summary>The same calls as Foundry commands</summary>
          <pre>{shown.casts.join("\n")}</pre>
        </details>
      </details>
    </>
  );
}
