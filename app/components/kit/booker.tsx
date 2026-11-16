"use client";

// A BOOKING IN THREE MOVES: a day, a time, one button. The calendar and the times are the parts on their own (calendar.tsx, slots.tsx); this
// puts them in the order a person reads them and keeps the one primary action at the end. The summary says in words what will be booked before
// the button can be pressed, and the button answers in its four poses (components/action-button.tsx). `onConfirm` is the app's own call (to its
// own server or its own contract); without one the booking is a sample and says so, so nothing pretends to have been saved.

import { useState } from "react";
import { dayLabel, type DayInfo, type Ymd } from "../../lib/calendar";
import { ActionButton } from "../action-button";
import { useAction } from "../use-action";
import { Calendar } from "./calendar";
import { Slots } from "./slots";

export function Booker({
  today,
  days,
  confirm = "Confirm booking",
  done = "Booked",
  what,
  onConfirm,
}: {
  today: Ymd;
  days: Readonly<Record<Ymd, DayInfo>>;
  confirm?: string;
  done?: string;
  /** What is being booked, said first in the summary ("Standard visit ($30.00)"). */
  what?: string;
  onConfirm?: (day: Ymd, slot: string) => Promise<void>;
}) {
  const [day, setDay] = useState<Ymd | null>(null);
  const [slot, setSlot] = useState<string | null>(null);
  const action = useAction();

  return (
    <div className="booker">
      <Calendar
        today={today}
        days={days}
        selected={day}
        onSelect={(value) => {
          setDay(value);
          setSlot(null);
        }}
      />
      {day && <Slots day={day} slots={days[day]?.slots ?? []} selected={slot} onSelect={setSlot} />}
      <div className="booker-summary" aria-live="polite">
        {day && slot ? (
          <p>
            Your booking: {what && <strong>{what}, </strong>}
            <strong>{dayLabel(day)}</strong> at <strong>{slot}</strong>
          </p>
        ) : (
          <p className="muted">{day ? "Now pick a time." : "Pick a day to start."}</p>
        )}
        <ActionButton
          primary
          state={action.state}
          idle={confirm}
          busy="Booking…"
          done={done}
          disabled={!(day && slot)}
          onClick={() =>
            void action.run(async () => {
              if (!day || !slot) return;
              if (onConfirm) return void (await onConfirm(day, slot));
              await new Promise((resolve) => setTimeout(resolve, 600));
              return "This is a sample, so nothing was saved.";
            })
          }
        />
        <p className="hint" data-kind={action.failed ? "error" : undefined} role={action.failed ? "alert" : "status"}>
          {action.message ?? ""}
        </p>
      </div>
    </div>
  );
}
