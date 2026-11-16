import Link from "next/link";
import { StageBars } from "../../components/kit/bars";
import { LineChart } from "../../components/kit/chart";
import { DataSource } from "../../components/kit/data-source";
import { PageHead } from "../../components/kit/page-head";
import { PaymentsTable } from "../../components/kit/payments";
import { PriceList } from "../../components/kit/price";
import { SampleTag } from "../../components/kit/sample-tag";
import { Agenda, Attention, SidePanel, Workspace } from "../../components/kit/side-panel";
import { Stat, StatGrid } from "../../components/kit/stat";
import { agendaOf, minutesOfDay } from "../../lib/agenda";
import { summary } from "../../lib/chart";
import { formatUsd } from "../../lib/money";
import { attentionItems, moneyChart, openOrders, sparkOf, stageCounts, statChange, usdNumber } from "../../lib/overview";
import { SAMPLE_BOOKINGS, sampleOrders } from "../../lib/sample";
import { compare, daily, dayOf, toRow, type SalesSource } from "../../lib/sales";
import { payerNames, readPrices, salesSnapshot } from "../../lib/sales-data";
import { chooseSource } from "../../lib/sales-source";

export const metadata = { title: "Overview" };
export const dynamic = "force-dynamic";

const PERIODS = [7, 30, 60] as const;
type Period = (typeof PERIODS)[number];
const choosePeriod = (value: string | string[] | undefined): Period => {
  const n = Number(Array.isArray(value) ? value[0] : value);
  return (PERIODS as readonly number[]).includes(n) ? (n as Period) : 30;
};

// OVERVIEW: how the business is doing, in the order a merchant asks. Four key numbers (what came in, what they receive, how many payments, what is open), then
// the money over time, the newest payments and the orders by stage; and, beside them, the side panels: what needs them now, what is on today, and the prices
// the money is worth. The payments come from the source the address names (the sample, the chain or an index), and the page says which. The prices are read
// from the chain on every request. The orders and the day's bookings are the kit's sample, tagged, until an app gives it its own.
export default async function Overview({ searchParams }: { searchParams: Promise<{ source?: string | string[]; days?: string | string[] }> }) {
  const query = await searchParams;
  const now = new Date().toISOString();
  const today = dayOf(now);
  const source = chooseSource(query.source);
  const days = choosePeriod(query.days);
  const [snap, prices] = await Promise.all([salesSnapshot(source, now), readPrices()]);
  const decimals = snap.asset.decimals;
  const names = await payerNames(snap.payments.slice(0, 5).map((p) => p.payer));
  const week = compare(snap.payments, 7, today);
  const trend = daily(snap.payments, 14, today);
  const rows = daily(snap.payments, days, today);
  const chart = moneyChart(rows, decimals);
  const orders = sampleOrders(now);
  const agenda = agendaOf(SAMPLE_BOOKINGS, minutesOfDay(now)).map((b) => ({ id: b.id, time: b.time, title: b.customer, detail: b.service, state: b.state }));
  const attention = attentionItems({ orders, prices, error: snap.error });
  const hrefs = Object.fromEntries((["sample", "chain", "graph"] as const).map((s) => [s, `/merchant?source=${s}&days=${days}`])) as Record<SalesSource, string>;
  const versus = "the 7 days before";

  return (
    <>
      <PageHead title="Overview" lead="How the business is doing: the money that came in, who is waiting, and what needs you." />
      <DataSource current={source} hrefs={hrefs} note={snap.note} error={snap.error} />
      <StatGrid label="Key numbers for the last 7 days">
        <Stat label="Sales" icon="coin" value={formatUsd(week.current.gross, decimals)} change={statChange(week.gross, versus)} hint="last 7 days" spark={sparkOf(trend, decimals)} />
        <Stat label="You receive" icon="download" value={formatUsd(week.current.net, decimals)} change={statChange(week.net, versus)} hint="after the router's fee" spark={sparkOf(trend, decimals, "net")} />
        <Stat label="Payments" icon="receipt" value={week.current.count.toLocaleString("en-US")} change={statChange(week.count, versus)} hint="last 7 days" spark={sparkOf(trend, decimals, "count")} />
        <Stat label="Open orders" icon="truck" value={openOrders(orders).toLocaleString("en-US")} hint="not yet delivered" source="Sample" />
      </StatGrid>
      <Workspace
        sideLabel="What needs you now"
        side={
          <>
            <SidePanel title="Needs you">
              <Attention items={attention} />
            </SidePanel>
            <SidePanel title="Today" action={<SampleTag />}>
              <Agenda items={agenda} />
            </SidePanel>
            <SidePanel title="Prices">
              <PriceList results={prices} />
            </SidePanel>
          </>
        }
      >
        <section className="panel" aria-labelledby="money-in">
          <header className="panel-head">
            <h2 id="money-in">Money in</h2>
            <nav className="seg" aria-label="Period">
              {PERIODS.map((p) => (
                <Link key={p} href={`/merchant?source=${source}&days=${p}`} aria-current={p === days ? "true" : undefined}>
                  {p} days
                </Link>
              ))}
            </nav>
          </header>
          <LineChart
            title={`Sales, last ${days} days`}
            data={chart}
            format="usd"
            summaryText={summary(chart.map((d) => d.value), chart.map((d) => d.label), usdNumber)}
          />
        </section>
        <section className="panel" aria-labelledby="recent">
          <header className="panel-head">
            <h2 id="recent">Recent payments</h2>
            <Link href={`/merchant/money/sales?source=${source}`}>All sales</Link>
          </header>
          <PaymentsTable rows={snap.payments.slice(0, 5).map(toRow)} decimals={decimals} names={names} />
        </section>
        <section className="panel" aria-labelledby="stages">
          <header className="panel-head">
            <h2 id="stages">Orders by stage</h2>
            <SampleTag />
          </header>
          <StageBars counts={stageCounts(orders)} href="/merchant/desk/orders" label="Orders by stage" />
        </section>
      </Workspace>
    </>
  );
}
