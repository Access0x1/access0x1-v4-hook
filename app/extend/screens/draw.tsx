"use client";

// THE DAILY DRAW PAGE (plan 13 part M3b): the tip jar's daily draw. A verified human enters once a UTC day, free; anyone tips a prize
// coin into the next prize; when a day is over anyone closes it (every tip not yet won becomes its prize and Chainlink VRF is asked for
// one word, which picks the winner among that day's entrants); a day whose answer has not come within three days anyone may expire, and
// its prize goes back to the next draw; the winner claims each prize coin to their own wallet. Nothing of the jar is shown or pressable
// until every contract the record names was checked on the chain at one block (use-partr.ts), and extend/calls.ts refuses the jar's
// calls without that check. Every number here is read at one block (lens.drawOf).

import { useEffect, useState } from "react";
import { type Address, type Hex } from "viem";
import { Banner } from "../../components/kit/banner";
import { buildApprove, buildClaimPrize, buildClose, buildEnter, buildExpire, buildTip, builderCode, type Built, type Context } from "../calls";
import { NETWORK, mandate, readable, type MandateRecord } from "../deployment";
import { allowanceOf, balanceOf, drawOf, head, isNative, receiptOf, tokenOf, type DrawDay, type DrawPrize, type DrawView, type Reading } from "../lens";
import { formatUnitsExact, parseUnitsExact } from "../shares";
import { busyLabel, useAccount, useRunner, type Phase } from "../use-account";
import { partRSentence, usePartR, type PartRState } from "../use-partr";
import { sendOurCall, walletOrError } from "../wallet";
import { NotDeployed, PageFrame, Source, WalletLine } from "../components/frame";

/** TipJar.ANSWER_WAIT: three days, in seconds. */
export const ANSWER_WAIT_SECONDS = 259_200n;
const DAY_MS = 86_400_000;

type Coin = { symbol: string; decimals: number };
type Reads = {
  draw: Reading<DrawView>;
  /** the head block's time, for whether an asked day may be expired */
  now: bigint;
  coins: Coin[];
  /** per prize coin, in the order of draw.coins; null with no wallet, and an allowance null for the network's own coin */
  balances: (bigint | null)[];
  allowances: (bigint | null)[];
};

const same = (a: string | null | undefined, b: string | null | undefined): boolean => !!a && !!b && a.toLowerCase() === b.toLowerCase();

/** The page's own sentence about the jar: the record check's, or that this network names no jar, or that its jar runs no draw. */
export function jarSentence(s: PartRState, rec: MandateRecord): { live: boolean; tone: "info" | "warn"; words: string } {
  // nothing of its own is named here: said at once, with nothing to wait for (the record check reads only what is named)
  if (rec.tipJar === null) return { live: false, tone: "info", words: `Not on ${rec.chainName} yet: this network's record names no tip jar, so there is nothing to press here.` };
  const c = partRSentence(s, rec.chainName);
  if (!c.live) return c;
  if (!rec.tipJar.draw) {
    return {
      live: false,
      tone: "info",
      words: `The daily draw does not run on ${rec.chainName}: the record's jar has no draw. A donation to a pool's providers still goes through the pool page.`,
    };
  }
  return c;
}

/** A day number (UTC days since 1970) as its date. */
export const dayDate = (day: bigint): string => new Date(Number(day) * DAY_MS).toISOString().slice(0, 10);

/** Where a day stands, in words. */
export function stateWords(d: DrawDay, today: bigint, account: string | null): string {
  if (d.state === "Open") {
    if (d.day >= today) return "taking entries";
    return d.entries > 0 ? "over, waiting to be closed" : "nobody entered";
  }
  if (d.state === "Asked") return "closed, waiting for Chainlink VRF's answer";
  if (d.state === "Won") return same(d.winner, account) ? "won by you" : `won by ${d.winner}`;
  return "ended with no winner";
}

/** CLOSE can be pressed only when there is a day with entries that is over, and the Safe has set the VRF subscription (TipJar.close). */
export const canClose = (v: Pick<DrawView, "next" | "today" | "subId">): boolean => v.next.any && v.next.day < v.today && v.subId !== 0n;

/** EXPIRE can be pressed only for an asked day whose answer has not come within three days of asking (TipJar.expire). */
export const canExpire = (d: DrawDay, now: bigint): boolean => d.state === "Asked" && now >= d.askedAt + ANSWER_WAIT_SECONDS;

/** What the connected wallet may claim of a day: only the winner, only a prize coin with something in it, only once (TipJar.claim). */
export function claimable(d: DrawDay, account: string | null): DrawPrize[] {
  if (d.state !== "Won" || !same(d.winner, account)) return [];
  return d.prizes.filter((p) => p.amount > 0n && !p.claimed);
}

/** Why Enter cannot be pressed, the first missing thing only; null when it can (or a request is open). */
export function enterBlocker(s: { busy: boolean; account: string | null; human: boolean | null; entered: boolean | null }): string | null {
  if (s.busy) return null;
  if (!s.account) return "Connect your wallet first (step 2).";
  if (s.human === null || s.entered === null) return "Reading your wallet…";
  if (!s.human) return "Only a verified human can enter. Verification opens when this network's badge issuer is live (the Verified humans page).";
  if (s.entered) return "You are in today's draw. You can enter again tomorrow (a new UTC day).";
  return null;
}

/** The approval a tip in a token needs, and the tip it is checked against: exactly the amount the tip takes, to the jar. */
export function tipApproval(rec: MandateRecord, coin: Address, amount: bigint, code: string | null): { call: Built; forCall: Built } {
  return { call: buildApprove(rec, coin, amount, code, "tipJar"), forCall: buildTip(rec, { coin, amount }, code) };
}

export function DrawPage({ rec = mandate }: { rec?: MandateRecord }) {
  const deployed = readable(rec);
  const pr = usePartR(rec);
  const sentence = jarSentence(pr, rec);
  const on = deployed && sentence.live && rec.tipJar !== null && rec.tipJar.draw;
  const jar = rec.tipJar?.address as Address;
  const { account, connect, problem: connectProblem } = useAccount(rec);
  const { problem, busy, run } = useRunner();
  const [phase, setPhase] = useState<Phase>(null);
  const [reads, setReads] = useState<Reads | null>(null);
  const [coinAt, setCoinAt] = useState(0);
  const [amount, setAmount] = useState("");
  const [sent, setSent] = useState<{ hash: Hex; call: Built; result: "waiting" | "success" | "reverted" | "unknown"; block?: bigint } | null>(null);
  const code = builderCode();

  /** The draw, the prize coins' names and, with a wallet, what it holds of each and has approved to the jar, at one block (never older
   *  than `atLeast`). */
  const readAll = async (atLeast = 0n) => {
    const h = (await head()).value;
    const block = h.number > atLeast ? h.number : atLeast;
    const who = account as Address | null;
    const draw = await drawOf(jar, who, block);
    const list = draw.value.coins;
    const [coins, balances, allowances] = await Promise.all([
      Promise.all(list.map(async (x) => (await tokenOf(x, block)).value)),
      Promise.all(list.map(async (x) => (who ? (await balanceOf(x, who, block)).value : null))),
      Promise.all(list.map(async (x) => (who && !isNative(x) ? (await allowanceOf(x, who, jar, block)).value : null))),
    ]);
    setReads({ draw, now: h.timestamp, coins, balances, allowances });
  };
  const readDraw = run(async () => {
    setPhase("reading");
    try {
      await readAll();
    } finally {
      setPhase(null);
    }
  });

  // Read once the check passed, and again when the wallet changes.
  useEffect(() => {
    if (on) readDraw();
    // Only these start a read: `readDraw` is a new function every render, and the runner starts nothing while one is open.
  }, [on, account]);

  const follow = async (hash: Hex, call: Built) => {
    setPhase("network");
    setSent({ hash, call, result: "waiting" });
    for (let i = 0; i < 60; i++) {
      await new Promise((r) => setTimeout(r, 2000));
      const r = await receiptOf(hash);
      if (r) {
        setSent({ hash, call, result: r.status, block: r.block });
        await readAll(r.block);
        return;
      }
    }
    setSent({ hash, call, result: "unknown" });
  };

  const send = async (call: Built, ctx: Context) => {
    if (!account) throw new Error("Connect your wallet first.");
    setPhase("wallet");
    try {
      await follow(await sendOurCall(walletOrError(), rec, account as Address, call, ctx), call);
    } finally {
      setPhase(null);
    }
  };

  const v = reads?.draw.value ?? null;
  const todayDay = v?.days[0] ?? null;
  const coinIn = v && reads ? (reads.coins[coinAt] ?? null) : null;
  const coinAddress = v ? (v.coins[coinAt] ?? null) : null;
  const typed = coinIn ? parseUnitsExact(amount, coinIn.decimals) : null;
  const balance = reads ? (reads.balances[coinAt] ?? null) : null;
  const allowance = reads ? (reads.allowances[coinAt] ?? null) : null;
  const tokenTip = coinAddress !== null && !isNative(coinAddress);
  const tipNeedsApproval = tokenTip && typed !== null && typed > 0n && (allowance ?? 0n) < typed;
  const tipValid = typed !== null && typed > 0n && balance !== null && typed <= balance;
  const amountOf = (value: bigint, at: number) => (reads?.coins[at] ? `${formatUnitsExact(value, reads.coins[at]!.decimals)} ${reads.coins[at]!.symbol}` : value.toString());
  const coinIndex = (coin: Address) => (v ? v.coins.findIndex((c) => same(c, coin)) : -1);
  const blocker = enterBlocker({ busy, account, human: v?.human ?? null, entered: v?.entered ?? null });
  const canEnter = on && !!v && blocker === null && !busy;

  const enter = run(async () => send(buildEnter(rec, code), { partR: pr.check }));
  const approveTip = run(async () => {
    if (!coinAddress || typed === null || typed === 0n) throw new Error("Choose a coin and type an amount first.");
    const { call, forCall } = tipApproval(rec, coinAddress, typed, code);
    await send(call, { partR: pr.check, spender: "tipJar", forCall });
  });
  const tip = run(async () => {
    if (!coinAddress || !tipValid || tipNeedsApproval || typed === null) throw new Error("Type an amount you hold, and approve it to the jar first if it is a token.");
    await send(buildTip(rec, { coin: coinAddress, amount: typed }, code), { partR: pr.check });
  });
  const close = run(async () => send(buildClose(rec, code), { partR: pr.check }));
  const expire = (day: bigint) => run(async () => send(buildExpire(rec, day, code), { partR: pr.check }))();
  const claim = (day: bigint, coin: Address) =>
    run(async () => {
      if (!account) throw new Error("Connect your wallet first.");
      await send(buildClaimPrize(rec, { day, coin, to: account as Address }, code), { partR: pr.check });
    })();

  const callWords: Partial<Record<Built["name"], string>> = { approve: "Approval", tip: "Tip", enter: "Entry", close: "Close", expire: "Expire", claimPrize: "Claim" };

  return (
    <PageFrame
      title="Daily draw"
      lead="A verified human enters once a day, free. Tips make the prize. When a day is over anyone may close it, Chainlink VRF picks one of that day's entrants, and the winner takes the prize to their own wallet."
    >
      <Banner tone={sentence.tone}>{sentence.words}</Banner>
      {!deployed && <NotDeployed chainName={rec.chainName} />}

      {on && reads && v && (
        <div className="panel stack">
          <h2>1. Today&apos;s draw</h2>
          <dl className="facts">
            <dt>Today (UTC)</dt>
            <dd className="num">{dayDate(v.today)}</dd>
            <dt>Entries today</dt>
            <dd className="num">{todayDay ? todayDay.entries : 0}</dd>
            <dt>The prize so far</dt>
            <dd className="num">{v.coins.length === 0 ? "no prize coin is set yet" : v.coins.map((_, i) => amountOf(v.open[i] ?? 0n, i)).join(", ")}</dd>
            <dt>The draw&apos;s randomness</dt>
            <dd>{v.subId !== 0n ? "paid for: the Chainlink VRF subscription is set" : "not set up yet: no day can close until the Safe sets the Chainlink VRF subscription"}</dd>
          </dl>
          <Source r={reads.draw} />
          <p className="muted">
            Entering moves no coin and costs only the network fee. A day with entries closes once it is over; if Chainlink VRF has not answered within three days of
            being asked, anyone may expire that day and its prize goes back to the next draw.
          </p>
        </div>
      )}

      {on && (
        <div className="panel stack">
          <h2>2. Enter today</h2>
          <WalletLine account={account} chainName={rec.chainName} live={on} connect={connect} />
          {v && v.human !== null && (
            <dl className="facts">
              <dt>Verified human, by the jar&apos;s check</dt>
              <dd>{v.human ? "yes" : "not yet"}</dd>
              <dt>In today&apos;s draw</dt>
              <dd>{v.entered ? "yes" : "not yet"}</dd>
            </dl>
          )}
          <button type="button" data-primary="true" onClick={enter} disabled={!canEnter} aria-busy={busy}>
            {busyLabel(phase) ?? "Enter today's draw"}
          </button>
          {blocker && <p className="hint">{blocker}</p>}
        </div>
      )}

      {on && reads && v && v.coins.length > 0 && coinIn && (
        <div className="panel stack">
          <h2>3. Add to the prize</h2>
          <p className="muted">A tip goes into the next day that closes. It is not yours to take back: it is that day&apos;s prize, or the next one&apos;s if that day ends with no winner.</p>
          <label className="field">
            Prize coin
            <select value={coinAt} onChange={(e) => setCoinAt(Number(e.target.value))} disabled={busy}>
              {reads.coins.map((c, i) => (
                <option key={v.coins[i]} value={i}>
                  {c.symbol}
                </option>
              ))}
            </select>
          </label>
          <label className="field">
            Amount of {coinIn.symbol}
            <input inputMode="decimal" value={amount} onChange={(e) => setAmount(e.target.value)} disabled={busy} />
          </label>
          <dl className="facts">
            <dt>Your wallet holds</dt>
            <dd className="num">{balance === null ? "connect your wallet" : amountOf(balance, coinAt)}</dd>
          </dl>
          {tipNeedsApproval && typed !== null && (
            <button type="button" onClick={approveTip} disabled={busy}>
              {`Approve exactly ${amountOf(typed, coinAt)} to the jar`}
            </button>
          )}
          <button type="button" onClick={tip} disabled={busy || !account || !tipValid || tipNeedsApproval}>
            Tip
          </button>
          {typed === null && amount.trim() !== "" && <p className="hint">That is not an amount: type a plain number, with no more decimals than the coin has.</p>}
          {typed !== null && balance !== null && typed > balance && <p className="hint">That is more than your wallet holds of this coin.</p>}
        </div>
      )}

      {on && reads && v && (
        <div className="panel stack">
          <h2>4. Close a day that is over</h2>
          <p>
            {v.next.any
              ? `Next to close: ${dayDate(v.next.day)}${v.next.day < v.today ? "." : ", once it is over."}`
              : "No day with entries is waiting to be closed."}
          </p>
          <button type="button" onClick={close} disabled={busy || !canClose(v)}>
            Close it
          </button>
          {v.next.any && v.next.day < v.today && v.subId === 0n && <p className="hint">It cannot close until the Safe sets the Chainlink VRF subscription.</p>}
          {v.days
            .filter((d) => canExpire(d, reads.now))
            .map((d) => (
              <button key={`expire-${d.day}`} type="button" onClick={() => expire(d.day)} disabled={busy}>
                {`Expire ${dayDate(d.day)}: no answer within three days`}
              </button>
            ))}
        </div>
      )}

      {on && reads && v && (
        <div className="panel stack">
          <h2>5. The last seven days</h2>
          <dl className="facts">
            {v.days.slice(1).map((d) => (
              <div key={String(d.day)}>
                <dt>{dayDate(d.day)}</dt>
                <dd>
                  {d.entries} {d.entries === 1 ? "entry" : "entries"}, {stateWords(d, v.today, account)}
                  {d.prizes.some((p) => p.amount > 0n) &&
                    `; prize ${d.prizes
                      .filter((p) => p.amount > 0n)
                      .map((p) => `${amountOf(p.amount, coinIndex(p.coin))}${p.claimed ? " (claimed)" : ""}`)
                      .join(", ")}`}
                </dd>
              </div>
            ))}
          </dl>
          {v.days.flatMap((d) =>
            claimable(d, account).map((p) => (
              <button key={`claim-${d.day}-${p.coin}`} type="button" onClick={() => claim(d.day, p.coin)} disabled={busy}>
                {`Claim ${amountOf(p.amount, coinIndex(p.coin))} from ${dayDate(d.day)} to your wallet`}
              </button>
            )),
          )}
        </div>
      )}

      {on && (sent || problem || connectProblem) && (
        <div className="panel stack">
          {sent && (
            <p role="status">
              {callWords[sent.call.name] ?? sent.call.name} <code>{sent.hash}</code>:{" "}
              {sent.result === "waiting" && "sent, waiting for the network…"}
              {sent.result === "success" && `done in block ${sent.block?.toString()}.`}
              {sent.result === "reverted" && `refused by the chain in block ${sent.block?.toString()}: nothing moved except the network fee.`}
              {sent.result === "unknown" && "not seen yet after two minutes: check it in your wallet before sending again."}{" "}
              <a href={`${NETWORK.explorer}/tx/${sent.hash}`} target="_blank" rel="noreferrer">
                Open it on the explorer
              </a>
              .
            </p>
          )}
          {(problem || connectProblem) && (
            <p role="alert" className="hint" data-kind="error">
              {problem ?? connectProblem}
            </p>
          )}
        </div>
      )}
    </PageFrame>
  );
}
