import Link from "next/link";
import { DeliveryCard } from "../../components/kit/delivery";
import { SampleArt } from "../../components/kit/sample-art";
import { SampleTag } from "../../components/kit/sample-tag";
import { Icon } from "../../components/icons";
import { board, furthest, isDelivered } from "../../lib/delivery";
import { SAMPLE_ADDRESS, SAMPLE_COURIER, sampleEta, sampleOrders } from "../../lib/sample";

export const metadata = { title: "Track" };
export const dynamic = "force-dynamic";

// TRACK: where an order is. The person types the number they were given (or follows a link, so the page can be sent); the answer is the four steps with a
// word on each, when it should arrive, the address and the courier, a picture as proof once it has arrived, and the reason when something has stopped it.
// There is no map: an address, a time and a person are what someone waiting needs. The orders are the kit's sample (tagged); an app looks its own up.
export default async function Track({ searchParams }: { searchParams: Promise<{ order?: string | string[] }> }) {
  const asked = (await searchParams).order;
  const text = ((Array.isArray(asked) ? asked[0] : asked) ?? "").trim();
  const now = new Date().toISOString();
  const orders = sampleOrders(now);
  const found = text === "" ? null : (orders.find((o) => o.id.toLowerCase() === text.toLowerCase()) ?? null);
  const stage = (id: string) => board(orders).find((c) => c.orders.some((o) => o.id === id))?.title ?? "";
  return (
    <>
      <h1>Track</h1>
      <p className="lead">Where your order is, when it should arrive, and who has it.</p>
      <p>
        <SampleTag />
      </p>
      <form method="get" className="panel" aria-labelledby="find-order">
        <h2 id="find-order">Find your order</h2>
        <div className="field">
          <label htmlFor="order">Order number</label>
          <input id="order" name="order" defaultValue={text} placeholder="A-1040" autoComplete="off" spellCheck={false} />
          <p className="hint">It is on the message that confirmed your order. The address of this page then holds your order, so you can keep it or send it.</p>
        </div>
        <button type="submit">Show my order</button>
      </form>
      {found && (
        <DeliveryCard
          id={found.id}
          events={found.events}
          problem={found.problem ?? null}
          eta={furthest(found.events) === 2 && !found.problem ? sampleEta(now) : null}
          now={now}
          address={SAMPLE_ADDRESS}
          courier={furthest(found.events) === 2 ? SAMPLE_COURIER : null}
          proof={isDelivered(found.events) ? { alt: "The parcel left on the doorstep, in the sun", children: <SampleArt scene="dawn" /> } : null}
        />
      )}
      {text !== "" && !found && (
        <div className="empty" role="status">
          <span className="tile">
            <Icon name="help" size={26} />
          </span>
          <p>
            <strong>No order has that number</strong>
          </p>
          <p className="muted">Check the number on your confirmation and try again, or try one of the sample orders below.</p>
        </div>
      )}
      <section aria-labelledby="try-orders">
        <h2 id="try-orders">Sample orders to try</h2>
        <ul className="sample-orders">
          {orders.map((o) => (
            <li key={o.id}>
              <Link className="btn" href={`/track?order=${o.id}`} aria-current={found?.id === o.id ? "true" : undefined}>
                {o.id} · {stage(o.id)}
              </Link>
            </li>
          ))}
        </ul>
      </section>
    </>
  );
}
