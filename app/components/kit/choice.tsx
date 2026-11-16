"use client";

// ONE CHOICE AMONG A FEW, as cards: a real group of radio buttons (the arrow keys move between them, a screen reader says "1 of 3"), each card a target at least
// 48 px tall, the chosen one marked three ways (a filled card, an edge, and a check). At most three options (Hick): a longer list is a menu, not cards.

import { LIMITS } from "../../lib/design";
import { Icon } from "../icons";

export type ChoiceOption = { id: string; name: string; detail?: string; note?: string };

export function ChoiceGroup({ legend, name, options, value, onChange }: { legend: string; name: string; options: readonly ChoiceOption[]; value: string | null; onChange: (id: string) => void }) {
  return (
    <fieldset className="choices">
      <legend>{legend}</legend>
      <div className="choices-list" data-count={Math.min(options.length, LIMITS.choices)}>
        {options.slice(0, LIMITS.choices).map((option) => (
          <label key={option.id} className="choice" data-checked={value === option.id ? "true" : undefined}>
            <input type="radio" name={name} value={option.id} checked={value === option.id} onChange={() => onChange(option.id)} />
            <span className="choice-mark" aria-hidden="true">
              <Icon name="check" size={14} />
            </span>
            <span className="choice-text">
              <strong>{option.name}</strong>
              {option.detail && <span className="muted">{option.detail}</span>}
            </span>
            {option.note && <span className="choice-note num">{option.note}</span>}
          </label>
        ))}
      </div>
    </fieldset>
  );
}
