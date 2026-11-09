"use client";

import { useEffect, useState } from "react";
import { chooseDirect, onReadStatus, readStatus, type ReadStatus } from "@/lib/anon";

// What the page says about its own reads, always: private through Tor, starting, failed (and nothing was read), or direct by the
// visitor's own choice. The only way to a direct read is the button here.
const words: Record<ReadStatus, string> = {
  idle: "Reads are private (Tor). Starting on the first read.",
  starting: "Starting private reads (Tor). The first read can take up to a minute.",
  private: "Reads are private: the network provider sees a Tor exit, not you.",
  failed: "Private reads could not start, so nothing was read. Try again, or read directly (not private).",
  direct: "Reads are direct and NOT private: the network provider sees your address.",
};

export function ReadsBadge() {
  const [status, setStatus] = useState<ReadStatus>(readStatus());
  useEffect(() => onReadStatus(setStatus), []);
  const direct = status === "direct";
  return (
    <p className={`small ${status === "failed" || direct ? "bad" : ""}`} data-testid="reads-status" data-status={status} role="status">
      {words[status]}{" "}
      <button type="button" className="btn quiet" onClick={() => chooseDirect(!direct)}>
        {direct ? "Go back to private reads" : "Read directly instead (not private)"}
      </button>
    </p>
  );
}
