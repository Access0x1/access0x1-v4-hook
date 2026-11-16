"use client";

// A SWITCH: one thing that is on or off, said three ways (the thumb's side, the track's colour, and the state a screen reader announces: role "switch").
// It is a real checkbox underneath, so the keyboard works (Space), and the whole row is the target, 48 px tall. The label says what the switch is, not
// what it does ("Monday", not "Toggle Monday"): the state is the switch's own.

import type { ReactNode } from "react";

export function Switch({ checked, onChange, children, disabled = false }: { checked: boolean; onChange: (checked: boolean) => void; children: ReactNode; disabled?: boolean }) {
  return (
    <label className="switch" data-disabled={disabled ? "true" : undefined}>
      <input type="checkbox" role="switch" checked={checked} disabled={disabled} onChange={(event) => onChange(event.target.checked)} />
      <span className="switch-track" aria-hidden="true">
        <span className="switch-thumb" />
      </span>
      <span className="switch-text">{children}</span>
    </label>
  );
}
