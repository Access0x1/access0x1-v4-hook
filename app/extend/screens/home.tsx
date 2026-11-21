"use client";

// THE FRONT PAGE: what Mandate does in one sentence, four live numbers read from the chain, one thing to do, how it works in three steps,
// what it does not protect against, and a way to send it to someone. Plain words first; the Pool page carries the detail and the sources.

import { useState } from "react";
import { SampleTag } from "../../components/kit/sample-tag";
import { Stat, StatGrid } from "../../components/kit/stat";
import { EXIT_HREF, NotDeployed, PageFrame } from "../components/frame";
import { OfferCard } from "../components/offer-card";
import { PUBLIC_URL, at } from "../components/site";
import { mandate, type MandateRecord } from "../deployment";
import { pipsToPercent } from "../fee";
import { priceAtTick } from "../math";
import { priceAge, priceGap, ticksAsPercent, type PoolView } from "../pool-view";
import { usePool } from "../use-pool";
import { feeOf } from "./pool";

/** The four numbers a newcomer asks about, each from a reading (the fee is computed from readings, as on the Pool page). */
export function headline(view: PoolView) {
  const age = priceAge(view);
  const fee = feeOf(view, age.live);
  // a pool that charges the gap to one side only: the two directions pay different fees right now, so both are shown
  const low = Math.min(feeOf(view, age.live, true).fee, feeOf(view, age.live, false).fee);
  const t0 = view.token0.value;
  const t1 = view.token1.value;
  return {
    pair: `${t0.symbol}/${t1.symbol}`,
    price: view.refTick === null ? null : priceAtTick(view.refTick, t0.decimals, t1.decimals).toPrecision(6),
    unit: `${t1.symbol} per ${t0.symbol}`,
    fee: low === fee.fee ? pipsToPercent(fee.fee) : `${pipsToPercent(low)} to ${pipsToPercent(fee.fee)}`,
    feeNote:
      low === fee.fee
        ? "goes to the pool's members"
        : `the higher fee for a swap that moves the price ${view.settings.value.flow === 1 ? "further from" : "back toward"} Chainlink's; goes to the pool's members`,
    live: age.live,
    // the hook's two rules before it takes new money (Price.sol `read`, Money.sol `_near`), the same ones the money page applies
    join: (() => {
      if (!age.live) return { open: false, hint: "Chainlink's price is too old; leaving never waits" };
      const g = priceGap(view);
      if (g.near) return { open: true, hint: "the price is live and the pool is at it" };
      return {
        open: false,
        hint: g.gap === null ? "no price from Chainlink; leaving never waits" : `the pool is ${ticksAsPercent(g.gap)}% from Chainlink's price; leaving never waits`,
      };
    })(),
    inRange: view.slot0.value.tick >= view.book.value.lower && view.slot0.value.tick < view.book.value.upper,
    block: view.slot0.block,
  };
}

/** What goes out when someone shares the page: the live fee when there is a reading, nothing invented when there is not. */
export function shareText(view: PoolView | null): string {
  const base = "Mandate: a Uniswap v4 pool whose range follows Chainlink's price, and you can take your money out at any time.";
  if (!view || view.sample) return base;
  const h = headline(view);
  return `${base} A swap in the ${h.pair} pool pays ${h.fee} right now.`;
}

/** The card people send: the live fee when there is a reading, and nothing invented when there is not. */
export function offerOf(view: PoolView | null, chainName: string) {
  const h = view && !view.sample ? headline(view) : null;
  return {
    pair: view ? `${view.token0.value.symbol}/${view.token1.value.symbol}` : "",
    fee: h ? h.fee : null,
    chainName,
    sample: !view || view.sample,
    link: PUBLIC_URL,
    text: shareText(view),
  };
}

export function HomeBody({ view }: { view: PoolView }) {
  const h = headline(view);
  const where = view.sample ? "sample" : `read at block ${h.block.toString()}`;
  return (
    <>
      <div className="panel stack">
        <h2>The {h.pair} pool right now</h2>
        {view.sample && <SampleTag />}
        <div className="home-stats">
          <StatGrid label={`The ${h.pair} pool right now`}>
            <Stat label="Chainlink's price" value={h.price ?? "no price"} state={h.price ? "ok" : "bad"} hint={h.unit} source={where} />
            <Stat label="A swap pays" value={h.fee} hint={h.feeNote} source={where} />
            <Stat label="Joining is" value={h.join.open ? "Open" : "Paused"} state={h.join.open ? "ok" : "bad"} hint={h.join.hint} />
            <Stat label="The pool's money is" value={h.inRange ? "Working" : "Waiting"} state={h.inRange ? "ok" : "unknown"} hint={h.inRange ? "in range, earning fees" : "out of range until the next move"} />
          </StatGrid>
        </div>
        <p className="action-row">
          <a className="btn" data-primary="true" href={at("/money/")}>
            Put money in
          </a>
          <a href={at("/pool/")}>See the pool in detail</a>
        </p>
        <p className="muted">
          Every number here is read from the chain or worked out from what was read, and marked Sample when it is not.
        </p>
      </div>

      <div className="panel stack">
        <h2>How it works</h2>
        <ol className="steps-plain">
          <li>
            <div>
              <strong>You put in two coins.</strong> Connect your wallet, choose how much, and you get shares of the pool.
            </div>
          </li>
          <li>
            <div>
              <strong>The pool keeps them working.</strong> Its range follows Chainlink&apos;s price, so your coins stay where swaps happen. Every swap pays a fee, and
              your shares hold your part of it.
            </div>
          </li>
          <li>
            <div>
              <strong>You take them out whenever you like.</strong> The exit needs no price, no permission and no one else. It works even from a saved copy of the page.
            </div>
          </li>
        </ol>
      </div>

      <div className="panel stack">
        <h2>What it does not do</h2>
        <ul className="plain-list">
          <li>It does not hold the coins&apos; prices still. What you take out is worth what the two coins are worth then.</li>
          <li>It does not let a curator take your coins. A curator can only move the range inside limits the pool fixed at the start, and is paid only a share of the gain above the pool's best mark so far, in pool shares, released over days.</li>
          <li>
            It does not need you to trust this page. The contracts are public; the <a href={at("/curators/")}>curators page</a> shows each pool's curator, its fixed limits and its last move.
          </li>
        </ul>
      </div>
    </>
  );
}

export function HomePage({ rec = mandate }: { rec?: MandateRecord }) {
  const [index] = useState(0);
  const { view, status, problem } = usePool(rec, index);
  return (
    <PageFrame
      hero
      kicker="A Uniswap v4 pool · priced by Chainlink"
      title="Your coins, working where the swaps are."
      lead="Put two coins into one Uniswap pool. Swappers pay a fee, your share of the pool collects it, and you can take your money out at any time."
    >
      {status === "sample" && <NotDeployed chainName={rec.chainName} />}
      {status === "reading" && <p role="status">Reading the chain…</p>}
      {problem && (
        <p role="alert" className="hint" data-kind="error">
          Could not read: {problem}
        </p>
      )}
      {view && <HomeBody view={view} />}
      <OfferCard offer={offerOf(view, rec.chainName)} />
      <p className="muted">
        Leaving? <a href={EXIT_HREF}>Withdraw my money</a> is always one press away, at the top of every page.
      </p>
    </PageFrame>
  );
}
