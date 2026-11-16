// THE GRAPH, AS A VIEW OF THE CHAIN AND NEVER AS ITS TRUTH. A subgraph indexes the router's PaymentReceived events into rows a page can ask for with one
// query, which is what a chart of weeks of sales needs and what a public node cannot give in one read. It is also someone else's service, it can lag the
// chain or be wrong about it, and a Studio endpoint is rate-limited and needs a key: so this page reads it on the SERVER only, with the address and key in
// KIT_GRAPH_URL (one secret, never sent to the browser, never printed), shows where the rows came from and how far the index has read, and every row it
// gives still opens its receipt, which is read from the chain. A source that cannot be read gives the reason (never the address) and no rows.
//
// The schema this reads is subgraph/schema.graphql in this folder: one `Payment` entity for each PaymentReceived log, its id the transaction hash and the log
// index (a transaction can emit more than one, and the pair keeps their order).

import type { Address } from "viem";
import type { Asset, Payment, Snapshot } from "./sales";

/** The one query that fills the sales pages: a merchant's payments in one token, newest first, and how far the index has read. */
export const PAYMENTS_QUERY = `query Payments($merchant: BigInt!, $token: Bytes!, $first: Int!) {
  payments(where: { merchantId: $merchant, token: $token }, orderBy: blockTimestamp, orderDirection: desc, first: $first) {
    id
    transactionHash
    blockTimestamp
    buyer
    gross
    fee
    net
  }
  _meta { block { number } hasIndexingErrors }
}`;

export const META_QUERY = "query Meta { _meta { block { number } hasIndexingErrors } }";

/** The most rows one read takes: a merchant's recent history, not the whole of it (the page says so when it was cut). */
export const GRAPH_MAX_ROWS = 500;
export const GRAPH_TIMEOUT_MS = 4000;

/** What a query needs of `fetch`: given an address, a request and a time limit, a response. Passed in so a test needs no network. */
export type GraphFetch = (url: string, init: { method: "POST"; headers: Record<string, string>; body: string; signal: AbortSignal }) => Promise<{ ok: boolean; status: number; json(): Promise<unknown> }>;

const DIGITS = /^\d+$/;
const reasonOf = (error: unknown): string => {
  // The message of a failed request can carry the address (and so the key): say what kind of failure it was, never what it said.
  if (error instanceof Error && (error.name === "TimeoutError" || error.name === "AbortError")) return "The index did not answer in time.";
  return "The index could not be reached.";
};

type Row = { id: unknown; transactionHash: unknown; blockTimestamp: unknown; buyer: unknown; gross: unknown; fee: unknown; net: unknown };
const isRow = (row: unknown): row is Row => typeof row === "object" && row !== null;

/** One row of the index as a payment, or null when it is not shaped like one (the whole answer is then refused: a half-understood index is not shown). */
function toPayment(row: unknown): Payment | null {
  if (!isRow(row)) return null;
  const { id, transactionHash, blockTimestamp, buyer, gross, fee, net } = row;
  if (typeof id !== "string" || typeof transactionHash !== "string" || typeof buyer !== "string") return null;
  for (const n of [blockTimestamp, gross, fee, net]) if (typeof n !== "string" || !DIGITS.test(n)) return null;
  const g = BigInt(gross as string);
  const f = BigInt(fee as string);
  const nt = BigInt(net as string);
  if (g !== f + nt) return null; // the one rule of money here: an index row that does not add up is not believed
  return { id, tx: transactionHash, at: new Date(Number(blockTimestamp) * 1000).toISOString(), payer: buyer, gross: g, fee: f, net: nt };
}

async function ask(doFetch: GraphFetch, url: string, query: string, variables: Record<string, unknown>): Promise<{ data?: unknown; error?: string }> {
  try {
    const res = await doFetch(url, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ query, variables }), signal: AbortSignal.timeout(GRAPH_TIMEOUT_MS) });
    if (!res.ok) return { error: res.status === 401 || res.status === 403 ? "The index refused the request (check its key)." : `The index answered with an error (${res.status}).` };
    const body = (await res.json()) as { data?: unknown; errors?: unknown[] };
    if (Array.isArray(body.errors) && body.errors.length > 0) return { error: "The index could not answer that question." };
    return { data: body.data };
  } catch (error) {
    return { error: reasonOf(error) };
  }
}

type Meta = { block?: { number?: unknown }; hasIndexingErrors?: unknown };

/** How far the index has read, or why it could not say. */
export async function graphMeta(doFetch: GraphFetch, url: string): Promise<{ ok: true; block: string; errors: boolean } | { ok: false; reason: string }> {
  const { data, error } = await ask(doFetch, url, META_QUERY, {});
  if (error) return { ok: false, reason: error };
  const meta = (data as { _meta?: Meta } | undefined)?._meta;
  const number = meta?.block?.number;
  if (typeof number !== "number" && typeof number !== "string") return { ok: false, reason: "The index did not say how far it has read." };
  return { ok: true, block: String(number), errors: meta?.hasIndexingErrors === true };
}

/** A merchant's payments in one token from the index, newest first. `url` is the whole query address (with its key) and is never shown. */
export async function readGraphSales(doFetch: GraphFetch, url: string | undefined, merchantId: bigint | null, token: Address, asset: Asset): Promise<Snapshot> {
  const none = (note: string, error: string): Snapshot => ({ source: "graph", payments: [], asset, note, error });
  if (!url) return none("An index of the chain would show weeks of history here, with each row opening its receipt from the chain.", "The Graph is not connected: set KIT_GRAPH_URL on the server.");
  if (merchantId === null) return none("No merchant is set, so there is no one to read payments for.", "No merchant id (NEXT_PUBLIC_ACCESS0X1_MERCHANT).");
  const { data, error } = await ask(doFetch, url, PAYMENTS_QUERY, { merchant: merchantId.toString(), token: token.toLowerCase(), first: GRAPH_MAX_ROWS });
  if (error) return none("The index could not be read, so no payments are shown.", error);
  const body = data as { payments?: unknown; _meta?: Meta } | undefined;
  if (!Array.isArray(body?.payments)) return none("The index could not be read, so no payments are shown.", "The index answered something this page does not understand.");
  const payments: Payment[] = [];
  for (const row of body.payments) {
    const payment = toPayment(row);
    if (!payment) return none("The index could not be read, so no payments are shown.", "A row of the index is not a payment that adds up, so none of it is shown.");
    payments.push(payment);
  }
  const block = body._meta?.block?.number;
  const read = block === undefined ? "" : ` It has read as far as block ${Number(block).toLocaleString("en-US")}${body._meta?.hasIndexingErrors === true ? ", and it reports errors" : ""}.`;
  const cut = payments.length >= GRAPH_MAX_ROWS ? ` Only the newest ${GRAPH_MAX_ROWS} are shown.` : "";
  return {
    source: "graph",
    payments,
    asset,
    ...(block === undefined ? {} : { block: String(block) }),
    note: `From an index of the chain (The Graph): a derived view that can lag it. Open a payment's receipt to read it from the chain itself.${read}${cut}`,
  };
}
