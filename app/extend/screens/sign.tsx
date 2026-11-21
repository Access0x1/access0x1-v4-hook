"use client";

// THE SIGN PAGE: the one place a signature is made. It shows EXACTLY what the wallet will be asked to sign (the typed data as JSON, and its
// digest, the same digest the hook computes in Intents.digest), checks the range against the bounds first, and asks the wallet only when
// "Sign in my wallet" is pressed. A signature sends nothing: it becomes a move only when someone sends it on the Curators page.

import { useState } from "react";
import { getAddress, isAddress, zeroAddress, type Hex } from "viem";
import { SampleTag } from "../../components/kit/sample-tag";
import { NotDeployed, PageFrame, WalletLine } from "../components/frame";
import { at } from "../components/site";
import { mandate, type MandateRecord } from "../deployment";
import { inside } from "../math";
import { rangeDigest, signRange, typedDataJson, type RangeMessage } from "../sign";
import { useAccount, useRunner } from "../use-account";
import { LiveLine } from "../components/live-line";
import { usePool } from "../use-pool";
import { walletOrError } from "../wallet";

const SAMPLE_HOOK = "0x00000000000000000000000000000000000028C8";

export function SignPage({ rec = mandate }: { rec?: MandateRecord }) {
  const { view, status, problem: readProblem, readAt } = usePool(rec, 0);
  const { account, connect, problem: connectProblem } = useAccount(rec);
  const { problem, run } = useRunner();
  const [lower, setLower] = useState(view?.sample ? "-540" : "");
  const [upper, setUpper] = useState(view?.sample ? "660" : "");
  const [minutes, setMinutes] = useState("30");
  const [sender, setSender] = useState("");
  const [signature, setSignature] = useState<Hex | null>(null);
  const live = status !== "sample";

  const hook = rec.hook ?? getAddress(SAMPLE_HOOK);
  const named = sender.trim();
  const valid = /^-?\d+$/.test(lower) && /^-?\d+$/.test(upper) && /^\d+$/.test(minutes) && (named === "" || isAddress(named));
  const message: RangeMessage | null =
    view && valid
      ? { pool: view.poolId, lower: Number(lower), upper: Number(upper), sender: named === "" ? zeroAddress : getAddress(named), nonce: view.book.value.nonce, deadline: view.now.value + BigInt(minutes) * 60n }
      : null;
  const fits = view && message && view.refTick !== null ? inside(view.settings.value, message.lower, message.upper, view.refTick, view.key.tickSpacing) : false;
  const isCurator = account !== null && view !== null && getAddress(view.settings.value.curator) === account;

  const sign = run(async () => {
    if (!account || !message) throw new Error("Connect the curator's wallet and fill in the range first.");
    setSignature(await signRange(walletOrError(), account, rec.chainId, hook, message));
  });

  return (
    <PageFrame title="Sign" lead="The curator signs a range for a pool here, and sees exactly what is signed before the wallet asks. Signing sends nothing.">
      {status === "sample" && <NotDeployed chainName={rec.chainName} />}
      <LiveLine view={view} readAt={readAt} />
      {readProblem && (
        <p role="alert" className="hint" data-kind="error">
          Could not read: {readProblem}
        </p>
      )}
      <div className="panel stack">
        <h2>The range to sign</h2>
        {view?.sample && <SampleTag />}
        <label className="field">
          Lower tick
          <input value={lower} onChange={(e) => setLower(e.target.value)} />
        </label>
        <label className="field">
          Upper tick
          <input value={upper} onChange={(e) => setUpper(e.target.value)} />
        </label>
        <label className="field">
          Who may send it (blank: anyone; an address: only that one, so nobody can copy it from the mempool and send it first)
          <input value={sender} onChange={(e) => setSender(e.target.value)} placeholder="0x… or blank" />
        </label>
        <label className="field">
          Good for (minutes from the block read)
          <input inputMode="numeric" value={minutes} onChange={(e) => setMinutes(e.target.value)} />
        </label>
        {message && (
          <p>
            <span className="chip" data-state={fits ? "ok" : "bad"}>
              {fits ? "Inside the bounds" : "Outside the bounds: the hook would refuse it"}
            </span>
          </p>
        )}
      </div>

      {message && view && (
        <div className="panel stack">
          <h2>Exactly what is signed</h2>
          {view.sample && <SampleTag />}
          <p>
            EIP-712 typed data, domain Mandate version 1 on chain {rec.chainId} for the hook <code>{hook}</code>. The nonce is the pool&apos;s current signing number (
            {view.book.value.nonce.toString()}), so this signature works once.
          </p>
          <pre data-typed-data="true">{typedDataJson(rec.chainId, hook, message)}</pre>
          <p>
            Digest (what the hook recomputes): <code>{rangeDigest(rec.chainId, hook, message)}</code>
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
        <button type="button" data-primary="true" onClick={sign} disabled={!live || !account || !message || !fits}>
          Sign in my wallet
        </button>
        {signature && (
          <p role="status">
            Signature: <code>{signature}</code>. Take it, with the range, the sender {message?.sender} and the deadline {message?.deadline.toString()}, to the <a href={at("/curators/")}>Curators page</a> to send it.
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
