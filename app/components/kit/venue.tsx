// A VENUE, AS ITS CONTRACTS DESCRIBE IT (lib/venue.ts). One card for a pool that only approved wallets can trade: first the thing a person most needs (can they trade here now, in a
// word and a sentence), then the four things a venue tells everyone (what it charges, who may trade, whether it can be halted, what its limits are), then the pool itself, and
// the contracts behind it in a closed list with the whole address (a long value is shortened, and the whole one is a press away). Never "compliant" and never "approved venue": it
// says what the chain says, and the notice under it says what that is not. No hooks, so it renders on the server; the app reads the venue and passes it in.

import { shortAddress } from "../../lib/identity";
import { VENUE_NOTICE, disclosures, poolPrice, venueStatus, type AssetView, type VenueStatus, type VenueView } from "../../lib/venue";
import { feeText } from "../../lib/uniswap";
import { Icon } from "../icons";

const STATUS: Record<VenueStatus, { label: string; tone: "ok" | "unknown" | "bad" | "muted"; mark: "check" | "alert" | "clock" }> = {
  open: { label: "Open", tone: "ok", mark: "check" },
  approved: { label: "Approved", tone: "ok", mark: "check" },
  "not-approved": { label: "Not approved", tone: "unknown", mark: "alert" },
  halted: { label: "Halted", tone: "bad", mark: "alert" },
  "not-created": { label: "Not created", tone: "muted", mark: "clock" },
};

/** The first letter of a coin's symbol, for the round mark on a pair (no logo of anyone's is drawn). */
const initial = (symbol: string): string => (symbol.trim()[0] ?? "?").toUpperCase();
const list = (items: readonly string[]): string => (items.length <= 1 ? (items[0] ?? "") : `${items.slice(0, -1).join(", ")} and ${items[items.length - 1]}`);
/** "before initialize" from "beforeInitialize": the callbacks a hook runs, in the words they are said in. */
const flagWords = (flag: string): string => flag.replace(/([A-Z])/g, " $1").toLowerCase();

const walletLine = (a: AssetView): string | null =>
  a.wallet ? `This wallet (${shortAddress(a.wallet.address)}) ${a.wallet.canSwap ? "may swap" : "may not swap"} ${a.symbol} and ${a.wallet.canProvide ? "may" : "may not"} add liquidity to it.` : null;

export function VenueCard({ view }: { view: VenueView }) {
  const { status, words } = venueStatus(view);
  const mark = STATUS[status];
  const asset = view.assets[0] as AssetView;
  const price = poolPrice(view, 4);
  const title = view.label ?? `${asset.symbol} / ${view.paired?.symbol ?? "pool"}`;
  const wallet = view.assets.map(walletLine).filter((l): l is string => l !== null);
  const id = `venue-${view.pool.id.slice(2, 10)}`;
  return (
    <article className="panel venue" data-status={status} aria-labelledby={id}>
      <header>
        <span className="pair" aria-hidden="true">
          <span className="pair-coin">{initial(asset.symbol)}</span>
          <span className="pair-coin" data-side="paired">
            {initial(view.paired?.symbol ?? "?")}
          </span>
        </span>
        <div className="venue-title">
          <h3 id={id}>{title}</h3>
          <span className="venue-tags">
            <span className="venue-tag">{feeText(view.pool.key.fee)}</span>
            <span className="venue-tag">v4</span>
          </span>
        </div>
        <span className="chip" data-state={mark.tone}>
          <Icon name={mark.mark} size={14} />
          {mark.label}
        </span>
      </header>
      <p className="venue-status">{words}</p>
      {wallet.map((line) => (
        <p key={line} className="muted">
          {line}
        </p>
      ))}
      <dl className="venue-stats" aria-label="The pool">
        <div>
          <dt>Price</dt>
          <dd className="num">{price && view.paired ? `1 ${asset.symbol} = ${price} ${view.paired.symbol}` : "Not read"}</dd>
        </div>
        <div>
          <dt>Fee</dt>
          <dd className="num">{feeText(view.pool.key.fee)}</dd>
        </div>
        <div>
          <dt>Tick spacing</dt>
          <dd className="num">{view.pool.key.tickSpacing}</dd>
        </div>
      </dl>
      <ul className="disclosures" aria-label="What this venue tells everyone">
        {disclosures(view).map((d) => (
          <li key={d.id}>
            <strong>{d.label}</strong>
            <span>{d.text}</span>
          </li>
        ))}
      </ul>
      <dl className="facts">
        <dt>Network</dt>
        <dd>{view.network}</dd>
        <dt>Hook</dt>
        <dd>Runs {list(view.hook.flags.map(flagWords))}</dd>
      </dl>
      <details className="venue-contracts">
        <summary>The contracts</summary>
        <dl className="facts">
          <dt>{asset.symbol}, the token</dt>
          <dd>
            <code>{asset.token}</code>
          </dd>
          <dt>{asset.adapterSymbol}, what the pool holds</dt>
          <dd>
            <code>{asset.adapter}</code>
          </dd>
          <dt>The allowlist</dt>
          <dd>
            <code>{asset.checker}</code>
          </dd>
          <dt>The key that can change it</dt>
          <dd>
            <code>{asset.owner}</code>
          </dd>
          <dt>The hook</dt>
          <dd>
            <code>{view.hook.address}</code>
          </dd>
        </dl>
        <ul className="pool-lines" aria-label="Uniswap's contracts this adapter has registered">
          {asset.routers.map((r) => (
            <li key={r.id}>
              <span className="chip" data-state={r.allowed ? "ok" : "unknown"}>
                <Icon name={r.allowed ? "check" : "alert"} size={14} />
                {r.allowed ? "Registered" : "Not registered"}
              </span>
              <span>{r.name}</span>
            </li>
          ))}
        </ul>
      </details>
      <p className="hint">{VENUE_NOTICE}</p>
    </article>
  );
}

/** A venue that could not be described, with the reason and nothing else: a pool is described whole or not at all. */
export function VenueNotRead({ label, reason }: { label?: string; reason: string }) {
  return (
    <article className="panel venue" data-status="not-read" aria-label={label ?? "A venue that was not read"}>
      <header>
        <h3>{label ?? "A venue"}</h3>
        <span className="chip" data-state="unknown">
          <Icon name="alert" size={14} />
          Not read
        </span>
      </header>
      <p className="venue-status">{reason}</p>
      <p className="hint">Nothing is shown of a pool that could not be read whole.</p>
    </article>
  );
}
