"use client";

// THE FLOOR SALE ON THE MONEY PAGE (plan 13 part M3c): NFTX trades each collection's floor token against flETH in its own Uniswap v4 pool.
// FloorToDollars sells exactly the amount typed there, unwraps the flETH to ETH and sells that ETH for dollars in a Mandate ETH pool, in one
// transaction, so that flow pays Mandate's providers. The floor pools are listed in the record (read from NFTX's hook at stage 2; none
// before), and one is offered only as FloorToDollars._check would take it: flETH (the helper's own flEth(), read in the record check) on
// exactly one side, and a token, not ETH, on the other. The number shown is FloorToDollars.quote at one block, and the sale is sent with that
// less half a percent as its minimum. Nothing of it is shown or pressable until the record check passed; extend/calls.ts refuses the sale
// and its approval without that check.

import { useEffect, useState } from "react";
import { getAddress, type Address, type Hex } from "viem";
import { Banner } from "../../components/kit/banner";
import { buildApprove, buildSell, builderCode, paysInEth, type Built, type Context } from "../calls";
import { fullKey, NETWORK, type FloorPool, type MandateRecord, type PoolKey } from "../deployment";
import { allowanceOf, balanceOf, floorQuoteOf, head, isNative, receiptOf, tokenOf, type Reading } from "../lens";
import { ZERO_ADDRESS } from "../record";
import { DEADLINE_SECONDS, minOutOf } from "../screens/human";
import { boxAmount, formatUnitsExact } from "../shares";
import { busyLabel, useAccount, useRunner, type Phase } from "../use-account";
import { partRSentence, usePartR, type PartRState } from "../use-partr";
import { sendOurCall, walletOrError } from "../wallet";
import { Source, WalletLine } from "./frame";

/** A listed floor pool as the helper would take it: its key, and the floor token (the side that is not flETH). */
export type FloorOffer = { label: string; key: PoolKey; floorToken: Address };
/** A Mandate pool the dollars may come from: an ETH pool of the record's hook; the dollar coin is its currency1. */
export type DollarPool = { label: string; key: PoolKey };
type Coin = { symbol: string; decimals: number };
/** What the panel read at one block: both coins, and the wallet's floor token and its approval to the helper (null with no wallet). */
type Reads = { block: bigint; floorCoin: Coin; dollarCoin: Coin; balance: bigint | null; allowance: bigint | null };
/** A quote, and what it was for: the amount, the two pools and the deadline set at the read. */
export type Quote = { r: Reading<{ amountOut: bigint; eth: bigint }>; amountIn: bigint; floor: number; dollar: number; deadline: bigint };

const same = (a: Address, b: Address) => a.toLowerCase() === b.toLowerCase();

/** The floor pools the record lists that the helper would take, given its flEth(): flETH on exactly one side, a token on the other. None
 *  when flETH is unknown or zero. */
export function floorOffers(rec: MandateRecord, flEth: Address | null | undefined): FloorOffer[] {
  if (!flEth || same(flEth, ZERO_ADDRESS)) return [];
  return rec.floorPools.flatMap((p: FloorPool) => {
    const at0 = same(p.key.currency0, flEth);
    const at1 = same(p.key.currency1, flEth);
    if (at0 === at1) return [];
    const floorToken = getAddress(at0 ? p.key.currency1 : p.key.currency0);
    return isNative(floorToken) ? [] : [{ label: p.label, key: p.key, floorToken }];
  });
}

/** The record's pools the dollars may come from: those whose currency0 is native ETH, as full keys on the record's hook. */
export function dollarPoolsOf(rec: MandateRecord): DollarPool[] {
  if (!rec.hook) return [];
  return rec.pools.map((p) => ({ label: p.label, key: fullKey(rec, p.key) })).filter((p) => paysInEth(p.key));
}

/** The panel's sentence: the record check's; or that the record names no floor sale; or that no floor pool it lists can be offered here. */
export function floorSentence(s: PartRState, rec: MandateRecord): { live: boolean; tone: "info" | "warn"; words: string } {
  // nothing of its own is named here: said at once, with nothing to wait for (the record check reads only what is named)
  if (rec.floorToDollars === null) return { live: false, tone: "info", words: `Not on ${rec.chainName} yet: this network's record names no floor sale, so there is nothing to press here.` };
  const c = partRSentence(s, rec.chainName);
  if (!c.live) return c;
  if (floorOffers(rec, s.read?.floorToDollars?.flEth).length === 0)
    return { live: false, tone: "info", words: `No floor pool is listed on ${rec.chainName} yet: the record lists them once they are read from NFTX's own pools.` };
  if (dollarPoolsOf(rec).length === 0) return { live: false, tone: "info", words: `No ETH pool of the hook is listed on ${rec.chainName}, so there is nowhere for the dollars to come from.` };
  return c;
}

/** The approval the sale needs, and the sale it is checked against: exactly the amount typed of the floor token, to the helper. The sale's
 *  minimum and deadline are set when it is quoted, so they do not change what the approval is for. */
export function sellApproval(rec: MandateRecord, floor: FloorOffer, dollar: DollarPool, amountIn: bigint, to: Address, code: string | null): { call: Built; forCall: Built } {
  const forCall = buildSell(rec, floor.key, dollar.key, { amountIn, minOut: 0n, to, deadline: 0n }, code);
  return { call: buildApprove(rec, floor.floorToken, amountIn, code, "floorToDollars"), forCall };
}

/** The sale as sent: the amount quoted, the quote less half a percent as the minimum, the quote's deadline, the dollars to the wallet. */
export function sellCall(rec: MandateRecord, floor: FloorOffer, dollar: DollarPool, q: { amountIn: bigint; out: bigint; deadline: bigint }, to: Address, code: string | null): Built {
  return buildSell(rec, floor.key, dollar.key, { amountIn: q.amountIn, minOut: minOutOf(q.out), to, deadline: q.deadline }, code);
}

/** What the amount box holds, as the sale reads it: empty is 0 ("type how much"), never "not an amount"; null before the floor coin is read. */
export const sellAmount = (text: string, coin: { decimals: number } | null): bigint | null => (coin ? boxAmount(text, coin.decimals) : null);

/** Why Sell cannot be pressed, the first missing thing only; null when it can (or a request is open). */
export function sellBlocker(s: { busy: boolean; account: string | null; typed: bigint | null; balance: bigint | null; needsApproval: boolean; quoted: boolean }): string | null {
  if (s.busy) return null;
  if (!s.account) return "Connect your wallet first.";
  if (s.typed === null) return "That is not an amount: type a plain number, with no more decimals than the floor token has.";
  if (s.typed === 0n) return "Type how much of the floor token to sell.";
  if (s.balance === null) return "Reading what your wallet holds…";
  if (s.typed > s.balance) return "That is more than your wallet holds.";
  if (s.needsApproval) return "Approve exactly this amount to the floor sale first.";
  if (!s.quoted) return "Reading the quote…";
  return null;
}

export function FloorSalePanel({ rec }: { rec: MandateRecord }) {
  const pr = usePartR(rec);
  const sentence = floorSentence(pr, rec);
  const helper = rec.floorToDollars as Address;
  const flEth = pr.read?.floorToDollars?.flEth ?? null;
  const offers = floorOffers(rec, flEth);
  const dollars = dollarPoolsOf(rec);
  const on = sentence.live && rec.floorToDollars !== null && offers.length > 0 && dollars.length > 0;
  const { account, connect, problem: connectProblem } = useAccount(rec);
  const { problem, busy, run } = useRunner();
  const [phase, setPhase] = useState<Phase>(null);
  const [floor, setFloor] = useState(0);
  const [dollar, setDollar] = useState(0);
  const [amount, setAmount] = useState("");
  const [reads, setReads] = useState<Reads | null>(null);
  const [quote, setQuote] = useState<Quote | null>(null);
  const [sent, setSent] = useState<{ hash: Hex; what: string; result: "waiting" | "success" | "reverted" | "unknown"; block?: bigint } | null>(null);
  const code = builderCode();
  const offer = offers[floor] ?? null;
  const pool = dollars[dollar] ?? null;

  /** Both coins, and the wallet's floor token and its approval to the helper, at one block (never older than `atLeast`). */
  const readAll = async (atLeast = 0n) => {
    if (!offer || !pool) return setReads(null);
    const h = (await head()).value.number;
    const block = h > atLeast ? h : atLeast;
    const who = account as Address | null;
    const [f, d, b, a] = await Promise.all([
      tokenOf(offer.floorToken, block),
      tokenOf(pool.key.currency1, block),
      who ? balanceOf(offer.floorToken, who, block) : null,
      who ? allowanceOf(offer.floorToken, who, helper, block) : null,
    ]);
    setReads({ block, floorCoin: f.value, dollarCoin: d.value, balance: b?.value ?? null, allowance: a?.value ?? null });
  };
  const read = run(async () => {
    setPhase("reading");
    try {
      await readAll();
    } finally {
      setPhase(null);
    }
  });

  // Read once the check passed, and again when the wallet or a pool changes.
  useEffect(() => {
    if (on) read();
    // Only these start a read: `read` is a new function every render, and the runner starts nothing while one is open.
  }, [on, account, floor, dollar]);

  const typed = sellAmount(amount, reads ? reads.floorCoin : null);
  const needsApproval = typed !== null && typed > 0n && (reads?.allowance ?? 0n) < typed;
  const current = quote !== null && quote.amountIn === typed && quote.floor === floor && quote.dollar === dollar;
  const blocker = sellBlocker({ busy, account, typed, balance: reads?.balance ?? null, needsApproval, quoted: current });

  // The quote needs no wallet and no approval (it pulls nothing): it is read a moment after the typing settles.
  const showQuote = run(async () => {
    if (!offer || !pool || typed === null || typed === 0n) return;
    const h = await head();
    const r = await floorQuoteOf(helper, offer.key, pool.key, typed, h.value.number);
    setQuote({ r, amountIn: typed, floor, dollar, deadline: h.value.timestamp + DEADLINE_SECONDS });
  });
  useEffect(() => {
    if (!on || typed === null || typed === 0n || current) return;
    const t = setTimeout(showQuote, 400);
    return () => clearTimeout(t);
    // The amount, the pools and the reading start it; `showQuote` is a new function every render.
  }, [amount, floor, dollar, reads?.block]);

  const send = async (call: Built, ctx: Context, what: string) => {
    if (!account) throw new Error("Connect your wallet first.");
    setPhase("wallet");
    try {
      const hash = await sendOurCall(walletOrError(), rec, account as Address, call, ctx);
      setPhase("network");
      setSent({ hash, what, result: "waiting" });
      for (let i = 0; i < 60; i++) {
        await new Promise((r) => setTimeout(r, 2000));
        const r = await receiptOf(hash);
        if (r) {
          setSent({ hash, what, result: r.status, block: r.block });
          await readAll(r.block);
          return;
        }
      }
      setSent({ hash, what, result: "unknown" });
    } finally {
      setPhase(null);
    }
  };
  const approve = run(async () => {
    if (!offer || !pool || !account || typed === null || typed === 0n) throw new Error("Type how much to sell first.");
    const { call, forCall } = sellApproval(rec, offer, pool, typed, account as Address, code);
    await send(call, { partR: pr.check, spender: "floorToDollars", forCall, flEth: flEth ?? undefined }, `Approval of ${reads?.floorCoin.symbol ?? "the floor token"}`);
  });
  const sell = run(async () => {
    if (!offer || !pool || !account || !quote || !current || blocker !== null) throw new Error(blocker ?? "Wait for the quote: the sale is sent with it as its minimum, less half a percent.");
    await send(sellCall(rec, offer, pool, { amountIn: quote.amountIn, out: quote.r.value.amountOut, deadline: quote.deadline }, account as Address, code), { partR: pr.check }, "Sale");
  });

  const shown = (v: bigint, c: Coin) => `${formatUnitsExact(v, c.decimals)} ${c.symbol}`;

  return (
    <div className="panel stack">
      <h2>Sell a floor token for dollars</h2>
      <Banner tone={sentence.tone}>{sentence.words}</Banner>
      {on && offer && pool && (
        <>
          <p>
            NFTX trades each collection&apos;s floor token against flETH in its own Uniswap v4 pool. This sells exactly the amount you type there, unwraps
            the flETH to ETH and sells that ETH for dollars in a Mandate pool, in one transaction, so the sale pays this pool&apos;s providers like any swap.
            The number below is the floor sale&apos;s own quote at one block; the sale is sent with that less half a percent as its minimum.
          </p>
          <WalletLine account={account} chainName={rec.chainName} live={on} connect={connect} />
          {offers.length > 1 && (
            <label className="field">
              Floor pool
              <select value={floor} onChange={(e) => setFloor(Number(e.target.value))} disabled={busy}>
                {offers.map((o, i) => (
                  <option key={o.label} value={i}>
                    {o.label}
                  </option>
                ))}
              </select>
            </label>
          )}
          {dollars.length > 1 && (
            <label className="field">
              Dollars from
              <select value={dollar} onChange={(e) => setDollar(Number(e.target.value))} disabled={busy}>
                {dollars.map((d, i) => (
                  <option key={d.label} value={i}>
                    {d.label}
                  </option>
                ))}
              </select>
            </label>
          )}
          <label className="field">
            Amount of {reads?.floorCoin.symbol ?? "the floor token"}
            <input inputMode="decimal" value={amount} onChange={(e) => setAmount(e.target.value)} disabled={busy} />
          </label>
          {reads && (
            <dl className="facts">
              <dt>Floor pool</dt>
              <dd>{offer.label}</dd>
              <dt>Dollars from</dt>
              <dd>{pool.label}</dd>
              {reads.balance !== null && (
                <>
                  <dt>Your wallet holds</dt>
                  <dd className="num">
                    {shown(reads.balance, reads.floorCoin)} (block {reads.block.toString()})
                  </dd>
                </>
              )}
              {current && quote && (
                <>
                  <dt>You would get</dt>
                  <dd className="num">{shown(quote.r.value.amountOut, reads.dollarCoin)}</dd>
                  <dt>ETH between the two pools</dt>
                  <dd className="num">{formatUnitsExact(quote.r.value.eth, 18)} ETH</dd>
                  <dt>Sent with the minimum</dt>
                  <dd className="num">{shown(minOutOf(quote.r.value.amountOut), reads.dollarCoin)}</dd>
                </>
              )}
            </dl>
          )}
          {current && quote && <Source r={quote.r} />}
          {reads && needsApproval && typed !== null && reads.balance !== null && typed <= reads.balance && (
            <button type="button" onClick={approve} disabled={busy}>
              {`Approve exactly ${shown(typed, reads.floorCoin)} to the floor sale`}
            </button>
          )}
          <button type="button" onClick={sell} disabled={busy || blocker !== null} aria-busy={busy}>
            {busyLabel(phase) ?? "Sell"}
          </button>
          {blocker && <p className="hint">{blocker}</p>}
          {sent && (
            <p role="status">
              {sent.what} <code>{sent.hash}</code>: {sent.result === "waiting" && "sent, waiting for the network…"}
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
        </>
      )}
    </div>
  );
}
