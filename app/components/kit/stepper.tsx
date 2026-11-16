"use client";

// A QUANTITY: minus, the number, plus. Both buttons are 48 px targets, the number is announced politely when it changes, and each button says what it does to
// what ("Add one Gift card"), not just "+". The minus is off at zero and the plus is off at the most, said by the button being disabled (and by the limit's words
// next to it where the page gives them).

import { Icon } from "../icons";

export function Stepper({ name, qty, max, onAdd, onRemove }: { name: string; qty: number; max: number; onAdd: () => void; onRemove: () => void }) {
  return (
    <div className="stepper" role="group" aria-label={`Quantity of ${name}`}>
      <button type="button" className="ghost" onClick={onRemove} disabled={qty <= 0} aria-label={`Remove one ${name}`}>
        <Icon name="minus" size={18} />
      </button>
      <output className="num" aria-live="polite">
        {qty}
      </output>
      <button type="button" className="ghost" onClick={onAdd} disabled={qty >= max} aria-label={`Add one ${name}`}>
        <Icon name="plus" size={18} />
      </button>
    </div>
  );
}
