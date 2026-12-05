"use client";

// ASK ABOUT MANDATE: a question box on the front page. The host site (access0x1.com) answers from these pages' own text through its
// helper route (POST /api/hook/ask, sent from lens.ts askHelper); the answer links the page that shows it. The panel never asks for a
// wallet, a key or a phrase, and says so under the box. Off, busy, done for the day or not on this copy: each is said in words, never
// a spinner that never ends.

import { useState, type FormEvent } from "react";
import { askHelper, type AskTurn } from "../lens";

export const MAX_QUESTION = 500;
const KEEP_TURNS = 6;

export type AskState =
  | { kind: "idle" }
  | { kind: "asking" }
  | { kind: "answer"; text: string }
  | { kind: "said"; tone: "info" | "warn"; text: string };

const PAGES = "Every answer is also on these pages.";

/** The host's reply as the panel shows it. */
export function askOutcome(status: number, body: unknown): AskState {
  const b = (body && typeof body === "object" ? body : {}) as Record<string, unknown>;
  const message = typeof b.message === "string" ? b.message : null;
  if (status === 200 && typeof b.answer === "string" && b.answer.trim()) return { kind: "answer", text: b.answer };
  if (status === 404) return { kind: "said", tone: "info", text: `The helper is only on access0x1.com/hook, not on this copy. ${PAGES}` };
  if (status === 429) return { kind: "said", tone: "warn", text: message ?? "Too many questions at once. Try again in a minute." };
  if (status === 503) return { kind: "said", tone: "info", text: message ?? `The helper is not switched on yet. ${PAGES}` };
  if (status === 400) return { kind: "said", tone: "warn", text: message ?? `Ask a question of up to ${MAX_QUESTION} characters.` };
  return { kind: "said", tone: "warn", text: message ?? `The helper could not answer just now. ${PAGES}` };
}

/** The answer split into text and links; only links to these pages become links, anything else stays plain text. */
export function answerParts(text: string): ({ text: string } | { href: string })[] {
  const parts: ({ text: string } | { href: string })[] = [];
  let last = 0;
  for (const m of text.matchAll(/https:\/\/access0x1\.com\/hook(?![^\s/?#.,;:!)<>"'])[^\s)<>"']*/g)) {
    const href = m[0].replace(/[.,;:!?]+$/, "");
    if (m.index > last) parts.push({ text: text.slice(last, m.index) });
    parts.push({ href });
    last = m.index + href.length;
  }
  if (last < text.length) parts.push({ text: text.slice(last) });
  return parts;
}

export function AskPanel({ start = { kind: "idle" } as AskState }: { start?: AskState }) {
  const [question, setQuestion] = useState("");
  const [state, setState] = useState<AskState>(start);
  const [turns, setTurns] = useState<AskTurn[]>([]);
  const [asked, setAsked] = useState("");

  async function onAsk(e: FormEvent) {
    e.preventDefault();
    const q = question.trim();
    if (!q || state.kind === "asking") return;
    setState({ kind: "asking" });
    setAsked(q);
    try {
      const r = await askHelper(q, turns.slice(-KEEP_TURNS));
      const out = askOutcome(r.status, r.body);
      setState(out);
      if (out.kind === "answer") {
        setTurns((t) => [...t, { role: "user" as const, content: q }, { role: "assistant" as const, content: out.text }].slice(-KEEP_TURNS));
        setQuestion("");
      }
    } catch {
      setState(askOutcome(0, null));
    }
  }

  return (
    <section className="panel stack ask-panel" aria-labelledby="ask-title" data-ask-panel="true">
      <h2 id="ask-title">Ask a question</h2>
      <p className="muted">Ask in your own words. The helper answers from these pages and links the one that shows it.</p>
      <form onSubmit={onAsk} className="stack">
        <label htmlFor="ask-question">Your question</label>
        <textarea
          id="ask-question"
          name="question"
          rows={3}
          maxLength={MAX_QUESTION}
          value={question}
          onChange={(e) => setQuestion(e.target.value)}
          placeholder="How do I take my money out?"
        />
        <button type="submit" disabled={!question.trim() || state.kind === "asking"}>
          {state.kind === "asking" ? "Asking…" : "Ask"}
        </button>
        {!question.trim() && state.kind !== "asking" && <p className="hint">Type a question to ask it.</p>}
      </form>
      <div aria-live="polite">
        {state.kind === "asking" && <p role="status">Asking the helper about: {asked}</p>}
        {state.kind === "answer" && (
          <div className="ask-answer" data-answer="true">
            <p className="muted">You asked: {asked}</p>
            <p>
              {answerParts(state.text).map((p, i) =>
                "href" in p ? (
                  <a key={i} href={p.href}>
                    {p.href}
                  </a>
                ) : (
                  <span key={i}>{p.text}</span>
                ),
              )}
            </p>
          </div>
        )}
        {state.kind === "said" && (
          <p className="hint" data-kind={state.tone === "warn" ? "error" : "info"}>
            {state.text}
          </p>
        )}
      </div>
      <p className="muted">
        The helper is an AI language model run by SebasTN, and it can be wrong: the pages and the chain are the record. It never needs your
        wallet. Never type a private key, a seed or recovery phrase, or a password here, or anywhere anyone asks for one.
      </p>
    </section>
  );
}
