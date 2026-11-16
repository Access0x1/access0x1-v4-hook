// WHERE THE NUMBERS ON A PAGE COME FROM, said at the top of the page and changeable in one press. A source is part of a number: the sample is
// tagged as invented, the chain is "read from the chain" with the block it was read at, and an index (The Graph) says it is one. A source that
// could not be read says why and shows no numbers, never the numbers of another source. The three are links (the choice is in the address, so a
// page can be sent and a reload keeps it), grouped as one choice among few.

import Link from "next/link";
import type { SalesSource } from "../../lib/sales";
import { SOURCES, SOURCE_NAMES } from "../../lib/sales-source";
import { SampleTag } from "./sample-tag";

export function DataSource({ current, hrefs, note, error }: { current: SalesSource; hrefs: Record<SalesSource, string>; note: string; error?: string }) {
  return (
    <>
      <div className="source">
        <nav className="seg" aria-label="Where the numbers come from">
          {SOURCES.map((source) => (
            <Link key={source} href={hrefs[source]} aria-current={source === current ? "true" : undefined}>
              {SOURCE_NAMES[source]}
            </Link>
          ))}
        </nav>
        <p>
          {current === "sample" ? (
            <SampleTag />
          ) : (
            <span className="chip" data-state={error ? "bad" : "ok"}>
              {error ? "Not read" : current === "chain" ? "Read from the chain" : "From an index"}
            </span>
          )}{" "}
          {note}
        </p>
      </div>
      {error && (
        <p className="notice bad" role="alert">
          {error}
        </p>
      )}
    </>
  );
}
