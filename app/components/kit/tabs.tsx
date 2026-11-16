"use client";

// TABS: one place in the tab order for the whole row, the arrow keys (and Home and End) between the tabs, one panel shown at a time, each tab and panel naming
// the other. At most five tabs (Miller): more is a menu or another page. The chosen tab is marked by an underline and heavier type as well as aria-selected.

import { useId, useRef, useState, type KeyboardEvent, type ReactNode } from "react";
import { LIMITS } from "../../lib/design";
import { moveIndex } from "../../lib/roving";

export type TabItem = { id: string; label: string; panel: ReactNode };

export function Tabs({ label, tabs }: { label: string; tabs: readonly TabItem[] }) {
  const shown = tabs.slice(0, LIMITS.group);
  const [active, setActive] = useState(0);
  const buttons = useRef<(HTMLButtonElement | null)[]>([]);
  const base = useId();

  function onKeyDown(event: KeyboardEvent<HTMLDivElement>) {
    const to = moveIndex(active, event.key, shown.length, "x");
    if (to === null) return;
    event.preventDefault();
    setActive(to);
    buttons.current[to]?.focus();
  }

  return (
    <div className="tabs">
      <div className="tablist" role="tablist" aria-label={label} onKeyDown={onKeyDown}>
        {shown.map((tab, i) => (
          <button
            key={tab.id}
            ref={(el) => { buttons.current[i] = el; }}
            type="button"
            role="tab"
            id={`${base}-t-${tab.id}`}
            aria-controls={`${base}-p-${tab.id}`}
            aria-selected={i === active}
            tabIndex={i === active ? 0 : -1}
            onClick={() => setActive(i)}
          >
            {tab.label}
          </button>
        ))}
      </div>
      {shown.map((tab, i) => (
        <div key={tab.id} className="tabpanel" role="tabpanel" id={`${base}-p-${tab.id}`} aria-labelledby={`${base}-t-${tab.id}`} hidden={i !== active} tabIndex={0}>
          {tab.panel}
        </div>
      ))}
    </div>
  );
}
