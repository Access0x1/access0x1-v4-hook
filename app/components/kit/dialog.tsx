"use client";

// A DIALOG, ON THE BROWSER'S OWN: a real <dialog> opened with showModal(), so everything a dialog must do is done by the platform and not by this file (the page
// behind it cannot be reached, focus goes in and comes back to where it was, Escape closes it). It has a title that names it, a Close button, and closes when the
// dark area outside it is pressed. `side` makes it a drawer, held to the right edge and as tall as the screen: for the details of one thing, not a question.

import { useEffect, useId, useRef, type ReactNode } from "react";
import { Icon } from "../icons";

export function Dialog({ open, onClose, title, children, side = false }: { open: boolean; onClose: () => void; title: string; children: ReactNode; side?: boolean }) {
  const ref = useRef<HTMLDialogElement>(null);
  const id = useId();
  useEffect(() => {
    const dialog = ref.current;
    if (!dialog) return;
    if (open && !dialog.open) dialog.showModal();
    if (!open && dialog.open) dialog.close();
  }, [open]);
  return (
    <dialog ref={ref} className="sheet" data-side={side ? "true" : undefined} aria-labelledby={id} onClose={onClose} onClick={(event) => { if (event.target === ref.current) onClose(); }}>
      <div className="sheet-body">
        <header>
          <h2 id={id}>{title}</h2>
          <button type="button" className="ghost" onClick={onClose} aria-label="Close">
            <Icon name="close" size={18} />
          </button>
        </header>
        {children}
      </div>
    </dialog>
  );
}
