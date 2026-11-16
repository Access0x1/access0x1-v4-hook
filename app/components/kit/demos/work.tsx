// THE DEMOS OF THE MERCHANT'S AND THE SHOPPER'S WORK: pictures to upload, opening hours, the orders board, a shop and its plans. Each is the real part the Merchant and
// Customer pages are built from, with the kit's sample in it. The dates are made when the page is, from the server's clock, and passed down as props.

import { SAMPLE_PLANS, SAMPLE_PRODUCTS, sampleOrders } from "../../../lib/sample";
import { CalendarWorkspace } from "../hours";
import { MediaLibrary } from "../media";
import { OrdersWorkspace } from "../orders";
import { Plans } from "../plans";
import { ShopFront } from "../shop-front";

export function UploadDemo() {
  return (
    <section className="panel" aria-labelledby="up-one">
      <h2 id="up-one">Drop them, describe them, publish them</h2>
      <p className="muted">
        A picture is checked when it arrives (the kind of file, its size, how many), shown from your browser&apos;s own memory, and needs a few words about what is in it before it can be published. Nothing is sent
        anywhere by this page.
      </p>
      <MediaLibrary />
    </section>
  );
}

export function HoursDemo() {
  const today = new Date().toISOString().slice(0, 10);
  return (
    <section aria-labelledby="hr-one">
      <h2 id="hr-one">Seven rows, and the calendar they make</h2>
      <p className="muted">Change an hour and the calendar changes in the same instant. A row that closes before it opens says so under itself, and Save will not pretend to have saved until every row is right.</p>
      <CalendarWorkspace today={today} />
    </section>
  );
}

export function OrdersDemo() {
  return (
    <section aria-labelledby="or-one">
      <h2 id="or-one">One column for each stage</h2>
      <p className="muted">Choose an order to see where it is and the one thing to do next. Doing it moves the order to the next column at once.</p>
      <OrdersWorkspace orders={sampleOrders(new Date().toISOString())} />
    </section>
  );
}

export function ShopDemo() {
  return (
    <section aria-labelledby="sh-one">
      <h2 id="sh-one">Products, a quantity on each, and the cart beside them</h2>
      <p className="muted">The cart says what is in it line by line and what it comes to, in whole cents. Pay is the one way forward.</p>
      <ShopFront products={SAMPLE_PRODUCTS} />
    </section>
  );
}

export function PlansDemo() {
  return (
    <section aria-labelledby="pl-one">
      <h2 id="pl-one">Three plans, the middle one recommended</h2>
      <p className="muted">Three is the most a person is asked to choose among at once. A year costs ten months, and the page says exactly that, with what it comes to by the month.</p>
      <Plans plans={SAMPLE_PLANS} />
    </section>
  );
}
