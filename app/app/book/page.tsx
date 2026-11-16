import { BookFlow } from "../../components/kit/book-flow";
import { SampleTag } from "../../components/kit/sample-tag";
import { SAMPLE_SERVICES, sampleAvailability } from "../../lib/sample";

export const metadata = { title: "Book" };
export const dynamic = "force-dynamic";

// BOOK: what, then when. The service is one of at most three cards; the day and time are the calendar and the times of the day; the summary above the one
// button says all three in words before it can be pressed. The services and the days that are open are the kit's sample (tagged); an app passes its own, and
// its own call that saves the booking.
export default function Book() {
  const today = new Date().toISOString().slice(0, 10);
  return (
    <>
      <h1>Book</h1>
      <p className="lead">Choose what you would like, then a day and a time. What you are booking is written out before you confirm.</p>
      <p>
        <SampleTag />
      </p>
      <BookFlow today={today} days={sampleAvailability(today)} services={SAMPLE_SERVICES} />
    </>
  );
}
