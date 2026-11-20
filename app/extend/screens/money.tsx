"use client";

// THE MONEY PAGE: your shares of a pool, and JOIN with at most an amount of each token. The approvals are for exactly the two maxima you type,
// to the hook and nothing else, and each is shown before it is sent. A JOIN needs a live price; the exit does not (it is one click away).
// One primary action: it is the next step that is needed (approve token0, approve token1, then join), worked out from the allowances read.

import { useState } from "react";
import type { Address, Hex } from "viem";
import { SampleTag } from "../../components/kit/sample-tag";
import { ShareBar } from "../../components/kit/share";
import { buildApprove, buildJoin, builderCode, type Built } from "../calls";
import { BuilderCodeNote, NotDeployed, PageFrame, Source } from "../components/frame";
import { PUBLIC_URL } from "../components/site";
import { mandate, type MandateRecord } from "../deployment";
import { allowanceOf, head, sharesOf, type Reading } from "../lens";
import { priceAge, type PoolView } from "../pool-view";
import { SAMPLE_SHARES } from "../sample";
import { formatUnitsExact, parseUnitsExact, partOfPool } from "../shares";
import { useAccount, useRunner } from "../use-account";
import { usePool } from "../use-pool";
import { sendOurCall, walletOrError } from "../wallet";

const DEADLINE_SECONDS = 1200n;

/** What goes out when someone shares their join: the pool's pair and what the page is, no amounts (those are theirs to tell). */
export function joinedText(view: PoolView): string {
  return `I just put money into the ${view.token0.value.symbol}/${view.token1.value.symbol} pool on Mandate: a Uniswap v4 pool whose range follows Chainlink's price, and I can take it out at any time.`;
}

export type JoinPlan = { max0: bigint; max1: bigint; shares: bigint } | { problem: string };

/** The typed join, checked: whole shares, two amounts in whole units with at most each token's decimals. */
export function planJoin(view: PoolView, shares: string, max0: string, max1: string): JoinPlan {
  if (!/^\d+$/.test(shares.trim()) || BigInt(shares.trim()) === 0n) return { problem: "Shares are a whole number above zero." };
  const a = parseUnitsExact(max0, view.token0.value.decimals);
  const b = parseUnitsExact(max1, view.token1.value.decimals);
  if (a === null || b === null) return { problem: "Each maximum is a plain amount with no more decimals than its token has." };
  const s = BigInt(shares.trim());
  if (view.supply.value === 0n && s <= 1000n) return { problem: "The first deposit must be more than the 1,000 shares it locks for ever." };
  if (view.supply.value + s > view.settings.value.capacity) return { problem: "That is more than the pool's capacity." };
  return { max0: a, max1: b, shares: s };
}

/** The next step: the first token whose allowance is under its maximum, else the join. */
export function nextStep(allow0: bigint | null, allow1: bigint | null, plan: { max0: bigint; max1: bigint }): "read" | "approve0" | "approve1" | "join" {
  if (allow0 === null || allow1 === null) return "read";
  if (allow0 < plan.max0) return "approve0";
  if (allow1 < plan.max1) return "approve1";
  return "join";
}

export function MoneyPage({ rec = mandate }: { rec?: MandateRecord }) {
  const { view, status, problem: readProblem } = usePool(rec, 0);
  const { account, connect, problem: connectProblem } = useAccount(rec);
  const { problem, run } = useRunner();
  const [mine, setMine] = useState<Reading<bigint> | null>(null);
  const [shares, setShares] = useState("");
  const [max0, setMax0] = useState("");
  const [max1, setMax1] = useState("");
  const [allow, setAllow] = useState<{ a0: Reading<bigint>; a1: Reading<bigint> } | null>(null);
  const [sent, setSent] = useState<{ hash: Hex; call: Built } | null>(null);
  const code = builderCode();
  const live = status !== "sample";

  const plan = view ? planJoin(view, shares, max0, max1) : { problem: "Nothing read yet." };
  const ok = "max0" in plan ? plan : null;
  const step = ok ? nextStep(allow?.a0.value ?? null, allow?.a1.value ?? null, ok) : "read";
  const age = view ? priceAge(view) : null;

  const readMine = run(async () => {
    if (!account || !view || !rec.hook) throw new Error("Connect a wallet first.");
    const h = await head();
    setMine(await sharesOf(rec.hook, account, view.poolId, h.value.number));
  });
  const readAllowances = run(async () => {
    if (!account || !view || !rec.hook) throw new Error("Connect a wallet first.");
    const h = await head();
    const [a0, a1] = await Promise.all([
      allowanceOf(view.key.currency0, account, rec.hook, h.value.number),
      allowanceOf(view.key.currency1, account, rec.hook, h.value.number),
    ]);
    setAllow({ a0, a1 });
  });
  const send = (call: Built, from: Address, exact?: bigint) => sendOurCall(walletOrError(), rec, from, call, { key: view?.key, exactApproval: exact });
  const primary = run(async () => {
    if (!account || !view || !ok) throw new Error("Connect a wallet and fill in the join first.");
    if (step === "approve0") setSent({ hash: await send(buildApprove(rec, view.key.currency0, ok.max0, code), account, ok.max0), call: buildApprove(rec, view.key.currency0, ok.max0, code) });
    else if (step === "approve1") setSent({ hash: await send(buildApprove(rec, view.key.currency1, ok.max1, code), account, ok.max1), call: buildApprove(rec, view.key.currency1, ok.max1, code) });
    else if (step === "join") {
      const h = await head();
      const call = buildJoin(rec, view.key, { shares: ok.shares, max0: ok.max0, max1: ok.max1, to: account, deadline: h.value.timestamp + DEADLINE_SECONDS }, code);
      setSent({ hash: await send(call, account), call });
    }
    setAllow(null); // read again before the next step
  });

  const label = { read: "Read my allowances first", approve0: "Approve token0", approve1: "Approve token1", join: "Join" }[step];
  const shown = view?.sample ? SAMPLE_SHARES : (mine?.value ?? null);

  return (
    <PageFrame title="Money" lead="Your shares of a pool, and joining it with at most an amount of each token. Leaving is on the exit page, one click away.">
      {status === "sample" && <NotDeployed chainName={rec.chainName} />}
      {status === "reading" && <p role="status">Reading the chain…</p>}
      {readProblem && (
        <p role="alert" className="hint" data-kind="error">
          Could not read: {readProblem}
        </p>
      )}

      <div className="panel stack">
        <h2>Your shares</h2>
        {view?.sample && <SampleTag />}
        <p>{account ? <>Connected: <code>{account}</code></> : "No wallet connected."}</p>
        <button type="button" onClick={connect} disabled={!live}>
          Connect wallet
        </button>
        <dl className="facts">
          <dt>Shares you hold</dt>
          <dd className="num">{shown === null ? "not read yet" : formatUnitsExact(shown, 0)}</dd>
          <dt>All shares of the pool</dt>
          <dd className="num">{view ? formatUnitsExact(view.supply.value, 0) : "not read yet"}</dd>
          <dt>Your part of the pool</dt>
          <dd className="num">{shown !== null && view ? partOfPool(shown, view.supply.value).text : "not read yet"}</dd>
        </dl>
        {mine ? <Source r={mine} /> : view && <Source r={view.supply} sample={view.sample} />}
        <button type="button" onClick={readMine} disabled={!live || !account}>
          Read my shares
        </button>
      </div>

      <div className="panel stack">
        <h2>Join</h2>
        {view?.sample && <SampleTag />}
        <p>
          A JOIN needs a live price.{" "}
          {age && (
            <span className="chip" data-state={age.live ? "ok" : "bad"}>
              {age.live ? "Price live" : "Price too old: a join would be refused"}
            </span>
          )}
        </p>
        <label className="field">
          Shares to get
          <input inputMode="numeric" value={shares} onChange={(e) => setShares(e.target.value)} disabled={!live} />
        </label>
        <label className="field">
          At most this much {view?.token0.value.symbol ?? "token0"}
          <input inputMode="decimal" value={max0} onChange={(e) => setMax0(e.target.value)} disabled={!live} />
        </label>
        <label className="field">
          At most this much {view?.token1.value.symbol ?? "token1"}
          <input inputMode="decimal" value={max1} onChange={(e) => setMax1(e.target.value)} disabled={!live} />
        </label>
        {"problem" in plan && live && <p className="hint">{plan.problem}</p>}
        {ok && view && (
          <ol>
            <li>
              Approve the hook for exactly {formatUnitsExact(ok.max0, view.token0.value.decimals)} {view.token0.value.symbol} (
              <code>approve({rec.hook}, {ok.max0.toString()})</code> on {view.key.currency0}).
            </li>
            <li>
              Approve the hook for exactly {formatUnitsExact(ok.max1, view.token1.value.decimals)} {view.token1.value.symbol} (
              <code>approve({rec.hook}, {ok.max1.toString()})</code> on {view.key.currency1}).
            </li>
            <li>
              <code>join(key, {ok.shares.toString()}, {ok.max0.toString()}, {ok.max1.toString()}, you, deadline)</code>: the hook takes what the shares cost, never more
              than these maxima, or reverts (Slippage). What it does not take stays approved: set the approval back to 0 in your wallet if you want it gone.
            </li>
          </ol>
        )}
        <button type="button" onClick={readAllowances} disabled={!live || !account || !ok}>
          Read my allowances
        </button>
        <BuilderCodeNote code={code} />
        <button type="button" data-primary="true" onClick={primary} disabled={!live || !account || !ok || step === "read"}>
          {label}
        </button>
        {allow && (
          <>
            <p className="num">
              Allowances now: {allow.a0.value.toString()} and {allow.a1.value.toString()}
            </p>
            <Source r={allow.a0} />
          </>
        )}
        {sent && (
          <p role="status">
            Your wallet returned transaction <code>{sent.hash}</code> ({sent.call.name}). That is a submission, not yet a result: check its receipt for status 1, then read your
            allowances again.
          </p>
        )}
        {sent?.call.name === "join" && view && !view.sample && (
          <div className="stack">
            <h2>Tell someone</h2>
            <ShareBar text={joinedText(view)} link={PUBLIC_URL} subject="Mandate" label="Share that you joined" />
          </div>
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
