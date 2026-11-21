"use client";

// THE MONEY PAGE: pick a pool, type ONE amount of one coin, and read in plain words what you pay, the most that can be taken, and the shares
// you get. The other coin's amount and the shares are worked out from the pool's own readings the way the hook prices a join (shares.ts
// quoteJoin, checked against a live join's receipt in extend/tests/quote.test.ts). ETH goes with the JOIN itself and the hook sends back, in
// the same transaction, what the shares did not cost; a token needs one approval first, for exactly the maximum shown, to the hook and
// nothing else. One primary action: the next step that is needed, worked out from the wallet's balances and approvals as read, and while a
// request is open it says what it waits for and cannot be pressed again. After a join the page reads everything again at one block and says
// what changed (extend/tests/after-wallet-test.test.ts holds what the live wallet test of 2026-11-21 found).

import { useEffect, useState } from "react";
import type { Address, Hex } from "viem";
import { ChoiceGroup } from "../../components/kit/choice";
import { SampleTag } from "../../components/kit/sample-tag";
import { ShareBar } from "../../components/kit/share";
import { buildApprove, buildJoin, builderCode, paysInEth, type Built } from "../calls";
import { coinWords } from "../coins";
import { BuilderCodeNote, EXIT_HREF, NotDeployed, PageFrame, Source, WalletLine } from "../components/frame";
import { PUBLIC_URL } from "../components/site";
import { mandate, type MandateRecord } from "../deployment";
import { allowanceOf, balanceOf, head, holdingOf, receiptOf, type Reading } from "../lens";
import { joinBlocker, joinBlockerNow, joinInputs, priceAge, type PoolView } from "../pool-view";
import { SAMPLE_SHARES } from "../sample";
import { formatAbout, formatUnitsExact, parseUnitsExact, partOfPool, quoteJoin, type JoinQuote } from "../shares";
import { busyLabel, useAccount, useRunner, type Phase } from "../use-account";
import { usePool } from "../use-pool";
import { Switch } from "../../components/kit/switch";
import { batchOutcome, batchRefused, batchSupport, injected, sendOurBatch, sendOurCall, walletOrError } from "../wallet";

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

/** Easy sign: the approvals still needed and then the join, to send together as one batch; null when there is nothing to put together
 *  (no approval needed, the wallet holds too little, or it was not read yet). extend/tests/easy-sign.test.ts. */
export type BatchStep = "approve0" | "approve1" | "join";
export function batchSteps(w: { bal0: bigint; bal1: bigint; allow0: bigint | null; allow1: bigint | null } | null, plan: { max0: bigint; max1: bigint }): BatchStep[] | null {
  if (!w || w.bal0 < plan.max0 || w.bal1 < plan.max1) return null;
  const steps: BatchStep[] = [];
  if (w.allow0 !== null && w.allow0 < plan.max0) steps.push("approve0");
  if (w.allow1 !== null && w.allow1 < plan.max1) steps.push("approve1");
  return steps.length ? [...steps, "join"] : null;
}

/** A holder's shares and the pool's total, read at one block (lens holdingOf). */
export type Holding = { shares: Reading<bigint>; supply: Reading<bigint> };

/** Your part of the pool, from two readings of ONE block. The pool view's total is read when the page opens: after a join it is the total
 *  before your shares, and the live test showed 41.8746% for a true 29.5152%. */
export function partHeld(h: Holding): string {
  if (h.shares.block !== h.supply.block) throw new Error("Your shares and the pool's total were read at different blocks.");
  return partOfPool(h.shares.value, h.supply.value).text;
}

/** What an approval left after a join: the approval was for the most that could be taken, the join took what the shares cost. */
export function leftoverText(left: bigint, decimals: number, symbol: string): string | null {
  if (left <= 0n) return null;
  return `${formatUnitsExact(left, decimals)} ${symbol} of your approval was not needed and stays approved to the hook until a join uses it. To remove it, set it back to 0 in your wallet.`;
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
  const { view, status, problem: readProblem, refresh } = usePool(rec, index);
  const { account, connect, problem: connectProblem } = useAccount(rec);
  const { problem, busy, run } = useRunner();
  const [held, setHeld] = useState<Holding | null>(null);
  const [phase, setPhase] = useState<Phase>(null);
  const [side, setSide] = useState<0 | 1>(0);
  const [amount, setAmount] = useState("");
  const [wallet, setWallet] = useState<WalletState | null>(null);
  const [sent, setSent] = useState<{ hash: Hex; call: Built; together?: boolean; result: "waiting" | "success" | "reverted" | "unknown"; block?: bigint } | null>(null);
  // Easy sign: what the wallet says it can do on this chain (asked without a prompt), and the person's choice, on by default.
  const [canBatch, setCanBatch] = useState<"ready" | "supported" | null>(null);
  const [together, setTogether] = useState(true);
  const code = builderCode();
  const live = status !== "sample";
  const entry = rec.pools[index] ?? null;

  // A new pool: what was read of the wallet for the old one (its coins, its approvals) no longer applies.
  useEffect(() => {
    setWallet(null);
    setSent(null);
    setHeld(null);
  }, [index]);

  const eth0 = view ? paysInEth(view.key) : false;
  const t0 = view?.token0.value;
  const t1 = view?.token1.value;
  const plan: JoinPlan = view ? planJoin(view, side, amount) : { problem: "Nothing read yet." };
  const ok = "shares" in plan ? plan : null;
  const step: Step | "type" = ok ? nextStep(plain(wallet), ok) : "type";
  const batchable = canBatch && ok ? batchSteps(plain(wallet), ok) : null;
  const batch = together ? batchable : null;
  const age = view ? priceAge(view) : null;
  // The two rules the hook checks before it takes money (a live price, the pool near it), said before anyone presses (2026-11-21: a join
  // the hook would have refused reached the wallet, which could not work out its fee).
  const blocked = view && !view.sample ? joinBlocker(view) : null;
  const fmt0 = (v: bigint) => `${formatUnitsExact(v, t0?.decimals ?? 18)} ${t0?.symbol ?? ""}`;
  const fmt1 = (v: bigint) => `${formatUnitsExact(v, t1?.decimals ?? 18)} ${t1?.symbol ?? ""}`;
  const about0 = (v: bigint) => `${formatAbout(v, t0?.decimals ?? 18)} ${t0?.symbol ?? ""}`;
  const about1 = (v: bigint) => `${formatAbout(v, t1?.decimals ?? 18)} ${t1?.symbol ?? ""}`;

  /** The wallet's coins and approvals and the holder's shares with the pool's total, all at one block (never older than `atLeast`). */
  const readAll = async (atLeast = 0n) => {
    if (!account || !view || !rec.hook) throw new Error("Connect a wallet first.");
    const head_ = (await head()).value.number;
    const block = head_ > atLeast ? head_ : atLeast;
    const [bal0, bal1, allow0, allow1, h] = await Promise.all([
      balanceOf(view.key.currency0, account, block),
      balanceOf(view.key.currency1, account, block),
      eth0 ? Promise.resolve(null) : allowanceOf(view.key.currency0, account, rec.hook, block),
      allowanceOf(view.key.currency1, account, rec.hook, block),
      holdingOf(rec.hook, account, view.poolId, block),
    ]);
    setWallet({ bal0, bal1, allow0, allow1 });
    setHeld(h);
  };
  const reading = run(async () => {
    setPhase("reading");
    try {
      await readAll();
    } finally {
      setPhase(null);
    }
  });

  // A connected wallet (found on load, or just connected) is read at once: no button stands between a person and their own numbers.
  const livePool = view && !view.sample ? view.poolId : null;
  useEffect(() => {
    if (account && livePool) reading();
    // Only the account and the pool start a read: `reading` is a new function every render, and the runner starts nothing while one is open.
  }, [account, livePool]);

  // Easy sign: ask the wallet (no prompt) whether it sends several calls on this chain as one all-or-nothing batch.
  useEffect(() => {
    setCanBatch(null);
    const w = injected();
    if (!account || !w) return;
    let gone = false;
    void batchSupport(w, account, rec.chainId).then((s) => !gone && setCanBatch(s));
    return () => {
      gone = true;
    };
  }, [account, rec.chainId]);

  /** Waits for the network to include what was sent (up to two minutes), says how it ended, then reads everything again at or after
   *  that block. A join that landed also clears the amount and reads the pool again, so no number on the page is from before it. */
  const follow = async (hash: Hex, call: Built, together = false) => {
    setPhase("network");
    setSent({ hash, call, together, result: "waiting" });
    for (let i = 0; i < 60; i++) {
      await new Promise((r) => setTimeout(r, 2000));
      const r = await receiptOf(hash);
      if (r) {
        setSent({ hash, call, together, result: r.status, block: r.block });
        if (call.name === "join" && r.status === "success") {
          setAmount("");
          refresh();
        }
        await readAll(r.block);
        return;
      }
    }
    setSent({ hash, call, together, result: "unknown" });
  };

  /** Waits for the wallet to report the batch's transaction (up to two minutes), then follows that hash on the chain like any other: the
   *  receipt, not the wallet's word, says how it ended. */
  const followBatch = async (id: string, call: Built) => {
    setPhase("network");
    for (let i = 0; i < 60; i++) {
      await new Promise((r) => setTimeout(r, 2000));
      const o = await batchOutcome(walletOrError(), id);
      if (!o) continue;
      if (o.hash) return follow(o.hash, call, true);
      if (!o.ok) throw new Error("Your wallet says the approval and the join did not go through. Nothing was kept: check your wallet's activity.");
      return readAll();
    }
    throw new Error("Your wallet has not reported the approval and the join after two minutes. Check your wallet's activity before sending again.");
  };

  /** The two rules read again at the chain's head, just before the wallet is asked for a join: a reading made when the page opened can be
   *  minutes old (extend/tests/after-wallet-test.test.ts, part 8). When they refuse, the page shows the fresh reading and sends nothing. */
  const mayJoin = async () => {
    setPhase("reading");
    try {
      const now = await joinBlockerNow(rec, index);
      if (now.blocked) {
        refresh();
        throw new Error(`${now.blocked} Nothing was sent.`);
      }
    } finally {
      setPhase(null);
    }
  };

  const send =(call: Built, from: Address, exact?: bigint) => sendOurCall(walletOrError(), rec, from, call, { key: view?.key, exactApproval: exact });
  const primary = run(async () => {
    if (!account || !view || !ok) throw new Error("Connect a wallet and type an amount first.");
    if (step === "read") {
      setPhase("reading");
      try {
        return await readAll();
      } finally {
        setPhase(null);
      }
    }
    if (batch) {
      // Easy sign: the approvals still needed and the join, in one confirmation, all or nothing.
      await mayJoin();
      const h = await head();
      const join = buildJoin(rec, view.key, { shares: ok.shares, max0: ok.max0, max1: ok.max1, to: account, deadline: h.value.timestamp + DEADLINE_SECONDS }, code);
      const items = batch.map((s) =>
        s === "approve0"
          ? { call: buildApprove(rec, view.key.currency0, ok.max0, code), ctx: { key: view.key, exactApproval: ok.max0 } }
          : s === "approve1"
            ? { call: buildApprove(rec, view.key.currency1, ok.max1, code), ctx: { key: view.key, exactApproval: ok.max1 } }
            : { call: join, ctx: { key: view.key } },
      );
      setPhase("wallet");
      try {
        let id: string;
        try {
          id = await sendOurBatch(walletOrError(), rec, account, items);
        } catch (e) {
          if (!batchRefused(e)) throw e;
          setCanBatch(null);
          throw new Error("Your wallet cannot send these together here. Nothing was sent: press the button again to do them one at a time.");
        }
        await followBatch(id, join);
      } finally {
        setPhase(null);
      }
      return;
    }
    let call: Built;
    let exact: bigint | undefined;
    if (step === "approve0") [call, exact] = [buildApprove(rec, view.key.currency0, ok.max0, code), ok.max0];
    else if (step === "approve1") [call, exact] = [buildApprove(rec, view.key.currency1, ok.max1, code), ok.max1];
    else if (step === "join") {
      await mayJoin();
      const h = await head();
      call = buildJoin(rec, view.key, { shares: ok.shares, max0: ok.max0, max1: ok.max1, to: account, deadline: h.value.timestamp + DEADLINE_SECONDS }, code);
    } else return;
    setPhase("wallet");
    try {
      const hash = await send(call, account, exact);
      await follow(hash, call);
    } finally {
      setPhase(null);
    }
  });

  const label: Record<Step | "type", string> = {
    type: "Join",
    read: "Check my wallet",
    short0: `Not enough ${t0?.symbol ?? "token0"}`,
    short1: `Not enough ${t1?.symbol ?? "token1"}`,
    approve0: ok ? `Approve ${fmt0(ok.max0)}` : "Approve",
    approve1: ok ? `Approve ${fmt1(ok.max1)}` : "Approve",
    join: "Join",
  };
  const sample = view?.sample ?? false;
  const shown = sample ? SAMPLE_SHARES : (held?.shares.value ?? null);
  const total = sample ? (view?.supply.value ?? null) : (held?.supply.value ?? view?.supply.value ?? null);
  const part = sample && view ? partOfPool(SAMPLE_SHARES, view.supply.value).text : held ? partHeld(held) : null;
  const after = ok && view ? partOfPool(ok.shares, view.supply.value + ok.shares).text : null;
  const joined = sent?.call.name === "join" && sent.result === "success";
  const needsWallet = live && !account;
  const leftovers = joined && wallet && t0 && t1
    ? [wallet.allow0 && leftoverText(wallet.allow0.value, t0.decimals, t0.symbol), wallet.allow1 && leftoverText(wallet.allow1.value, t1.decimals, t1.symbol)].filter((x): x is string => !!x)
    : [];

  return (
    <PageFrame title="Put money in" lead="Put money into a pool by typing one amount, and see your shares. Leaving is on the exit page, one click away, and needs no price.">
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
        <WalletLine account={account} chainName={rec.chainName} live={live} connect={connect} />
        <dl className="facts">
          <dt>Shares you hold</dt>
          <dd className="num">{shown === null ? "not read yet" : formatUnitsExact(shown, 0)}</dd>
          <dt>All shares of the pool</dt>
          <dd className="num">{total === null ? "not read yet" : formatUnitsExact(total, 0)}</dd>
          <dt>Your part of the pool</dt>
          <dd className="num">{part ?? "not read yet"}</dd>
        </dl>
        {held ? <Source r={held.shares} /> : view && <Source r={view.supply} sample={view.sample} />}
        {account && (
          <button type="button" onClick={reading} disabled={!live || busy}>
            Read again
          </button>
        )}
      </div>

      <div className="panel stack">
        <h2>Join</h2>
        {view?.sample && <SampleTag />}
        <p>
          Putting money in needs a live price from Chainlink.{" "}
          {age && (
            <span className="chip" data-state={age.live && !blocked ? "ok" : "bad"}>
              {!age.live ? "Price too old: a join would be refused" : blocked ? "Joining paused: the pool is away from Chainlink's price" : "Price live"}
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

        {/* With no wallet the next step is connecting it, so the one button does that (on a phone the other Connect is a screen above). */}
        <button
          type="button"
          data-primary="true"
          onClick={needsWallet ? connect : primary}
          disabled={needsWallet ? busy : !live || !ok || blocked !== null || step === "short0" || step === "short1" || busy}
          aria-busy={busy}
        >
          {busyLabel(phase) ?? (needsWallet ? "Connect wallet" : batch ? "Approve and join: one confirmation" : label[step])}
        </button>
        {blocked && !needsWallet && <p className="hint">{blocked}</p>}
        {batchable && (
          <>
            <Switch checked={together} onChange={setTogether} disabled={busy}>
              Confirm once: send the approval and the join together. If the join fails, the approval is not kept either.
            </Switch>
            {together && canBatch === "supported" && (
              <p className="muted">
                Your wallet may first ask to use its smart account for this (the wallet&apos;s own feature). Saying no there sends nothing; turn this off to
                confirm them one at a time.
              </p>
            )}
          </>
        )}

        {ok && view && (
          <details>
            <summary>Exactly what is sent</summary>
            {batch && (
              <p>
                Sent together as one all-or-nothing request (EIP-5792): your wallet shows them once, and either every call
                below goes through or none does.
              </p>
            )}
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
            <BuilderCodeNote code={code} />
          </details>
        )}

        {sent && (
          <p role="status">
            {sent.together ? "Approval and join" : sent.call.name === "join" ? "Join" : "Approval"} <code>{sent.hash}</code>:{" "}
            {sent.result === "waiting" && "sent, waiting for the network…"}
            {sent.result === "success" && `done in block ${sent.block?.toString()}.`}
            {sent.result === "reverted" && `refused by the chain in block ${sent.block?.toString()}: nothing was taken but the network fee.`}
            {sent.result === "unknown" && "not seen yet after two minutes: check it in your wallet before sending again."}
          </p>
        )}
        {joined && held && view && !view.sample && (
          <div className="stack" role="status">
            <h2>Done: you are in the pool</h2>
            <p>
              You hold <strong>{formatUnitsExact(held.shares.value, 0)} shares</strong>, {partHeld(held)} of the pool, read at block {held.shares.block.toString()}.
            </p>
            {leftovers.map((t) => (
              <p key={t} className="muted">
                {t}
              </p>
            ))}
            <p>
              To take money out, at any time: the <a href={EXIT_HREF}>exit page</a>.
            </p>
          </div>
        )}
        {joined && view && !view.sample && (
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
