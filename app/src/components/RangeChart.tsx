import { usdPerEthAtTick } from "@/lib/ticks";
import type { Moved } from "@/lib/chain";
import { blockNo } from "@/lib/format";

type Props = {
  /** Chainlink's tick now: the centre every range is judged from. */
  centre: number | null;
  /** The managed range [lower, upper), or null before the pool opens. */
  range: [number, number] | null;
  /** How far an edge may sit from the centre under the pool's bounds, or null before the pool opens. */
  reach: number | null;
  /** The centre at the pool's last re-centre (lens.priceTick). */
  lastCentre: number | null;
  /** The ranges the pool has held, from its Moved logs. */
  history: Moved[];
  block: bigint | null;
};

const W = 720;
const H = 210;
const PAD = 24;

/**
 * The managed range on a tick axis. Chainlink's tick history is not stored anywhere on chain, so the chart shows
 * what exists: the price now, the range, how far the bounds let it go, and the past ranges from the Moved logs.
 */
export function RangeChart({ centre, range, reach, lastCentre, history, block }: Props) {
  const anchor = centre ?? (range ? Math.round((range[0] + range[1]) / 2) : 0);
  const spanCandidates = [1500, reach ? reach * 1.3 : 0, range ? Math.max(Math.abs(range[0] - anchor), Math.abs(range[1] - anchor)) * 1.3 : 0];
  for (const m of history) spanCandidates.push(Math.abs(m.lower - anchor) * 1.1, Math.abs(m.upper - anchor) * 1.1);
  const span = Math.ceil(Math.max(...spanCandidates));
  const lo = anchor - span;
  const hi = anchor + span;
  const x = (t: number) => PAD + ((Math.min(Math.max(t, lo), hi) - lo) / (hi - lo)) * (W - 2 * PAD);
  const axisY = 150;
  const ticks = [lo, Math.round(anchor - span / 2), anchor, Math.round(anchor + span / 2), hi];

  const recent = history.slice(-6);
  const rowH = 6;

  const summary = [
    centre !== null ? `Chainlink's tick now is ${centre}, ${usdPerEthAtTick(centre)} USDC per ETH.` : "Chainlink's price could not be read.",
    range ? `The managed range is ticks ${range[0]} to ${range[1]}.` : "There is no managed range yet.",
    reach !== null && centre !== null ? `The bounds let an edge go from tick ${centre - reach} to ${centre + reach}.` : "",
    recent.length ? `The last ${recent.length} of ${history.length} ranges from the Moved logs are drawn above.` : "",
  ].join(" ");

  return (
    <figure className="chart">
      <svg viewBox={`0 0 ${W} ${H}`} role="img" aria-label={summary}>
        <defs>
          <pattern id="hatch" width="8" height="8" patternUnits="userSpaceOnUse" patternTransform="rotate(45)">
            <line x1="0" y1="0" x2="0" y2="8" stroke="var(--bound)" strokeWidth="2" />
          </pattern>
        </defs>

        {/* how far the bounds allow an edge to go */}
        {reach !== null && centre !== null ? (
          <rect x={x(centre - reach)} y={70} width={x(centre + reach) - x(centre - reach)} height={60} fill="url(#hatch)" opacity="0.55" />
        ) : null}

        {/* past ranges, oldest at the top */}
        {recent.map((m, i) => (
          <rect
            key={`${m.tx}-${i}`}
            x={x(m.lower)}
            y={12 + i * (rowH + 2)}
            width={Math.max(2, x(m.upper) - x(m.lower))}
            height={rowH}
            fill={m.byIntent ? "var(--needle)" : "var(--range)"}
            opacity={0.35 + (0.65 * (i + 1)) / recent.length}
          />
        ))}

        {/* the managed range */}
        {range ? (
          <>
            <rect x={x(range[0])} y={82} width={Math.max(2, x(range[1]) - x(range[0]))} height={36} fill="var(--range-soft)" stroke="var(--range)" strokeWidth="2" />
            <text x={x(range[0])} y={78} fontSize="12" fill="var(--range)" textAnchor="start">
              {range[0]}
            </text>
            <text x={x(range[1])} y={78} fontSize="12" fill="var(--range)" textAnchor="end">
              {range[1]}
            </text>
          </>
        ) : (
          <text x={W / 2} y={104} fontSize="14" fill="var(--muted)" textAnchor="middle">
            No range yet: the pool is not open
          </text>
        )}

        {/* the last re-centre */}
        {lastCentre !== null && range ? (
          <line x1={x(lastCentre)} x2={x(lastCentre)} y1={74} y2={axisY} stroke="var(--muted)" strokeDasharray="3 3" strokeWidth="1.5" />
        ) : null}

        {/* Chainlink now */}
        {centre !== null ? (
          <>
            <line x1={x(centre)} x2={x(centre)} y1={62} y2={axisY + 6} stroke="var(--needle)" strokeWidth="2.5" />
            <circle cx={x(centre)} cy={62} r="4" fill="var(--needle)" />
          </>
        ) : null}

        {/* the tick axis */}
        <line x1={PAD} x2={W - PAD} y1={axisY} y2={axisY} stroke="var(--line)" strokeWidth="1" />
        {ticks.map((t, i) => (
          <g key={i}>
            <line x1={x(t)} x2={x(t)} y1={axisY} y2={axisY + 5} stroke="var(--muted)" />
            <text x={x(t)} y={axisY + 20} fontSize="12" fill="var(--muted)" textAnchor={i === 0 ? "start" : i === ticks.length - 1 ? "end" : "middle"}>
              {t}
            </text>
            <text x={x(t)} y={axisY + 36} fontSize="12" fill="var(--muted)" textAnchor={i === 0 ? "start" : i === ticks.length - 1 ? "end" : "middle"}>
              ${usdPerEthAtTick(t)}
            </text>
          </g>
        ))}
      </svg>
      <figcaption>
        <ul className="legend">
          <li>
            <span className="swatch" style={{ background: "var(--needle)" }} aria-hidden="true" />
            Chainlink&apos;s price now{centre !== null ? `: tick ${centre}, $${usdPerEthAtTick(centre)} per ETH` : ""}
          </li>
          <li>
            <span className="swatch" style={{ background: "var(--range-soft)", border: "2px solid var(--range)" }} aria-hidden="true" />
            The managed range
          </li>
          <li>
            <span className="swatch" style={{ backgroundImage: "repeating-linear-gradient(45deg, var(--bound) 0 2px, transparent 2px 6px)" }} aria-hidden="true" />
            Where the bounds let an edge go
          </li>
          <li>
            <span className="swatch" style={{ borderTop: "2px dashed var(--muted)", height: 0 }} aria-hidden="true" />
            The centre at the last re-centre
          </li>
          <li>Bars above: the last six ranges from the Moved logs, blue by rule, plum by the curator&apos;s signature</li>
          <li>Axis: ticks, and USDC per ETH at each tick{block ? `; read at block ${blockNo(block)}` : ""}</li>
        </ul>
      </figcaption>
    </figure>
  );
}
