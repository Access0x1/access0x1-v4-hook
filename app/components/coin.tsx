// THE COIN: a paid payment, drawn solid. Three nested elements, so its path is a curve and not a line (app/globals.css): the outer one
// carries it across (eased out), the middle one hops it up and down with squash and stretch, the inner one turns it in the air. When it
// lands it throws a ring of sparks (each its own angle, --a), which are invisible without their animation. It is decoration: the words that
// say what happened are next to it.

import type { CSSProperties } from "react";

const SPARKS = Array.from({ length: 10 }, (_, i) => i * 36);

export function Coin({ mark = "$" }: { mark?: string }) {
  return (
    <span className="coin-flight" aria-hidden="true">
      <span className="burst">
        {SPARKS.map((angle) => (
          <i key={angle} style={{ "--a": `${angle}deg` } as CSSProperties} />
        ))}
      </span>
      <span className="coin-hop">
        <span className="coin">{mark}</span>
      </span>
    </span>
  );
}
