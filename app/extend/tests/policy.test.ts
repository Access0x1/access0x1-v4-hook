// THE PAGES' POLICY NAMES EVERY NODE A PAGE READS DIRECTLY (2026-12-05: the Lend page's Robinhood Chain testnet node was missing; Tor reads
// had hidden it, because the worker's requests are not the page's).

import { describe, expect, it } from "vitest";
import { CONTENT_POLICY } from "../components/site";
import { DRAW_NETWORK, NETWORKS, STOCK_NETWORK, lend } from "../deployment";

const connect = CONTENT_POLICY.split("; ").find((d) => d.startsWith("connect-src "))!.split(" ");

describe("connect-src", () => {
  const read = [...Object.values(NETWORKS), STOCK_NETWORK, DRAW_NETWORK, ...lend].flatMap((n) => n.rpcUrls);
  it("has something to check, the lend networks included", () => {
    expect(lend.length).toBeGreaterThan(0);
    expect(read.length).toBeGreaterThan(lend.length);
  });
  it("names every node a page may read", () => {
    expect(read.filter((u) => !connect.includes(new URL(u).origin))).toEqual([]);
  });
});
