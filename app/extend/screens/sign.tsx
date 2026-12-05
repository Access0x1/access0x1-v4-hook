"use client";

// THE SIGN PAGE: the one place a signature is made. It shows EXACTLY what the wallet will be asked to sign (the typed data as JSON, and its
// digest, the same digest the hook computes in Intents.digest), checks the width against the pool's bounds first, and asks the wallet only
// when "Sign in my wallet" is pressed. The curator signs a WIDTH, never ticks: the hook places the range of that width by what the pool holds
// (plan 16, D2). A signature sends nothing: it becomes a move only when someone sends it on the Curators page.

import { useState } from "react";
import { getAddress, isAddress, zeroAddress, type Hex } from "viem";
import { SampleTag } from "../../components/kit/sample-tag";
import { PageFrame, ReadState, WalletLine } from "../components/frame";
import { NetA } from "../components/net-link";
import { at } from "../components/site";
import { mandate, type MandateRecord } from "../deployment";
import { widthAllowed } from "../math";
import { widthDigest, signIdle, signWidth, typedDataJson, type WidthMessage } from "../sign";
import { useAccount, useRunner } from "../use-account";
import { LiveLine } from "../components/live-line";
import { usePool } from "../use-pool";
import { walletOrError } from "../wallet";

const SAMPLE_HOOK = "0x00000000000000000000000000000000000028C8";

export function SignPage({ rec = mandate }: { rec?: MandateRecord }) {
  const { view, status, problem: readProblem, readAt, live: readsAgain, refresh } = usePool(rec, 0);
  const { account, connect, problem: connectProblem } = useAccount(rec);
  const { problem, run } = useRunner();
  const [width, setWidth] = useState(view?.sample ? "1200" : "");
  const [minutes, setMinutes] = useState("30");
  const [sender, setSender] = useState("");
  const [signature, setSignature] = useState<Hex | null>(null);
  const live = status !== "sample";

  const hook = rec.hook ?? getAddress(SAMPLE_HOOK);
  const named = sender.trim();
  const valid = /^\d+$/.test(width) && /^\d+$/.test(minutes) && (named === "" || isAddress(named));
  const message: WidthMessage | null =
    view && valid
      ? { pool: view.poolId, width: Number(width), sender: named === "" ? zeroAddress : getAddress(named), nonce: view.book.value.nonce, deadline: view.now.value + BigInt(minutes) * 60n }
      : null;
  const fits = view && message ? widthAllowed(view.settings.value, message.width, view.key.tickSpacing) : false;
  const isCurator = account !== null && view !== null && getAddress(view.settings.value.curator) === account;

  const idle = signIdle({ live, account, hasMessage: message !== null, fits, chainName: rec.chainName });

  const sign = run(async () => {
    if (!account || !message) throw new Error("Connect the curator's wallet and fill in the width first.");
    setSignature(await signWidth(walletOrError(), account, rec.chainId, hook, message));
  });

  return (
    <PageFrame title="Sign" lead="Sign a range width. See exactly what is signed first. Signing sends nothing." reads={{ chain: rec.chainName, now: status === "reading" }}>
      <ReadState status={status} chainName={rec.chainName} problem={readProblem} retry={readsAgain ? refresh : undefined}>
        <LiveLine view={view} readAt={readAt} />
      </ReadState>
      <div className="panel stack">
        <h2>The width to sign</h2>
        {view?.sample && <SampleTag />}
        <details>
          <summary>The curator chooses how wide; the hook chooses where</summary>
          <p>
            When the signed width is sent, the hook takes the range out and places a range of that width by everything the pool holds, at the pool&apos;s
            price, which must be near Chainlink&apos;s.
          </p>
        </details>
        <label className="field">
          Width in ticks
          {view && (
            <span className="hint num">
              {" "}
              ({view.settings.value.widthMin} to {view.settings.value.widthMax}, a multiple of {view.key.tickSpacing})
            </span>
          )}
          <input inputMode="numeric" value={width} onChange={(e) => setWidth(e.target.value)} />
        </label>
        <label className="field">
          Who may send it (blank: anyone)
          <input value={sender} onChange={(e) => setSender(e.target.value)} placeholder="0x… or blank" />
        </label>
        <details>
          <summary>Why name a sender</summary>
          <p className="muted">An address here means only that one may send it, so nobody can copy it from the mempool and send it first.</p>
        </details>
        <label className="field">
          Good for (minutes)
          <input inputMode="numeric" value={minutes} onChange={(e) => setMinutes(e.target.value)} />
        </label>
        {message && (
          <p>
            <span className="chip" data-state={fits ? "ok" : "bad"}>
              {fits ? "A width the pool allows" : "Not a width the pool allows: the hook would refuse it (OutOfBounds)"}
            </span>
          </p>
        )}
      </div>

      {message && view && (
        <div className="panel stack">
          <h2>Exactly what is signed</h2>
          {view.sample && <SampleTag />}
          <p>
            EIP-712 typed data for the hook <code>{hook}</code> on chain {rec.chainId} (domain Mandate, version 1). Nonce{" "}
            {view.book.value.nonce.toString()}, the pool&apos;s current signing number: this signature works once.
          </p>
          <pre data-typed-data="true">{typedDataJson(rec.chainId, hook, message)}</pre>
          <p>
            Digest (what the hook recomputes): <code>{widthDigest(rec.chainId, hook, message)}</code>
          </p>
        </div>
      )}

      <div className="panel stack">
        <h2>Sign</h2>
        <WalletLine
          account={account}
          chainName={rec.chainName}
          live={live}
          connect={connect}
          note={isCurator ? " (the pool's curator)" : " (not the pool's curator: the hook accepts only the curator's signature)"}
        />
        <button type="button" data-primary="true" onClick={sign} disabled={!live || idle !== null}>
          Sign in my wallet
        </button>
        {idle && !problem && !connectProblem && <p className="hint">{idle}</p>}
        {signature && (
          <p role="status">
            Signature: <code>{signature}</code>. Take it, with the width {message?.width}, the sender {message?.sender} and the deadline {message?.deadline.toString()}, to the <NetA href={at("/curators/")}>Curators page</NetA> to send it.
          </p>
        )}
        {(problem || connectProblem) && (
          <p role="alert" className="hint" data-kind="error">
            {problem ?? connectProblem}
          </p>
        )}
      </div>
    </PageFrame>
  );
}
