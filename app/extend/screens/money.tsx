"use client";

// THE MONEY PAGE: pick a pool, type ONE amount of one coin, and read in plain words what you pay, the most that can be taken, and the shares
// you get. The other coin's amount and the shares are worked out from the pool's own readings the way the hook prices a join (shares.ts
// quoteJoin, checked against a live join's receipt in extend/tests/quote.test.ts). ETH goes with the JOIN itself and the hook sends back, in
// the same transaction, what the shares did not cost; a token needs one approval first, for exactly the maximum shown, to the hook and
// nothing else. One primary action: the next step that is needed, worked out from the wallet's balances and approvals as read.

import { useEffect, useState } from "react";
import type { Address, Hex } from "viem";
import { ChoiceGroup } from "../../components/kit/choice";
import { SampleTag } from "../../components/kit/sample-tag";
import { ShareBar } from "../../components/kit/share";
import { buildApprove, buildJoin, builderCode, paysInEth, type Built } from "../calls";
import { coinWords } from "../coins";
import { BuilderCodeNote, EXIT_HREF, NotDeployed, PageFrame, Source } from "../components/frame";
import { PUBLIC_URL } from "../components/site";
import { mandate, type MandateRecord } from "../deployment";
import { allowanceOf, balanceOf, head, receiptOf, sharesOf, type Reading } from "../lens";
import { joinInputs, priceAge, type PoolView } from "../pool-view";
import { SAMPLE_SHARES } from "../sample";
import { formatAbout, formatUnitsExact, parseUnitsExact, partOfPool, quoteJoin, type JoinQuote } from "../shares";
import { useAccount, useRunner } from "../use-account";
import { usePool } from "../use-pool";
import { sendOurCall, walletOrError } from "../wallet";

const DEADLINE_SECONDS = 1200n;

/** What goes out when someone shares their join: the pool's pair and what the page is, no amounts (those are theirs to tell). */
export function joinedText(view: PoolView): string {
  return `I just put money into the ${view.token0.value.symbol}/${view.token1.value.symbol} pool on Mandate: a Uniswap v4 pool whose range follows Chainlink's price, and I can take it out at any time.`;
}

export type JoinPlan = JoinQuote | { problem: string };

/** One typed amount of one coin, checked and turned into a join: the shares it pays for and the two maxima (shares.ts quoteJoin). */
export function planJoin(view: PoolView, side: 0 | 1, amount: string): JoinPlan {
  const coin = side === 0 ? view.token0.value : view.token1.value;
  if (!amount.trim()) return { problem: `Type how much ${coin.symbol} to put in.` };
  const typed = parseUnitsExact(amount, coin.decimals);
  if (typed === null) return { problem: `Type a plain amount of ${coin.symbol}, like 0.01, with at most ${coin.decimals} decimals.` };
  const q = quoteJoin(joinInputs(view), side, typed);
  if ("problem" in q) return q;
  if (view.supply.value + q.shares > view.settings.value.capacity) return { problem: "That is more than the pool can take: type a smaller amount." };
  return q;
}

/** What the wallet holds and has approved, read at one block. An allowance is null for ETH: it is sent with the join, never approved. */
export type WalletState = { bal0: Reading<bigint>; bal1: Reading<bigint>; allow0: Reading<bigint> | null; allow1: Reading<bigint> | null };
export type Step = "read" | "short0" | "short1" | "approve0" | "approve1" | "join";

/** The next step: read the wallet; then a coin it holds too little of; then an approval that is short; then the join. */
export function nextStep(w: { bal0: bigint; bal1: bigint; allow0: bigint | null; allow1: bigint | null } | null, plan: { max0: bigint; max1: bigint }): Step {
  if (!w) return "read";
  if (w.bal0 < plan.max0) return "short0";
  if (w.bal1 < plan.max1) return "short1";
  if (w.allow0 !== null && w.allow0 < plan.max0) return "approve0";
  if (w.allow1 !== null && w.allow1 < plan.max1) return "approve1";
  return "join";
}

const plain = (w: WalletState | null) => (w ? { bal0: w.bal0.value, bal1: w.bal1.value, allow0: w.allow0?.value ?? null, allow1: w.allow1?.value ?? null } : null);

function CoinNote({ currency, symbol }: { currency: Address; symbol: string }) {
  const c = coinWords(currency, symbol);
  return (
    <li>
      <strong>{c.name}</strong>: {c.what}{" "}
      {c.get.map((l, i) => (
        <span key={l.href}>
          {i > 0 && " or "}
          <a href={l.href} target="_blank" rel="noopener noreferrer">
            {l.label}
          </a>
        </span>
      ))}
    </li>
  );
}

export function MoneyPage({ rec = mandate }: { rec?: MandateRecord }) {
  const [index, setIndex] = useState(0);
  const { view, status, problem: readProblem } = usePool(rec, index);
  const { account, connect, problem: connectProblem } = useAccount(rec);
  const { problem, run } = useRunner();
  const [mine, setMine] = useState<Reading<bigint> | null>(null);
  const [side, setSide] = useState<0 | 1>(0);
  const [amount, setAmount] = useState("");
  const [wallet, setWallet] = useState<WalletState | null>(null);
  const [sent, setSent] = useState<{ hash: Hex; call: Built; result: "waiting" | "success" | "reverted" | "unknown"; block?: bigint } | null>(null);
  const code = builderCode();
  const live = status !== "sample";
  const entry = rec.pools[index] ?? null;

  // A new pool: what was read of the wallet for the old one (its coins, its approvals) no longer applies.
  useEffect(() => {
    setWallet(null);
    setSent(null);
    setMine(null);
  }, [index]);

  const eth0 = view ? paysInEth(view.key) : false;
  const t0 = view?.token0.value;
  const t1 = view?.token1.value;
  const plan: JoinPlan = view ? planJoin(view, side, amount) : { problem: "Nothing read yet." };
  const ok = "shares" in plan ? plan : null;
  const step: Step = ok ? nextStep(plain(wallet), ok) : "read";
  const age = view ? priceAge(view) : null;
  const fmt0 = (v: bigint) => `${formatUnitsExact(v, t0?.decimals ?? 18)} ${t0?.symbol ?? ""}`;
  const fmt1 = (v: bigint) => `${formatUnitsExact(v, t1?.decimals ?? 18)} ${t1?.symbol ?? ""}`;
  const about0 = (v: bigint) => `${formatAbout(v, t0?.decimals ?? 18)} ${t0?.symbol ?? ""}`;
  const about1 = (v: bigint) => `${formatAbout(v, t1?.decimals ?? 18)} ${t1?.symbol ?? ""}`;

  const readMine = run(async () => {
    if (!account || !view || !rec.hook) throw new Error("Connect a wallet first.");
    const h = await head();
    setMine(await sharesOf(rec.hook, account, view.poolId, h.value.number));
  });

  const readWallet = async () => {
    if (!account || !view || !rec.hook) throw new Error("Connect a wallet first.");
    const block = (await head()).value.number;
    const [bal0, bal1, allow0, allow1] = await Promise.all([
      balanceOf(view.key.currency0, account, block),
      balanceOf(view.key.currency1, account, block),
      eth0 ? Promise.resolve(null) : allowanceOf(view.key.currency0, account, rec.hook, block),
      allowanceOf(view.key.currency1, account, rec.hook, block),
    ]);
    setWallet({ bal0, bal1, allow0, allow1 });
  };

  /** Waits for the network to include what was sent (up to two minutes), says how it ended, then reads the wallet again. */
  const follow = async (hash: Hex, call: Built) => {
    setSent({ hash, call, result: "waiting" });
    for (let i = 0; i < 60; i++) {
      await new Promise((r) => setTimeout(r, 2000));
      const r = await receiptOf(hash);
      if (r) {
        setSent({ hash, call, result: r.status, block: r.block });
        await readWallet();
        if (call.name === "join") {
          const h = await head();
          if (rec.hook && account && view) setMine(await sharesOf(rec.hook, account, view.poolId, h.value.number));
        }
        return;
      }
    }
    setSent({ hash, call, result: "unknown" });
  };

  const send = (call: Built, from: Address, exact?: bigint) => sendOurCall(walletOrError(), rec, from, call, { key: view?.key, exactApproval: exact });
  const primary = run(async () => {
    if (!account || !view || !ok) throw new Error("Connect a wallet and type an amount first.");
    if (step === "read") return readWallet();
    let call: Built;
    let exact: bigint | undefined;
    if (step === "approve0") [call, exact] = [buildApprove(rec, view.key.currency0, ok.max0, code), ok.max0];
    else if (step === "approve1") [call, exact] = [buildApprove(rec, view.key.currency1, ok.max1, code), ok.max1];
    else if (step === "join") {
      const h = await head();
      call = buildJoin(rec, view.key, { shares: ok.shares, max0: ok.max0, max1: ok.max1, to: account, deadline: h.value.timestamp + DEADLINE_SECONDS }, code);
    } else return;
    const hash = await send(call, account, exact);
    await follow(hash, call);
  });

  const label: Record<Step, string> = {
    read: "Check my wallet",
    short0: `Not enough ${t0?.symbol ?? "token0"}`,
    short1: `Not enough ${t1?.symbol ?? "token1"}`,
    approve0: ok ? `Approve ${fmt0(ok.max0)}` : "Approve",
    approve1: ok ? `Approve ${fmt1(ok.max1)}` : "Approve",
    join: "Join",
  };
  const shown = view?.sample ? SAMPLE_SHARES : (mine?.value ?? null);
  const after = ok && view ? partOfPool(ok.shares, view.supply.value + ok.shares).text : null;

  return (
    <PageFrame title="Money" lead="Put money into a pool by typing one amount, and see your shares. Leaving is on the exit page, one click away, and needs no price.">
      {status === "sample" && <NotDeployed chainName={rec.chainName} />}
      {status === "reading" && <p role="status">Reading the chain…</p>}
      {readProblem && (
        <p role="alert" className="hint" data-kind="error">
          Could not read: {readProblem}
        </p>
      )}

      {rec.pools.length > 1 ? (
        <div className="panel stack">
          <ChoiceGroup
            legend="Which pool"
            name="pool"
            options={rec.pools.map((p, i) => ({ id: String(i), name: p.label, detail: p.note ?? undefined }))}
            value={String(index)}
            onChange={(id) => setIndex(Number(id))}
          />
        </div>
      ) : (
        entry && (
          <div className="panel stack">
            <p>
              Pool: <strong>{entry.label}</strong>
            </p>
            {entry.note && <p className="muted">{entry.note}</p>}
          </div>
        )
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

        {view && t0 && t1 && (
          <>
            <ChoiceGroup
              legend="I want to put in"
              name="side"
              options={[
                { id: "0", name: t0.symbol, detail: coinWords(view.key.currency0, t0.symbol).what },
                { id: "1", name: t1.symbol, detail: coinWords(view.key.currency1, t1.symbol).what },
              ]}
              value={String(side)}
              onChange={(id) => setSide(id === "1" ? 1 : 0)}
            />
            <label className="field">
              How much {side === 0 ? t0.symbol : t1.symbol}
              <input inputMode="decimal" placeholder={side === 0 ? "0.001" : "2"} value={amount} onChange={(e) => setAmount(e.target.value)} disabled={!live} />
            </label>
            <p className="muted">The pool takes both coins in the proportion it holds them; the other amount is worked out for you.</p>
          </>
        )}

        {"problem" in plan && live && <p className="hint">{plan.problem}</p>}

        {ok && view && t0 && t1 && (
          <div className="stack" aria-live="polite">
            <p>
              You pay about <strong>{about0(ok.cost0)}</strong> and <strong>{about1(ok.cost1)}</strong>.
            </p>
            <p>
              The most that can be taken is {fmt0(ok.max0)} and {fmt1(ok.max1)}. The pool takes only what your shares cost when the join lands; if that is more
              than these, nothing is taken and the join is refused.
            </p>
            <p>
              You get <strong>{formatUnitsExact(ok.shares, 0)} shares</strong>, {after} of the pool. You can leave at any time on the{" "}
              <a href={EXIT_HREF}>exit page</a>.
            </p>
            {eth0 && <p>Your wallet sends {fmt0(ok.max0)} with the join, and the ETH your shares do not cost comes back to you in the same transaction.</p>}
            {(!eth0 || ok.max1 > 0n) && (
              <p>
                {eth0 ? `${t1.symbol} needs one approval first` : "Each coin needs one approval first"}: it lets the hook take at most the amount above, exactly that and
                nothing more.
              </p>
            )}
          </div>
        )}

        {view && t0 && t1 && (
          <details>
            <summary>What these coins are, and where to get some</summary>
            <ul>
              <CoinNote currency={view.key.currency0} symbol={t0.symbol} />
              <CoinNote currency={view.key.currency1} symbol={t1.symbol} />
            </ul>
          </details>
        )}

        {wallet && t0 && t1 && (
          <>
            <p className="num">
              Your wallet holds {formatUnitsExact(wallet.bal0.value, t0.decimals)} {t0.symbol} and {formatUnitsExact(wallet.bal1.value, t1.decimals)} {t1.symbol}.
            </p>
            <Source r={wallet.bal0} />
          </>
        )}
        {(step === "short0" || step === "short1") && (
          <p className="hint" data-kind="error">
            Your wallet holds too little {step === "short0" ? t0?.symbol : t1?.symbol} for this amount. Type a smaller amount, or get some for free (see “What these coins
            are”).
          </p>
        )}

        <BuilderCodeNote code={code} />
        <button type="button" data-primary="true" onClick={primary} disabled={!live || !account || !ok || step === "short0" || step === "short1" || sent?.result === "waiting"}>
          {label[step]}
        </button>

        {ok && view && (
          <details>
            <summary>Exactly what is sent</summary>
            <ol>
              {!eth0 && (
                <li>
                  <code>approve({rec.hook}, {ok.max0.toString()})</code> on {view.key.currency0}
                </li>
              )}
              {ok.max1 > 0n && (
                <li>
                  <code>approve({rec.hook}, {ok.max1.toString()})</code> on {view.key.currency1}
                </li>
              )}
              <li>
                <code>
                  join(key, {ok.shares.toString()}, {ok.max0.toString()}, {ok.max1.toString()}, you, deadline)
                </code>
                {eth0 ? ` with ${ok.max0.toString()} wei of ETH` : ""} to the hook {rec.hook}. What an approval is not used for stays approved: set it back to 0 in your
                wallet if you want it gone.
              </li>
            </ol>
          </details>
        )}

        {sent && (
          <p role="status">
            {sent.call.name === "join" ? "Join" : "Approval"} <code>{sent.hash}</code>:{" "}
            {sent.result === "waiting" && "sent, waiting for the network…"}
            {sent.result === "success" && `done in block ${sent.block?.toString()}.`}
            {sent.result === "reverted" && `refused by the chain in block ${sent.block?.toString()}: nothing was taken but the network fee.`}
            {sent.result === "unknown" && "not seen yet after two minutes: check it in your wallet before sending again."}
          </p>
        )}
        {sent?.call.name === "join" && sent.result === "success" && view && !view.sample && (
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
