// THE SERVICES A DASHBOARD CONNECTS TO, AND THE TRUTH ABOUT EACH. A sponsor's name on a page is a claim, so every service here says one of four
// things and means it:
//
//   live     working now: something was read from it a moment ago, or it is the browser's own wallet that the page was tested with
//   late     connected, but what it answered is late, could not be read, or cannot be trusted (the reason is shown)
//   ready    built and tested in this kit, and switched off until its address or key is set (the setting is named)
//   app      not in this kit, BY DESIGN: it needs someone else's code, servers or key, which this kit never carries; an app adds it, and what it would need is written beside it
//
// The state of a service is computed from what the checks found (`input`), never written by hand where a check can decide it. A service that
// needs someone else's code, servers or key is not made to look connected: this kit loads no one else's script and names no one else's host. Nothing is
// "planned" here: a word that promises something is not used for a thing nobody has promised.

import type { PriceResult } from "./feeds";
import { coinText, describePriceCheck, oracleWords, venueWords, type PriceCheck, type SwapVenue } from "./uniswap";

export type ServiceState = "live" | "late" | "ready" | "app";
export type ServiceGroup = "Data" | "Identity" | "Wallets" | "Money" | "More";
export const GROUPS: readonly ServiceGroup[] = ["Data", "Identity", "Wallets", "Money", "More"];

export const STATE_WORDS: Record<ServiceState, { label: string; about: string }> = {
  live: { label: "Live", about: "Working now: something was read from it a moment ago." },
  late: { label: "Late", about: "Connected, but what it answered is late, could not be read, or cannot be trusted." },
  ready: { label: "Ready", about: "Built and tested here; switched off until its address or key is set." },
  app: { label: "In your app", about: "Not in this kit, by design: it needs someone else's code, servers or key, which this kit never carries. An app adds it; what it would need is written beside it." },
};

export type Service = {
  id: string;
  name: string;
  group: ServiceGroup;
  /** What it gives the person using the dashboard, in their terms. */
  does: string;
  /** How it is connected, in the kit's terms (what is read, from where). */
  how: string;
  state: ServiceState;
  /** What must be set or built for it to work (null for a live service). */
  needs: string | null;
  /** What the last check found, or null. */
  detail: string | null;
  /** More that the last check found, one sentence each (the pools that were asked about, for instance). */
  lines?: readonly string[];
  /** A page of this kit that shows the service working, in every state. */
  see?: { href: string; label: string };
};

export type GraphCheck = { configured: false } | { configured: true; ok: true; block: string; errors: boolean } | { configured: true; ok: false; reason: string };
export type EnsCheck = { configured: false } | { configured: true; ok: true; chainId: number } | { configured: true; ok: false; reason: string };
/** What was found of Uniswap's pools on this network: the price check and whether the router can swap-and-pay, or why neither could be read. */
export type UniswapCheck = { ok: true; check: PriceCheck; venue: SwapVenue } | { ok: false; reason: string };
/** What was found of Uniswap's permissioned pools: whether a read address is set, whether the recorded contracts are on it, and how many of the listed pools could be read. */
export type VenuesCheck =
  | { configured: false }
  | { configured: true; ok: false; reason: string }
  | { configured: true; ok: true; network: string; listed: number; readable: number; problems: readonly string[] };

/** What the checks found. The index and the registry are only asked when their setting is on the server (their values are never shown). */
export type ServiceInput = { prices: readonly PriceResult[]; graph?: GraphCheck; ens?: EnsCheck; uniswap?: UniswapCheck; venues?: VenuesCheck };

const NETWORKS: Record<number, string> = { 1: "Ethereum", 11155111: "Sepolia" };

function graphState(check: GraphCheck | undefined): Pick<Service, "state" | "needs" | "detail"> {
  if (!check || !check.configured) return { state: "ready", needs: "A deployed subgraph with the kit's schema (subgraph/schema.graphql) and its query address in KIT_GRAPH_URL on the server.", detail: null };
  if (!check.ok) return { state: "late", needs: null, detail: check.reason };
  return { state: check.errors ? "late" : "live", needs: null, detail: `The index has read as far as block ${Number(check.block).toLocaleString("en-US")}${check.errors ? ", and it reports errors" : ""}.` };
}

function ensState(check: EnsCheck | undefined): Pick<Service, "state" | "needs" | "detail"> {
  if (!check || !check.configured) return { state: "ready", needs: "An Ethereum or Sepolia read address in KIT_ENS_RPC on the server (this network has no registry of its own).", detail: null };
  if (!check.ok) return { state: "late", needs: null, detail: check.reason };
  return { state: "live", needs: null, detail: `Reading names from ${NETWORKS[check.chainId] ?? `network ${check.chainId}`}.` };
}

function chainlink(prices: readonly PriceResult[]): Pick<Service, "state" | "detail"> {
  if (prices.length === 0) return { state: "late", detail: "No feeds are recorded for this network." };
  const parts = prices.map((p) => (p.ok ? `${p.view.pair} ${p.view.text}, ${p.view.age}${p.view.state === "fresh" ? "" : ` (${p.view.state})`}` : `${p.pair}: ${p.reason}`));
  const allFresh = prices.every((p) => p.ok && p.view.state === "fresh");
  const sentence = (text: string): string => (text.endsWith(".") ? text : `${text}.`);
  return { state: allFresh ? "live" : "late", detail: parts.map(sentence).join(" ") };
}

/** Uniswap's pools are live only when a pool answered AND agreed with Chainlink: a pool that answers with a price nobody should rely on is late, with the reason. */
function uniswapState(check: UniswapCheck | undefined): Pick<Service, "state" | "needs" | "detail" | "lines"> {
  if (!check) return { state: "late", needs: null, detail: "Not checked." };
  if (!check.ok) return { state: "late", needs: null, detail: check.reason };
  const described = describePriceCheck(check.check);
  return {
    state: check.check.verdict === "agrees" ? "live" : "late",
    needs: null,
    detail: `${described.headline} ${venueWords(check.venue)}`,
    lines: [...described.lines, `Checked against ${oracleWords(check.check.oracle)}.${check.check.fairIn === null ? "" : ` At that price $1.00 is ${coinText(check.check.fairIn)}.`}`],
  };
}

function venuesState(check: VenuesCheck | undefined): Pick<Service, "state" | "needs" | "detail"> {
  const needsAll = "A Sepolia read address in KIT_UNISWAP_RPC on the server, and the pools to describe in KIT_VENUES (or the venues of deployment.json).";
  if (!check || !check.configured) return { state: "ready", needs: needsAll, detail: null };
  if (!check.ok) return { state: "late", needs: null, detail: check.reason };
  if (check.listed === 0) return { state: "ready", needs: "List the pools to describe in KIT_VENUES (or the venues of deployment.json).", detail: `Reading ${check.network}: Uniswap's hook and factory there are the recorded code.${check.problems.length ? ` ${check.problems.join(" ")}` : ""}` };
  const pools = (n: number) => `${n} ${n === 1 ? "pool" : "pools"}`;
  if (check.readable === check.listed && check.problems.length === 0) return { state: "live", needs: null, detail: `Read ${pools(check.listed)} from ${check.network}; Uniswap's hook and factory there are the recorded code.` };
  return { state: "late", needs: null, detail: `Read ${check.readable} of ${pools(check.listed)} from ${check.network}.${check.problems.length ? ` ${check.problems.join(" ")}` : ""}` };
}

export function services(input: ServiceInput): Service[] {
  const link = chainlink(input.prices);
  const graph = graphState(input.graph);
  const ens = ensState(input.ens);
  const uniswap = uniswapState(input.uniswap);
  const venues = venuesState(input.venues);
  return [
    {
      id: "chainlink",
      name: "Chainlink Data Feeds",
      group: "Data",
      does: "Dollar prices (ETH and USDC) with how old each is; a late price says it is late.",
      how: "Read from each feed's contract on the same read client as everything else: no key and no SDK.",
      state: link.state,
      needs: null,
      detail: link.detail,
    },
    {
      id: "graph",
      name: "The Graph",
      group: "Data",
      does: "Sales history over weeks (a chart, totals, a payer's payments) that a public node cannot search in one read. Each row still opens its receipt from the chain.",
      how: "A server-side query to the subgraph named in KIT_GRAPH_URL; the key never reaches the browser. An index is a derived view, so a row that does not add up refuses the whole answer.",
      ...graph,
    },
    {
      id: "ens",
      name: "ENS",
      group: "Identity",
      does: "A person's name and profile in place of a long address, drawn the way a name service draws them. The address is always shown beside the name.",
      how: "A name read from the registry on a network that has one (KIT_ENS_RPC), believed only when it points back at the same address; pictures are drawn from the address, nothing is fetched.",
      ...ens,
    },
    {
      id: "world",
      name: "World ID",
      group: "Identity",
      does: "One verified human behind an account.",
      how: "A proof from World's widget, checked by their verifier, then a ledger of the proofs already used, so one person gets one badge.",
      state: "app",
      needs: "World's widget (their code, in the browser) and, on the server, a signing key and a ledger of used proofs. This kit holds no key and no database, so the check belongs to the app.",
      detail: null,
    },
    {
      id: "wallets",
      name: "Browser wallets (MetaMask, Rabby, Coinbase Wallet)",
      group: "Wallets",
      does: "Connect, see what you are owed, claim: the wallet's own approval screen shows every call before it is signed. A Ledger works through the wallet it is connected to.",
      how: "The wallet the browser provides (EIP-1193): no SDK, no one else's script.",
      state: "live",
      needs: null,
      detail: "Tested in a real browser against a fork of the recorded network (npm run prove).",
    },
    {
      id: "embedded",
      name: "Privy, Dynamic",
      group: "Wallets",
      does: "Sign in with email or a social account and get a wallet.",
      how: "Their SDKs and their servers.",
      state: "app",
      needs: "Their SDK: it loads their code into the page and talks to their servers, which this kit never does. An app that wants it adds it itself.",
      detail: null,
    },
    {
      id: "usdc",
      name: "Circle USDC",
      group: "Money",
      does: "The money this kit moves: one dollar a coin, paid to a merchant through the router.",
      how: "The recorded USDC contract, checked against the chain on every page (the status line).",
      state: "live",
      needs: null,
      detail: "The recorded token is read and compared on every request.",
    },
    {
      id: "uniswap",
      name: "Uniswap prices",
      group: "Money",
      does: "What paying in another token would cost, read from Uniswap's pools and checked against Chainlink's price. It is a price, never a payment.",
      how: "The recorded v4 Quoter is called (an eth_call: nothing is sent) on the same read client as everything else, with no key and no SDK. A pool more than 2% from Chainlink's price is not used. The checks are kept for 30 seconds.",
      ...uniswap,
      see: { href: "/features/swap", label: "How it is shown" },
    },
    {
      id: "uniswap-venues",
      name: "Uniswap permissioned pools",
      group: "Money",
      does: "Shows what a pool that only approved wallets can trade tells everyone (what it charges, who may trade, whether it is halted, what its limits are) and whether a wallet is approved. It reads; it never trades.",
      how: "Read on the server from Sepolia (KIT_UNISWAP_RPC) through the contracts Uniswap records for it, the hook and the factory checked against the code hashes in kit.record.json.",
      ...venues,
      see: { href: "/features/venue", label: "How it is shown" },
    },
    {
      id: "0g",
      name: "0G",
      group: "More",
      does: "Storage for pictures and files on a decentralised network.",
      how: "Their SDK, and a key that pays for each upload.",
      state: "app",
      needs: "A key that pays for each upload, and their SDK. This kit holds no key. An app's own upload seam (the Upload part) is where it plugs in.",
      detail: null,
    },
    {
      id: "lifi",
      name: "LI.FI",
      group: "More",
      does: "Paying from another network.",
      how: "Their API returns a route; the person's wallet sends the transaction it describes.",
      state: "app",
      needs: "A route is arbitrary calldata, and this kit's calls table lists four transactions and refuses any other. A cross-network payment belongs to the app, through a receiver it checks itself.",
      detail: null,
    },
    {
      id: "yellow",
      name: "Yellow",
      group: "More",
      does: "Off-chain payment sessions that settle once.",
      how: "Signed messages to a clearing node, through their SDK.",
      state: "app",
      needs: "Typed-data signatures and a connection to their node. The kit's gate refuses the first and names no host for the second, so an app adds it.",
      detail: null,
    },
  ];
}

/** The services of one group, in the order given. */
export const inGroup = (list: readonly Service[], group: ServiceGroup): Service[] => list.filter((s) => s.group === group);

const TALLY_WORDS: Record<ServiceState, string> = { live: "live", late: "late", ready: "ready", app: "for your app" };

/** "2 live, 1 late, 2 ready, 5 for your app": the count of each state, for the line under the title. */
export function tally(list: readonly Service[]): string {
  return (["live", "late", "ready", "app"] as const)
    .map((state) => [state, list.filter((s) => s.state === state).length] as const)
    .filter(([, n]) => n > 0)
    .map(([state, n]) => `${n} ${TALLY_WORDS[state]}`)
    .join(", ");
}
