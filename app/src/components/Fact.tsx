import type { ReactNode } from "react";

/** One number: what it is, its value with its unit, and where and when it was read. */
export function Fact({ label, children, src }: { label: string; children: ReactNode; src: ReactNode }) {
  return (
    <div className="fact">
      <dt>{label}</dt>
      <dd>
        {children}
        <span className="src">{src}</span>
      </dd>
    </div>
  );
}

export function Facts({ children, label }: { children: ReactNode; label: string }) {
  return (
    <dl className="facts" aria-label={label}>
      {children}
    </dl>
  );
}
