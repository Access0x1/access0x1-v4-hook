// PAYMENTS, SHOWN TWO WAYS. The recent few on the Overview are a plain table of five rows (no state, so it renders on the server). The whole list
// on the Sales page is a sortable, paged table whose rows can be chosen, with the chosen payment beside it: who paid, what the router kept, what
// the merchant received, when, and where to read the receipt. A payment from the chain or an index opens its receipt, which is read from the
// chain; a sample payment says it has none.

"use client";

import Link from "next/link";
import { useState } from "react";
import { formatUsd } from "../../lib/money";
import { whenText } from "../../lib/receipt";
import { shortWhen, type PaymentRow } from "../../lib/sales";
import { Addr } from "../addr";
import { DataTable, type Column } from "./data-table";
import { Identity } from "./identity";
import { SidePanel, Workspace } from "./side-panel";

function columnsFor(decimals: number, names: Readonly<Record<string, string>> = {}): Column<PaymentRow>[] {
  const money = (digits: string) => <span className="num">{formatUsd(BigInt(digits), decimals)}</span>;
  return [
    {
      key: "at",
      label: "When",
      value: (r) => r.at,
      cell: (r) => (
        <time dateTime={r.at} title={whenText(r.at)}>
          {shortWhen(r.at)}
        </time>
      ),
    },
    { key: "payer", label: "Payer", value: (r) => r.payer, cell: (r) => <Identity address={r.payer} name={names[r.payer.toLowerCase()]} size="sm" /> },
    { key: "gross", label: "Amount", align: "end", value: (r) => BigInt(r.gross), cell: (r) => money(r.gross) },
    { key: "net", label: "You receive", align: "end", value: (r) => BigInt(r.net), cell: (r) => money(r.net) },
  ];
}

/** The five newest payments as a plain table, with nothing to choose. */
export function PaymentsTable({ rows, decimals, names }: { rows: readonly PaymentRow[]; decimals: number; names?: Readonly<Record<string, string>> }) {
  const columns = columnsFor(decimals, names);
  if (rows.length === 0) return <p className="side-empty">No payments in this source yet.</p>;
  return (
    <div className="table-scroll">
      <table className="dt-table" role="table">
        <caption className="sr-only">The newest payments</caption>
        <thead role="rowgroup">
          <tr role="row">
            {columns.map((c) => (
              <th key={c.key} scope="col" role="columnheader" data-align={c.align}>
                {c.label}
              </th>
            ))}
          </tr>
        </thead>
        <tbody role="rowgroup">
          {rows.slice(0, 5).map((row) => (
            <tr key={row.id} role="row">
              {columns.map((c) => (
                <td key={c.key} role="cell" data-label={c.label} data-align={c.align}>
                  {c.cell(row)}
                </td>
              ))}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

/** The whole list and, beside it, the payment that was chosen. */
export function SalesWorkspace({ rows, decimals, sample, names }: { rows: readonly PaymentRow[]; decimals: number; sample: boolean; names?: Readonly<Record<string, string>> }) {
  const [chosen, setChosen] = useState<string | null>(null);
  const payment = rows.find((r) => r.id === chosen) ?? null;
  const usd = (digits: string) => formatUsd(BigInt(digits), decimals);
  return (
    <Workspace
      sideLabel="The payment you chose"
      side={
        <SidePanel title="Payment">
          {payment ? (
            <div className="detail">
              <Identity address={payment.payer} name={names?.[payment.payer.toLowerCase()]} />
              <dl className="facts">
                <dt>Amount</dt>
                <dd className="num">{usd(payment.gross)}</dd>
                <dt>Router&apos;s fee</dt>
                <dd className="num">{usd(payment.fee)}</dd>
                <dt>You receive</dt>
                <dd className="num">{usd(payment.net)}</dd>
                <dt>When</dt>
                <dd>{whenText(payment.at)}</dd>
                <dt>Transaction</dt>
                <dd>
                  <Addr value={payment.tx} />
                </dd>
              </dl>
              {sample ? (
                <p className="hint">This is a sample payment, so it has no receipt.</p>
              ) : (
                <Link className="btn" href={`/receipt?tx=${payment.tx}`}>
                  Open the receipt
                </Link>
              )}
            </div>
          ) : (
            <p className="side-empty">Choose a payment in the table to see it here: who paid, what the router kept and what you received.</p>
          )}
        </SidePanel>
      }
    >
      <section className="panel" aria-labelledby="all-payments">
        <header className="panel-head">
          <h2 id="all-payments">All payments</h2>
        </header>
        <DataTable
          caption="All payments"
          hideCaption
          columns={columnsFor(decimals, names)}
          rows={rows}
          rowId={(r) => r.id}
          initialSort={{ key: "at", direction: "desc" }}
          selectedId={chosen}
          onSelect={setChosen}
          pickLabel={(r) => `Show the payment from ${r.payer.slice(0, 6)} at ${whenText(r.at)}`}
          empty={<p className="muted">No payments in this source yet.</p>}
        />
      </section>
    </Workspace>
  );
}
