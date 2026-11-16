// THE SERVICES PAGE TELLS THE TRUTH: a service is live only when something was read from it, late when what it answered is late, unreadable or not to be trusted, ready when it
// is built and waiting for a setting, and "in your app" when it is not in the kit by design; the states come from the checks, and a secret is never in the words.

import { describe, expect, it } from "vitest";
import type { Address, Hex } from "viem";

import type { PriceResult } from "../lib/feeds";
import { FEATURES } from "../lib/features";
import { GROUPS, STATE_WORDS, inGroup, services, tally, type UniswapCheck, type VenuesCheck } from "../lib/services";
import type { PoolQuote, PriceCheck, Quoted, SwapVenue } from "../lib/uniswap";

const ETH = "0x4aDC67696bA383F43DD60A9e78F2C97Fbbfc7cb1" as Address;
const fresh: PriceResult = { ok: true, view: { pair: "ETH / USD", text: "$1,812.15", state: "fresh", ageS: 3158, age: "53 minutes ago", reason: null, address: ETH, updatedAt: 1 } };
const stale: PriceResult = { ok: true, view: { ...fresh.view, state: "stale", reason: "The answer is older than 3 hours." } };
const unread: PriceResult = { ok: false, pair: "USDC / USD", reason: "HTTP request failed." };
const get = (list: ReturnType<typeof services>, id: string) => list.find((s) => s.id === id)!;

const ID = `0x${"ab".repeat(32)}` as Hex;
const shape = (fee: number) => ({ fee, tickSpacing: 10 });
const quoted = (fee: number, amountIn: bigint, deviationBps: number | null): Quoted => ({ status: "quoted", shape: shape(fee), id: ID, liquidity: 1n, amountIn, gas: 36_610n, deviationBps });
const oracle = { ok: true as const, reading: { answer: 180690423387n, decimals: 8, ageS: 217 } };
// What Base Sepolia's pools said at block 59,212,560 (tests/fixtures-uniswap.ts): two quoted and far from Chainlink, one empty, one too thin.
const poolsApart: PoolQuote[] = [{ status: "no-liquidity", shape: shape(100), id: ID }, quoted(500, 521703912593220n, -579), { status: "too-thin", shape: shape(3000), id: ID, liquidity: 1n }, quoted(10000, 517020658371963n, -751)];
const apart: PriceCheck = { usdOut: 1_000_000n, pools: poolsApart, fairIn: 553432761546092n, oracle, best: null, verdict: "disagrees" };
const goodPool = quoted(500, 553_000_000_000_000n, 10);
const agreeing: PriceCheck = { usdOut: 1_000_000n, pools: [goodPool], fairIn: 553432761546092n, oracle, best: goodPool, verdict: "agrees" };
const uni = (check: PriceCheck, venue: SwapVenue = { status: "none" }): UniswapCheck => ({ ok: true, check, venue });

describe("every service says one of four things", () => {
  const list = services({ prices: [fresh] });

  it("has a state with words, a group that exists, and at most five in a group (Miller)", () => {
    for (const s of list) {
      expect(Object.keys(STATE_WORDS), s.id).toContain(s.state);
      expect(GROUPS, s.id).toContain(s.group);
    }
    for (const g of GROUPS) expect(inGroup(list, g).length, g).toBeLessThanOrEqual(5);
    expect(new Set(list.map((s) => s.id)).size).toBe(list.length);
    expect(Object.keys(STATE_WORDS)).toEqual(["live", "late", "ready", "app"]);
  });

  it("says what it still needs unless it is live or late, and needs nothing once it is connected", () => {
    for (const s of list) {
      if (s.state === "ready" || s.state === "app") expect(s.needs, s.id).toBeTruthy();
      else expect(s.needs, s.id).toBeNull();
    }
  });

  it("calls nothing planned: a word that promises something is not used for what nobody has promised", () => {
    expect(JSON.stringify(list)).not.toMatch(/planned/i);
    expect(JSON.stringify(STATE_WORDS)).not.toMatch(/planned/i);
  });

  it("says a service is in your app, by design, when it needs someone else's code, servers or key, and says what it would need", () => {
    const app = list.filter((s) => s.state === "app").map((s) => s.id);
    expect(app).toEqual(["world", "embedded", "0g", "lifi", "yellow"]);
    for (const id of app) expect(get(list, id).needs, id).toMatch(/key|SDK|code|signature|calls table/i);
    expect(STATE_WORDS.app.about).toContain("by design");
  });

  it("gives each state a distinct label", () => {
    expect(new Set(Object.values(STATE_WORDS).map((w) => w.label)).size).toBe(4);
  });
});

describe("Chainlink is judged by what was read", () => {
  it("is live when every feed is fresh, with the prices in its detail", () => {
    const s = get(services({ prices: [fresh] }), "chainlink");
    expect(s.state).toBe("live");
    expect(s.detail).toBe("ETH / USD $1,812.15, 53 minutes ago.");
  });

  it("is late when a feed is late or could not be read, and says which", () => {
    expect(get(services({ prices: [fresh, stale] }), "chainlink").state).toBe("late");
    const mixed = get(services({ prices: [fresh, unread] }), "chainlink");
    expect(mixed.state).toBe("late");
    expect(mixed.detail).toContain("USDC / USD: HTTP request failed.");
  });

  it("is late, not live, when there are no feeds to read for this network", () => {
    const s = get(services({ prices: [] }), "chainlink");
    expect(s.state).toBe("late");
    expect(s.detail).toBe("No feeds are recorded for this network.");
  });
});

describe("The Graph and ENS are ready until their setting is on, then judged by what they answer", () => {
  it("are ready, naming the setting, when off (the default)", () => {
    const list = services({ prices: [fresh] });
    expect(get(list, "graph").state).toBe("ready");
    expect(get(list, "graph").needs).toContain("KIT_GRAPH_URL");
    expect(get(list, "ens").state).toBe("ready");
    expect(get(list, "ens").needs).toContain("KIT_ENS_RPC");
    expect(services({ prices: [fresh], graph: { configured: false }, ens: { configured: false } })).toEqual(list);
  });

  it("are live when they answer, and say how far the index has read and which network the names come from", () => {
    const list = services({ prices: [fresh], graph: { configured: true, ok: true, block: "59158102", errors: false }, ens: { configured: true, ok: true, chainId: 11155111 } });
    expect(get(list, "graph")).toMatchObject({ state: "live", needs: null, detail: "The index has read as far as block 59,158,102." });
    expect(get(list, "ens")).toMatchObject({ state: "live", needs: null, detail: "Reading names from Sepolia." });
  });

  it("are late when they do not answer, with the reason, and an index that reports errors is late too", () => {
    const list = services({ prices: [fresh], graph: { configured: true, ok: false, reason: "The index did not answer in time." }, ens: { configured: true, ok: false, reason: "KIT_ENS_RPC could not be reached." } });
    expect(get(list, "graph")).toMatchObject({ state: "late", detail: "The index did not answer in time." });
    expect(get(list, "ens")).toMatchObject({ state: "late", detail: "KIT_ENS_RPC could not be reached." });
    const errors = services({ prices: [fresh], graph: { configured: true, ok: true, block: "7", errors: true } });
    expect(get(errors, "graph")).toMatchObject({ state: "late", detail: "The index has read as far as block 7, and it reports errors." });
  });

  it("never carry a setting's value: the words say which setting, not what it is", () => {
    const text = JSON.stringify(services({ prices: [fresh], graph: { configured: true, ok: false, reason: "The index could not be reached." }, ens: { configured: false } }));
    expect(text).not.toMatch(/https?:\/\//);
  });
});

describe("Uniswap's prices are live only when a pool answered and agreed with Chainlink", () => {
  it("is late, not live, when no one has asked yet", () => {
    expect(get(services({ prices: [fresh] }), "uniswap")).toMatchObject({ state: "late", needs: null, detail: "Not checked." });
  });

  it("is late when the pools answer and are far from Chainlink (the testnet's today), and says so, with a line for every pool and for what it was checked against", () => {
    const s = get(services({ prices: [fresh], uniswap: uni(apart) }), "uniswap");
    expect(s.state).toBe("late");
    expect(s.detail).toBe("Uniswap's pools and Chainlink are more than 2% apart, so no pool is used to price $1.00. Paying with this price would need a router with a swap venue, and the recorded router has none (swapExecutor() is not there), so a price is all this kit can show.");
    expect(s.lines).toEqual([
      "0.01% pool: it exists and holds no liquidity.",
      "0.05% pool: $1.00 costs 0.00052170 ETH, 5.8% less than Chainlink's price implies. Not used: more than 2% apart.",
      "0.3% pool: it cannot give $1.00; it holds too little.",
      "1% pool: $1.00 costs 0.00051702 ETH, 7.5% less than Chainlink's price implies. Not used: more than 2% apart.",
      "Checked against Chainlink ETH / USD, updated 4 minutes ago. At that price $1.00 is 0.00055343 ETH.",
    ]);
  });

  it("is live when a pool agrees, and still says the router has no swap venue: a price is not a payment", () => {
    const s = get(services({ prices: [fresh], uniswap: uni(agreeing) }), "uniswap");
    expect(s).toMatchObject({ state: "live", needs: null });
    expect(s.detail).toContain("Uniswap and Chainlink agree within 2%");
    expect(s.detail).toContain("a price is all this kit can show");
  });

  it("says when the router does have a swap venue, and when that could not be read", () => {
    const withVenue = get(services({ prices: [fresh], uniswap: uni(agreeing, { status: "available", executor: ETH }) }), "uniswap");
    expect(withVenue.detail).toContain("paying with another token is possible on this network");
    const unknown = get(services({ prices: [fresh], uniswap: uni(agreeing, { status: "unknown", reason: "fetch failed" }) }), "uniswap");
    expect(unknown.detail).toContain("could not be read (fetch failed)");
  });

  it("is late, with the reason, when it could not be read at all", () => {
    expect(get(services({ prices: [fresh], uniswap: { ok: false, reason: "The record has no Uniswap entry for this network." } }), "uniswap")).toMatchObject({ state: "late", detail: "The record has no Uniswap entry for this network." });
  });

  it("points at the page that shows it working, and that page exists", () => {
    const s = get(services({ prices: [fresh] }), "uniswap");
    expect(s.see).toEqual({ href: "/features/swap", label: "How it is shown" });
    expect(FEATURES.map((f) => `/features/${f.slug}`)).toContain(s.see?.href);
  });
});

describe("Uniswap's permissioned pools are ready until a read address is set, then judged by what was read", () => {
  const venues = (check: VenuesCheck) => get(services({ prices: [fresh], venues: check }), "uniswap-venues");

  it("is ready, naming both settings, when off (the default)", () => {
    const s = get(services({ prices: [fresh] }), "uniswap-venues");
    expect(s).toMatchObject({ state: "ready", detail: null });
    expect(s.needs).toContain("KIT_UNISWAP_RPC");
    expect(s.needs).toContain("KIT_VENUES");
    expect(services({ prices: [fresh], venues: { configured: false } })).toEqual(services({ prices: [fresh] }));
  });

  it("is ready, asking for the pools, when the contracts are the recorded ones and none is listed", () => {
    const s = venues({ configured: true, ok: true, network: "Sepolia", listed: 0, readable: 0, problems: [] });
    expect(s.state).toBe("ready");
    expect(s.needs).toBe("List the pools to describe in KIT_VENUES (or the venues of deployment.json).");
    expect(s.detail).toBe("Reading Sepolia: Uniswap's hook and factory there are the recorded code.");
  });

  it("is live when every listed pool was read, and says how many and from where", () => {
    expect(venues({ configured: true, ok: true, network: "Sepolia", listed: 2, readable: 2, problems: [] })).toMatchObject({ state: "live", needs: null, detail: "Read 2 pools from Sepolia; Uniswap's hook and factory there are the recorded code." });
    expect(venues({ configured: true, ok: true, network: "Sepolia", listed: 1, readable: 1, problems: [] }).detail).toContain("Read 1 pool from Sepolia");
  });

  it("is late when some could not be read or the list had problems, with each reason", () => {
    const s = venues({ configured: true, ok: true, network: "Sepolia", listed: 2, readable: 1, problems: ["Venue 2: The hook's code is not the recorded code."] });
    expect(s).toMatchObject({ state: "late", needs: null });
    expect(s.detail).toBe("Read 1 of 2 pools from Sepolia. Venue 2: The hook's code is not the recorded code.");
    expect(venues({ configured: true, ok: true, network: "Sepolia", listed: 1, readable: 1, problems: ["Venue 2: fee must be a whole number from 0 to 1,000,000 (hundredths of a basis point)."] }).state).toBe("late");
  });

  it("is late, with the reason, when the read address is wrong or does not answer, and never carries the address", () => {
    const s = venues({ configured: true, ok: false, reason: "The read address is on network 1, not Sepolia (11155111)." });
    expect(s).toMatchObject({ state: "late", detail: "The read address is on network 1, not Sepolia (11155111)." });
    expect(JSON.stringify(services({ prices: [fresh], venues: { configured: true, ok: false, reason: "The node did not answer in time." } }))).not.toMatch(/https?:\/\//);
  });

  it("points at the page that shows it working, and that page exists", () => {
    const s = get(services({ prices: [fresh] }), "uniswap-venues");
    expect(s.see).toEqual({ href: "/features/venue", label: "How it is shown" });
    expect(FEATURES.map((f) => `/features/${f.slug}`)).toContain(s.see?.href);
  });
});

describe("the count line", () => {
  it("counts each state that is present, in the order live, late, ready, for your app", () => {
    expect(tally(services({ prices: [fresh] }))).toBe("3 live, 1 late, 3 ready, 5 for your app");
    expect(tally(services({ prices: [stale] }))).toBe("2 live, 2 late, 3 ready, 5 for your app");
    expect(tally(services({ prices: [fresh], uniswap: uni(agreeing) }))).toBe("4 live, 3 ready, 5 for your app");
  });
});
