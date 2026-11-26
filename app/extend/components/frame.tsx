// THE FRAME OF EVERY PAGE OF OURS: the one h1, a sentence under it, the exit link (always the first thing after the title: nothing hides
// it), and, while nothing is deployed, the notice that says so. Plain parts, no hooks, so they render on the server and in the tests.

import type { ReactNode } from "react";
import { at } from "./site";
import { Banner } from "../../components/kit/banner";
import type { Reading } from "../lens";

export const EXIT_HREF = at("/exit/");

export function ExitLink() {
  return (
    <p className="exit-link">
      <a href={EXIT_HREF} data-exit-link="true">
        Withdraw my money
      </a>{" "}
      <span className="muted">(always open, even when the price feed stops)</span>
    </p>
  );
}

export function PageFrame({ title, lead, kicker, hero, children }: { title: string; lead: ReactNode; kicker?: string; hero?: boolean; children: ReactNode }) {
  return (
    <section className="stack">
      <header className={hero ? "hero" : undefined}>
        {kicker && <p className="kicker">{kicker}</p>}
        <h1>{title}</h1>
        <p className="lead">{lead}</p>
      </header>
      <ExitLink />
      {children}
    </section>
  );
}

export function NotDeployed({ chainName }: { chainName: string }) {
  return (
    <Banner tone="warn" title="Not deployed yet">
      The Mandate hook has no address on {chainName} in this copy&apos;s record, so nothing on this page was read from a chain. The numbers below are a sample, not a reading.
    </Banner>
  );
}

/**
 * Where a pool's reading stands, in words: the sample's notice while nothing is deployed; while a deployed pool is being read, which network
 * (no number: a deployed record never shows the sample, owner 2026-11-25); and a read that failed, with Read again when the page reads on
 * its own (`retry`; left out where nothing would read again, or where the page draws its own button). `children` goes between the two (the
 * live line).
 */
export function ReadState({ status, chainName, problem, retry, children }: { status: "sample" | "reading" | "read" | "failed"; chainName: string; problem: string | null; retry?: () => void; children?: ReactNode }) {
  return (
    <>
      {status === "sample" && <NotDeployed chainName={chainName} />}
      {status === "reading" && <p role="status">{`Reading ${chainName}…`}</p>}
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
