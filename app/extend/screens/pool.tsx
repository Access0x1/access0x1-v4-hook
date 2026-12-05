"use client";

// THE POOL PAGE: where the range is against Chainlink's price, what a swap would pay and why, and how old the price is. Every number carries
// its unit, the call it came from and the block. The fee is worked out by extend/fee.ts from the settings and the book (the same formula as
// the hook's Swapping._fee); the hook has no view that returns it, so the page says the fee is computed, not read.

import { CreChoices } from "../components/cre-choices";
import { useState } from "react";
import { SampleTag } from "../../components/kit/sample-tag";
import { DonatePanel } from "../components/donate-panel";
import { HookCheck } from "../components/hook-check";
import { RangeBand } from "../components/range-band";
import { FirstActions, PageFrame, ReadState, Source } from "../components/frame";
import { at } from "../components/site";
import { mandate, type MandateRecord } from "../deployment";
import { FLOW, feeParts, pipsToPercent, type FeeParts } from "../fee";
import { bounds, priceAtTick } from "../math";
import { priceAge, type PoolView } from "../pool-view";
import { usePool } from "../use-pool";
import { LiveLine } from "../components/live-line";

/**
 * The fee for a swap in the NEXT block (a swap in the block the hook last looked in would add that block's earlier move), in one direction
 * (zeroForOne true sells token0). With no direction given, the dearer of the two: the most a swap pays right now.
 */
export function feeOf(view: PoolView, live: boolean, zeroForOne?: boolean): FeeParts {
  if (zeroForOne === undefined) {
    const a = feeOf(view, live, true);
    const b = feeOf(view, live, false);
    return b.fee > a.fee ? b : a;
  }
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
    lookedBlock: view.book.value.lookedBlock,
    moveBlock: view.book.value.moveBlock,
    block: view.block + 1n,
    flow: s.flow,
    zeroForOne,
  });
}

/** For a pool that charges the gap to one side only (flow 1 or 2): what each direction pays right now, in words. Null when every swap pays the same. */
export function directionSentence(view: PoolView, live: boolean): string | null {
  const flow = view.settings.value.flow;
  if (flow === FLOW.BOTH || view.settings.value.feeCap === 0) return null;
  const t0 = view.token0.value.symbol;
  const t1 = view.token1.value.symbol;
  const sell0 = feeOf(view, live, true);
  const sell1 = feeOf(view, live, false);
  const side = flow === FLOW.AWAY ? "moves its price further from Chainlink's" : "moves its price back toward Chainlink's";
  return `This pool charges the gap part only to a swap that ${side}. Right now selling ${t0} for ${t1} pays ${pipsToPercent(sell0.fee)}, and selling ${t1} for ${t0} pays ${pipsToPercent(sell1.fee)}. The table shows the dearer one.`;
}

export function feeSentence(f: FeeParts): string {
  if (f.kind === "fixed") return `A swap pays the pool's fixed fee, ${pipsToPercent(f.fee)}.`;
  if (f.kind !== "curve") return `With no live price the hook charges the base, ${pipsToPercent(f.fee)}; the most it can ever be is ${pipsToPercent(f.cap)}.`;
  const capped = f.capped > 0 ? ` The cap took ${pipsToPercent(f.capped)} off.` : "";
  return (
    `A swap in the next block pays ${pipsToPercent(f.fee)}: ${pipsToPercent(f.base)} base, ${pipsToPercent(f.gapPart)} because the pool is ${f.gapTicks} ticks from ` +
    `Chainlink's price, and ${pipsToPercent(f.movePart)} because Chainlink's price moved ${f.moveTicks} ticks in the last few blocks (a move stays owed for five blocks).${capped} ` +
    `The most it can ever be is ${pipsToPercent(f.cap)}.`
  );
}

/** Basis points as a percent, exact: 2000 is "20%", 125 is "1.25%". */
export const bpsToPercent = (bps: number): string => {
  const whole = Math.floor(bps / 100);
  const rest = String(bps % 100).padStart(2, "0").replace(/0+$/, "");
  return rest ? `${whole}.${rest}%` : `${whole}%`;
};

/** Who is paid from the pool besides its members, as the hook stores it: fixed at OPEN, the same for the pool's whole life. */
export function PaidPanel({ view }: { view: PoolView }) {
  const { split, share } = view.lists.value;
  const shareBps = view.settings.value.shareBps;
  const rows = (l: { to: readonly string[]; bps: readonly number[] }) => (
    <ul>
      {l.to.map((to, i) => (
        <li key={`${to}-${i}`} className="num">
          <code>{to}</code>: {bpsToPercent(l.bps[i] ?? 0)}
        </li>
      ))}
    </ul>
  );
  return (
    <details className="panel">
      <summary>
        <h2>Who is paid</h2>
      </summary>
      <div className="stack">
      {view.sample && <SampleTag />}
      {split.to.length === 0 && share.to.length === 0 ? (
        <p>Only the pool's members (by their shares) and its curator (a part of the gain, settings.feeCapBps). No other list was set when the pool opened.</p>
      ) : (
        <>
          {split.to.length > 0 && (
            <>
              <p>The curator's fee is paid in shares of the pool as it vests, and split this way:</p>
              {rows(split)}
            </>
          )}
          {share.to.length > 0 && (
            <>
              <p>
                {bpsToPercent(shareBps)} of every swap fee goes to this list, in both coins, held for each until they claim it (claimShare); the rest goes to the
                pool's members:
              </p>
              {rows(share)}
            </>
          )}
          <p className="muted">These lists can never change: the hook has no way to edit them.</p>
        </>
      )}
      {view.sample ? <Source sample /> : <Source r={view.lists} />}
      </div>
    </details>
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

      <details className="panel">
        <summary>
          <h2>The two prices</h2>
        </summary>
        <div className="stack">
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
        <details>
          <summary>How the prices are shown</summary>
          <p className="muted">Prices are shown at the lower edge of their tick, with each token&apos;s decimals applied; every rule of the hook works on the tick itself.</p>
        </details>
        </div>
      </details>

      <details className="panel">
        <summary>
          <h2>How old the price is</h2>
        </summary>
        <div className="stack">
        {view.sample && <SampleTag />}
        <p>
          <span className="chip" data-state={age.live ? "ok" : "bad"}>
            {age.live ? "Live" : "Too old or missing"}
          </span>{" "}
          {age.age === null ? "The source gave no usable time." : `${age.age.toString()} seconds old`}; the pool allows at most {age.maxAge} seconds (maxAge).
        </p>
        <details>
          <summary>When the price is too old</summary>
          <p className="muted">JOIN, SETTLE UP and range moves refuse; swaps and exits carry on, and the exit needs no price at all.</p>
          {src(view.ref, view.now)}
        </details>
        </div>
      </details>

      <div className="panel stack">
        <h2>The swap fee</h2>
        {view.sample && <SampleTag />}
        <p>
          A swap pays <strong>{pipsToPercent(fee.fee)}</strong> now{fee.kind === "fixed" ? ", the pool's fixed fee" : `, at most ${pipsToPercent(fee.cap)}`}.
        </p>
        <details>
          <summary>The fee, part by part</summary>
        <p>{feeSentence(fee)}</p>
        {directionSentence(view, age.live) && <p>{directionSentence(view, age.live)}</p>}
        <div className="table-scroll">
          <table>
            <caption className="sr-only">The swap fee, part by part, in pips (1 pip is 0.0001%)</caption>
            <thead>
              <tr>
                <th scope="col">Part, and where it comes from</th>
                <th scope="col">Pips</th>
                <th scope="col">Percent</th>
              </tr>
            </thead>
            <tbody>
              <tr>
                <th scope="row">
                  Base<span className="cell-note">{fee.kind === "fixed" ? "the pool key's fee" : "settings.feeBase"}</span>
                </th>
                <td className="num">{fee.base}</td>
                <td className="num">{pipsToPercent(fee.base)}</td>
              </tr>
              <tr>
                <th scope="row">
                  Gap<span className="cell-note">{fee.gapTicks} ticks x gapSlope {s.gapSlope}</span>
                </th>
                <td className="num">{fee.gapPart}</td>
                <td className="num">{pipsToPercent(fee.gapPart)}</td>
              </tr>
              <tr>
                <th scope="row">
                  Move<span className="cell-note">{fee.moveTicks} ticks x moveSlope {s.moveSlope}</span>
                </th>
                <td className="num">{fee.movePart}</td>
                <td className="num">{pipsToPercent(fee.movePart)}</td>
              </tr>
              <tr>
                <th scope="row">
                  Taken off by the cap<span className="cell-note">settings.feeCap {s.feeCap}</span>
                </th>
                <td className="num">{fee.capped}</td>
                <td className="num">{pipsToPercent(fee.capped)}</td>
              </tr>
              <tr>
                <th scope="row">
                  This swap pays<span className="cell-note">computed by this page from the readings below (the hook has no view that returns it)</span>
                </th>
                <td className="num">{fee.fee}</td>
                <td className="num">{pipsToPercent(fee.fee)}</td>
              </tr>
            </tbody>
          </table>
        </div>
        <p>Nothing a swapper sends can lower this fee: the hook never reads hook data to set it.</p>
        {src(view.settings, view.book, view.slot0)}
        </details>
      </div>

      <PaidPanel view={view} />
    </>
  );
}

/** The donate panel is on the pool page only for a pool read from the chain (never the sample) whose record names its tip jar: a part
 *  that does not run is not on the page. */
export const donateShown = (view: Pick<PoolView, "sample"> | null, rec: Pick<MandateRecord, "tipJar">): boolean => view !== null && !view.sample && rec.tipJar !== null;

export function PoolPage({ rec = mandate }: { rec?: MandateRecord }) {
  const [index] = useState(0);
  const { view, status, problem, readAt, live: readsAgain, refresh } = usePool(rec, index);
  return (
    <PageFrame
      title="The pool"
      lead="Read from the chain."
      reads={{ chain: rec.chainName, now: status === "reading" }}
      actions={<FirstActions primary={{ href: at("/money/"), label: "Put money in" }} />}
    >
      <ReadState status={status} chainName={rec.chainName} problem={problem}>
        <LiveLine view={view} readAt={readAt} />
      </ReadState>
      {view && <PoolBody view={view} />}
      {view && <CreChoices />}
      {view && donateShown(view, rec) && (
        <DonatePanel
          rec={rec}
          poolKey={view.key}
          coins={[
            { address: view.key.currency0, ...view.token0.value },
            { address: view.key.currency1, ...view.token1.value },
          ]}
        />
      )}
      {view && (
        <details className="panel">
          <summary>
            <h2>Is this the hook?</h2>
          </summary>
          <HookCheck address={view.sample ? null : rec.hook} permissions={view.permissions} sample={view.sample} />
        </details>
      )}
      {readsAgain && (
        <button type="button" onClick={refresh}>
          Read again
        </button>
      )}
    </PageFrame>
  );
}
