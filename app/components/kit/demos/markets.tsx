// THE DEMOS OF MARKETS: what paying in another token would cost, and a pool that only approved wallets can trade. Each page has two halves that are never mixed up: what this app reads
// from the chain right now (said to be read just now, or said why it could not be), and the made-up examples of every state (each tagged as a sample, because a sample must never pass for
// a reading). Neither half can send a transaction.

import { Suspense } from "react";
import { parseAddress } from "../../../lib/input";
import { readUniswap, readVenues } from "../../../lib/market-data";
import { SAMPLE_PRICE_CHECKS, sampleVenue } from "../../../lib/sample";
import type { SwapVenue } from "../../../lib/uniswap";
import { PanelSkeleton } from "../../skeletons";
import { Banner } from "../banner";
import { PriceCheckCard } from "../swap-check";
import { SampleTag } from "../sample-tag";
import { VenueCard, VenueNotRead } from "../venue";

type Query = Record<string, string | string[] | undefined>;
const first = (value: string | string[] | undefined): string => ((Array.isArray(value) ? value[0] : value) ?? "").trim();

const Cell = ({ title, children }: { title: string; children: React.ReactNode }) => (
  <div className="demo-cell">
    <h3>{title}</h3>
    {children}
  </div>
);

async function LiveSwap() {
  const found = await readUniswap();
  if (!found.ok) return <Banner tone="warn" title="Uniswap could not be read">{found.reason}</Banner>;
  return (
    <>
      <PriceCheckCard check={found.check} venue={found.venue} title="Paying with ETH, for $1.00" />
      <p className="hint">Read from the chain when this page was made, and kept for 30 seconds. The pools on a test network are whatever someone left there: when they disagree with Chainlink, this says so.</p>
    </>
  );
}

const AVAILABLE: SwapVenue = { status: "available", executor: "0x0000000000000000000000000000000000002009" };

export function SwapDemo() {
  const s = SAMPLE_PRICE_CHECKS;
  return (
    <>
      <section aria-labelledby="sw-now">
        <h2 id="sw-now">Right now, on this network</h2>
        <p className="muted">Uniswap&apos;s pools asked for the price of one dollar, checked against Chainlink&apos;s ETH price. Every pool that was asked has a line, including the ones that cannot answer.</p>
        <Suspense fallback={<PanelSkeleton label="Asking Uniswap's pools" />}>
          <LiveSwap />
        </Suspense>
      </section>
      <section aria-labelledby="sw-states">
        <h2 id="sw-states">Every way the answer can come out</h2>
        <p className="muted">
          <SampleTag /> The pools, prices and ages below are made up. The verdicts are not: each is judged by the same rule as the real check, so an example cannot show what the rule would not say.
        </p>
        <div className="demo-grid" data-wide>
          <Cell title="The pools agree with Chainlink">
            <PriceCheckCard check={s.agrees} venue={AVAILABLE} title="Paying with ETH, for $1.00" />
          </Cell>
          <Cell title="The pools are far from Chainlink">
            <PriceCheckCard check={s.apart} venue={{ status: "none" }} title="Paying with ETH, for $1.00" />
          </Cell>
          <Cell title="There is no pool">
            <PriceCheckCard check={s.none} venue={{ status: "none" }} title="Paying with ETH, for $1.00" />
          </Cell>
          <Cell title="Chainlink's price is late">
            <PriceCheckCard check={s.noOracle} venue={{ status: "unknown", reason: "the router did not answer" }} title="Paying with ETH, for $1.00" />
          </Cell>
          <Cell title="The node did not answer">
            <PriceCheckCard check={s.unread} title="Paying with ETH, for $1.00" />
          </Cell>
        </div>
      </section>
    </>
  );
}

async function LiveVenues({ wallet }: { wallet?: `0x${string}` }) {
  const read = await readVenues(wallet);
  if (!read.check.configured) {
    return (
      <Banner tone="info" title="No pool is read yet">
        This server has no Sepolia read address, so nothing is read. Set KIT_UNISWAP_RPC on the server, and list the pools to describe in KIT_VENUES (or in deployment.json). The examples below are made up.
      </Banner>
    );
  }
  if (!read.check.ok) return <Banner tone="warn" title="Sepolia could not be read as the record says">{read.check.reason}</Banner>;
  if (read.results.length === 0) {
    return (
      <Banner tone="info" title="No pool is listed">
        Uniswap&apos;s hook and factory on {read.check.network} are the recorded code. List the pools to describe in KIT_VENUES (or the venues of deployment.json).{read.problems.length ? ` ${read.problems.join(" ")}` : ""}
      </Banner>
    );
  }
  return (
    <div className="demo-grid" data-wide>
      {read.results.map((r, i) => (r.ok ? <VenueCard key={r.view.pool.id} view={r.view} /> : <VenueNotRead key={i} label={r.config.label ?? `Venue ${i + 1}`} reason={r.reason} />))}
    </div>
  );
}

export async function VenueDemo({ query }: { query?: Query }) {
  const asked = first(query?.wallet);
  const parsed = asked === "" ? null : parseAddress(asked);
  return (
    <>
      <section aria-labelledby="vn-now">
        <h2 id="vn-now">The pools this app lists, read from Sepolia now</h2>
        <p className="muted">Each pool is read whole or not at all: Uniswap&apos;s hook and factory are checked against the code the record holds before anything about a pool is believed.</p>
        <form method="get" className="panel" aria-labelledby="vn-wallet">
          <h3 id="vn-wallet">Is a wallet approved?</h3>
          <div className="field">
            <label htmlFor="wallet">Wallet address</label>
            <input id="wallet" name="wallet" defaultValue={asked} placeholder="0x…" autoComplete="off" spellCheck={false} />
            <p className="hint" data-kind={parsed && !parsed.ok ? "warn" : undefined}>
              {parsed && !parsed.ok ? parsed.hint : "Paste an address to ask each listed pool's allowlist about it. Nothing is signed or sent."}
            </p>
          </div>
          <button type="submit">Check this wallet</button>
        </form>
        <Suspense fallback={<PanelSkeleton label="Reading the listed pools" />}>
          <LiveVenues {...(parsed && parsed.ok ? { wallet: parsed.value } : {})} />
        </Suspense>
      </section>
      <section aria-labelledby="vn-states">
        <h2 id="vn-states">Every state of a venue</h2>
        <p className="muted">
          <SampleTag /> The token, the pool, the addresses and the allowlist below are made up; the hook&apos;s address carries the four permission bits (0x28C0) that Uniswap&apos;s own does. Nothing here is a statement about any real venue.
        </p>
        <div className="demo-grid" data-wide>
          <Cell title="Open to approved wallets">
            <VenueCard view={sampleVenue()} />
          </Cell>
          <Cell title="A wallet that is approved">
            <VenueCard view={sampleVenue({ wallet: "approved" })} />
          </Cell>
          <Cell title="A wallet that is not">
            <VenueCard view={sampleVenue({ wallet: "stranger", quoterRegistered: false })} />
          </Cell>
          <Cell title="Halted by the adapter's owner">
            <VenueCard view={sampleVenue({ halted: true, wallet: "approved" })} />
          </Cell>
          <Cell title="A pool that could not be read">
            <VenueNotRead label="Sample dollar / USDC" reason="The hook's code is not the recorded code." />
          </Cell>
        </div>
      </section>
    </>
  );
}
