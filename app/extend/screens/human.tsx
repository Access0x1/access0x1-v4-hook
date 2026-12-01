"use client";

// THE VERIFIED HUMANS PAGE (plan 13 part M3a): a verified human swaps through the pot (HumanRebate) and gets part of the swap's fee back,
// in the coin spent; anyone moves a pool's fee share into the pot (collect). Nothing of the pot is shown or pressable until every contract
// the record names was checked on the chain at one block (use-partr.ts), and extend/calls.ts refuses the pot's calls without that check.
// The swap is read first as an eth_call from the person's account (lens.previewPotSwap). It is sent with that output less half a percent
// as its minimum, so it pays at least that or reverts. A token in is approved to the pot first, for exactly the amount the swap takes.

import { useEffect, useMemo, useState } from "react";
import { type Address, type Hex } from "viem";
import { Banner } from "../../components/kit/banner";
import { buildApprove, buildCollect, buildSwapWithRebate, builderCode, verifyOpen, type Built, type Context } from "../calls";
import { NETWORK, NETWORKS, fullKey, networkOfChain, readable, recordFor, type MandateRecord, type PoolKey } from "../deployment";
import { NETS, type NetKey } from "../net";
import { pipsToPercent } from "../fee";
import { allowanceOf, balanceOf, head, isNative, owedOf, potHumanOf, potTermsOf, previewPotSwap, receiptOf, tokenOf, type PotTerms, type Reading } from "../lens";
import { poolIdOf } from "../math";
import { boxAmount, formatUnitsExact } from "../shares";
import { busyLabel, useAccount, useRunner, type Phase } from "../use-account";
import { partRSentence, usePartR, type PartRState } from "../use-partr";
import { sendOurCall, walletOrError } from "../wallet";
import { NotDeployed, PageFrame, Source, WalletLine } from "../components/frame";
import { WorldVerify } from "../components/world-verify";
import { useLoadNet } from "../components/net-link";
import { PartElsewhere } from "../components/part-elsewhere";
import { humanNets, humanOpen } from "../components/site";

export const DEADLINE_SECONDS = 1200n;
/** The minimum is what the read showed less this many thousandths: 5 is half a percent. */
export const SLIPPAGE_PER_MILLE = 5n;

type Coin = { symbol: string; decimals: number };
type Reads = {
  block: bigint;
  coin0: Coin;
  coin1: Coin;
  terms: Reading<PotTerms>;
  owed: Reading<{ amount0: bigint; amount1: bigint }>;
  human: Reading<boolean> | null;
  balance0: bigint | null;
  balance1: bigint | null;
  /** null for the network's own coin (it goes as the call's value, never approved) and with no wallet */
  allow0: bigint | null;
  allow1: bigint | null;
};
type Preview = { r: Reading<{ out: bigint; rebate: bigint }>; zeroForOne: boolean; amountIn: bigint; deadline: bigint };

/** The swap's minimum: the output the read showed, less half a percent, rounded down. */
export const minOutOf = (out: bigint): bigint => (out * (1000n - SLIPPAGE_PER_MILLE)) / 1000n;

/** What may still be paid back today in one coin: the Safe's daily cap less what was paid already, never below zero. */
export const capLeft = (cap: bigint, used: bigint): bigint => (cap > used ? cap - used : 0n);

/** The terms in words, exact: the Safe's rate (basis points as a percent), the pool's lowest fee, and the part of what is put in that comes
 *  back (lowest fee x rate, in pips x basis points, so a percent with 8 decimals), before the daily cap and the pot's holding. */
export function termsText(t: Pick<PotTerms, "rateBps" | "lowestFee">): { rate: string; fee: string; back: string } {
  return {
    rate: `${formatUnitsExact(BigInt(t.rateBps), 2)}%`,
    fee: pipsToPercent(t.lowestFee),
    back: `${formatUnitsExact(BigInt(t.lowestFee) * BigInt(t.rateBps), 8)}%`,
  };
}

/** The approval a token in needs, and the swap it is checked against: what that swap takes of this coin, exactly. The swap's minimum and
 *  deadline are set when the swap itself is read, after the approval lands, so they do not change what the approval is for. */
export function potApproval(rec: MandateRecord, key: PoolKey, zeroForOne: boolean, amountIn: bigint, code: string | null): { call: Built; forCall: Built } {
  const forCall = buildSwapWithRebate(rec, key, { zeroForOne, amountIn, minOut: 0n, deadline: 0n }, code);
  return { call: buildApprove(rec, zeroForOne ? key.currency0 : key.currency1, amountIn, code, "pot"), forCall };
}

/** The swap as sent: the amount that was read, the output it read less half a percent as the minimum, and the read's deadline. */
export function potSwapCall(rec: MandateRecord, key: PoolKey, p: { zeroForOne: boolean; amountIn: bigint; out: bigint; deadline: bigint }, code: string | null): Built {
  return buildSwapWithRebate(rec, key, { zeroForOne: p.zeroForOne, amountIn: p.amountIn, minOut: minOutOf(p.out), deadline: p.deadline }, code);
}

/** The page's own sentence about the pot: the record check's, or that this network names no pot though it names other parts. */
export function potSentence(s: PartRState, rec: MandateRecord): { live: boolean; tone: "info" | "warn"; words: string } {
  const c = partRSentence(s, rec.chainName);
  if (c.live && rec.pot === null) return { live: false, tone: "info", words: `${rec.chainName}'s record names no pot: there is nothing to press here.` };
  return c;
}

/** What the amount box holds, as the swap reads it: empty is 0 ("type how much"), never "not an amount"; null with no coin chosen. */
export const swapAmount = (text: string, coin: { decimals: number } | null): bigint | null => (coin ? boxAmount(text, coin.decimals) : null);

/** Why Swap cannot be pressed yet, the first missing thing only; null when it can (or nothing is live, or a request is open). */
export function swapBlocker(s: {
  live: boolean;
  busy: boolean;
  account: string | null;
  pooled: boolean;
  amount: bigint | null;
  balance: bigint | null;
  needsApproval: boolean;
  previewed: boolean;
}): string | null {
  if (!s.live || s.busy) return null;
  if (!s.account) return "Connect your wallet first (step 2).";
  if (!s.pooled) return "This network's record lists no pool to swap in.";
  if (s.amount === null) return "That is not an amount: type a plain number, with no more decimals than the coin has (step 3).";
  if (s.amount === 0n) return "Type how much to put in (step 3).";
  if (s.balance === null) return "Reading what your wallet holds…";
  if (s.amount > s.balance) return "That is more than your wallet holds of this coin.";
  if (s.needsApproval) return "Approve exactly this amount to the pot first (step 3).";
  if (!s.previewed) return "Reading exactly what you get…";
  return null;
}

/** The switch's key of a record's network (the test network for any chain it does not offer). */
const netOfRecord = (rec: MandateRecord): NetKey => NETS.find((k) => NETWORKS[k].chainId === rec.chainId) ?? "test";

/** THE PAGE OF THIS LOAD'S NETWORK (second review of the switch, 2026-12-01): the record of the network this load picked (read once the
 *  page runs, net-link.tsx useLoadNet; the test network's while built and hydrating, as the HTML was), or `rec` when one is given. A network
 *  whose record names a pot draws the pot (its own badges, check and pot, its wallet asked for that network); any other says where Verified
 *  humans runs, with a link to each (components/part-elsewhere.tsx). */
export function HumanPage({ rec }: { rec?: MandateRecord }) {
  const net = useLoadNet() ?? "test";
  const loaded = useMemo(() => recordFor(net), [net]);
  const r = rec ?? loaded;
  if (!humanOpen(r)) return <PartElsewhere title="Verified humans" path="/human/" here={rec ? netOfRecord(rec) : net} nets={humanNets()} />;
  return <HumanPot rec={r} />;
}

function HumanPot({ rec }: { rec: MandateRecord }) {
  const deployed = readable(rec);
  const pr = usePartR(rec);
  const sentence = potSentence(pr, rec);
  const on = deployed && sentence.live && rec.pot !== null;
  const pot = rec.pot as Address;
  const { account, connect, problem: connectProblem } = useAccount(rec);
  const { problem, busy, run } = useRunner();
  const [phase, setPhase] = useState<Phase>(null);
  const [pool, setPool] = useState(0);
  const [zeroForOne, setZeroForOne] = useState(true);
  const [amount, setAmount] = useState("");
  const [reads, setReads] = useState<Reads | null>(null);
  const [preview, setPreview] = useState<Preview | null>(null);
  const [sent, setSent] = useState<{ hash: Hex; call: Built; result: "waiting" | "success" | "reverted" | "unknown"; block?: bigint } | null>(null);
  const code = builderCode();

  const entry = rec.pools[pool];
  const key = on && entry ? fullKey(rec, entry.key) : null;
  const poolId = key ? poolIdOf(key) : null;

  /** Everything the panels show, at one block (never older than `atLeast`): the coins, the terms, the fee share owed to the pot, and with
   *  a wallet its answer from the pot, its balances and its approvals to the pot. */
  const readAll = async (atLeast = 0n) => {
    if (!key || !poolId || !rec.hook) throw new Error("Pick a pool first.");
    const h = (await head()).value.number;
    const block = h > atLeast ? h : atLeast;
    const who = account as Address | null;
    const native0 = isNative(key.currency0);
    const [c0, c1, terms, owed, human, b0, b1, a0, a1] = await Promise.all([
      tokenOf(key.currency0, block),
      tokenOf(key.currency1, block),
      potTermsOf(pot, key, poolId, who, block),
      owedOf(rec.hook, poolId, pot, block),
      who ? potHumanOf(pot, who, block) : Promise.resolve(null),
      who ? balanceOf(key.currency0, who, block) : Promise.resolve(null),
      who ? balanceOf(key.currency1, who, block) : Promise.resolve(null),
      who && !native0 ? allowanceOf(key.currency0, who, pot, block) : Promise.resolve(null),
      who ? allowanceOf(key.currency1, who, pot, block) : Promise.resolve(null),
    ]);
    setReads({
      block,
      coin0: c0.value,
      coin1: c1.value,
      terms,
      owed,
      human,
      balance0: b0?.value ?? null,
      balance1: b1?.value ?? null,
      allow0: a0?.value ?? null,
      allow1: a1?.value ?? null,
    });
    setPreview(null);
  };
  const readPool = run(async () => {
    setPhase("reading");
    try {
      await readAll();
    } finally {
      setPhase(null);
    }
  });

  // Read once the check passed, and again when the wallet or the pool changes.
  useEffect(() => {
    if (key) readPool();
    // Only these start a read: `readPool` is a new function every render, and the runner starts nothing while one is open.
  }, [on, account, poolId]);

  const coinIn = reads ? (zeroForOne ? reads.coin0 : reads.coin1) : null;
  const coinOut = reads ? (zeroForOne ? reads.coin1 : reads.coin0) : null;
  const typed = swapAmount(amount, coinIn);
  const balance = reads ? (zeroForOne ? reads.balance0 : reads.balance1) : null;
  const allowance = reads ? (zeroForOne ? reads.allow0 : reads.allow1) : null;
  const tokenIn = key ? !isNative(zeroForOne ? key.currency0 : key.currency1) : false;
  const needsApproval = tokenIn && typed !== null && typed > 0n && (allowance ?? 0n) < typed;
  const valid = typed !== null && typed > 0n && balance !== null && typed <= balance;
  const current = preview !== null && preview.zeroForOne === zeroForOne && preview.amountIn === typed;

  const showPreview = run(async () => {
    if (!account || !key || !reads || typed === null) throw new Error("Connect a wallet and type an amount first.");
    if (needsApproval) throw new Error("Approve exactly this amount to the pot first: the read of the swap needs it.");
    const h = await head();
    const deadline = h.value.timestamp + DEADLINE_SECONDS;
    setPreview({ r: await previewPotSwap(pot, key, zeroForOne, typed, account as Address, deadline, h.value.number), zeroForOne, amountIn: typed, deadline });
  });

  // What a typed amount pays is read by itself, a moment after the typing settles, once nothing stands before the read.
  useEffect(() => {
    if (!valid || needsApproval || current) return;
    const t = setTimeout(showPreview, 400);
    return () => clearTimeout(t);
    // The amount, the direction and the reading start it; `showPreview` is a new function every render.
  }, [amount, zeroForOne, reads?.block]);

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

  const approve = run(async () => {
    if (!key || typed === null || typed === 0n) throw new Error("Type how much to put in first.");
    const { call, forCall } = potApproval(rec, key, zeroForOne, typed, code);
    await send(call, { partR: pr.check, spender: "pot", forCall });
  });

  const swap = run(async () => {
    if (!key || !preview || !current) throw new Error("Wait for the amounts: the swap is sent with the amount read as its minimum, less half a percent.");
    await send(potSwapCall(rec, key, { zeroForOne, amountIn: preview.amountIn, out: preview.r.value.out, deadline: preview.deadline }, code), { partR: pr.check });
  });

  const collect = run(async () => {
    if (!key) throw new Error("Pick a pool first.");
    await send(buildCollect(rec, key, code), { partR: pr.check });
  });

  const terms = reads?.terms.value ?? null;
  const words = terms ? termsText(terms) : null;
  const left = terms ? capLeft(zeroForOne ? terms.cap0 : terms.cap1, zeroForOne ? terms.used0 : terms.used1) : null;
  const held = terms ? (zeroForOne ? terms.held0 : terms.held1) : null;
  const owed = reads?.owed.value ?? null;
  const potHuman = pr.read?.pot?.human ?? null;
  const noCheck = potHuman !== null && /^0x0{40}$/i.test(potHuman);
  const blocker = swapBlocker({ live: on, busy, account, pooled: rec.pools.length > 0, amount: typed, balance, needsApproval, previewed: current });
  const ready = on && !busy && valid && !needsApproval && current;
  const amountOf = (v: bigint, c: Coin | null) => (c ? `${formatUnitsExact(v, c.decimals)} ${c.symbol}` : v.toString());

  return (
    <PageFrame
      title="Verified humans"
      lead="A verified human who swaps through the pot gets part of the pool's fee back, in the coin they spent. The pot is filled only from the owner's side of the pool's fees, and pays back at most a tenth of the pool's lowest fee on what you put in."
    >
      <Banner tone={sentence.tone}>{sentence.words}</Banner>
      {!deployed && <NotDeployed chainName={rec.chainName} />}

      <div className="panel stack">
        <h2>1. Verify</h2>
        {rec.badgesTest && rec.badges ? (
          <p data-test-badges="true">
            On {rec.chainName} the badges are a TEST list the owner keeps by hand ({rec.badges}), not World ID: neither World&apos;s check
            nor the Access0x1 badge exists on this test network yet. A wallet on that list counts as a verified human here, and nowhere else.
          </p>
        ) : deployed && sentence.live && verifyOpen(rec) ? (
          <WorldVerify rec={rec} account={account} connect={connect} />
        ) : deployed && verifyOpen(rec) ? (
          <p data-verify-waits="true">Verifying opens here once the chain check above agrees with {rec.chainName}&apos;s record.</p>
        ) : (
          <p>{rec.chainName}&apos;s record names no badge issuer: there is no verifying here.</p>
        )}
        <p className="muted">
          A wallet counts as a verified human when the human check the Safe named in the pot says so. Until then a swap through the pot still goes through,
          and nothing is paid back.
        </p>
      </div>

      {on && (
        <div className="panel stack">
          <h2>2. Your wallet</h2>
          <WalletLine account={account} chainName={rec.chainName} live={on} connect={connect} />
          {reads?.human && (
            <>
              <dl className="facts">
                <dt>Verified human, by the pot&apos;s check</dt>
                <dd>{reads.human.value ? "yes: a swap through the pot pays your part back" : "no: a swap through the pot pays nothing back"}</dd>
              </dl>
              <Source r={reads.human} />
            </>
          )}
          {noCheck && <p className="hint">The Safe has not named a human check in the pot yet, so nobody is paid back until it does.</p>}
        </div>
      )}

      {on && (
        <div className="panel stack">
          <h2>3. Swap with your part of the fee back</h2>
          <p className="muted">Connecting and reading are reads. This page sends a transaction only when you press Approve, Swap or Collect and approve it in your wallet.</p>
          {rec.pools.length > 0 && (
            <label className="field">
              Pool
              <select value={pool} onChange={(e) => setPool(Number(e.target.value))} disabled={busy}>
                {rec.pools.map((p, i) => (
                  <option key={p.id} value={i}>
                    {p.label}
                  </option>
                ))}
              </select>
            </label>
          )}
          {reads && (
            <label className="field">
              You put in
              <select value={zeroForOne ? "0" : "1"} onChange={(e) => setZeroForOne(e.target.value === "0")} disabled={busy}>
                <option value="0">
                  {reads.coin0.symbol}, for {reads.coin1.symbol}
                </option>
                <option value="1">
                  {reads.coin1.symbol}, for {reads.coin0.symbol}
                </option>
              </select>
            </label>
          )}
          {reads && coinIn && (
            <label className="field">
              Amount of {coinIn.symbol}
              <input inputMode="decimal" value={amount} onChange={(e) => setAmount(e.target.value)} disabled={busy} />
            </label>
          )}
          {reads && terms && words && (
            <>
              <dl className="facts">
                <dt>The Safe&apos;s rate</dt>
                <dd className="num">{words.rate} of the pool&apos;s lowest fee</dd>
                <dt>The pool&apos;s lowest fee</dt>
                <dd className="num">{words.fee}</dd>
                <dt>Back on what you put in</dt>
                <dd className="num">{terms.rateBps === 0 ? "nothing: the Safe has set no rate for this pool" : words.back}</dd>
                <dt>Still payable to you today</dt>
                <dd className="num">{left === null ? "not read yet" : amountOf(left, coinIn)}</dd>
                <dt>The pot holds</dt>
                <dd className="num">{held === null ? "not read yet" : amountOf(held, coinIn)}</dd>
                <dt>Your wallet holds</dt>
                <dd className="num">{balance === null ? "connect your wallet" : amountOf(balance, coinIn)}</dd>
              </dl>
              <Source r={reads.terms} />
            </>
          )}
          {needsApproval && coinIn && typed !== null && (
            <button type="button" onClick={approve} disabled={busy}>
              {busyLabel(phase) ?? `Approve exactly ${amountOf(typed, coinIn)} to the pot`}
            </button>
          )}
          {current && preview && coinOut && coinIn && (
            <>
              <dl className="facts">
                <dt>The pool pays you</dt>
                <dd className="num">{amountOf(preview.r.value.out, coinOut)}</dd>
                <dt>Sent as the minimum (half a percent less)</dt>
                <dd className="num">{amountOf(minOutOf(preview.r.value.out), coinOut)}</dd>
                <dt>The pot pays you back</dt>
                <dd className="num">{amountOf(preview.r.value.rebate, coinIn)}</dd>
              </dl>
              <Source r={preview.r} />
            </>
          )}
          <button type="button" data-primary="true" onClick={swap} disabled={!ready} aria-busy={busy}>
            {busyLabel(phase) ?? "Swap"}
          </button>
          {blocker && <p className="hint">{blocker}</p>}
        </div>
      )}

      {on && (
        <div className="panel stack">
          <h2>4. Fill the pot</h2>
          <p>
            The pot is named on the pool&apos;s fee-share list. What that share has earned waits in the hook until someone collects it into the pot; anyone may, and it
            moves only into the pot.
          </p>
          {reads && owed && (
            <>
              <dl className="facts">
                <dt>Waiting for the pot</dt>
                <dd className="num">
                  {amountOf(owed.amount0, reads.coin0)} and {amountOf(owed.amount1, reads.coin1)}
                </dd>
              </dl>
              <Source r={reads.owed} />
            </>
          )}
          <button type="button" onClick={collect} disabled={busy || !owed || (owed.amount0 === 0n && owed.amount1 === 0n)}>
            Collect into the pot
          </button>
        </div>
      )}

      {on && (sent || problem || connectProblem) && (
        <div className="panel stack">
          {sent && (
            <p role="status">
              {sent.call.name === "approve" ? "Approval" : sent.call.name === "collect" ? "Collect" : "Swap"} <code>{sent.hash}</code>:{" "}
              {sent.result === "waiting" && "sent, waiting for the network…"}
              {sent.result === "success" && `done in block ${sent.block?.toString()}.`}
              {sent.result === "reverted" && `refused by the chain in block ${sent.block?.toString()}: nothing moved except the network fee.`}
              {sent.result === "unknown" && "not seen yet after two minutes: check it in your wallet before sending again."}{" "}
              <a href={`${(networkOfChain(rec.chainId) ?? NETWORK).explorer}/tx/${sent.hash}`} target="_blank" rel="noreferrer">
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
