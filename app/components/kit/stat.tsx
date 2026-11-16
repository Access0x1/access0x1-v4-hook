// A KEY NUMBER: the name of the thing, its value in large type, and how it compares with before (an arrow, a percentage and a colour, and the
// same said in words for a screen reader, so it is never colour alone). A group of them is a description list: each name is a term, each number
// its description, so "Sales, 7 days: $1,240.50" is what a screen reader says. There are no hooks here, so a stat renders on the server.
//
// A number with a source says so (`source`): "Chainlink", "The Graph", "Sample". And a stat that is about the health of something (a price that
// is out of date) takes the same chip colours a status does (`state`), so a late number does not look like a fine one.

import type { ReactNode } from "react";
import { layout, linePath } from "../../lib/chart";
import type { IconName } from "../../lib/design";
import type { StatChange } from "../../lib/overview";
import { Icon } from "../icons";

/** A line with no axes: the shape of the last few numbers. Decorative (the number and its words say the same), so it is hidden from a screen reader. */
export function Sparkline({ values }: { values: readonly number[] }) {
  const top = Math.max(1, ...values);
  return (
    <svg className="spark" viewBox="0 0 100 28" preserveAspectRatio="none" aria-hidden="true" focusable="false">
      <path d={linePath(layout(values, 100, 28, top, 2))} />
    </svg>
  );
}

export type StatProps = {
  label: string;
  value: ReactNode;
  icon?: IconName;
  change?: StatChange;
  hint?: ReactNode;
  spark?: readonly number[];
  state?: "ok" | "unknown" | "bad";
  source?: string;
};

export function Stat({ label, value, icon, change, hint, spark, state, source }: StatProps) {
  return (
    <div className="stat" data-state={state}>
      <dt className="stat-label">
        {icon && <Icon name={icon} size={16} />}
        {label}
      </dt>
      <dd className="stat-value num">{value}</dd>
      <dd className="stat-foot">
        {change && (
          <span className="delta" data-tone={change.tone} data-direction={change.direction}>
            <Icon name={change.direction === "down" ? "down" : change.direction === "up" ? "up" : "arrow"} size={14} />
            <span aria-hidden="true">{change.short}</span>
            <span className="sr-only">{change.words}</span>
          </span>
        )}
        {hint && <span className="muted">{hint}</span>}
        {source && <span className="stat-source">{source}</span>}
      </dd>
      {spark && spark.length > 1 && <Sparkline values={spark} />}
    </div>
  );
}

/** Up to four key numbers in a row (Miller), as one description list. */
export function StatGrid({ label, children }: { label: string; children: ReactNode }) {
  return (
    <dl className="stat-grid" aria-label={label}>
      {children}
    </dl>
  );
}
