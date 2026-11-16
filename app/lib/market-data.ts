// THE READS THE UNISWAP PARTS MAKE ON THE SERVER, in one place: the price check (through the one read client, like every other read of this network) and the permissioned
// pools (through KIT_UNISWAP_RPC, a Sepolia read address that only the server has; the browser is never sent it). Every one answers with the reason when it cannot read,
// never with another source's numbers, and nothing here sends a transaction.
//
// The two checks are kept for 30 seconds: a page that shows them is asked for by many people, and a pool's price does not change in a way that matters faster than that.

import { createPublicClient, http, type Address } from "viem";
import { sepolia } from "viem/chains";
import { chain, deployment, kit, record, uniswapHere } from "./chain";
import { feedsFor } from "./feeds";
import { readClient } from "./read-client";
import { uniswapRecord } from "./record";
import type { UniswapCheck, VenuesCheck } from "./services";
import { REFERENCE_USD, priceCheck, readOracle, readSwapVenue, type UniReader } from "./uniswap";
import { checkContracts, parseVenues, readVenue, type VenueConfig, type VenueReader, type VenueResult } from "./venue";

export const CHECK_KEPT_MS = 30_000;

/** A read that is asked for again within `ms` gives the answer it gave. The reads here never reject (they answer `ok: false`), so a failure is kept as an answer too. */
function kept<T>(ms: number, run: () => Promise<T>): () => Promise<T> {
  let hit: { at: number; value: Promise<T> } | null = null;
  return () => {
    if (hit && Date.now() - hit.at < ms) return hit.value;
    const value = run();
    hit = { at: Date.now(), value };
    return value;
  };
}

async function uniswapNow(amount: bigint = REFERENCE_USD): Promise<UniswapCheck> {
  if (!uniswapHere) return { ok: false, reason: "The record has no Uniswap entry for this network." };
  const reader = readClient() as unknown as UniReader;
  const feed = feedsFor(chain.id).find((f) => f.id === "eth-usd");
  const oracle = feed ? await readOracle(reader as never, feed, Math.floor(Date.now() / 1000)) : { ok: false as const, reason: "No ETH / USD feed is recorded for this network." };
  const [check, venue] = await Promise.all([
    priceCheck({ reader, record: uniswapHere, usdc: record.usdc.address, usdDecimals: record.usdc.decimals, usdOut: amount, oracle }),
    readSwapVenue(reader, record.router.address),
  ]);
  return { ok: true, check, venue };
}

/** The price check for one dollar and whether the router can swap-and-pay, kept for 30 seconds. */
export const readUniswap: () => Promise<UniswapCheck> = kept(CHECK_KEPT_MS, () => uniswapNow());
/** The price check for any amount of USDC (not kept: the amount is the caller's). */
export const readUniswapFor = (usdOut: bigint): Promise<UniswapCheck> => uniswapNow(usdOut);

/** The pools this app lists: KIT_VENUES (a JSON list) when it is set, else the `venues` of deployment.json (the app's own file, left out of the release hash). */
export function listedVenues(): { venues: VenueConfig[]; problems: string[] } {
  const raw = process.env.KIT_VENUES;
  if (raw) {
    try {
      return parseVenues(JSON.parse(raw));
    } catch {
      return { venues: [], problems: ["KIT_VENUES is not valid JSON."] };
    }
  }
  return parseVenues(deployment.venues);
}

export type VenuesRead = { check: VenuesCheck; results: VenueResult[]; problems: string[] };

/** The listed pools, each read whole or refused with its reason, through the Sepolia read address. Nothing is read when there is no address, and the address is never shown. */
export async function readVenues(wallet?: Address): Promise<VenuesRead> {
  const rpc = process.env.KIT_UNISWAP_RPC;
  const { venues, problems } = listedVenues();
  if (!rpc) return { check: { configured: false }, results: [], problems };
  const rec = uniswapRecord(kit, sepolia.id);
  if (!rec) return { check: { configured: true, ok: false, reason: "The record has no Uniswap entry for Sepolia." }, results: [], problems };
  const reader = createPublicClient({ chain: sepolia, transport: http(rpc, { timeout: 4000, retryCount: 1 }) }) as unknown as VenueReader;
  const contracts = await checkContracts(reader, rec);
  if (!contracts.ok) return { check: { configured: true, ok: false, reason: contracts.reason }, results: [], problems };
  const results = await Promise.all(venues.map((venue) => readVenue(reader, rec, venue, wallet)));
  const readable = results.filter((r) => r.ok).length;
  const failed = results.flatMap((r, i) => (r.ok ? [] : [`Venue ${i + 1}: ${r.reason}`]));
  return { check: { configured: true, ok: true, network: rec.name, listed: venues.length, readable, problems: [...problems, ...failed] }, results, problems };
}

/** The permissioned-pool check for the Services page, kept for 30 seconds (it has no wallet in it). */
export const readVenuesCheck: () => Promise<VenuesCheck> = kept(CHECK_KEPT_MS, async () => (await readVenues()).check);
