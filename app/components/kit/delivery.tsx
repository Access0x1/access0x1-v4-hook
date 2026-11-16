// THE PARTS OF A DELIVERY: the four steps with a word on each (never colour alone), the arrival time, the address, the courier, a picture as
// proof, and the merchant's board. There is no map: an address, a time and a person are what someone waiting needs, and a map tile server
// would learn where people are. The logic is lib/delivery.ts (pure, tested); these only draw it. No hooks, so they render on the server.

import type { CSSProperties, ReactNode } from "react";
import { board, clock, etaWords, isDelivered, percentDone, timeline, type DeliveryEvent, type Order, type Problem } from "../../lib/delivery";
import { telLink } from "../../lib/share";
import { Icon } from "../icons";
import { Picture } from "./picture";

const STATE_WORDS = { done: "Done", current: "Next", upcoming: "Later", problem: "Problem" } as const;

export function DeliveryTimeline({ events, problem = null, timeZone }: { events: readonly DeliveryEvent[]; problem?: Problem; timeZone?: string }) {
  return (
    <ol className="timeline" aria-label="Delivery progress">
      {timeline(events, problem).map((step) => (
        <li key={step.id} data-state={step.state} aria-current={step.state === "current" ? "step" : undefined}>
          <span className="timeline-mark" aria-hidden="true">
            {step.state === "done" && <Icon name="check" size={16} />}
            {step.state === "problem" && <Icon name="alert" size={16} />}
          </span>
          <span className="timeline-label">{step.label}</span>
          <span className="timeline-state">
            {STATE_WORDS[step.state]}
            {step.at ? `, ${clock(step.at, timeZone)}` : ""}
          </span>
        </li>
      ))}
    </ol>
  );
}

export type Address = { lines: readonly string[]; note?: string };
export type Courier = { name: string; vehicle: string; phone: string };

export function DeliveryCard(props: {
  id: string;
  events: readonly DeliveryEvent[];
  problem?: Problem;
  /** When it should arrive (ISO 8601), or null when nobody knows yet. */
  eta: string | null;
  /** The time the page was made (ISO 8601): passed in so the words about the arrival are the same on the server and in the browser. */
  now: string;
  address: Address;
  courier?: Courier | null;
  /** The proof of delivery: a drawn or file picture, with its words. */
  proof?: { alt: string; children: ReactNode } | null;
  timeZone?: string;
}) {
  const delivered = isDelivered(props.events);
  const deliveredAt = props.events.find((e) => e.step === "delivered")?.at ?? null;
  const words = etaWords({ eta: props.eta, now: props.now, delivered: deliveredAt, timeZone: props.timeZone });
  const percent = percentDone(props.events);
  return (
    <article className="panel delivery" aria-label={`Delivery ${props.id}`}>
      <header className="delivery-head">
        <span className="chip" data-state="neutral">
          <Icon name="truck" size={15} />
          Order {props.id}
        </span>
        <p className="eta">
          <strong>{words.headline}</strong>
          <span className="muted">{words.detail}</span>
        </p>
      </header>
      <div className="meter" role="progressbar" aria-label="Delivery progress" aria-valuemin={0} aria-valuemax={100} aria-valuenow={percent}>
        <span style={{ "--p": `${percent}%` } as CSSProperties} />
      </div>
      <DeliveryTimeline events={props.events} problem={props.problem} timeZone={props.timeZone} />
      {props.problem && (
        <p className="notice bad" role="alert">
          {props.problem.note}
        </p>
      )}
      <address className="address">
        <Icon name="pin" size={20} />
        <span>
          {props.address.lines.map((line) => (
            <span key={line}>{line}</span>
          ))}
          {props.address.note && <span className="muted">{props.address.note}</span>}
        </span>
      </address>
      {props.courier && !delivered && (
        <div className="courier">
          <span className="tile">
            <Icon name="user" size={20} />
          </span>
          <span className="courier-who">
            <strong>{props.courier.name}</strong>
            <span className="muted">{props.courier.vehicle}</span>
          </span>
          {telLink(props.courier.phone) && (
            <a className="btn" href={telLink(props.courier.phone) ?? undefined}>
              Call {props.courier.name.split(" ")[0]}
            </a>
          )}
        </div>
      )}
      {delivered && props.proof && (
        <Picture alt={props.proof.alt} ratio="3/2" caption="Proof of delivery">
          {props.proof.children}
        </Picture>
      )}
    </article>
  );
}

/** The merchant's board: one column per stage (five at most), each showing at most five orders and counting the rest. */
export function DeliveryBoard({ orders, timeZone }: { orders: readonly Order[]; timeZone?: string }) {
  const last = (order: Order) => [...order.events].sort((a, b) => a.at.localeCompare(b.at)).at(-1)?.at;
  return (
    <div className="board" role="group" aria-label="Orders by stage">
      {board(orders).map((column) => (
        <section key={column.id} className="board-col" aria-labelledby={`col-${column.id}`}>
          <header>
            <strong id={`col-${column.id}`}>{column.title}</strong>
            <span className="chip" data-state="neutral">
              {column.orders.length}
            </span>
          </header>
          {column.orders.length === 0 ? (
            <p className="muted">Nothing here.</p>
          ) : (
            <ul>
              {column.orders.slice(0, 5).map((order) => (
                <li key={order.id} className="order">
                  <strong>{order.id}</strong>
                  <span>{order.customer}</span>
                  <span className="muted">{order.items}</span>
                  {last(order) && <span className="muted">Updated {clock(last(order) as string, timeZone)}</span>}
                </li>
              ))}
            </ul>
          )}
          {column.orders.length > 5 && <p className="muted">+{column.orders.length - 5} more</p>}
        </section>
      ))}
    </div>
  );
}
