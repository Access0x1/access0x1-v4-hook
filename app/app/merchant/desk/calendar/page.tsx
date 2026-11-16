import { CalendarWorkspace } from "../../../../components/kit/hours";
import { PageHead } from "../../../../components/kit/page-head";
import { SampleTag } from "../../../../components/kit/sample-tag";
import { sampleFullDays } from "../../../../lib/hours";

export const metadata = { title: "Calendar" };
export const dynamic = "force-dynamic";

// CALENDAR: the week's opening hours, and the calendar they make. Change an hour and the calendar below it changes in the same instant. The days that are
// fully booked are the kit's sample (every seventh date), tagged; an app marks the days its own bookings have filled.
export default function Calendar() {
  const today = new Date().toISOString().slice(0, 10);
  void sampleFullDays; // the sample's full days are made inside the workspace from the same function
  return (
    <>
      <PageHead title="Calendar" lead="When you are open, and what customers can book because of it. Change an hour and the calendar changes with it." actions={<SampleTag />} />
      <CalendarWorkspace today={today} />
    </>
  );
}
