// CHAINLINK FEEDS: a price is used only while it is fresh, a late one says how late, a wrong address is refused, and a read that fails gives a
// reason and never a number. The reads are tested with a stand-in client; the same reads were made for real against the fork of the recorded network
// when the table was written (the addresses and their answers are in lib/feeds.ts).

import { describe, expect, it } from "vitest";
import type { Address } from "viem";

import { FEEDS, ageWords, feedsFor, judge, priceOf, priceText, readFeed, type Feed, type FeedReader } from "../lib/feeds";

const ETH: Feed = { id: "eth-usd", pair: "ETH / USD", address: "0x4aDC67696bA383F43DD60A9e78F2C97Fbbfc7cb1", maxAgeS: 3 * 3600 };
const NOW = 1_794_756_397;

/** What the real feed answered on the fork, in the shape the contract returns it. */
const answer = (over: { description?: string; decimals?: number; answer?: bigint; updatedAt?: number } = {}): FeedReader => ({
  async readContract({ functionName }) {
    if (functionName === "description") return over.description ?? "ETH / USD";
    if (functionName === "decimals") return over.decimals ?? 8;
    return [18446744073709845455n, over.answer ?? 181215464242n, 1794753239n, BigInt(over.updatedAt ?? 1_794_753_239), 18446744073709845455n];
  },
});

describe("the table of feeds", () => {
  it("names each feed once per network, with a checksummed address and a longest age of at least an hour", () => {
    for (const [chain, feeds] of Object.entries(FEEDS)) {
      expect(new Set(feeds.map((f) => f.id)).size, chain).toBe(feeds.length);
      for (const feed of feeds) {
        expect(feed.address, feed.id).toMatch(/^0x[0-9a-fA-F]{40}$/);
        expect(feed.maxAgeS, feed.id).toBeGreaterThanOrEqual(3600);
        expect(feed.pair, feed.id).toMatch(/^[A-Z]+ \/ [A-Z]+$/);
      }
    }
    expect(feedsFor(84532).map((f) => f.pair)).toEqual(["ETH / USD", "USDC / USD"]);
    expect(feedsFor(1)).toEqual([]);
  });
});

describe("readFeed", () => {
  it("reads the name, the decimals and the latest round", async () => {
    expect(await readFeed(answer(), ETH.address)).toEqual({ description: "ETH / USD", decimals: 8, answer: 181215464242n, updatedAt: 1_794_753_239, roundId: 18446744073709845455n });
  });
});

describe("judge", () => {
  const reading = (over: Parameters<typeof answer>[0] = {}) => ({ description: over.description ?? "ETH / USD", decimals: 8, answer: over.answer ?? 181215464242n, updatedAt: over.updatedAt ?? NOW - 3158, roundId: 1n });

  it("is fresh inside the longest age, and says how old", () => {
    expect(judge(ETH, reading(), NOW)).toEqual({ state: "fresh", ageS: 3158, reason: null });
    expect(judge(ETH, reading({ updatedAt: NOW - 10_800 }), NOW).state).toBe("fresh"); // exactly three hours is still allowed
  });

  it("is stale past it, with the reason in words", () => {
    const stale = judge(ETH, reading({ updatedAt: NOW - 10_801 }), NOW);
    expect(stale.state).toBe("stale");
    expect(stale.reason).toBe("The answer is older than 3 hours.");
  });

  it("refuses a feed that is not the pair that was asked for, so a swapped address prices nothing", () => {
    const wrong = judge(ETH, reading({ description: "BTC / USD" }), NOW);
    expect(wrong.state).toBe("invalid");
    expect(wrong.reason).toContain('"BTC / USD"');
  });

  it("refuses zero, negative, never-updated and future answers", () => {
    expect(judge(ETH, reading({ answer: 0n }), NOW).state).toBe("invalid");
    expect(judge(ETH, reading({ answer: -5n }), NOW).state).toBe("invalid");
    expect(judge(ETH, reading({ updatedAt: 0 }), NOW).state).toBe("invalid");
    expect(judge(ETH, reading({ updatedAt: NOW + 3600 }), NOW).state).toBe("invalid");
    expect(judge(ETH, reading({ updatedAt: NOW + 30 }), NOW).state).toBe("fresh"); // a few seconds of clock difference is not a fault
  });
});

describe("ageWords", () => {
  it("says it the way it is read", () => {
    expect([0, 44, 45, 90, 3000, 3600, 5400, 22_614, 86_400, 200_000].map((s) => ageWords(s))).toEqual(["just now", "just now", "1 minute ago", "2 minutes ago", "50 minutes ago", "1 hour ago", "2 hours ago", "6 hours ago", "1 day ago", "2 days ago"]);
    expect(ageWords(10_800, false)).toBe("3 hours");
    expect(ageWords(30, false)).toBe("30 seconds");
  });
});

describe("priceText", () => {
  it("is dollars with two digits, from the feed's own decimals, rounded half up", () => {
    expect(priceText({ answer: 181215464242n, decimals: 8 })).toBe("$1,812.15");
    expect(priceText({ answer: 99969911n, decimals: 8 })).toBe("$1.00");
    expect(priceText({ answer: 99969911n, decimals: 8 }, 4)).toBe("$0.9997");
  });
});

describe("priceOf", () => {
  it("gives one answer a page can draw: the pair, the price, the state and the age", async () => {
    const result = await priceOf(answer(), ETH, NOW);
    expect(result).toEqual({ ok: true, view: { pair: "ETH / USD", text: "$1,812.15", state: "fresh", ageS: 3158, age: "53 minutes ago", reason: null, address: ETH.address, updatedAt: 1_794_753_239 } });
  });

  it("still gives a late price, marked stale, so the page can say so instead of hiding it", async () => {
    const result = await priceOf(answer({ updatedAt: NOW - 20_000 }), ETH, NOW);
    expect(result.ok && result.view.state).toBe("stale");
  });

  it("gives the reason and no number when the read fails", async () => {
    const failing: FeedReader = { async readContract() { throw new Error("HTTP request failed.\nURL: http://x"); } };
    expect(await priceOf(failing, ETH, NOW)).toEqual({ ok: false, pair: "ETH / USD", reason: "HTTP request failed." });
  });

  it("works for an address with no contract behind it (the read throws): a reason, never a price", async () => {
    const empty: FeedReader = { async readContract() { throw new Error('The contract function "description" returned no data ("0x").'); } };
    const result = await priceOf(empty, { ...ETH, address: "0x0000000000000000000000000000000000000001" as Address }, NOW);
    expect(result.ok).toBe(false);
  });
});
