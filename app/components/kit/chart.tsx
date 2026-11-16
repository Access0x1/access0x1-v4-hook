"use client";

// A LINE CHART THAT CAN BE READ WITHOUT SEEING IT. The picture is a line and an area drawn in SVG from the theme's own colours; the axis words are
// plain text laid over it (so they stay the size of the page's text on a phone instead of shrinking with the drawing); and everything the picture
// says is said another way too:
//   - a sentence under the title (the highest, the lowest, the total: lib/chart.ts summary),
//   - a readout of the point you are on, changed by the pointer or by the arrow keys (the chart is one stop for the keyboard: left, right, Home, End),
//   - a paginated table of every number, behind "Show the numbers".
// Nothing moves by itself, and the line has no colour of its own: a person who cannot tell the colours apart still has the words.

import { useId, useState, type KeyboardEvent } from "react";
import { areaPath, linePath, nearest, niceMax, ticks, type ChartDatum } from "../../lib/chart";
import { axisUsd } from "../../lib/overview";
import { DataTable } from "./data-table";

/** How a number on the vertical axis is written. A name, not a function: a page (on the server) cannot hand a function to a part in the browser. */
export type AxisFormat = "usd" | "number";
const AXIS: Record<AxisFormat, (value: number) => string> = { usd: axisUsd, number: (value) => Math.round(value).toLocaleString("en-US") };

export function LineChart({
  title,
  data,
  format = "usd",
  summaryText,
  labelHeading = "Day",
  valueHeading = "Amount",
}: {
  title: string;
  data: readonly ChartDatum[];
  /** How a number on the vertical axis is written ("$250" or "250"). */
  format?: AxisFormat;
  summaryText: string;
  labelHeading?: string;
  valueHeading?: string;
}) {
  const id = useId();
  const n = data.length;
  const [active, setActive] = useState(Math.max(0, n - 1));
  const [keyboard, setKeyboard] = useState(false);
  const top = niceMax(Math.max(0, ...data.map((d) => d.value)));
  const at = (i: number) => ({ x: n <= 1 ? 50 : (i / (n - 1)) * 100, y: 100 - (((data[i]?.value ?? 0) / top) * 100) });
  const points = data.map((_, i) => at(i));
  const here = data[Math.min(active, n - 1)];
  const spot = at(Math.min(active, Math.max(0, n - 1)));
  const every = Math.max(1, Math.ceil(n / 6));

  function onKey(event: KeyboardEvent<HTMLDivElement>) {
    const moves: Record<string, number> = { ArrowLeft: active - 1, ArrowRight: active + 1, Home: 0, End: n - 1 };
    if (!(event.key in moves)) return;
    event.preventDefault();
    setKeyboard(true);
    setActive(Math.min(n - 1, Math.max(0, moves[event.key] as number)));
  }

  if (n === 0) {
    return (
      <div className="empty" role="status">
        <p className="muted">Nothing to chart yet.</p>
      </div>
    );
  }

  return (
    <figure className="chart" aria-labelledby={`${id}-t`}>
      <figcaption>
        <strong id={`${id}-t`}>{title}</strong>
        <span className="muted">{summaryText}</span>
      </figcaption>
      <p className="chart-readout" aria-live={keyboard ? "polite" : "off"}>
        <strong>{here?.label}</strong>
        <span className="num">{here?.text}</span>
      </p>
      <div className="chart-body">
        <ol className="chart-y" aria-hidden="true">
          {ticks(top).map((t) => (
            <li key={t} style={{ bottom: `${(t / top) * 100}%` }}>
              {AXIS[format](t)}
            </li>
          ))}
        </ol>
        <div
          className="chart-plot"
          role="group"
          tabIndex={0}
          aria-label={`${title}. ${summaryText} Use the left and right arrow keys to read each point.`}
          onKeyDown={onKey}
          onPointerMove={(event) => {
            const box = event.currentTarget.getBoundingClientRect();
            setKeyboard(false);
            setActive(nearest(event.clientX - box.left, n, box.width));
          }}
        >
          <svg viewBox="0 0 100 100" preserveAspectRatio="none" aria-hidden="true" focusable="false">
            {ticks(top).map((t) => (
              <line key={t} className="chart-grid" x1="0" x2="100" y1={100 - (t / top) * 100} y2={100 - (t / top) * 100} />
            ))}
            <path className="chart-area" d={areaPath(points, 100)} />
            <path className="chart-line" d={linePath(points)} />
          </svg>
          <span className="chart-rule" style={{ left: `${spot.x}%` }} aria-hidden="true" />
          <span className="chart-dot" style={{ left: `${spot.x}%`, top: `${spot.y}%` }} aria-hidden="true" />
        </div>
        <div className="chart-x" aria-hidden="true">
          {data.map((d, i) => (i % every === 0 || i === n - 1 ? <span key={d.label} style={{ left: `${at(i).x}%` }}>{d.short}</span> : null))}
        </div>
      </div>
      <details className="chart-numbers">
        <summary>Show the numbers</summary>
        <DataTable
          caption={`${title}: every number`}
          hideCaption
          rows={[...data].reverse()}
          rowId={(d) => d.label}
          columns={[
            { key: "label", label: labelHeading, cell: (d) => d.label },
            { key: "value", label: valueHeading, align: "end", value: (d) => d.value, cell: (d) => <span className="num">{d.text}</span> },
          ]}
        />
      </details>
    </figure>
  );
}
