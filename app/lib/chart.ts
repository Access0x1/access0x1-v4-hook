// A CHART, AS PURE FUNCTIONS: nice axis numbers, the scales from numbers to places on the page, the line and area paths, and the sentence that says
// what the chart shows. The component (components/kit/chart.tsx) only draws what these decide. A chart is never the only way to read its
// numbers: the same words are written under it (summary) and the numbers themselves are in a table beside it.

export type Point = { x: number; y: number };

/** One point of a chart in words as well as numbers: the long name of the day, the short mark under the axis, the value, and how the value is written. */
export type ChartDatum = { label: string; short: string; value: number; text: string };

/** The least "round" number (1, 2 or 5 times a power of ten) that is at least `max`. A chart of nothing still has a top: 1. */
export function niceMax(max: number): number {
  if (!Number.isFinite(max) || max <= 0) return 1;
  const exponent = Math.floor(Math.log10(max));
  const base = 10 ** exponent;
  const fraction = max / base;
  const nice = fraction <= 1 ? 1 : fraction <= 2 ? 2 : fraction <= 5 ? 5 : 10;
  return nice * base;
}

/** The numbers on the vertical axis: from nothing to the nice top, `count` steps (default 4), so there are count + 1 of them. */
export function ticks(max: number, count = 4): number[] {
  const top = niceMax(max);
  const steps = Math.max(1, Math.floor(count));
  return Array.from({ length: steps + 1 }, (_, i) => (top * i) / steps);
}

/** A straight scale from a domain of numbers to a range of places. A domain with no width puts everything at the start of the range. */
export function scale(domain: readonly [number, number], range: readonly [number, number]): (value: number) => number {
  const [d0, d1] = domain;
  const [r0, r1] = range;
  const span = d1 - d0;
  return (value) => (span === 0 ? r0 : r0 + ((value - d0) / span) * (r1 - r0));
}

const round = (n: number): string => (Math.round(n * 100) / 100).toString();

/** "M x,y L x,y ...": the line through the points (nothing for no points; a single point is a dot, drawn as a zero-length line). */
export function linePath(points: readonly Point[]): string {
  if (points.length === 0) return "";
  const [first, ...rest] = points as [Point, ...Point[]];
  const body = (rest.length === 0 ? [first] : rest).map((p) => `L${round(p.x)},${round(p.y)}`).join(" ");
  return `M${round(first.x)},${round(first.y)} ${body}`;
}

/** The area under the line down to `baseline` (a y), closed. */
export function areaPath(points: readonly Point[], baseline: number): string {
  if (points.length === 0) return "";
  const last = points[points.length - 1] as Point;
  const first = points[0] as Point;
  return `${linePath(points)} L${round(last.x)},${round(baseline)} L${round(first.x)},${round(baseline)} Z`;
}

/** The points of a series laid out left to right in `width` by `height` with `pad` around it; `top` is the number at the top (a nice max). */
export function layout(values: readonly number[], width: number, height: number, top: number, pad = 0): Point[] {
  const x = scale([0, Math.max(1, values.length - 1)], [pad, width - pad]);
  const y = scale([0, top], [height - pad, pad]);
  return values.map((value, i) => ({ x: values.length === 1 ? width / 2 : x(i), y: y(value) }));
}

/**
 * What a chart of one series says, in a sentence: the highest and lowest, and the total. `label` names a point (a day), `show` writes a value.
 * An empty or all-zero series says there is nothing to show.
 */
export function summary(values: readonly number[], labels: readonly string[], show: (value: number) => string): string {
  if (values.length === 0 || values.every((v) => v === 0)) return "Nothing to show yet.";
  let hi = 0;
  let lo = 0;
  values.forEach((v, i) => {
    if (v > (values[hi] as number)) hi = i;
    if (v < (values[lo] as number)) lo = i;
  });
  const total = values.reduce((a, b) => a + b, 0);
  return `Highest ${show(values[hi] as number)} on ${labels[hi]}, lowest ${show(values[lo] as number)} on ${labels[lo]}, ${show(total)} in all.`;
}

/** The index of the point nearest to a place on the page, for a pointer: the points are evenly spread across `width`. */
export function nearest(x: number, count: number, width: number): number {
  if (count <= 1) return 0;
  const i = Math.round((x / width) * (count - 1));
  return Math.min(count - 1, Math.max(0, i));
}
