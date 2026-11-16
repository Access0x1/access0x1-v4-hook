// THE DEMOS OF DATA: key numbers, a chart, a table, a price and a person, each in the states it can be in (up, down, new, empty, late, unreadable). The numbers come
// from the kit's sample (lib/sample.ts) and the page that shows a demo tags them as a sample.

import type { Address } from "viem";
import type { PriceResult } from "../../../lib/feeds";
import { summary } from "../../../lib/chart";
import { change } from "../../../lib/money";
import { moneyChart, sparkOf, statChange, usdNumber } from "../../../lib/overview";
import { SAMPLE_PROFILE } from "../../../lib/sample";
import { daily, dayOf, sampleSales, toRow } from "../../../lib/sales";
import { LineChart } from "../chart";
import { Avatar, Identity, ProfileCard } from "../identity";
import { PriceList } from "../price";
import { Stat, StatGrid } from "../stat";
import { TableDemo } from "./table-demo";

const Cell = ({ title, children }: { title: string; children: React.ReactNode }) => (
  <div className="demo-cell">
    <h3>{title}</h3>
    {children}
  </div>
);

export function StatDemo() {
  const now = new Date().toISOString();
  const rows = daily(sampleSales(now), 14, dayOf(now));
  const spark = sparkOf(rows, 6);
  return (
    <>
      <section aria-labelledby="st-up">
        <h2 id="st-up">A number, how it compares, and where it came from</h2>
        <p className="muted">The name, the value in large type, an arrow with a percentage and the same said in words for a screen reader, and a line of the last days. It is never colour alone.</p>
        <StatGrid label="Key numbers">
          <Stat label="Sales" icon="coin" value="$1,944.20" change={statChange(change(124_000n, 100_000n), "the 7 days before")} hint="last 7 days" spark={spark} />
          <Stat label="Refunds" icon="receipt" value="$48.00" change={statChange(change(150n, 100n), "the 7 days before", "less")} hint="last 7 days" />
          <Stat label="Payments" icon="receipt" value="26" change={statChange(change(5n, 0n), "the 7 days before")} hint="last 7 days" />
          <Stat label="Open orders" icon="truck" value="4" hint="not yet delivered" source="Sample" />
        </StatGrid>
      </section>
      <section aria-labelledby="st-bad">
        <h2 id="st-bad">A number that is about the health of something</h2>
        <StatGrid label="Health">
          <Stat label="ETH price" icon="coin" value="$1,812.15" state="unknown" hint="updated 5 hours ago, late" source="Chainlink" />
          <Stat label="The index" icon="plug" value="Not read" state="bad" hint="it did not answer in time" source="The Graph" />
          <Stat label="Names" icon="user" value="Off" hint="no registry is set" />
          <Stat label="Same as before" icon="chart" value="$300.00" change={statChange(change(5n, 5n), "the 7 days before")} />
        </StatGrid>
      </section>
    </>
  );
}

export function ChartDemo() {
  const now = new Date().toISOString();
  const today = dayOf(now);
  const sales = sampleSales(now);
  const month = moneyChart(daily(sales, 30, today), 6);
  const one = moneyChart(daily(sales.slice(0, 1), 1, today), 6);
  return (
    <>
      <section className="panel" aria-labelledby="ch-full">
        <h2 id="ch-full">Thirty days</h2>
        <p className="muted">Move the pointer, or press Tab to reach the chart and use the arrow keys: the readout names the day and the number. Behind &ldquo;Show the numbers&rdquo; is every one, in a table.</p>
        <LineChart title="Sales, last 30 days" data={month} format="usd" summaryText={summary(month.map((d) => d.value), month.map((d) => d.label), usdNumber)} />
      </section>
      <div className="demo-grid">
        <Cell title="One point">
          <LineChart title="Sales today" data={one} format="usd" summaryText={summary(one.map((d) => d.value), one.map((d) => d.label), usdNumber)} />
        </Cell>
        <Cell title="Nothing yet">
          <LineChart title="Sales" data={[]} format="usd" summaryText="Nothing to show yet." />
        </Cell>
      </div>
    </>
  );
}

export function TableDemoPage() {
  const rows = sampleSales(new Date().toISOString()).slice(0, 23).map(toRow);
  return <TableDemo rows={rows} />;
}

const ETH = "0x4aDC67696bA383F43DD60A9e78F2C97Fbbfc7cb1" as Address;
const fresh: PriceResult = { ok: true, view: { pair: "ETH / USD", text: "$1,812.15", state: "fresh", ageS: 3158, age: "53 minutes ago", reason: null, address: ETH, updatedAt: 0 } };
const late: PriceResult = { ok: true, view: { pair: "USDC / USD", text: "$1.00", state: "stale", ageS: 100_000, age: "1 day ago", reason: "The answer is older than 25 hours.", address: ETH, updatedAt: 0 } };
const unread: PriceResult = { ok: false, pair: "BTC / USD", reason: "The network did not answer." };

export function PriceDemo() {
  return (
    <>
      <section className="panel" aria-labelledby="pr-all">
        <h2 id="pr-all">Fresh, late and unreadable</h2>
        <p className="muted">A price is shown with how old it is and who said it. A late one still shows its number and says it is late; one that could not be read shows the reason and no number at all.</p>
        <PriceList results={[fresh, late, unread]} note="These three are made up for this page. They were read from no chain." />
      </section>
      <section className="panel" aria-labelledby="pr-none">
        <h2 id="pr-none">No feeds for this network</h2>
        <PriceList results={[]} />
      </section>
    </>
  );
}

export function IdentityDemo() {
  const a = SAMPLE_PROFILE.address;
  return (
    <>
      <section aria-labelledby="id-profile">
        <h2 id="id-profile">A profile, drawn the way a name service draws one</h2>
        <p className="muted">A banner, the round picture lifted over its edge, the name large, the address small with Copy, a line about them and the records they published. The picture is drawn from the address, so the same address looks the same everywhere and nothing is fetched. Records are printed as given and never followed.</p>
        <ProfileCard profile={SAMPLE_PROFILE} />
      </section>
      <section className="panel" aria-labelledby="id-chip">
        <h2 id="id-chip">The chip, in three sizes, with and without a name</h2>
        <div className="demo-grid">
          <Cell title="With a name">
            <Identity address={a} name="yourname.eth" />
          </Cell>
          <Cell title="Address only">
            <Identity address={a} />
          </Cell>
          <Cell title="A note under it">
            <Identity address={a} note="Connected" size="sm" />
          </Cell>
          <Cell title="The pictures alone">
            <p style={{ display: "flex", gap: "0.5rem", margin: 0 }}>
              {[0, 1, 2, 3, 4, 5].map((i) => (
                <Avatar key={i} address={`0x${(0x2000 + i).toString(16).padStart(40, "0")}`} size="lg" />
              ))}
            </p>
          </Cell>
        </div>
      </section>
    </>
  );
}
