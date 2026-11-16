import { DataSource } from "../../../../components/kit/data-source";
import { PageHead } from "../../../../components/kit/page-head";
import { SalesWorkspace } from "../../../../components/kit/payments";
import { Stat, StatGrid } from "../../../../components/kit/stat";
import { formatUsd } from "../../../../lib/money";
import { sparkOf, statChange } from "../../../../lib/overview";
import { compare, daily, dayOf, toRow, type SalesSource } from "../../../../lib/sales";
import { payerNames, salesSnapshot } from "../../../../lib/sales-data";
import { chooseSource } from "../../../../lib/sales-source";

export const metadata = { title: "Sales" };
export const dynamic = "force-dynamic";

// SALES: every payment, newest first, who paid it, what the router kept and what the merchant received. The numbers above the table are the last 30 days against
// the 30 before; the table is sortable and has five rows a page; a payment that is chosen is shown beside it and, when it came from the chain or an index,
// links to its receipt, which is read from the chain (an index is a derived view; the receipt is the proof).
export default async function Sales({ searchParams }: { searchParams: Promise<{ source?: string | string[] }> }) {
  const query = await searchParams;
  const now = new Date().toISOString();
  const today = dayOf(now);
  const source = chooseSource(query.source);
  const snap = await salesSnapshot(source, now);
  const decimals = snap.asset.decimals;
  const names = await payerNames(snap.payments.slice(0, 20).map((p) => p.payer));
  const month = compare(snap.payments, 30, today);
  const trend = daily(snap.payments, 30, today);
  const hrefs = Object.fromEntries((["sample", "chain", "graph"] as const).map((s) => [s, `/merchant/money/sales?source=${s}`])) as Record<SalesSource, string>;
  const versus = "the 30 days before";

  return (
    <>
      <PageHead title="Sales" lead="Every payment, who paid it, what the router kept and what you received. Choose one to see it beside the table." />
      <DataSource current={source} hrefs={hrefs} note={snap.note} error={snap.error} />
      <StatGrid label="Key numbers for the last 30 days">
        <Stat label="Sales" icon="coin" value={formatUsd(month.current.gross, decimals)} change={statChange(month.gross, versus)} hint="last 30 days" spark={sparkOf(trend, decimals)} />
        <Stat label="Router's fee" icon="shield" value={formatUsd(month.current.fee, decimals)} hint="kept by the router" />
        <Stat label="You receive" icon="download" value={formatUsd(month.current.net, decimals)} change={statChange(month.net, versus)} hint="after the fee" spark={sparkOf(trend, decimals, "net")} />
        <Stat label="Payments" icon="receipt" value={month.current.count.toLocaleString("en-US")} change={statChange(month.count, versus)} hint="last 30 days" />
      </StatGrid>
      <SalesWorkspace rows={snap.payments.map(toRow)} decimals={decimals} sample={source === "sample"} names={names} />
    </>
  );
}
