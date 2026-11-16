// CHAINLINK DATA FEEDS, READ WITH NO KEY AND NO SDK: a feed is a contract, its answer is one call on the same read client as everything else, and the
// answer is used only while it is fresh. A price that is late says it is late and how late, and never passes for a current one; a feed whose own
// name is not the pair this page asked for (a wrong address) is refused, so a mistyped or swapped address cannot quietly price anything.
//
// The addresses are the ones Chainlink publishes for the recorded test network; each was read with `cast call <feed> "description()(string)"`,
// `decimals()` and `latestRoundData()` on 2026-11-15 (see tests/feeds.test.ts for what a good answer looks like). The longest a feed may go without
// an update before it is called stale is its own heartbeat plus room, because test-network feeds are updated less often than the main ones.

import { parseAbi, type Address } from "viem";
import { formatUnits } from "./money";

export const FEED_ABI = parseAbi([
  "function description() view returns (string)",
  "function decimals() view returns (uint8)",
  "function latestRoundData() view returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound)",
]);

export type Feed = { id: string; pair: string; address: Address; /** Longest an answer may be before it is called stale, in seconds. */ maxAgeS: number };

export const FEEDS: Readonly<Record<number, readonly Feed[]>> = {
  // Base Sepolia. ETH / USD updates about hourly; USDC / USD about daily (its answer was 6.3 hours old when first read here).
  84532: [
    { id: "eth-usd", pair: "ETH / USD", address: "0x4aDC67696bA383F43DD60A9e78F2C97Fbbfc7cb1", maxAgeS: 3 * 3600 },
    { id: "usdc-usd", pair: "USDC / USD", address: "0xd30e2101a97dcbAeBCBC04F14C3f624E67A35165", maxAgeS: 25 * 3600 },
  ],
};

export const feedsFor = (chainId: number): readonly Feed[] => FEEDS[chainId] ?? [];

export type FeedReading = { description: string; decimals: number; answer: bigint; updatedAt: number; roundId: bigint };

/** The one read a feed needs. A viem public client satisfies this (cast at the call site). */
export type FeedReader = { readContract(args: { address: Address; abi: readonly unknown[]; functionName: string }): Promise<unknown> };

export async function readFeed(reader: FeedReader, address: Address): Promise<FeedReading> {
  const [description, decimals, round] = await Promise.all([
    reader.readContract({ address, abi: FEED_ABI, functionName: "description" }),
    reader.readContract({ address, abi: FEED_ABI, functionName: "decimals" }),
    reader.readContract({ address, abi: FEED_ABI, functionName: "latestRoundData" }),
  ]);
  const [roundId, answer, , updatedAt] = round as readonly [bigint, bigint, bigint, bigint, bigint];
  return { description: String(description), decimals: Number(decimals), answer, updatedAt: Number(updatedAt), roundId };
}

export type PriceState = "fresh" | "stale" | "invalid";

/**
 * Is the answer usable? Invalid when it is zero or negative, was never updated, claims a time in the future (more than a minute ahead of this
 * clock), or does not name the pair that was asked for. Stale when it is older than the feed's longest allowed age. Fresh otherwise.
 */
export function judge(feed: Pick<Feed, "pair" | "maxAgeS">, reading: FeedReading, nowS: number): { state: PriceState; ageS: number; reason: string | null } {
  const ageS = Math.max(0, nowS - reading.updatedAt);
  if (reading.description !== feed.pair) return { state: "invalid", ageS, reason: `This address is not the ${feed.pair} feed: it says ${JSON.stringify(reading.description)}.` };
  if (reading.answer <= 0n) return { state: "invalid", ageS, reason: "The feed answered zero or less." };
  if (reading.updatedAt <= 0) return { state: "invalid", ageS, reason: "The feed has never been updated." };
  if (reading.updatedAt > nowS + 60) return { state: "invalid", ageS: 0, reason: "The feed's time is ahead of this clock." };
  if (ageS > feed.maxAgeS) return { state: "stale", ageS, reason: `The answer is older than ${ageWords(feed.maxAgeS, false)}.` };
  return { state: "fresh", ageS, reason: null };
}

/** "just now", "5 minutes ago", "1 hour ago", "6 hours ago", "2 days ago" (or, with `ago` false, the span: "3 hours"). */
export function ageWords(seconds: number, ago = true): string {
  const s = Math.max(0, Math.floor(seconds));
  const unit = (n: number, one: string) => `${n} ${one}${n === 1 ? "" : "s"}`;
  let span: string;
  if (s < 45) return ago ? "just now" : unit(s, "second");
  if (s < 3600) span = unit(Math.max(1, Math.round(s / 60)), "minute");
  else if (s < 86400) span = unit(Math.round(s / 3600), "hour");
  else span = unit(Math.round(s / 86400), "day");
  return ago ? `${span} ago` : span;
}

/** The price as a person reads it: "$1,812.15". */
export const priceText = (reading: Pick<FeedReading, "answer" | "decimals">, fraction = 2): string => `$${formatUnits(reading.answer, reading.decimals, fraction)}`;

export type PriceView = { pair: string; text: string; state: PriceState; ageS: number; age: string; reason: string | null; address: Address; updatedAt: number };
export type PriceResult = { ok: true; view: PriceView } | { ok: false; pair: string; reason: string };

/** Reads one feed and says what it found, in one answer a page can draw. A read that fails is `ok: false` with the reason, never a number. */
export async function priceOf(reader: FeedReader, feed: Feed, nowS: number): Promise<PriceResult> {
  try {
    const reading = await readFeed(reader, feed.address);
    const verdict = judge(feed, reading, nowS);
    return { ok: true, view: { pair: feed.pair, text: priceText(reading), state: verdict.state, ageS: verdict.ageS, age: ageWords(verdict.ageS), reason: verdict.reason, address: feed.address, updatedAt: reading.updatedAt } };
  } catch (error) {
    return { ok: false, pair: feed.pair, reason: error instanceof Error ? error.message.split("\n")[0] ?? "The read failed." : "The read failed." };
  }
}
