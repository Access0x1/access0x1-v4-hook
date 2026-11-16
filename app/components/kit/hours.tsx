"use client";

// THE MERCHANT'S CALENDAR: the week's opening hours as seven rows (a switch for open or closed, and two times), and, beside them, the calendar those hours
// make over the next weeks. Change an hour and the calendar changes in the same instant, because both read lib/hours.ts. A row that does not make sense
// (it closes before it opens) says so under itself in words and in the error colour, and the one Save button will not pretend to have saved until every row
// is right. Choosing a day shows its hours and its times in the side panel. Nothing is saved here (the sample): the page says so when it answers.

import { useMemo, useState } from "react";
import { dayLabel, type Ymd } from "../../lib/calendar";
import { DAY_NAMES, DEFAULT_HOURS, DISPLAY_ORDER, availabilityFrom, hoursWords, sampleFullDays, validateDay, weekSummary, type DayHours, type WeekHours } from "../../lib/hours";
import { ActionButton } from "../action-button";
import { useAction } from "../use-action";
import { Calendar } from "./calendar";
import { SidePanel, Workspace } from "./side-panel";
import { Switch } from "./switch";

export function CalendarWorkspace({ today }: { today: Ymd }) {
  const [hours, setHours] = useState<WeekHours>(DEFAULT_HOURS);
  const [selected, setSelected] = useState<Ymd | null>(null);
  const action = useAction();
  const days = useMemo(() => availabilityFrom(hours, today, 45, sampleFullDays(today)), [hours, today]);
  const info = selected ? days[selected] : undefined;
  const problems = DISPLAY_ORDER.filter((d) => validateDay(hours[d] as DayHours) !== null);

  function change(day: number, patch: Partial<DayHours>) {
    setHours((previous) => previous.map((h, i) => (i === day ? { ...h, ...patch } : h)) as unknown as WeekHours);
  }

  return (
    <Workspace
      sideLabel="The day you chose"
      side={
        <SidePanel title={selected ? dayLabel(selected) : "A day"}>
          {selected && info ? (
            <div className="detail">
              <p>
                <strong>{hoursWords(hours, selected)}</strong>
              </p>
              {info.status === "open" && (
                <p>
                  {info.slots.length} times to book, from {info.slots[0]} to {info.slots.at(-1)}.
                </p>
              )}
              {info.status === "full" && <p>Fully booked: every time on this day is taken.</p>}
              {info.status === "closed" && <p>Nobody can book this day.</p>}
              <p className="hint">The bookings themselves are the kit&apos;s sample: an app shows its own here.</p>
            </div>
          ) : (
            <p className="side-empty">Choose a day on the calendar to see its hours and its times.</p>
          )}
        </SidePanel>
      }
    >
      <section className="panel" aria-labelledby="hours-title">
        <header className="panel-head">
          <h2 id="hours-title">Opening hours</h2>
        </header>
        <p className="muted" aria-live="polite">
          {weekSummary(hours)}
        </p>
        <ul className="hours">
          {DISPLAY_ORDER.map((d) => {
            const day = hours[d] as DayHours;
            const problem = validateDay(day);
            return (
              <li key={d} className="hours-row">
                <Switch checked={day.open} onChange={(open) => change(d, { open })}>
                  {DAY_NAMES[d]}
                </Switch>
                <span className="hours-times">
                  <label className="sr-only" htmlFor={`from-${d}`}>
                    {DAY_NAMES[d]} opens
                  </label>
                  <input id={`from-${d}`} type="time" step={1800} value={day.from} disabled={!day.open} aria-invalid={problem ? true : undefined} onChange={(e) => change(d, { from: e.target.value })} />
                  <span aria-hidden="true">to</span>
                  <label className="sr-only" htmlFor={`to-${d}`}>
                    {DAY_NAMES[d]} closes
                  </label>
                  <input id={`to-${d}`} type="time" step={1800} value={day.to} disabled={!day.open} aria-invalid={problem ? true : undefined} onChange={(e) => change(d, { to: e.target.value })} />
                </span>
                {problem && (
                  <p className="hint" data-kind="error" role="alert">
                    {problem}
                  </p>
                )}
              </li>
            );
          })}
        </ul>
        <div className="hours-save">
          <ActionButton
            primary
            state={action.state}
            idle="Save hours"
            busy="Saving…"
            done="Saved"
            error="Fix the times first"
            onClick={() =>
              void action.run(async () => {
                if (problems.length > 0) throw new Error("Some days have times that do not make sense. They are marked above.");
                return "This is a sample, so nothing was saved.";
              })
            }
          />
          <p className="hint" data-kind={action.failed ? "error" : undefined} role="status">
            {action.message ?? ""}
          </p>
        </div>
      </section>
      <section className="panel" aria-labelledby="cal-title">
        <header className="panel-head">
          <h2 id="cal-title">The next weeks</h2>
        </header>
        <p className="muted">What a customer will see, made from the hours above.</p>
        <Calendar today={today} days={days} selected={selected} onSelect={setSelected} />
      </section>
    </Workspace>
  );
}
