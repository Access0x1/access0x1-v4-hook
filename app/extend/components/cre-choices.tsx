"use client";

// WHAT CHAINLINK'S WORKFLOW DID (owner, 2026-12-05: use what Chainlink offers without changing a contract). The range chooser is a
// Chainlink CRE workflow that runs inside a trusted enclave (cre/range-chooser, ACTIVE since 2026-12-01) and writes a width to the
// RangeDesk on Base and Ethereum through Chainlink's forwarder. This panel names each write it has made, reads its receipt from Base at
// the moment the page opens, and shows the width and block from the receipt's own Chosen event, never from this file. The hashes are
// the workflow's writes as recorded in docs/CONFIDENTIAL.md; the receipt proves each one.

import { useEffect, useState } from "react";
import { decodeEventLog, parseAbiItem, type Hex } from "viem";
import { NETWORKS } from "../deployment";
import { baseClient } from "../lens";

const DESK = "0x914f69453AC6e3644FBC62D1D0D6e7467c08a40F";
const CHOSEN = parseAbiItem("event Chosen(bytes32 indexed id, int24 width, address indexed by)");
/** The range chooser's writes on Base, oldest first (docs/CONFIDENTIAL.md). */
export const CRE_WRITES: readonly Hex[] = [
  "0x075f716165b20fe8925dd8cddb68d871ad994b684f24eeea42dcf5e17d1f2ed2",
  "0xc73e21a9efe9527c2f30e939067450b4af604e2d89d61593b8b8a2049add0ac3",
];

type Choice = { hash: Hex; width: number; block: bigint };

/** The Chosen event of one receipt, or null when the receipt has none from the desk. */
export function chosenOf(logs: readonly { address: string; topics: readonly Hex[]; data: Hex }[]): number | null {
  for (const log of logs) {
    if (log.address.toLowerCase() !== DESK.toLowerCase()) continue;
    try {
      const ev = decodeEventLog({ abi: [CHOSEN], topics: log.topics as [Hex, ...Hex[]], data: log.data });
      return Number(ev.args.width);
    } catch {
      /* another event of the desk */
    }
  }
  return null;
}

export function CreChoices() {
  const [rows, setRows] = useState<Choice[] | null>(null);
  const [failed, setFailed] = useState(false);
  useEffect(() => {
    const client = baseClient();
    let gone = false;
    Promise.all(
      CRE_WRITES.map(async (hash) => {
        const r = await client.getTransactionReceipt({ hash });
        const width = r.status === "success" ? chosenOf(r.logs) : null;
        return width === null ? null : { hash, width, block: r.blockNumber };
      }),
    )
      .then((all) => !gone && setRows(all.filter((x): x is Choice => x !== null)))
      .catch(() => !gone && setFailed(true));
    return () => {
      gone = true;
    };
  }, []);
  const scan = NETWORKS.base.explorer;
  return (
    <details className="panel">
      <summary>
        <h2>Chainlink chose the width</h2>
      </summary>
      <p className="muted">
        A Chainlink CRE workflow, run in a sealed enclave, sets how wide the range is. It wrote to the desk on Base{" "}
        {rows ? (rows.length === 1 ? "once" : `${rows.length} times`) : ""}; each line is read from its receipt now.
      </p>
      {failed && <p className="muted">Base did not answer just now; the links below still open each write.</p>}
      <ul className="stack">
        {(rows ?? CRE_WRITES.map((hash) => ({ hash, width: null, block: null }))).map((r) => (
          <li key={r.hash}>
            {r.width !== null ? (
              <>
                Width <strong>{r.width}</strong> ticks, block {String(r.block)}.{" "}
              </>
            ) : (
              <span className="muted">Reading… </span>
            )}
            <a href={`${scan}/tx/${r.hash}`} target="_blank" rel="noreferrer">
              See it on Basescan
            </a>
          </li>
        ))}
      </ul>
    </details>
  );
}
