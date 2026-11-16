"use client";

// A RECEIPT YOU CAN KEEP: what the payment was, in the words of lib/receipt.ts, with the three things people do with one (download it, share it,
// print it) and a link to the network's own record. Download is the one primary action: it is what a person who has just paid most wants, and it
// answers in its four poses. Share uses the phone's own share sheet where there is one and copies the link where there is not. Print hides
// everything but the receipt (app/globals.css, @media print). Nothing here is sent anywhere: the file is made in the browser from the facts on
// the page. A receipt that was not read from a chain says so on its face.

import { useState } from "react";
import { receiptFileName, receiptText, whenText, type ReceiptView } from "../../lib/receipt";
import { ActionButton } from "../action-button";
import { Addr } from "../addr";
import { Icon } from "../icons";
import { useAction } from "../use-action";

function saveFile(name: string, text: string, type: string) {
  const url = URL.createObjectURL(new Blob([text], { type }));
  const link = document.createElement("a");
  link.href = url;
  link.download = name;
  document.body.append(link);
  link.click();
  link.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

export function ReceiptCard({ receipt }: { receipt: ReceiptView }) {
  const download = useAction();
  const [said, setSaid] = useState("");

  async function share() {
    const text = `Receipt: ${receipt.gross} ${receipt.asset} to merchant ${receipt.merchantId} on ${receipt.network}`;
    try {
      if (typeof navigator.share === "function") {
        await navigator.share({ title: "Receipt", text, url: window.location.href });
        setSaid("Shared.");
      } else {
        await navigator.clipboard.writeText(window.location.href);
        setSaid("Link copied.");
      }
    } catch {
      setSaid("Nothing was shared.");
    }
  }

  return (
    <article className="panel slip" aria-label="Receipt" data-focus="true">
      <header className="slip-head">
        <span className="slip-mark" aria-hidden="true">
          <Icon name="check" size={30} />
        </span>
        <p className="slip-status">Paid</p>
        <p className="slip-amount">
          <span className="num">{receipt.gross}</span>
          <span className="unit">{receipt.asset}</span>
        </p>
        <p className="slip-sub muted">
          To Merchant {receipt.merchantId} · {whenText(receipt.when)}
        </p>
      </header>
      <dl className="facts slip-rows">
        <dt>From</dt>
        <dd>
          <Addr value={receipt.payer} />
        </dd>
        <dt>The router&apos;s fee</dt>
        <dd className="num">
          {receipt.fee} {receipt.asset}
        </dd>
        <dt>The merchant receives</dt>
        <dd className="num">
          {receipt.net} {receipt.asset}
        </dd>
        <dt>Network</dt>
        <dd>{receipt.network}</dd>
        <dt>Transaction</dt>
        <dd>
          <Addr value={receipt.tx} />
        </dd>
      </dl>
      <p className="hint" data-kind={receipt.fromChain ? "ok" : "warn"}>
        {receipt.fromChain ? `Read from the chain at block ${receipt.block}.` : "Sample: this receipt was not read from any chain."}
      </p>
      <div className="slip-actions no-print">
        <ActionButton
          primary
          state={download.state}
          idle={
            <>
              <Icon name="download" size={18} />
              Download
            </>
          }
          busy="Making the file…"
          done="Downloaded"
          onClick={() => void download.run(async () => saveFile(receiptFileName(receipt, "txt"), receiptText(receipt), "text/plain"))}
        />
        <button type="button" onClick={() => void share()}>
          <Icon name="share" size={18} />
          Share
        </button>
        <button type="button" onClick={() => window.print()}>
          <Icon name="print" size={18} />
          Print
        </button>
      </div>
      <p className="hint no-print" role="status">
        {said}
      </p>
      <p className="no-print">
        <a href={`${receipt.explorer}/tx/${receipt.tx}`} rel="noopener noreferrer" target="_blank">
          Open on the network&apos;s own explorer
        </a>
      </p>
    </article>
  );
}
