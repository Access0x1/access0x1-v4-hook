"use client";

// COPY, for the values a person has to carry somewhere else (an address, a transaction, a command). It looks small and is pressed from
// 48 px (app/globals.css .copy::after, measured by tests/design.test.ts). It answers at once with a word, a check and a small pop
// (secondary action) and says so to a screen reader too.

import { useEffect, useRef, useState } from "react";
import { Icon } from "./icons";

export function CopyButton({ text, label = "Copy", done = "Copied", error = "Select and copy it by hand" }: { text: string; label?: string; done?: string; error?: string }) {
  const [state, setState] = useState<"idle" | "done" | "error">("idle");
  const timer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined);
  useEffect(() => () => clearTimeout(timer.current), []);

  async function copy() {
    try {
      await navigator.clipboard.writeText(text);
      setState("done");
    } catch {
      setState("error");
    }
    clearTimeout(timer.current);
    timer.current = setTimeout(() => setState("idle"), 1400);
  }

  return (
    <>
      <button type="button" className="ghost copy" data-state={state} onClick={() => void copy()} aria-label={`${label} ${text}`}>
        <Icon name={state === "done" ? "check" : "copy"} size={14} />
        {state === "done" ? done : state === "error" ? error : label}
      </button>
      <span className="sr-only" role="status">
        {state === "done" ? done : ""}
      </span>
    </>
  );
}
