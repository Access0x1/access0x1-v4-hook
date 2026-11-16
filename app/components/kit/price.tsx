// A PRICE, WITH HOW OLD IT IS. Each line is a pair, the price in large type, a word for its state (Fresh, Late, Unusable) that is also a colour,
// and how long ago it was updated and by whom. A price that could not be read shows the reason and no number; a late one shows its number and
// says so, because hiding it would be a different way of misleading. No hooks, so it renders on the server.

import type { PriceResult } from "../../lib/feeds";
import { Icon } from "../icons";

const WORDS = { fresh: "Fresh", stale: "Late", invalid: "Unusable" } as const;
const CHIP = { fresh: "ok", stale: "unknown", invalid: "bad" } as const;

/** `note` replaces the line under the list when the prices were not read from a chain just now (a sample says so), because "read from the chain just now" is a claim that has to be true. */
export function PriceList({ results, source = "Chainlink Data Feeds", note }: { results: readonly PriceResult[]; source?: string; note?: string }) {
  if (results.length === 0) return <p className="side-empty">No price feeds are recorded for this network.</p>;
  return (
    <>
      <ul className="prices">
        {results.map((result) => (
          <li key={result.ok ? result.view.pair : result.pair}>
            {result.ok ? (
              <>
                <span className="pair">{result.view.pair}</span>
                <span className="price num">{result.view.text}</span>
                <small>
                  <span className="chip" data-state={CHIP[result.view.state]}>
                    <Icon name={result.view.state === "fresh" ? "check" : "alert"} size={14} />
                    {WORDS[result.view.state]}
                  </span>{" "}
                  Updated {result.view.age}
                  {result.view.reason ? `. ${result.view.reason}` : ""}
                </small>
              </>
            ) : (
              <>
                <span className="pair">{result.pair}</span>
                <span className="muted">No price</span>
                <small>
                  <span className="chip" data-state="unknown">
                    <Icon name="alert" size={14} />
                    Not read
                  </span>{" "}
                  {result.reason}
                </small>
              </>
            )}
          </li>
        ))}
      </ul>
      <p className="hint">{note ?? `${source}, read from the chain just now.`}</p>
    </>
  );
}
