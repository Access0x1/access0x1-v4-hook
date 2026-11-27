"use client";

// HOW THIS PAGE READS, always said: private through Tor, starting, failed (and nothing was read), or direct by the visitor's own choice.
// The only way to a direct read is the button here (anon.ts chooseDirect).

import { useEffect, useState } from "react";
import { chooseDirect, onReadStatus, readStatus, type ReadStatus } from "../anon";

export const READ_WORDS: Record<ReadStatus, string> = {
  idle: "Reads are private (Tor). They start on the first read.",
  starting: "Starting private reads (Tor). The first read can take up to a minute.",
  private: "Reads are private: the network provider sees a Tor exit, not you.",
  failed: "Private reads could not start, so nothing was read. Try again, or read directly (not private).",
  direct: "Reads are direct and NOT private: the network provider sees your address.",
};

export function ReadsBadge() {
  const [status, setStatus] = useState<ReadStatus>("idle");
  useEffect(() => {
    setStatus(readStatus());
    return onReadStatus(setStatus);
  }, []);
  const direct = status === "direct";
  return (
    <p className="muted reads-status" data-testid="reads-status" data-status={status} role="status">
      {READ_WORDS[status]}{" "}
      <button type="button" className="link-button" onClick={() => chooseDirect(!direct)}>
        {direct ? "Go back to private reads" : "Read directly instead (not private)"}
      </button>
    </p>
  );
}
