"use client";

// THE TABLE DEMO, in the browser because a table takes functions (what is in each column) and a page on the server cannot hand it any: sortable columns, five rows
// a page, a row that can be chosen, and the same table with nothing in it.

import { useState } from "react";
import { formatUsd } from "../../../lib/money";
import { shortWhen, type PaymentRow } from "../../../lib/sales";
import { DataTable, type Column } from "../data-table";
import { Identity } from "../identity";

const columns: Column<PaymentRow>[] = [
  { key: "at", label: "When", value: (r) => r.at, cell: (r) => <time dateTime={r.at}>{shortWhen(r.at)}</time> },
  { key: "payer", label: "Payer", value: (r) => r.payer, cell: (r) => <Identity address={r.payer} size="sm" /> },
  { key: "gross", label: "Amount", align: "end", value: (r) => BigInt(r.gross), cell: (r) => <span className="num">{formatUsd(BigInt(r.gross), 6)}</span> },
  { key: "net", label: "You receive", align: "end", value: (r) => BigInt(r.net), cell: (r) => <span className="num">{formatUsd(BigInt(r.net), 6)}</span> },
];

export function TableDemo({ rows }: { rows: readonly PaymentRow[] }) {
  const [chosen, setChosen] = useState<string | null>(null);
  return (
    <>
      <section className="panel" aria-labelledby="tb-full">
        <h2 id="tb-full">Sort, page, choose</h2>
        <p className="muted">Press a column name to sort by it (again for the other way, a third time for none). Five rows a page, never more. Choose a row and it is marked in words and by a bar at its start.</p>
        <DataTable caption="Payments" columns={columns} rows={rows} rowId={(r) => r.id} initialSort={{ key: "at", direction: "desc" }} selectedId={chosen} onSelect={setChosen} pickLabel={(r) => `Choose the payment at ${shortWhen(r.at)}`} />
      </section>
      <section className="panel" aria-labelledby="tb-empty">
        <h2 id="tb-empty">Nothing in it</h2>
        <DataTable caption="Payments" columns={columns} rows={[]} rowId={(r) => r.id} empty={<p className="muted">No payments yet. They appear here as they come in.</p>} />
      </section>
    </>
  );
}
