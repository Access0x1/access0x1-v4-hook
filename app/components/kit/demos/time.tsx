// THE DEMOS OF TIME AND ORDERS: the calendar with its times, and a delivery in every stage. The dates and times are made when the page is, from the
// clock of the server, and passed down as props, so what the server draws and what the browser draws are the same.

import type { ReactNode } from "react";
import { SAMPLE_ADDRESS, SAMPLE_COURIER, sampleAvailability, sampleEta, sampleOrders } from "../../../lib/sample";
import { Booker } from "../booker";
import { Calendar } from "../calendar";
import { DeliveryBoard, DeliveryCard, DeliveryTimeline } from "../delivery";
import { SampleArt } from "../sample-art";

const Cell = ({ title, children }: { title: string; children: ReactNode }) => (
  <div className="demo-cell">
    <h3>{title}</h3>
    {children}
  </div>
);

export function CalendarDemo() {
  const today = new Date().toISOString().slice(0, 10);
  return (
    <>
      <section className="panel" aria-labelledby="cal-booker">
        <h2 id="cal-booker">Book a day and a time</h2>
        <p className="muted">
          Press a day, then a time. A dot is open, a ring is fully booked, a dash is closed, and the words say the same. The arrow keys move a day or a week; Home and End go to the ends of the
          week; PageUp and PageDown change the month.
        </p>
        <Booker today={today} days={sampleAvailability(today)} />
      </section>
      <section className="panel" aria-labelledby="cal-empty">
        <h2 id="cal-empty">Nothing open yet</h2>
        <p className="muted">A business that has not set up its days shows a calendar that says so, instead of a month of dead buttons.</p>
        <Calendar today={today} days={{}} />
      </section>
    </>
  );
}

export function DeliveriesDemo() {
  const now = new Date().toISOString();
  const [, preparing, onTheWay, delivered, stuck] = sampleOrders(now);
  const placed = sampleOrders(now)[0];
  return (
    <>
      <section aria-labelledby="del-way">
        <h2 id="del-way">On its way</h2>
        <p className="muted">The arrival time, how far along, the four steps with a word on each, the address and the courier. There is no map.</p>
        {onTheWay && <DeliveryCard id={onTheWay.id} events={onTheWay.events} eta={sampleEta(now)} now={now} address={SAMPLE_ADDRESS} courier={SAMPLE_COURIER} />}
      </section>
      <section aria-labelledby="del-done">
        <h2 id="del-done">Delivered, with proof</h2>
        {delivered && (
          <DeliveryCard id={delivered.id} events={delivered.events} eta={null} now={now} address={SAMPLE_ADDRESS} proof={{ alt: "The parcel left on the doorstep, in the sun", children: <SampleArt scene="dawn" /> }} />
        )}
      </section>
      <section aria-labelledby="del-stuck">
        <h2 id="del-stuck">When something goes wrong</h2>
        {stuck && <DeliveryCard id={stuck.id} events={stuck.events} problem={stuck.problem} eta={null} now={now} address={SAMPLE_ADDRESS} />}
      </section>
      <section className="panel" aria-labelledby="del-stages">
        <h2 id="del-stages">Every stage</h2>
        <div className="demo-grid">
          <Cell title="Placed">{placed && <DeliveryTimeline events={placed.events} />}</Cell>
          <Cell title="Being prepared">{preparing && <DeliveryTimeline events={preparing.events} />}</Cell>
          <Cell title="On the way">{onTheWay && <DeliveryTimeline events={onTheWay.events} />}</Cell>
          <Cell title="Delivered">{delivered && <DeliveryTimeline events={delivered.events} />}</Cell>
        </div>
      </section>
      <section aria-labelledby="del-board">
        <h2 id="del-board">The merchant&apos;s board</h2>
        <p className="muted">One column for each stage, five at most, with the orders in it. A problem has a column of its own, so it is never buried.</p>
        <DeliveryBoard orders={sampleOrders(now)} />
      </section>
    </>
  );
}
