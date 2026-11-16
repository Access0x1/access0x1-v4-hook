// HOW MANY, STAGE BY STAGE: a label, a bar drawn against the largest, and the number written out, so the bar is never the only way to read the count.
// A stage that is a problem is drawn in the problem colour and also says so in its name. No hooks, so it renders on the server.

import Link from "next/link";
import type { CSSProperties } from "react";
import type { StageCount } from "../../lib/overview";

export function StageBars({ counts, href, label }: { counts: readonly StageCount[]; href: string; label: string }) {
  return (
    <>
      <ul className="bars" aria-label={label}>
        {counts.map((c) => (
          <li key={c.id} data-tone={c.tone}>
            <span>{c.title}</span>
            <span className="bars-track" aria-hidden="true">
              <span className="bars-fill" style={{ "--p": `${c.share}%` } as CSSProperties} />
            </span>
            <span className="num">{c.count}</span>
          </li>
        ))}
      </ul>
      <p>
        <Link href={href}>Open the board</Link>
      </p>
    </>
  );
}
