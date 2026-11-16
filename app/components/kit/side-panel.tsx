// THE SIDE OF A DASHBOARD PAGE, AND WHAT GOES IN IT. A page is a main column and a column of side panels; the rule that makes the side panels make
// sense is that the side is always about "right now, and this one thing": what needs the person (Attention), what is on today, or the details of
// the row they chose (a payment, an order, a day). The main column is for looking across many things; the side is for looking closely at one.
// Where the side has nothing to say it says so in a sentence, so a panel is never an empty box. On a phone the side stacks under the main column.
//
// These have no hooks, so they render on the server; a page that needs the side to follow a choice puts both columns in one client part.

import Link from "next/link";
import type { ReactNode } from "react";
import { LIMITS } from "../../lib/design";
import type { AttentionItem } from "../../lib/overview";
import { Icon } from "../icons";

/** `stack`: the side goes under the main column at every width, for a page whose main column needs all the room (a board of five columns). */
export function Workspace({ children, side, sideLabel, stack = false }: { children: ReactNode; side: ReactNode; sideLabel: string; stack?: boolean }) {
  return (
    <div className="workspace" data-stack={stack ? "true" : undefined}>
      <div className="workspace-main">{children}</div>
      <aside className="workspace-side" aria-label={sideLabel}>
        {side}
      </aside>
    </div>
  );
}

export function SidePanel({ title, children, action }: { title: string; children: ReactNode; action?: ReactNode }) {
  return (
    <section className="side-panel">
      <header>
        <h2>{title}</h2>
        {action}
      </header>
      {children}
    </section>
  );
}

/** What needs the person, most urgent first, at most five (Miller). Each says what, why, and where to go; nothing here is only a number. */
export function Attention({ items, empty = "Nothing needs you right now." }: { items: readonly AttentionItem[]; empty?: string }) {
  if (items.length === 0) {
    return (
      <p className="side-empty">
        <Icon name="check" size={18} />
        {empty}
      </p>
    );
  }
  return (
    <ul className="attn">
      {items.slice(0, LIMITS.group).map((item) => (
        <li key={item.id}>
          <span className="attn-mark" data-tone={item.tone} aria-hidden="true">
            <Icon name={item.tone === "ok" ? "check" : "alert"} size={16} />
          </span>
          <span className="attn-text">
            <strong>
              {item.title}
              {item.sample && (
                <>
                  {" "}
                  <span className="chip" data-state="unknown">
                    Sample
                  </span>
                </>
              )}
            </strong>
            <span className="muted">{item.detail}</span>
          </span>
          {item.href && (
            <Link className="btn ghost" href={item.href}>
              {item.action ?? "Open"}
            </Link>
          )}
        </li>
      ))}
    </ul>
  );
}

export type AgendaItem = { id: string; time: string; title: string; detail: string; state: "next" | "done" | "later" };

/** What is on today, in time order: the time first, then what and for whom; the next one is marked in words as well as by weight. */
export function Agenda({ items, empty = "Nothing is booked today." }: { items: readonly AgendaItem[]; empty?: string }) {
  if (items.length === 0) return <p className="side-empty">{empty}</p>;
  return (
    <ol className="agenda">
      {items.slice(0, LIMITS.group).map((item) => (
        <li key={item.id} data-state={item.state} aria-current={item.state === "next" ? "step" : undefined}>
          <time className="num">{item.time}</time>
          <span className="attn-text">
            <strong>{item.title}</strong>
            <span className="muted">{item.state === "next" ? `Next · ${item.detail}` : item.state === "done" ? `Done · ${item.detail}` : item.detail}</span>
          </span>
        </li>
      ))}
    </ol>
  );
}
