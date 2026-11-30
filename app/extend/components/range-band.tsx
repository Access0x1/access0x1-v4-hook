// THE RANGE BAND, plain SVG (no chart library): on one axis of ticks, the outermost bounds any allowed range can reach, the zone the range's
// centre must stay in, the range now, Chainlink's tick, the pool's own tick, and the gap between those two. A table under it gives the same
// numbers, so the picture is never the only way to read them, and every mark has a word next to it, so colour is never the only signal.

export type BandProps = {
  outerLow: number;
  outerHigh: number;
  centreLow: number;
  centreHigh: number;
  lower: number;
  upper: number;
  refTick: number | null;
  poolTick: number;
};

const W = 420;
const H = 158;
const PAD = 20;

/** Where a tick lands on the drawing (exported for the test that checks the picture against the numbers). */
export function scaleOf(p: BandProps): (tick: number) => number {
  const ticks = [p.outerLow, p.outerHigh, p.lower, p.upper, p.poolTick, ...(p.refTick === null ? [] : [p.refTick])];
  const lo = Math.min(...ticks);
  const hi = Math.max(...ticks);
  const span = hi - lo || 1;
  return (tick: number) => PAD + ((tick - lo) / span) * (W - 2 * PAD);
}

export function RangeBand(p: BandProps) {
  const x = scaleOf(p);
  const gap = p.refTick === null ? null : Math.abs(p.poolTick - p.refTick);
  return (
    <figure className="range-band stack">
      <svg viewBox={`0 0 ${W} ${H}`} role="img" aria-labelledby="band-title band-desc" width="100%">
        <title id="band-title">The pool&apos;s range against Chainlink&apos;s price</title>
        <desc id="band-desc">
          {`Range ${p.lower} to ${p.upper}; allowed bounds ${p.outerLow} to ${p.outerHigh}; Chainlink tick ${p.refTick ?? "unknown"}; pool tick ${p.poolTick}; gap ${gap ?? "unknown"} ticks.`}
        </desc>
        <rect data-part="outer" x={x(p.outerLow)} y={34} width={x(p.outerHigh) - x(p.outerLow)} height={60} fill="var(--band-outer)" stroke="var(--band-axis)" strokeDasharray="4 3" />
        <rect data-part="centre" x={x(p.centreLow)} y={98} width={Math.max(1, x(p.centreHigh) - x(p.centreLow))} height={6} fill="var(--band-centre)" />
        <rect data-part="range" x={x(p.lower)} y={44} width={x(p.upper) - x(p.lower)} height={40} fill="var(--band-range)" fillOpacity={0.35} stroke="var(--band-range)" />
        {p.refTick !== null && (
          <g data-part="ref">
            <line x1={x(p.refTick)} x2={x(p.refTick)} y1={22} y2={108} stroke="var(--band-ref)" strokeWidth={2} />
            <text x={x(p.refTick)} y={16} textAnchor="middle" fill="var(--band-text)" fontSize={15}>
              Chainlink
            </text>
          </g>
        )}
        <g data-part="pool">
          <line x1={x(p.poolTick)} x2={x(p.poolTick)} y1={30} y2={116} stroke="var(--band-pool)" strokeWidth={2} strokeDasharray="5 3" />
          <text x={x(p.poolTick)} y={132} textAnchor="middle" fill="var(--band-text)" fontSize={15}>
            Pool
          </text>
        </g>
        <line x1={PAD} x2={W - PAD} y1={140} y2={140} stroke="var(--band-axis)" />
        <text x={PAD} y={155} fill="var(--band-axis)" fontSize={12}>
          {Math.min(p.outerLow, p.lower, p.poolTick, p.refTick ?? p.poolTick)}
        </text>
        <text x={W - PAD} y={155} textAnchor="end" fill="var(--band-axis)" fontSize={12}>
          {Math.max(p.outerHigh, p.upper, p.poolTick, p.refTick ?? p.poolTick)}
        </text>
      </svg>
      <figcaption>
        <details>
          <summary>The numbers, in ticks</summary>
        <div className="table-scroll">
        <table>
          <caption className="sr-only">The same numbers as the picture, in ticks</caption>
          <tbody>
            <tr>
              <th scope="row">Range now (lower to upper)</th>
              <td className="num">
                {p.lower} to {p.upper}
              </td>
            </tr>
            <tr>
              <th scope="row">Allowed bounds (outermost)</th>
              <td className="num">
                {p.outerLow} to {p.outerHigh}
              </td>
            </tr>
            <tr>
              <th scope="row">Where the centre may be</th>
              <td className="num">
                {p.centreLow} to {p.centreHigh}
              </td>
            </tr>
            <tr>
              <th scope="row">Chainlink&apos;s tick</th>
              <td className="num">{p.refTick ?? "no live price"}</td>
            </tr>
            <tr>
              <th scope="row">The pool&apos;s own tick</th>
              <td className="num">{p.poolTick}</td>
            </tr>
            <tr>
              <th scope="row">The gap</th>
              <td className="num">{gap === null ? "unknown without a price" : `${gap} ticks`}</td>
            </tr>
          </tbody>
        </table>
        </div>
        </details>
      </figcaption>
    </figure>
  );
}
