// THE READS THE DASHBOARD PAGES MAKE ON THE SERVER, in one place: the payments from the chosen source, the prices from the recorded feeds, and the names of the
// payers where a registry can be read. The chain reads use the one read client (lib/read-client.ts); the index and the registry are read only when their
// setting is on the server (KIT_GRAPH_URL, KIT_ENS_RPC). Every one answers with the reason when it cannot read, never with another source's numbers.

import { chain, merchantId, record } from "./chain";
import { ensReader, namesFor } from "./ens";
import { feedsFor, priceOf, type PriceResult } from "./feeds";
import { readGraphSales, type GraphFetch } from "./graph";
import { readClient } from "./read-client";
import type { SalesSource, Snapshot } from "./sales";
import { readChainSales, sampleSnapshot } from "./sales-source";

/** The payments from one source. The sample is made for `now`; the chain is read for the configured merchant; an index only when it is switched on. */
export async function salesSnapshot(source: SalesSource, now: string): Promise<Snapshot> {
  const asset = { symbol: "USDC", decimals: record.usdc.decimals };
  if (source === "sample") return sampleSnapshot(now, asset);
  if (source === "chain") return readChainSales(readClient() as never, record, merchantId());
  return readGraphSales(fetch as unknown as GraphFetch, process.env.KIT_GRAPH_URL, merchantId(), record.usdc.address, asset);
}

/** Every recorded price feed for the network, each read and judged now. */
export async function readPrices(): Promise<PriceResult[]> {
  const nowS = Math.floor(Date.now() / 1000);
  const client = readClient();
  return Promise.all(feedsFor(chain.id).map((feed) => priceOf(client as never, feed, nowS)));
}

/** The trusted names of some payers, or none at all when no registry can be read: a name is a nicety and a page never waits on it for long. */
export async function payerNames(payers: readonly string[]): Promise<Record<string, string>> {
  if (!process.env.KIT_ENS_RPC) return {};
  const status = await ensReader(process.env.KIT_ENS_RPC);
  return status.ok ? namesFor(status.reader, payers) : {};
}
