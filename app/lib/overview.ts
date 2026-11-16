// THE OVERVIEW, AS PURE FUNCTIONS: the key numbers with how each compares, the points of the chart written in words, and the orders counted by stage.
// The pages (app/merchant/page.tsx and sales/page.tsx) only draw what these decide, so what a page says is tested without a page.

import { MONTHS, WEEKDAYS, weekdayOf, type Ymd } from "./calendar";
import type { ChartDatum } from "./chart";
import { board } from "./delivery";
import type { Order } from "./delivery";
import { change, changeWords, formatUsd, type Change } from "./money";
import type { PriceResult } from "./feeds";
import type { DayRow } from "./sales";

export type Tone = "good" | "bad" | "neutral";
/** How a key number compares with before: the short mark ("12.5%"), the sentence for a screen reader, and whether it is good news. */
export type StatChange = { direction: Change["direction"]; short: string; words: string; tone: Tone };

/** A change as a stat shows it. More of something wanted (sales) is good; `wanted: "less"` is for something that should fall. */
export function statChange(value: Change, versus: string, wanted: "more" | "less" = "more"): StatChange {
  const words = changeWords(value, versus);
  if (value.direction === "flat") return { direction: "flat", short: "No change", words, tone: "neutral" };
  if (value.direction === "new") return { direction: "new", short: "New", words, tone: wanted === "more" ? "good" : "bad" };
  const up = value.direction === "up";
  return { direction: value.direction, short: `${value.percent}%`, words, tone: up === (wanted === "more") ? "good" : "bad" };
}

/** "Tue 12 Nov": a day for a chart's readout and its table. */
export function shortDay(day: Ymd): string {
  const [, m, d] = day.split("-").map(Number) as [number, number, number];
  return `${WEEKDAYS[weekdayOf(day)]?.slice(0, 3)} ${d} ${MONTHS[m - 1]?.slice(0, 3)}`;
}

/** The chart of money in: one point a day, the number plain, the text the readout shows ("$84.20 · 3 payments"). */
export function moneyChart(rows: readonly DayRow[], decimals: number): ChartDatum[] {
  return rows.map((row) => ({
    label: shortDay(row.day),
    short: String(Number(row.day.slice(8))),
    value: Number(row.gross) / 10 ** decimals,
    text: `${formatUsd(row.gross, decimals)} · ${row.count} payment${row.count === 1 ? "" : "s"}`,
  }));
}

/** A whole-dollar axis label: "$250", "$1,000", and "$0.50" for a chart whose top is small. */
export const axisUsd = (value: number): string => (value >= 10 || Number.isInteger(value) ? `$${Math.round(value).toLocaleString("en-US")}` : `$${value.toFixed(2)}`);

/** The recent daily values for a sparkline, as plain numbers. */
export const sparkOf = (rows: readonly DayRow[], decimals: number, pick: "gross" | "net" | "count" = "gross"): number[] => rows.map((r) => (pick === "count" ? r.count : Number(r[pick]) / 10 ** decimals));

export type StageCount = { id: string; title: string; count: number; tone: "bad" | "normal"; share: number };

/** Orders counted by stage, each as a share of the largest, so the bars are drawn against each other. */
export function stageCounts(orders: readonly Order[]): StageCount[] {
  const columns = board(orders);
  const most = Math.max(1, ...columns.map((c) => c.orders.length));
  return columns.map((c) => ({ id: c.id, title: c.title, count: c.orders.length, tone: c.id === "problem" ? "bad" : "normal", share: Math.round((c.orders.length / most) * 100) }));
}

/** The orders still open (not delivered): what a merchant has to do something about. */
export const openOrders = (orders: readonly Order[]): number => board(orders).filter((c) => c.id !== "delivered").reduce((n, c) => n + c.orders.length, 0);

/** A number that is already a plain number (a chart's), written as dollars: "$1,240.50". */
export const usdNumber = (value: number): string => `$${value.toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;

export type AttentionItem = {
  id: string;
  tone: "bad" | "warn" | "ok";
  title: string;
  detail: string;
  href?: string;
  action?: string;
  /** True when it comes from the kit's sample orders, so it is marked as one. */
  sample?: boolean;
};

/**
 * What needs the merchant, most urgent first: a source that could not be read, a price that is late or unusable, an order with a problem, new orders
 * waiting. Each says what, why, and where to go. Nothing is invented: an item is here because a check found it.
 */
export function attentionItems(input: { orders: readonly Order[]; prices: readonly PriceResult[]; error?: string }): AttentionItem[] {
  const items: AttentionItem[] = [];
  if (input.error) items.push({ id: "source", tone: "bad", title: "The payments could not be read", detail: input.error, href: "/merchant/settings/connections", action: "See why" });
  for (const price of input.prices) {
    if (!price.ok) items.push({ id: `price-${price.pair}`, tone: "warn", title: `The ${price.pair} price could not be read`, detail: price.reason, href: "/merchant/settings/connections", action: "Look" });
    else if (price.view.state === "invalid") items.push({ id: `price-${price.view.pair}`, tone: "bad", title: `The ${price.view.pair} feed cannot be used`, detail: price.view.reason ?? "Its answer is not usable.", href: "/merchant/settings/connections", action: "Look" });
    else if (price.view.state === "stale") items.push({ id: `price-${price.view.pair}`, tone: "warn", title: `The ${price.view.pair} price is out of date`, detail: `Updated ${price.view.age}. ${price.view.reason ?? ""}`.trim(), href: "/merchant/settings/connections", action: "Look" });
  }
  for (const order of input.orders) {
    if (order.problem) items.push({ id: `order-${order.id}`, tone: "bad", title: `Order ${order.id} has a problem`, detail: order.problem.note, href: "/merchant/desk/orders", action: "Open", sample: true });
  }
  const fresh = input.orders.filter((o) => !o.problem && o.events.length === 1 && o.events[0]?.step === "placed");
  if (fresh.length > 0) {
    items.push({ id: "new-orders", tone: "warn", title: `${fresh.length} new order${fresh.length === 1 ? "" : "s"} waiting`, detail: fresh.map((o) => `${o.id}, ${o.customer}`).join("; "), href: "/merchant/desk/orders", action: "Open", sample: true });
  }
  const rank = { bad: 0, warn: 1, ok: 2 } as const;
  return items.sort((a, b) => rank[a.tone] - rank[b.tone]);
}
