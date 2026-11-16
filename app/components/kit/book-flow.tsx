"use client";

// A BOOKING IN TWO PARTS: what (one of at most three services, as cards with their length and price), then when (the calendar, the times, the one button).
// The summary above the button says all three in words before it can be pressed: the service, the day and the time. Nothing is saved here (the sample): an app
// passes `onConfirm` to its own server.

import { useState } from "react";
import type { Ymd, DayInfo } from "../../lib/calendar";
import { centsText } from "../../lib/shop";
import { Booker } from "./booker";
import { ChoiceGroup } from "./choice";

export type Service = { id: string; name: string; minutes: number; cents: number; about: string };

export function BookFlow({ today, days, services }: { today: Ymd; days: Readonly<Record<Ymd, DayInfo>>; services: readonly Service[] }) {
  const [serviceId, setServiceId] = useState<string>(services[1]?.id ?? services[0]?.id ?? "");
  const service = services.find((s) => s.id === serviceId);
  return (
    <>
      <section className="panel" aria-labelledby="book-what">
        <h2 id="book-what">What would you like?</h2>
        <ChoiceGroup
          legend="Choose one"
          name="service"
          value={serviceId}
          onChange={setServiceId}
          options={services.map((s) => ({ id: s.id, name: s.name, detail: `${s.minutes} minutes · ${s.about}`, note: centsText(s.cents) }))}
        />
      </section>
      <section className="panel" aria-labelledby="book-when">
        <h2 id="book-when">When?</h2>
        <p className="muted">Press a day, then a time. A dot is open, a ring is fully booked, a dash is closed.</p>
        <Booker today={today} days={days} what={service ? `${service.name} (${centsText(service.cents)})` : undefined} />
      </section>
    </>
  );
}
