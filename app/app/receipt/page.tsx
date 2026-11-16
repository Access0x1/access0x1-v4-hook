import { createPublicClient, http } from "viem";
import { Icon } from "../../components/icons";
import { ReceiptCard } from "../../components/kit/receipt-card";
import { SampleTag } from "../../components/kit/sample-tag";
import { chain, record, rpcUrl } from "../../lib/chain";
import { LOOKUP_WORDS, parseTx, readReceipt, type ReceiptLookup } from "../../lib/receipt";
import { SAMPLE_RECEIPT } from "../../lib/sample";

export const metadata = { title: "Receipt" };
export const dynamic = "force-dynamic";

// RECEIPT: one payment as the chain says it, or, with no transaction named, the kit's sample (tagged as one). A transaction that is missing,
// failed or is not a payment through this router gets its own words and never the word "paid". The lookup is a plain form that puts the hash in
// the address, so a receipt is a link that can be kept and sent.
export default async function ReceiptPage({ searchParams }: { searchParams: Promise<{ tx?: string | string[] }> }) {
  const asked = (await searchParams).tx;
  const text = (Array.isArray(asked) ? asked[0] : asked) ?? "";
  const hash = parseTx(text);
  let lookup: ReceiptLookup | null = null;
  if (hash) lookup = await readReceipt(createPublicClient({ chain, transport: http(rpcUrl, { timeout: 4000, retryCount: 1 }) }) as never, record, hash);

  return (
    <div className="narrow">
      <h1>Receipt</h1>
      <p className="lead">What the chain says about one payment: who paid, how much, what the router kept and what the merchant received.</p>
      {lookup?.kind === "paid" && <ReceiptCard receipt={lookup.receipt} />}
      {lookup && lookup.kind !== "paid" && (
        <div className="empty" role="status">
          <span className="tile">
            <Icon name="alert" size={26} />
          </span>
          <p>
            <strong>{LOOKUP_WORDS[lookup.kind].title}</strong>
          </p>
          <p className="muted">{LOOKUP_WORDS[lookup.kind].detail}</p>
        </div>
      )}
      {text !== "" && !hash && (
        <div className="empty" role="status">
          <span className="tile">
            <Icon name="help" size={26} />
          </span>
          <p>
            <strong>That is not a transaction hash</strong>
          </p>
          <p className="muted">A hash starts with 0x and has 64 more letters and digits. You can paste the whole link from the explorer.</p>
        </div>
      )}
      {text === "" && (
        <>
          <p>
            <SampleTag />
          </p>
          <ReceiptCard receipt={SAMPLE_RECEIPT} />
        </>
      )}
      <form method="get" className="panel" aria-labelledby="look-up">
        <h2 id="look-up">Look up a payment</h2>
        <div className="field">
          <label htmlFor="tx">Transaction hash, or the link from the explorer</label>
          <input id="tx" name="tx" defaultValue={text} placeholder="0x…" autoComplete="off" spellCheck={false} />
          <p className="hint">The address of the page then holds the receipt, so you can keep it or send it.</p>
        </div>
        <button type="submit">Show the receipt</button>
      </form>
    </div>
  );
}
