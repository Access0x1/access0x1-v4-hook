// A VALUE TO CARRY AWAY: a label above, the value in a box that cannot be typed into, and Copy beside it. It is for the few things a person has to put somewhere else (their link, their code, an address of
// their page): the box shows the WHOLE value (it scrolls, and a person can select it by hand), Copy answers at once in words and says so to a screen reader (components/copy-button.tsx), and on a narrow
// card the box takes a line of its own and Copy goes under it. It makes no request and keeps nothing. One part for every such box, so no page builds a second one. No hooks, so it renders on the server;
// the copy button is the one client part inside it.
//
// The value is printed left to right whatever the page's direction (an address does not reorder), and `id` names this box on the page: two on one page must not share the id their label hangs from.

import type { ReactNode } from "react";
import { CopyButton } from "../copy-button";

export function CopyField({ id, label, value, copyLabel = "Copy", done, error, hint }: { id: string; label: string; value: string; copyLabel?: string; done?: string; error?: string; hint?: ReactNode }) {
  return (
    <div className="field">
      <label htmlFor={id}>{label}</label>
      <div className="copy-field-row">
        <input id={id} type="text" readOnly value={value} dir="ltr" aria-describedby={hint ? `${id}-hint` : undefined} />
        <CopyButton text={value} label={copyLabel} done={done} error={error} />
      </div>
      {hint && (
        <p id={`${id}-hint`} className="hint">
          {hint}
        </p>
      )}
    </div>
  );
}
