"use client";

// THE POOL PAGE: where the range is against Chainlink's price, what a swap would pay and why, and how old the price is. Every number carries
// its unit, the call it came from and the block. The fee is worked out by extend/fee.ts from the settings and the book (the same formula as
// the hook's Swapping._fee); the hook has no view that returns it, so the page says the fee is computed, not read.

import { useState } from "react";
import { SampleTag } from "../../components/kit/sample-tag";
import { HookCheck } from "../components/hook-check";
import { RangeBand } from "../components/range-band";
import { NotDeployed, PageFrame, Source } from "../components/frame";
import { mandate, type MandateRecord } from "../deployment";
import { feeParts, pipsToPercent, type FeeParts } from "../fee";
import { bounds, priceAtTick } from "../math";
import { priceAge, type PoolView } from "../pool-view";
import { usePool } from "../use-pool";

/** The fee for a swap in the NEXT block (a swap in the block the hook last looked in would add that block's earlier move). */
export function feeOf(view: PoolView, live: boolean): FeeParts {
  const s = view.settings.value;
  return feeParts({
    feeBase: s.feeBase,
    feeCap: s.feeCap,
    gapSlope: s.gapSlope,
    moveSlope: s.moveSlope,
    keyFee: view.key.fee,
    live: live && view.refTick !== null,
    poolTick: view.slot0.value.tick,
    refTick: view.refTick ?? 0,
    lastRefTick: view.book.value.lastRefTick,
    moveTicks: view.book.value.moveTicks,
    sameBlock: false,
  });
}

export function feeSentence(f: FeeParts): string {
  if (f.kind === "fixed") return `A swap pays the pool's fixed fee, ${pipsToPercent(f.fee)}.`;
  if (f.kind !== "curve") return `With no live price the hook charges the base, ${pipsToPercent(f.fee)}; the most it can ever be is ${pipsToPercent(f.cap)}.`;
  const capped = f.capped > 0 ? ` The cap took ${pipsToPercent(f.capped)} off.` : "";
  return (
    `A swap in the next block pays ${pipsToPercent(f.fee)}: ${pipsToPercent(f.base)} base, ${pipsToPercent(f.gapPart)} because the pool is ${f.gapTicks} ticks from ` +
    `Chainlink's price, and ${pipsToPercent(f.movePart)} because Chainlink's price moved ${f.moveTicks} ticks since the hook last looked.${capped} ` +
    `The most it can ever be is ${pipsToPercent(f.cap)}.`
  );
}

export function PoolBody({ view }: { view: PoolView }) {
  const s = view.settings.value;
  const age = priceAge(view);
  const b = view.refTick === null ? null : bounds(s, view.refTick);
  const fee = feeOf(view, age.live);
  const d0 = view.token0.value.decimals;
  const d1 = view.token1.value.decimals;
  const pair = `${view.token1.value.symbol} per ${view.token0.value.symbol}`;
  type R = { unit: string; call: string; block: bigint };
  // Where each number came from; a sample says so once per panel, not once per reading.
  const src = (...rs: R[]) => (view.sample ? <Source sample /> : rs.map((r) => <Source key={`${r.call}@${r.block}`} r={r} />));
  return (
    <>
      <div className="panel stack">
        <h2>The range</h2>
        {view.sample && <SampleTag />}
        {b ? (
          <RangeBand
            outerLow={b.outerLow}
            outerHigh={b.outerHigh}
            centreLow={b.centreLow}
            centreHigh={b.centreHigh}
            lower={view.book.value.lower}
            upper={view.book.value.upper}
            refTick={view.refTick}
            poolTick={view.slot0.value.tick}
          />
        ) : (
          <p>The source gave no price, so the bounds around it cannot be drawn. The range now is {view.book.value.lower} to {view.book.value.upper}.</p>
        )}
        {src(view.book, view.slot0)}
      </div>

      <div className="panel stack">
        <h2>The two prices</h2>
        {view.sample && <SampleTag />}
        <dl className="facts">
          <dt>Chainlink&apos;s price (the pool&apos;s source)</dt>
          <dd className="num">{view.refTick === null ? "no price" : `${priceAtTick(view.refTick, d0, d1).toPrecision(8)} ${pair} (tick ${view.refTick})`}</dd>
          <dt>The pool&apos;s own price</dt>
          <dd className="num">
            {priceAtTick(view.slot0.value.tick, d0, d1).toPrecision(8)} {pair} (tick {view.slot0.value.tick})
          </dd>
          <dt>The gap</dt>
          <dd className="num">{view.refTick === null ? "unknown" : `${Math.abs(view.slot0.value.tick - view.refTick)} ticks`}</dd>
        </dl>
        {src(view.ref)}
        <p className="muted">Prices are shown at the lower edge of their tick, with each token&apos;s decimals applied; every rule of the hook works on the tick itself.</p>
      </div>

      <div className="panel stack">
        <h2>How old the price is</h2>
        {view.sample && <SampleTag />}
        <p>
          <span className="chip" data-state={age.live ? "ok" : "bad"}>
            {age.live ? "Live" : "Too old or missing"}
          </span>{" "}
          {age.age === null ? "The source gave no usable time." : `${age.age.toString()} seconds old`}; the pool allows at most {age.maxAge} seconds (maxAge).
        </p>
        <p className="muted">
          When the price is too old, JOIN, SETTLE UP and range moves refuse; swaps and exits carry on, and the exit needs no price at all.
        </p>
        {src(view.ref, view.now)}
      </div>

      <div className="panel stack">
        <h2>The swap fee</h2>
        {view.sample && <SampleTag />}
        <p>{feeSentence(fee)}</p>
        <div className="table-scroll">
          <table>
            <caption className="sr-only">The swap fee, part by part, in pips (1 pip is 0.0001%)</caption>
            <thead>
              <tr>
                <th scope="col">Part</th>
                <th scope="col">Pips</th>
                <th scope="col">Percent</th>
                <th scope="col">From</th>
              </tr>
            </thead>
            <tbody>
              <tr>
                <th scope="row">Base</th>
                <td className="num">{fee.base}</td>
                <td className="num">{pipsToPercent(fee.base)}</td>
                <td>{fee.kind === "fixed" ? "the pool key's fee" : "settings.feeBase"}</td>
              </tr>
              <tr>
                <th scope="row">Gap</th>
                <td className="num">{fee.gapPart}</td>
                <td className="num">{pipsToPercent(fee.gapPart)}</td>
                <td>
                  {fee.gapTicks} ticks x gapSlope {s.gapSlope}
                </td>
              </tr>
              <tr>
                <th scope="row">Move</th>
                <td className="num">{fee.movePart}</td>
                <td className="num">{pipsToPercent(fee.movePart)}</td>
                <td>
                  {fee.moveTicks} ticks x moveSlope {s.moveSlope}
                </td>
              </tr>
              <tr>
                <th scope="row">Taken off by the cap</th>
                <td className="num">{fee.capped}</td>
                <td className="num">{pipsToPercent(fee.capped)}</td>
                <td>settings.feeCap {s.feeCap}</td>
              </tr>
              <tr>
                <th scope="row">This swap pays</th>
                <td className="num">{fee.fee}</td>
                <td className="num">{pipsToPercent(fee.fee)}</td>
                <td>computed by this page from the readings below (the hook has no view that returns it)</td>
              </tr>
            </tbody>
          </table>
        </div>
        <p>Nothing a swapper sends can lower this fee: the hook never reads hook data to set it.</p>
        {src(view.settings, view.book, view.slot0)}
      </div>
    </>
  );
}

export function PoolPage({ rec = mandate }: { rec?: MandateRecord }) {
  const [index] = useState(0);
  const { view, status, problem, refresh } = usePool(rec, index);
  return (
    <PageFrame title="Pool" lead="Where the range sits against Chainlink's price, what a swap pays and why, and how old the price is.">
      {status === "sample" && <NotDeployed chainName={rec.chainName} />}
      {status === "reading" && <p role="status">Reading the chain…</p>}
      {problem && (
        <p role="alert" className="hint" data-kind="error">
          Could not read: {problem}
        </p>
      )}
      {view && <PoolBody view={view} />}
      {view && <HookCheck address={view.sample ? null : rec.hook} permissions={view.permissions} sample={view.sample} />}
      {status !== "sample" && (
        <button type="button" onClick={refresh}>
          Read again
        </button>
      )}
    </PageFrame>
  );
}
