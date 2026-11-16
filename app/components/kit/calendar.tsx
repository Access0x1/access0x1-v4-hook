"use client";

// A CALENDAR THAT WORKS WITH A KEYBOARD AND SAYS WHAT EACH DAY IS. A month of six weeks of seven days (the grid never changes height), every
// day a full-size target, every day named in words for a screen reader ("Tuesday 9 June 2026, available") and marked on screen by a shape as
// well as a colour: a dot is open, a ring is fully booked, a dash is closed. Arrow keys move a day or a week, Home and End the ends of the week,
// PageUp and PageDown a month; Enter or Space chooses an open day. Only open days can be chosen; the others can still be reached, so a person
// using the keyboard is never stopped by them. The logic is lib/calendar.ts (pure, tested); this file only draws it.

import { useEffect, useRef, useState, type KeyboardEvent } from "react";
import { STATUS_WORDS, addMonths, dayLabel, isKey, monthGrid, monthOf, monthTitle, moveFocus, statusOf, weekdayHeads, type DayInfo, type Ymd } from "../../lib/calendar";
import { Icon } from "../icons";

export type CalendarProps = {
  /** Today as a calendar date in the business's own zone. Passed in, so the server and the browser agree on it. */
  today: Ymd;
  /** The days the business has set up: what is open, what is full. A day that is not listed is closed. */
  days: Readonly<Record<Ymd, DayInfo>>;
  selected?: Ymd | null;
  onSelect?: (value: Ymd) => void;
  /** 1 starts the week on Monday (the default), 0 on Sunday. */
  weekStart?: 0 | 1;
};

export function Calendar({ today, days, selected = null, onSelect, weekStart = 1 }: CalendarProps) {
  const start = selected ?? today;
  const [shown, setShown] = useState(monthOf(start));
  const [focus, setFocus] = useState<Ymd>(start);
  const cells = useRef(new Map<Ymd, HTMLButtonElement>());
  const moveDomFocus = useRef(false);
  const grid = monthGrid(shown.y, shown.m, weekStart);
  const anyOpen = Object.entries(days).some(([value, info]) => statusOf(value, today, info) === "open");

  // After a key moves the focus to a day (possibly in another month), the focus follows once that day is on screen.
  useEffect(() => {
    if (moveDomFocus.current) {
      cells.current.get(focus)?.focus();
      moveDomFocus.current = false;
    }
  }, [focus, shown]);

  const go = (value: Ymd, takeFocus: boolean) => {
    moveDomFocus.current = takeFocus;
    setFocus(value);
    setShown(monthOf(value));
  };
  const onKey = (event: KeyboardEvent, value: Ymd) => {
    if (!isKey(event.key)) return;
    event.preventDefault();
    go(moveFocus(value, event.key, weekStart), true);
  };
  const pick = (value: Ymd) => {
    const status = statusOf(value, today, days[value]);
    setFocus(value);
    if (status === "open") onSelect?.(value);
  };

  return (
    <div className="cal">
      <div className="cal-head">
        <button type="button" onClick={() => go(addMonths(focus, -1), false)} aria-label="Previous month">
          <Icon name="left" size={18} />
        </button>
        <strong className="cal-title" aria-live="polite">
          {monthTitle(shown.y, shown.m)}
        </strong>
        <button type="button" onClick={() => go(addMonths(focus, 1), false)} aria-label="Next month">
          <Icon name="right" size={18} />
        </button>
      </div>
      <div className="cal-grid" role="grid" aria-label={monthTitle(shown.y, shown.m)}>
        <div className="cal-row" role="row">
          {weekdayHeads(weekStart).map((head) => (
            <span key={head.name} className="cal-dow" role="columnheader" aria-label={head.name}>
              {head.short}
            </span>
          ))}
        </div>
        {grid.map((week) => (
          <div key={week[0]?.ymd} className="cal-row" role="row">
            {week.map((cell) => {
              const status = statusOf(cell.ymd, today, days[cell.ymd]);
              const chosen = cell.ymd === selected;
              const isToday = cell.ymd === today;
              return (
                <div key={cell.ymd} role="gridcell" aria-selected={chosen}>
                  <button
                    type="button"
                    className="day"
                    ref={(el) => {
                      if (el) cells.current.set(cell.ymd, el);
                      else cells.current.delete(cell.ymd);
                    }}
                    data-status={status}
                    data-today={isToday}
                    data-selected={chosen}
                    data-outside={!cell.inMonth}
                    tabIndex={cell.ymd === focus ? 0 : -1}
                    aria-disabled={status !== "open"}
                    aria-label={`${dayLabel(cell.ymd)}${isToday ? ", today" : ""}, ${STATUS_WORDS[status]}`}
                    onClick={() => pick(cell.ymd)}
                    onKeyDown={(event) => onKey(event, cell.ymd)}
                  >
                    <span>{cell.day}</span>
                    <span className="day-mark" aria-hidden="true" />
                  </button>
                </div>
              );
            })}
          </div>
        ))}
      </div>
      <ul className="legend" aria-label="What the marks mean">
        <li>
          <span className="day-mark" data-status="open" aria-hidden="true" /> Available
        </li>
        <li>
          <span className="day-mark" data-status="full" aria-hidden="true" /> Fully booked
        </li>
        <li>
          <span className="day-mark" data-status="closed" aria-hidden="true" /> Closed
        </li>
        <li>
          <span className="legend-ring" aria-hidden="true" /> Today
        </li>
      </ul>
      {!anyOpen && (
        <p className="hint" role="status">
          No day is open for booking yet.
        </p>
      )}
    </div>
  );
}
