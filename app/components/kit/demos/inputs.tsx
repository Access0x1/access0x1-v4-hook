"use client";

// THE DEMO OF FIELDS: the boxes a person fills in and the small controls beside them, each in the states it can be in (waiting, right, wrong, not available). The
// label is always above the box and never replaced by what is inside it; the hint under it keeps its line, so nothing jumps when it speaks; a wrong box says what is
// wrong in words as well as by its edge; and what the page takes it does not fight (lib/input.ts is where an app cleans what was pasted).

import { useId, useState } from "react";
import { MAX_QTY } from "../../../lib/shop";
import { ChoiceGroup } from "../choice";
import { Stepper } from "../stepper";
import { Switch } from "../switch";

const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/;
const MONEY = /^\d{1,9}(\.\d{1,2})?$/;

export function FieldsDemo() {
  const base = useId();
  const [email, setEmail] = useState("");
  const [amount, setAmount] = useState("");
  const [network, setNetwork] = useState("base");
  const [receipts, setReceipts] = useState(true);
  const [texts, setTexts] = useState(false);
  const [how, setHow] = useState<string | null>("wallet");
  const [qty, setQty] = useState(1);

  const emailBad = email.trim().length > 0 && !EMAIL.test(email.trim());
  const emailOk = email.trim().length > 0 && !emailBad;
  const amountBad = amount.trim().length > 0 && !MONEY.test(amount.trim());
  const amountOk = amount.trim().length > 0 && !amountBad;

  return (
    <>
      <section className="panel" aria-labelledby="fl-text">
        <h2 id="fl-text">Text, with a hint that keeps its line</h2>
        <p className="muted">Type something that is not an email address, then fix it. The hint changes in words, the edge changes colour, and the page below does not move.</p>
        <div className="field">
          <label htmlFor={`${base}-email`}>Email for the receipt</label>
          <input id={`${base}-email`} inputMode="email" autoComplete="email" spellCheck={false} placeholder="name@example.com" value={email} aria-invalid={emailBad ? true : undefined} aria-describedby={`${base}-email-hint`} onChange={(event) => setEmail(event.target.value)} />
          <p id={`${base}-email-hint`} className="hint" data-kind={emailBad ? "error" : emailOk ? "ok" : undefined}>
            {emailBad ? "That does not look like an email address: it needs an @ and a dot after it." : emailOk ? "Looks right." : "We send the receipt here, and nothing else."}
          </p>
        </div>
        <div className="field">
          <label htmlFor={`${base}-amount`}>Amount in dollars</label>
          <input id={`${base}-amount`} inputMode="decimal" autoComplete="off" spellCheck={false} placeholder="12.50" value={amount} aria-invalid={amountBad ? true : undefined} aria-describedby={`${base}-amount-hint`} onChange={(event) => setAmount(event.target.value)} />
          <p id={`${base}-amount-hint`} className="hint" data-kind={amountBad ? "error" : amountOk ? "ok" : undefined}>
            {amountBad ? "Use digits and at most two decimals, like 12.50." : amountOk ? `${Number(amount.trim()).toFixed(2)} dollars.` : "Dollars and cents."}
          </p>
        </div>
        <div className="field">
          <label htmlFor={`${base}-off`}>Customer</label>
          <input id={`${base}-off`} value="Chosen on the order" disabled readOnly aria-describedby={`${base}-off-hint`} />
          <p id={`${base}-off-hint`} className="hint">
            A box that cannot be used says why, under it, instead of just going grey.
          </p>
        </div>
      </section>

      <section className="panel" aria-labelledby="fl-list">
        <h2 id="fl-list">A choice from a list</h2>
        <div className="field">
          <label htmlFor={`${base}-net`}>Network</label>
          <select id={`${base}-net`} value={network} onChange={(event) => setNetwork(event.target.value)}>
            <option value="base">Base</option>
            <option value="ethereum">Ethereum</option>
            <option value="unichain">Unichain</option>
          </select>
          <p className="hint" role="status">
            Chosen: {network === "base" ? "Base" : network === "ethereum" ? "Ethereum" : "Unichain"}.
          </p>
        </div>
      </section>

      <section className="panel" aria-labelledby="fl-switch">
        <h2 id="fl-switch">On or off</h2>
        <p className="muted">Said three ways: the side the thumb is on, the colour of the track, and the state a screen reader announces. The label names the thing, not the action.</p>
        <Switch checked={receipts} onChange={setReceipts}>
          Email me a receipt
        </Switch>
        <Switch checked={texts} onChange={setTexts}>
          Text me when it is ready
        </Switch>
        <Switch checked={false} onChange={() => undefined} disabled>
          Print on paper (not available here)
        </Switch>
      </section>

      <section className="panel" aria-labelledby="fl-choice">
        <h2 id="fl-choice">One of a few</h2>
        <p className="muted">Three at the most. More than that is a list, not cards.</p>
        <ChoiceGroup
          legend="How do you want to pay?"
          name={`${base}-how`}
          value={how}
          onChange={setHow}
          options={[
            { id: "wallet", name: "Wallet", detail: "Pay from your own wallet", note: "1%" },
            { id: "card", name: "Card", detail: "Pay with a card", note: "3%" },
            { id: "cash", name: "Cash", detail: "Pay when you arrive" },
          ]}
        />
      </section>

      <section className="panel" aria-labelledby="fl-qty">
        <h2 id="fl-qty">A quantity</h2>
        <p className="muted">Minus is off at zero and plus is off at {MAX_QTY}, said by the buttons being unavailable. Each button names what it changes.</p>
        <Stepper name="Gift card" qty={qty} max={MAX_QTY} onAdd={() => setQty((n) => Math.min(MAX_QTY, n + 1))} onRemove={() => setQty((n) => Math.max(0, n - 1))} />
      </section>
    </>
  );
}
