"use client";

// THE TIMES OF ONE DAY: grouped by the part of the day, at most five in a group (Miller) and the rest behind "More times", each a toggle that says
// whether it is chosen (aria-pressed, a filled button: never colour alone). A day with no time left says so and tells the person what to do.

import { dayLabel, groupSlots, type Ymd } from "../../lib/calendar";

export function Slots({ day, slots, selected, onSelect }: { day: Ymd; slots: readonly string[]; selected: string | null; onSelect: (slot: string) => void }) {
  const groups = groupSlots(slots);
  const button = (slot: string) => (
    <button key={slot} type="button" className="slot" aria-pressed={slot === selected} onClick={() => onSelect(slot)}>
      {slot}
    </button>
  );
  return (
    <section className="slots-block" aria-label={`Times on ${dayLabel(day)}`}>
      <p className="slots-title">
        <strong>{dayLabel(day)}</strong>
      </p>
      {groups.length === 0 ? (
        <p className="hint" role="status">
          No time is left on this day. Pick another day.
        </p>
      ) : (
        groups.map((group) => (
          <div key={group.id} role="group" aria-label={group.title}>
            <p className="group-title">{group.title}</p>
            <div className="slots">{group.shown.map(button)}</div>
            {group.more.length > 0 && (
              <details>
                <summary>More times ({group.more.length})</summary>
                <div className="slots">{group.more.map(button)}</div>
              </details>
            )}
          </div>
        ))
      )}
    </section>
  );
}
