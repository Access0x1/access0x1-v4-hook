"use client";

// A MENU OF ACTIONS, ON THE BROWSER'S OWN POPOVER: a button that opens a list, a list that closes when anything outside it is pressed or Escape is pressed (the
// platform does that), the arrow keys (and Home and End) between the items with the first one focused when it opens, and the item chosen run and the menu
// closed. It is for a few things done to one thing (a row's actions), never for places to go (those are links). Items are buttons, 48 px each.

import { useId, useRef, useState, type KeyboardEvent } from "react";
import { moveIndex } from "../../lib/roving";
import { Icon } from "../icons";

export type MenuItem = { id: string; label: string; onSelect?: () => void };

export function ActionMenu({ label, items }: { label: string; items: readonly MenuItem[] }) {
  const id = useId();
  const trigger = useRef<HTMLButtonElement>(null);
  const list = useRef<HTMLDivElement>(null);
  const buttons = useRef<(HTMLButtonElement | null)[]>([]);
  const [active, setActive] = useState(0);

  function opened(open: boolean) {
    const pop = list.current;
    const from = trigger.current;
    if (!open || !pop || !from) return;
    const box = from.getBoundingClientRect();
    pop.style.top = `${box.bottom + 6}px`;
    pop.style.left = `${Math.max(8, Math.min(box.left, window.innerWidth - pop.offsetWidth - 8))}px`;
    setActive(0);
    buttons.current[0]?.focus();
  }

  function onKeyDown(event: KeyboardEvent<HTMLDivElement>) {
    const to = moveIndex(active, event.key, items.length, "y");
    if (to === null) return;
    event.preventDefault();
    setActive(to);
    buttons.current[to]?.focus();
  }

  return (
    <>
      <button ref={trigger} type="button" popoverTarget={id} aria-haspopup="menu">
        {label}
        <Icon name="down" size={16} />
      </button>
      <div ref={list} id={id} className="menu" popover="auto" role="menu" aria-label={label} onKeyDown={onKeyDown} onToggle={(event) => opened((event as unknown as { newState: string }).newState === "open")}>
        {items.map((item, i) => (
          <button
            key={item.id}
            ref={(el) => { buttons.current[i] = el; }}
            type="button"
            role="menuitem"
            className="ghost"
            tabIndex={i === active ? 0 : -1}
            onClick={() => {
              item.onSelect?.();
              list.current?.hidePopover();
              trigger.current?.focus();
            }}
          >
            {item.label}
          </button>
        ))}
      </div>
    </>
  );
}
