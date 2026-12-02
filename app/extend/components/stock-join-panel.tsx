"use client";

// JOIN WITH A STOCK TOKEN, on the money page: pick the coin you hold, type one amount, read what you get, press one button. Robinhood
// Chain only, through the record's stocks block (deployment.ts), its own client (lens.ts stockClient) and its own check (calls.ts
// assertStockCall). What the button does, and how many confirmations it takes, is extend/stocks.ts; this file draws it. Until the record
// names a pool there (the kit is live since 2026-11-28) the panel says what its record names and offers nothing to press; the money
// page does not render it at all until then (stocksReadable).

import { useEffect, useState } from "react";
import { type Address } from "viem";
import { Banner } from "../../components/kit/banner";
import { builderCode } from "../calls";
import { STOCK_ELIGIBILITY, STOCK_NETWORK, stockKey, stocks, stocksReadable, type StockRecord } from "../deployment";
import { permitDomainOf, rehearseStockJoin, stockGasOf, stockFloorOf, stockHead, stockOfferOf, stockReceiptOf, stockSharesOf, type Reading, type StockOffer } from "../lens";
import { formatAbout, formatUnitsExact, parseUnitsExact, partOfPool } from "../shares";
import {
  confirmationsOf,
  isEth,
  joinWithStock,
  minSharesOf,
  stockButton,
  stockItems,
  stockRefusalWords,
  stockWay,
  stockWayWords,
  STOCK_DEADLINE_SECONDS,
  type StockJoinDone,
} from "../stocks";
import { autoAccount, problemOf, useRunner } from "../use-account";
import { ownMoneyWords } from "./site";
import { batchSupport, connectToStocks, injected, walletOrError } from "../wallet";

/** Chainlink's dollar price, about, from the answer and its decimals. */
const dollars = (answer: bigint, decimals: number): string => `$${formatAbout(answer, decimals, 2)}`;
/** How long ago a price was printed, in words. */
export function ageWords(now: bigint, updatedAt: bigint): string {
  const s = now > updatedAt ? Number(now - updatedAt) : 0;
  if (s < 90) return `${s} seconds ago`;
  if (s < 5400) return `${Math.round(s / 60)} minutes ago`;
  return `${(s / 3600).toFixed(1)} hours ago`;
}
/** The coin as a person knows it: the chain's own name, then its symbol. */
export const coinLabel = (o: Pick<StockOffer, "name" | "symbol">): string => (o.name && o.name !== o.symbol ? `${o.name} (${o.symbol})` : o.symbol);
/** The coins a wallet holds first (in the record's order), then the others. Without a wallet, the record's order. */
export const heldFirst = <T extends { value: { balance: bigint | null } }>(list: readonly T[]): T[] => [
  ...list.filter((o) => (o.value.balance ?? 0n) > 0n),
  ...list.filter((o) => (o.value.balance ?? 0n) === 0n),
];
/** A pool fee in pips, as a percentage. */
const feeWords = (pips: number): string => (pips & 0x800000 ? "a changing fee" : `${(pips / 10_000).toFixed(2)}% fee`);

type Preview = { amountIn: bigint; shares: bigint; minShares: bigint; supply: bigint; floor: Reading<bigint | null>; way: ReturnType<typeof stockWay> } | { amountIn: bigint; problem: string };

export function StockJoinPanel({ rec = stocks }: { rec?: StockRecord }) {
  const on = stocksReadable(rec);
  const [account, setAccount] = useState<Address | null>(null);
  const [poolIndex, setPoolIndex] = useState(0);
  const [coinIndex, setCoinIndex] = useState(0);
  const [amount, setAmount] = useState("");
  const [offers, setOffers] = useState<Reading<StockOffer>[] | null>(null);
  const [now, setNow] = useState<bigint>(0n);
  const [readProblem, setReadProblem] = useState<string | null>(null);
  const [preview, setPreview] = useState<Preview | null>(null);
  const [canBatch, setCanBatch] = useState(false);
  const [phase, setPhase] = useState<string | null>(null);
  const [done, setDone] = useState<(StockJoinDone & { shares: bigint }) | null>(null);
  const { problem, busy, run } = useRunner();
  const entry = rec.pools[poolIndex] ?? null;
  const key = on && entry ? stockKey(rec, entry.key) : null;
  const offer = offers?.[coinIndex]?.value ?? null;
  const typed = offer ? parseUnitsExact(amount, offer.decimals) : null;
  const code = builderCode();

  // A wallet that already lets this page see an account on Robinhood Chain is found again on load (no prompt).
  useEffect(() => {
    const w = injected();
    if (!w || !on) return;
    void autoAccount(w, rec).then(setAccount, () => undefined);
  }, [on, rec]);

  // Easy sign: does the wallet send calls together on Robinhood Chain? Asked without a prompt.
  useEffect(() => {
    setCanBatch(false);
    const w = injected();
    if (!w || !account) return;
    let gone = false;
    void batchSupport(w, account, rec.chainId).then((s) => !gone && setCanBatch(s !== null));
    return () => {
      gone = true;
    };
  }, [account, rec.chainId]);

  /** Every listed coin for this pool, with the wallet's balance and approval, at one block. */
  const readOffers = async () => {
    if (!key || !entry) return;
    setReadProblem(null);
    try {
      const h = await stockHead();
      const list = await Promise.all(rec.coins.map((c) => stockOfferOf(rec, key, entry.id, c, account, h.value.number, h.value.timestamp)));
      setNow(h.value.timestamp);
      // the coins the person already holds come first, then the rest in the record's order: no dead end on a coin they do not have
      setOffers(heldFirst(list));
      setCoinIndex(0);
    } catch (e) {
      setReadProblem(problemOf(e));
    }
  };
  useEffect(() => {
    void readOffers();
    // the pool and the account start a read; readOffers is a new function every render
  }, [poolIndex, account, on]);

  // What the typed amount gives, read live: the route's least (the gate's minOut), and the shares from a rehearsal of the exact calls.
  useEffect(() => {
    setPreview(null);
    if (!key || !entry || !offer || typed === null || typed === 0n || offer.blocked) return;
    const t = setTimeout(async () => {
      try {
        const h = await stockHead();
        const floor = await stockFloorOf(rec, offer, typed, h.value.number);
        if (!account) return setPreview({ amountIn: typed, problem: "Connect your wallet to see the shares you would get: the page works them out from your own account." });
        if (offer.balance !== null && offer.balance < typed) return setPreview({ amountIn: typed, problem: `Your wallet holds ${formatUnitsExact(offer.balance, offer.decimals)} ${offer.symbol}: type that or less.` });
        const eth = isEth(offer.coin);
        const permit = eth ? null : await permitDomainOf(offer.coin, account, rec.chainId, h.value.number);
        const way = eth ? "join" : stockWay(offer.allowance ?? 0n, typed, canBatch, permit?.value != null);
        const calls = stockItems(rec, { key, payIn0: offer.payIn0, tokenIn: offer.coin, amountIn: typed, minShares: 1n, deadline: h.value.timestamp + STOCK_DEADLINE_SECONDS }, way !== "join", code).map((i) => i.call);
        const r = await rehearseStockJoin(account, calls);
        if (!r.ok) return setPreview({ amountIn: typed, problem: stockRefusalWords(r) });
        const held = await stockSharesOf(rec, account, entry.id, h.value.number);
        setPreview({ amountIn: typed, shares: r.shares, minShares: minSharesOf(r.shares), supply: held.supply.value, floor, way });
      } catch (e) {
        setPreview({ amountIn: typed, problem: problemOf(e) });
      }
    }, 400);
    return () => clearTimeout(t);
  }, [amount, coinIndex, offers, canBatch]);

  const ready = preview && "shares" in preview && typed !== null && preview.amountIn === typed ? preview : null;

  const press = run(async () => {
    const w = walletOrError();
    if (!account) {
      const a = await connectToStocks(w, rec);
      setAccount(a);
      return;
    }
    if (!key || !offer || !ready) throw new Error("Type an amount and wait for the shares to be worked out.");
    setDone(null);
    const result = await joinWithStock(
      {
        provider: w,
        rec,
        account,
        canBatch,
        code,
        fresh: async () => {
          const h = await stockHead();
          const [o, permit] = await Promise.all([
            stockOfferOf(rec, key, entry!.id, offer.coin, account, h.value.number, h.value.timestamp),
            isEth(offer.coin) ? Promise.resolve({ value: null }) : permitDomainOf(offer.coin, account, rec.chainId, h.value.number),
          ]);
          return { allowance: o.value.allowance ?? 0n, balance: o.value.balance ?? 0n, now: h.value.timestamp, permit: permit.value };
        },
        rehearse: (from, calls) => rehearseStockJoin(from, calls),
        estimate: (from, call) => stockGasOf(from, call),
        receipt: (hash) => stockReceiptOf(hash),
        onPhase: (p, step) =>
          setPhase(
            p === "wallet"
              ? confirmationsOf(ready.way) === 2
                ? `Step ${step ?? 1} of 2: ${ready.way === "permit" && (step ?? 1) === 1 ? "sign" : "confirm"} in your wallet…`
                : "Confirm in your wallet…"
              : p === "network"
                ? "Waiting for the network…"
                : "Reading again…",
          ),
      },
      { key, payIn0: offer.payIn0, tokenIn: offer.coin, amountIn: ready.amountIn, minShares: ready.minShares, coinName: coinLabel(offer) },
    ).finally(() => setPhase(null));
    const held = await stockSharesOf(rec, account, entry!.id, result.block);
    setDone({ ...result, shares: held.shares.value });
    setAmount("");
    await readOffers();
  });

  return (
    <div className="panel stack" id="stock">
      <h2>Join with a Stock Token</h2>
      {/* real money by itself, whatever the switch names (components/site.ts ownMoneyWords): said first, in one fixed line */}
      <p className="own-money" data-own-money="true">
        <strong>{ownMoneyWords(STOCK_NETWORK.chainName, "part")}</strong>
      </p>
      <p>
        Hold Tesla or another Stock Token on {STOCK_NETWORK.chainName}? Put it straight into a pool of the hook on Uniswap. The hook swaps it on Uniswap to the
        coin the pool needs, at no less than Chainlink&apos;s price less a small band, then swaps only the part the pool&apos;s mix needs and joins. The
        shares come to you, and anything the join does not use comes back to your wallet in the same transaction.
      </p>
      <p className="muted">
        Stock Tokens are not offered in the US and some other countries.{" "}
        <a href={STOCK_ELIGIBILITY} target="_blank" rel="noreferrer">
          Who can hold them
        </a>
        .
      </p>
      {/* the kit live with a door and no pool in its record (2026-11-28): say that, not that there is no door */}
      {!on && (
        <Banner tone="info">
          {rec.gate && rec.pools.length === 0
            ? `The hook is live on ${STOCK_NETWORK.chainName}, and its record names no Stock Token pool: there is nothing to press here.`
            : `The hook's record on ${STOCK_NETWORK.chainName} names no Stock Token door: there is nothing to press here.`}
        </Banner>
      )}
      {on && (
        <>
          {rec.pools.length > 1 && (
            <label className="field">
              Pool
              <select value={poolIndex} onChange={(e) => setPoolIndex(Number(e.target.value))} disabled={busy}>
                {rec.pools.map((p, i) => (
                  <option key={p.id} value={i}>
                    {p.label}
                  </option>
                ))}
              </select>
            </label>
          )}
          {offers && (
            <label className="field">
              The coin you hold
              <select value={coinIndex} onChange={(e) => { setCoinIndex(Number(e.target.value)); setAmount(""); }} disabled={busy}>
                {offers.map((o, i) => (
                  <option key={o.value.coin} value={i}>
                    {coinLabel(o.value)}
                    {o.value.balance !== null ? `: you hold ${formatAbout(o.value.balance, o.value.decimals)}` : ""}
                  </option>
                ))}
              </select>
            </label>
          )}
          {offer && (
            <label className="field">
              How much {offer.symbol}
              <input inputMode="decimal" value={amount} onChange={(e) => setAmount(e.target.value)} disabled={busy || offer.blocked !== null} />
            </label>
          )}
          {offer?.blocked && <p className="hint">{offer.blocked}</p>}
          {offer && !offer.blocked && (
            <dl className="facts">
              {offer.price && (
                <>
                  <dt>Chainlink&apos;s price</dt>
                  <dd className="num">
                    {dollars(offer.price.answer, offer.price.decimals)} per {offer.symbol}, printed {ageWords(now, offer.price.updatedAt)}
                  </dd>
                </>
              )}
              <dt>The route</dt>
              <dd>
                {offer.route.length === 0
                  ? `${offer.symbol} is one of this pool's coins: no route needed.`
                  : `${offer.symbol} to ${offer.targetSymbol}${offer.route.length === 1 ? "" : " in " + offer.route.length + " hops"} on Uniswap v4 (${offer.route.map((h) => feeWords(h.fee)).join(", then ")}), then only the part the mix needs is swapped.`}
              </dd>
              {ready?.floor.value != null && offer.route.length > 0 && (
                <>
                  <dt>The route gives at least</dt>
                  <dd className="num">
                    {formatUnitsExact(ready.floor.value, offer.targetDecimals)} {offer.targetSymbol} (Chainlink&apos;s price less the hook&apos;s band), or nothing happens
                  </dd>
                </>
              )}
              {ready && (
                <>
                  <dt>You get</dt>
                  <dd className="num">
                    about {ready.shares.toString()} shares, {partOfPool(ready.shares, ready.supply + ready.shares).text} of the pool
                  </dd>
                  <dt>At least</dt>
                  <dd className="num">{ready.minShares.toString()} shares (0.5% room for the price to move), or nothing happens</dd>
                </>
              )}
            </dl>
          )}
          {preview && "problem" in preview && <p className="hint">{preview.problem}</p>}
          {ready && offer && <p>{stockWayWords(ready.way, coinLabel(offer))}</p>}
          <p className="muted">{account ? <>Connected: <code>{account}</code> on {STOCK_NETWORK.chainName}</> : "No wallet connected."}</p>
          <button type="button" onClick={press} disabled={busy || (account !== null && !ready)} aria-busy={busy}>
            {phase ?? (account ? (ready ? stockButton(ready.way) : "Join") : `Connect wallet on ${STOCK_NETWORK.chainName}`)}
          </button>
          {done && (
            <p role="status">
              Joined in block {done.block.toString()}: you now hold {done.shares.toString()} shares of this pool (
              {done.way === "two" ? "two confirmations" : done.way === "permit" ? "a signature and one transaction" : "one confirmation"}).{" "}
              <a href={`${STOCK_NETWORK.explorer}/tx/${done.hashes.at(-1)}`} target="_blank" rel="noreferrer">
                Open it on the explorer
              </a>
              . Leaving is on the exit page, any time, with no price needed.
            </p>
          )}
          {(problem || readProblem) && (
            <p role="alert" className="hint" data-kind="error">
              {problem ?? readProblem}
            </p>
          )}
        </>
      )}
    </div>
  );
}
