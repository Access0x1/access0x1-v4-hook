"use client";

// HOW THIS PAGE READS, always said, in one chip at the top of the page (2026-11-29: it was two loose lines, this one and the page's own
// "Reading …"): which network a pool page reads and whether that read is still out, and how: direct (the default, and said to be not
// private), or private through Tor once the visitor presses for it, starting or failed (and then nothing was read). The whole sentence is the
// chip's title. The button here is the only switch, both ways (anon.ts chooseDirect).

import { useEffect, useState } from "react";
import { chooseDirect, onReadStatus, readStatus, type ReadStatus } from "../anon";

export const READ_WORDS: Record<ReadStatus, string> = {
  idle: "Private reads (Tor) are chosen. They start on the first read.",
  starting: "Starting private reads (Tor). The first read can take up to a minute.",
  private: "Reads are private: the network provider sees a Tor exit, not you.",
  failed: "Private reads could not start, so nothing was read. Try again, or read directly (not private).",
  direct: "Reads are direct, so the page is quick and NOT private: the network provider sees your address. You can read through Tor instead.",
};

/** The same, short, for the chip. */
export const READ_SHORT: Record<ReadStatus, string> = {
  idle: "Private reads (Tor)",
  starting: "Starting private reads (Tor)…",
  private: "Private reads (Tor)",
  failed: "Private reads did not start: nothing was read.",
  direct: "Direct: not private",
};

export function ReadsBadge({ reads }: { reads?: { chain: string; now: boolean } }) {
  const [status, setStatus] = useState<ReadStatus>("direct");
  useEffect(() => {
    setStatus(readStatus());
    return onReadStatus(setStatus);
  }, []);
  const direct = status === "direct";
  return (
    <p className="reads-status" data-testid="reads-status" data-status={status} role="status" title={READ_WORDS[status]}>
      {reads && <span data-reading={reads.now ? "true" : undefined}>{reads.now ? `Reading ${reads.chain}…` : reads.chain}</span>}
      <span>{READ_SHORT[status]}</span>
      <button type="button" className="link-button" onClick={() => chooseDirect(!direct)}>
        {direct ? "Read privately (Tor, slower)" : "Read directly (not private)"}
      </button>
    </p>
  );
}
