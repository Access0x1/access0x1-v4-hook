"use client";

// THE BUTTON THAT ANSWERS: one control with four key poses (idle, busy, done, error) that the stylesheet draws and moves between
// (app/globals.css, [data-state]). `primary` marks THE one primary action of a page: the biggest target, in the accent (staging).
// Colour is never the only signal: busy shows a spinner and says what it waits for, done and error show a mark and a word.

import type { ButtonHTMLAttributes, ReactNode } from "react";
import type { UiState } from "../lib/ui-state";

type Props = Omit<ButtonHTMLAttributes<HTMLButtonElement>, "children" | "type"> & {
  state: UiState;
  primary?: boolean;
  idle: ReactNode;
  busy?: ReactNode;
  done?: ReactNode;
  error?: ReactNode;
};

export function ActionButton({ state, primary = false, idle, busy = "Working…", done = "Done", error = "Try again", ...rest }: Props) {
  const label = { idle, busy, done, error }[state];
  return (
    <button {...rest} type="button" data-state={state} data-primary={primary ? "true" : "false"} aria-busy={state === "busy"}>
      {state === "busy" && <span className="spinner" aria-hidden="true" />}
      {state === "done" && (
        <span className="mark" aria-hidden="true">
          ✓
        </span>
      )}
      {state === "error" && (
        <span className="mark" aria-hidden="true">
          !
        </span>
      )}
      <span>{label}</span>
    </button>
  );
}
