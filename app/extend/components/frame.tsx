// THE FRAME OF EVERY PAGE OF OURS: the one h1, a sentence under it, the exit link (always the first thing after the title: nothing hides
// it), and, while nothing is deployed, the notice that says so. Plain parts, no hooks of their own, so they render on the server and in the
// tests; the links and the network switch are small browser parts (net-link.tsx, net-switch.tsx) that name this load's network once it runs.

import type { ReactNode } from "react";
import { at, ownMoneyWords } from "./site";
import { Banner } from "../../components/kit/banner";
import { ReadsBadge } from "./reads-badge";
import type { Reading } from "../lens";
import { LIVE_ON } from "../proof";
import { NET, NETWORKS } from "../deployment";
import type { NetKey } from "../net";
import { NetA } from "./net-link";
import { NetSwitch } from "./net-switch";

export const EXIT_HREF = at("/exit/");

export function ExitLink() {
  return (
    <p className="exit-link">
      <NetA href={EXIT_HREF} data-exit-link="true">
        Withdraw my money
      </NetA>{" "}
      <span className="muted">(always open)</span>
    </p>
  );
}

/**
 * The top of a page: how it reads (one chip: `reads` names the network a pool page reads, and `now` says the read is out), the title, a
 * short sentence, then the exit link, or, where a page gives `actions`, its one primary action with the exit beside it as a button.
 */
export function PageFrame({
  title,
  lead,
  kicker,
  hero,
  reads,
  actions,
  netSwitch = true,
  realMoneyOn,
  children,
}: {
  title: string;
  lead: ReactNode;
  kicker?: string;
  hero?: boolean;
  reads?: { chain: string; now: boolean };
  actions?: ReactNode;
  /** False on a page that runs on its own networks (lend: the test networks; borrow: Robinhood Chain; the daily draw: Ethereum): the switch would change nothing there. */
  netSwitch?: boolean;
  /** A page that is real money by itself (the daily draw, Borrow): its network, said in the first screen with one fixed line under the title
   *  (components/site.ts ownMoneyWords). */
  realMoneyOn?: string;
  children: ReactNode;
}) {
  return (
    <section className="stack">
      <header className={hero ? "hero" : undefined}>
        {netSwitch && <NetSwitch />}
        {reads && <ReadsBadge reads={reads} />}
        {kicker && <p className="kicker">{kicker}</p>}
        <h1>{title}</h1>
        {realMoneyOn && (
          <p className="own-money" data-own-money="true">
            <strong>{ownMoneyWords(realMoneyOn)}</strong>
          </p>
        )}
        <p className="lead">{lead}</p>
      </header>
      {actions ?? <ExitLink />}
      {children}
    </section>
  );
}

/** The page's one primary action and the exit beside it as a button, the full width each on a phone; under them, in one short line, that
 *  the pool is on a test network with test coins of no value, and that leaving is always open. */
export function FirstActions({ primary }: { primary: { href: string; label: string } }) {
  return (
    <div className="stack">
      <p className="first-actions">
        <NetA className="btn" data-primary="true" href={primary.href}>
          {primary.label}
        </NetA>
        <NetA className="btn" href={EXIT_HREF} data-exit-link="true">
          Withdraw my money
        </NetA>
      </p>
      <NetLine leaving />
    </div>
  );
}

/** One short line: where the hook is live (networks.json, owner 2026-11-30: never "test network only"), that these pages' buttons use the
 *  record's test pool (NETWORK; the chip above names it) with coins of no value, and, where the exit is a button rather than the exit link
 *  that says so, that leaving is always open. */
/** What the buttons here use, said once (the chip above names the network, NETWORK). */
export const TEST_WORDS = "test coins only.";
export function netWords(leaving: boolean, net: NetKey = NET): string {
  const live = LIVE_ON ? `${LIVE_ON}. ` : "";
  const here = net === "test" ? TEST_WORDS : `real money on ${NETWORKS[net].chainName}.`;
  return `${live}Here: ${here}${leaving ? " Leaving is always open." : ""}`;
}
export function NetLine({ leaving = false }: { leaving?: boolean }) {
  return <p className="net-line">{netWords(leaving)}</p>;
}

export function NotDeployed({ chainName }: { chainName: string }) {
  return (
    <Banner tone="warn" title="Not deployed yet">
      This copy&apos;s record has no Mandate hook on {chainName}, so nothing here was read from a chain. The numbers below are a sample.
    </Banner>
  );
}

/**
 * Where a pool's reading stands, in words: the sample's notice while nothing is deployed; and a read that failed, with Read again when the
 * page reads on its own (`retry`; left out where nothing would read again, or where the page draws its own button). `children` goes between
 * the two (the live line). While a deployed pool is being read, the page's chip says which network (PageFrame `reads`; no number: a deployed
 * record never shows the sample, owner 2026-11-25).
 */
export function ReadState({ status, chainName, problem, retry, children }: { status: "sample" | "reading" | "read" | "failed"; chainName: string; problem: string | null; retry?: () => void; children?: ReactNode }) {
  return (
    <>
      {status === "sample" && <NotDeployed chainName={chainName} />}
      {children}
      {problem && (
        <p role="alert" className="hint" data-kind="error">
          {/* a re-read that failed over a shown reading says so in its own words (twenty-second review: never "Could not read: The newest
              reading failed") */}
          {status === "read" ? problem : `Could not read: ${problem}`}
          {retry && (
            <>
              {" "}
              <button type="button" onClick={retry}>
                Read again
              </button>
            </>
          )}
        </p>
      )}
    </>
  );
}

/** Where a number came from: its unit, the call, the block. A sample says it was read from nothing. */
export function Source({ r, sample }: { r?: Pick<Reading<unknown>, "unit" | "call" | "block">; sample?: boolean }) {
  if (sample || !r) return <small className="muted reading">sample: not read from any chain</small>;
  return (
    <small className="muted reading">
      {r.unit} · <code>{r.call}</code> · block {r.block.toString()}
    </small>
  );
}

/** The wallet, said once: connected (and to which network) with no button, or not connected with the one button that connects it. */
export function WalletLine({ account, chainName, live, connect, note }: { account: string | null; chainName: string; live: boolean; connect(): void; note?: ReactNode }) {
  if (account)
    return (
      <p>
        Connected: <code>{account}</code> on {chainName}
        {note}
      </p>
    );
  return (
    <>
      <p>No wallet connected.</p>
      <button type="button" onClick={connect} disabled={!live}>
        Connect wallet
      </button>
    </>
  );
}

export function BuilderCodeNote({ code }: { code: string | null }) {
  return (
    <p className="muted">
      Builder code: {code ? <code>{code}</code> : "none set"}. It is optional: when one is set at build time (BUILDER_CODE) it is appended to the end of the
      transaction as an ERC-8021 suffix, which the hook does not read and which changes nothing it does.
    </p>
  );
}
