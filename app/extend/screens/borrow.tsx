"use client";

// BORROW AGAINST YOUR STOCK: keep a Stock Token and get dollars (USDG) for it from Morpho Blue's own market on Robinhood Chain; then, while
// Mandate's Stock Token pools are open, put the stock or the dollars to work in a pool of the hook on Uniswap (owner, 2026-11-29: "uniswap is
// the main player in mandate"). Nothing here lends our money: Morpho lends, Morpho checks the loan on every block, and the page shows what
// Morpho will check (extend/borrow.ts), read from the chain at one block (extend/lens.ts borrowReadOf). Every call passes
// extend/calls.ts assertBorrowCall and is run first on the chain from the person's own account before the wallet is asked.

import { useEffect, useState } from "react";
import { type Address, type Hex } from "viem";
import { Banner } from "../../components/kit/banner";
import { builderCode } from "../calls";
import {
  borrowSteps,
  centsPerShare,
  debtOf,
  liquidationPriceOf,
  maxBorrowOf,
  repaySteps,
  roomBps,
  sendSteps,
  suggestedOf,
  worthOf,
  yearBps,
} from "../borrow";
import { PageFrame } from "../components/frame";
import { NetA } from "../components/net-link";
import { at, borrowOpen } from "../components/site";
import { STOCK_ELIGIBILITY, STOCK_NETWORK, borrow, stocks, stocksReadable, type BorrowMarket, type BorrowRecord, type StockRecord } from "../deployment";
import { borrowReadOf, rehearseBorrow, stockHead, stockReceiptOf, type BorrowRead } from "../lens";
import { formatAbout, formatUnitsExact, parseUnitsExact } from "../shares";
import { autoAccount, problemOf, useRunner } from "../use-account";
import { batchSupport, connectToBorrow, injected, walletOrError } from "../wallet";

const cents = (c: bigint): string => `$${(c / 100n).toString()}.${(c % 100n).toString().padStart(2, "0")}`;
const pct = (bps: bigint): string => `${(Number(bps) / 100).toFixed(2)}%`;
const usd = (raw: bigint, decimals: number): string => `$${formatAbout(raw, decimals, 2)}`;

/** Whether the hook's pools on Robinhood Chain take a stock now: the Uniswap step renders only then. */
const poolsOpen = (rec: StockRecord): boolean => stocksReadable(rec) && rec.pools.length > 0;

type Picked = { m: BorrowMarket; read: BorrowRead; block: bigint };

export function BorrowPage({ rec = borrow, stockRec = stocks }: { rec?: BorrowRecord; stockRec?: StockRecord }) {
  const open = borrowOpen(rec);
  return (
    <PageFrame
      netSwitch={false}
      realMoneyOn={STOCK_NETWORK.chainName}
      title="Borrow against your stock"
      lead={`Keep your Stock Token and get dollars for it. Morpho lends USDG against it on ${STOCK_NETWORK.chainName}; your stock stays yours, held as collateral, and comes back when you pay the loan.`}
    >
      {open ? (
        <BorrowBody rec={rec} stockRec={stockRec} />
      ) : (
        <Banner tone="info">No Morpho market on {STOCK_NETWORK.chainName} lends dollars against a stock the hook lists right now.</Banner>
      )}
    </PageFrame>
  );
}

function BorrowBody({ rec, stockRec }: { rec: BorrowRecord; stockRec: StockRecord }) {
  const [index, setIndex] = useState(0);
  const [account, setAccount] = useState<Address | null>(null);
  const [reads, setReads] = useState<(Picked | null)[] | null>(null);
  const [readProblem, setReadProblem] = useState<string | null>(null);
  const [canBatch, setCanBatch] = useState(false);
  const [put, setPut] = useState("");
  const [take, setTake] = useState("");
  const [back, setBack] = useState("");
  const [out, setOut] = useState("");
  const [phase, setPhase] = useState<string | null>(null);
  const [done, setDone] = useState<{ what: string; hash: Hex; block: bigint } | null>(null);
  const { problem, busy, run } = useRunner();
  const code = builderCode();
  const uniswap = poolsOpen(stockRec);

  useEffect(() => {
    const w = injected();
    if (!w) return;
    void autoAccount(w, { chainId: STOCK_NETWORK.chainId }).then(setAccount, () => undefined);
  }, []);

  useEffect(() => {
    setCanBatch(false);
    const w = injected();
    if (!w || !account) return;
    let gone = false;
    void batchSupport(w, account, STOCK_NETWORK.chainId).then((s) => !gone && setCanBatch(s !== null));
    return () => {
      gone = true;
    };
  }, [account]);

  /** Every listed market at one block: its totals, Morpho's price, the rate now, and with a wallet the person's own position. */
  const readAll = async () => {
    setReadProblem(null);
    try {
      const h = await stockHead();
      const list = await Promise.all(
        rec.markets.map((m) =>
          borrowReadOf(rec, m, account, h.value.number).then(
            (r) => ({ m, read: r.value, block: h.value.number }),
            () => null,
          ),
        ),
      );
      setReads(list);
      if (list.every((x) => x === null)) setReadProblem("Robinhood Chain did not answer for any market. Press Read again.");
    } catch (e) {
      setReadProblem(problemOf(e));
    }
  };
  useEffect(() => {
    void readAll();
    // a new account starts a read; readAll is a new function every render
  }, [account]);

  const picked = reads?.[index] ?? null;
  const m = picked?.m ?? rec.markets[index]!;
  const r = picked?.read ?? null;
  const dec = m.tokenDecimals;
  const ld = r?.loanDecimals ?? 6;
  const mine = r?.mine ?? null;
  const owed = r && mine ? debtOf(mine.borrowShares, r.totalBorrowAssets, r.totalBorrowShares) : 0n;
  const held = mine?.collateral ?? 0n;
  const available = r ? r.totalSupplyAssets - r.totalBorrowAssets : 0n;

  const putRaw = put.trim() === "" ? 0n : parseUnitsExact(put, dec);
  const takeRaw = take.trim() === "" ? 0n : parseUnitsExact(take, ld);
  const backRaw = back.trim() === "" ? 0n : parseUnitsExact(back, ld);
  const outRaw = out.trim() === "" ? 0n : parseUnitsExact(out, dec);

  // The position after PUT UP + BORROW, as Morpho will check it.
  const collAfter = held + (putRaw ?? 0n);
  const owedAfter = owed + (takeRaw ?? 0n);
  const maxAfter = r ? maxBorrowOf(collAfter, r.price, m.lltv) : 0n;
  const liqAfter = liquidationPriceOf(owedAfter, collAfter, m.lltv);
  const borrowProblem =
    putRaw === null || takeRaw === null
      ? "Type the amounts as plain numbers."
      : mine && putRaw > mine.stock
        ? `Your wallet holds ${formatUnitsExact(mine.stock, dec)} ${m.symbol}: put up that or less.`
        : takeRaw > 0n && owedAfter > maxAfter
          ? `Morpho lends at most ${usd(maxAfter, ld)} against ${formatAbout(collAfter, dec)} ${m.symbol}: borrow less or put up more.`
          : takeRaw > available
            ? `This market holds ${usd(available, ld)} to lend right now: borrow less.`
            : null;
  const borrowReady = account !== null && r !== null && borrowProblem === null && ((putRaw ?? 0n) > 0n || (takeRaw ?? 0n) > 0n);

  // The position after PAY BACK + TAKE BACK.
  const owedLeft = owed > (backRaw ?? 0n) ? owed - (backRaw ?? 0n) : 0n;
  const collLeft = held > (outRaw ?? 0n) ? held - (outRaw ?? 0n) : 0n;
  const repayProblem =
    backRaw === null || outRaw === null
      ? "Type the amounts as plain numbers."
      : (backRaw ?? 0n) > owed
        ? `You owe about ${usd(owed, ld)}: pay that or less.`
        : mine && backRaw > mine.dollars
          ? `Your wallet holds ${usd(mine.dollars, ld)}: pay that or less.`
          : (outRaw ?? 0n) > held
            ? `You have ${formatUnitsExact(held, dec)} ${m.symbol} put up: take that or less.`
            : r && owedLeft > maxBorrowOf(collLeft, r.price, m.lltv)
              ? "Morpho keeps enough stock to cover what you still owe: pay back more first, or take back less."
              : null;
  const repayReady = account !== null && r !== null && repayProblem === null && ((backRaw ?? 0n) > 0n || (outRaw ?? 0n) > 0n);

  const press = (which: "borrow" | "repay") =>
    run(async () => {
      const w = walletOrError();
      if (!account) {
        setAccount(await connectToBorrow(w));
        return;
      }
      if (!r || !mine) throw new Error("Wait for the market to be read.");
      setDone(null);
      const steps =
        which === "borrow"
          ? borrowSteps(rec, m, account, { collateral: putRaw ?? 0n, borrow: takeRaw ?? 0n, allowance: mine.stockAllowance }, code)
          : repaySteps(rec, m, account, { repay: backRaw ?? 0n, withdraw: outRaw ?? 0n, allowance: mine.dollarAllowance }, code);
      const sent = await sendSteps(
        {
          provider: w,
          rec,
          account,
          canBatch,
          rehearse: (from, calls) => rehearseBorrow(from, calls),
          receipt: (hash) => stockReceiptOf(hash),
          onPhase: (p, step, of) => setPhase(p === "wallet" ? (of > 1 ? `Step ${step} of ${of}: confirm in your wallet…` : "Confirm in your wallet…") : "Waiting for the network…"),
        },
        steps,
      ).finally(() => setPhase(null));
      setDone({ what: which === "borrow" ? "Done" : "Paid", hash: sent.hashes.at(-1)!, block: sent.block });
      setPut("");
      setTake("");
      setBack("");
      setOut("");
      await readAll();
    });

  const confirmations = (n: number): string => (canBatch || n <= 1 ? "one confirmation" : `${n} confirmations`);
  const borrowCount = account && mine ? borrowSteps(rec, m, account, { collateral: putRaw ?? 0n, borrow: takeRaw ?? 0n, allowance: mine.stockAllowance }, code).length : 0;
  const repayCount = account && mine ? repaySteps(rec, m, account, { repay: backRaw ?? 0n, withdraw: outRaw ?? 0n, allowance: mine.dollarAllowance }, code).length : 0;

  return (
    <>
      {uniswap && (
        <div className="panel stack">
          <h2>First: earn with your stock on Uniswap</h2>
          <p>
            Put the stock straight into a pool of the hook on Uniswap and earn your part of every swap&apos;s fee. You can take it out any time, with no
            price needed.
          </p>
          <NetA className="btn" href={at("/money/#stock")}>
            Put my stock into a pool of the hook
          </NetA>
        </div>
      )}

      <div className="panel stack">
        <h2>{uniswap ? "Or borrow dollars against it" : "Borrow dollars against your stock"}</h2>
        <label className="field">
          The stock
          <select value={index} onChange={(e) => setIndex(Number(e.target.value))} disabled={busy}>
            {rec.markets.map((x, i) => {
              const rr = reads?.[i]?.read;
              return (
                <option key={x.id} value={i}>
                  {x.symbol}
                  {rr ? `: ${usd(rr.totalSupplyAssets - rr.totalBorrowAssets, rr.loanDecimals)} to lend` : ""}
                </option>
              );
            })}
          </select>
        </label>
        {r && (
          <dl className="facts">
            <dt>Morpho&apos;s price</dt>
            <dd className="num">
              {cents(centsPerShare(r.price, dec, ld))} per {m.symbol}
            </dd>
            <dt>Lends at most</dt>
            <dd className="num">{pct((m.lltv * 10_000n) / 10n ** 18n)} of what the stock is worth</dd>
            <dt>Rate now</dt>
            <dd className="num">{r.ratePerSecond === null ? "not known: the market's interest model gives no reading" : `about ${pct(yearBps(r.ratePerSecond))} a year, and it moves with how much is borrowed`}</dd>
            <dt>Left to lend</dt>
            <dd className="num">{usd(available, ld)} USDG</dd>
          </dl>
        )}
        {mine && (
          <dl className="facts">
            <dt>You hold</dt>
            <dd className="num">
              {formatAbout(mine.stock, dec)} {m.symbol} and {usd(mine.dollars, ld)} USDG
            </dd>
            <dt>You have put up</dt>
            <dd className="num">
              {formatAbout(held, dec)} {m.symbol}
              {r && held > 0n ? `, worth ${usd(worthOf(held, r.price), ld)}` : ""}
            </dd>
            <dt>You owe</dt>
            <dd className="num">about {usd(owed, ld)} USDG</dd>
            {r && owed > 0n && (
              <>
                <dt>Your stock can fall</dt>
                <dd className="num">
                  {pct(roomBps(owed, held, r.price, m.lltv))} before anyone may sell part of it to repay the loan (at {cents(centsPerShare(liquidationPriceOf(owed, held, m.lltv) ?? 0n, dec, ld))} per {m.symbol})
                </dd>
              </>
            )}
          </dl>
        )}

        <label className="field">
          {m.symbol} to put up
          <input inputMode="decimal" value={put} onChange={(e) => setPut(e.target.value)} disabled={busy} />
        </label>
        {mine && mine.stock > 0n && (
          <button type="button" className="ghost" onClick={() => setPut(formatUnitsExact(mine.stock, dec))} disabled={busy}>
            All my {m.symbol}
          </button>
        )}
        <label className="field">
          Dollars to borrow (USDG)
          <input inputMode="decimal" value={take} onChange={(e) => setTake(e.target.value)} disabled={busy} />
        </label>
        {r && collAfter > 0n && (
          <button
            type="button"
            className="ghost"
            onClick={() => {
              const s = suggestedOf(maxAfter);
              setTake(formatUnitsExact(s > owed ? s - owed : 0n, ld));
            }}
            disabled={busy}
          >
            Half the most: the stock can then fall by half
          </button>
        )}
        {r && collAfter > 0n && (putRaw ?? 0n) + (takeRaw ?? 0n) > 0n && borrowProblem === null && (
          <dl className="facts">
            <dt>After this</dt>
            <dd className="num">
              {formatAbout(collAfter, dec)} {m.symbol} put up, {usd(owedAfter, ld)} owed, at most {usd(maxAfter, ld)}
            </dd>
            {owedAfter > 0n && (
              <>
                <dt>Your stock can fall</dt>
                <dd className="num">
                  {pct(roomBps(owedAfter, collAfter, r.price, m.lltv))} (to {cents(centsPerShare(liqAfter ?? 0n, dec, ld))} per {m.symbol}) before anyone may sell part of it
                </dd>
              </>
            )}
          </dl>
        )}
        {borrowProblem && <p className="hint">{borrowProblem}</p>}
        <p className="muted">
          A loan grows with interest. If it grows past {pct((m.lltv * 10_000n) / 10n ** 18n)} of what your stock is worth, anyone may sell part of the stock
          to repay it, as Morpho allows. Stock Tokens are not offered in the US and some other countries.{" "}
          <a href={STOCK_ELIGIBILITY} target="_blank" rel="noreferrer">
            Who can hold them
          </a>
          .
        </p>
        <button type="button" data-primary="true" onClick={press("borrow")} disabled={busy || (account !== null && !borrowReady)} aria-busy={busy}>
          {phase ?? (account ? `Put up and borrow: ${confirmations(borrowCount)}` : `Connect wallet on ${STOCK_NETWORK.chainName}`)}
        </button>
      </div>

      {mine && (held > 0n || owed > 0n) && (
        <div className="panel stack">
          <h2>Pay back and take your stock back</h2>
          <label className="field">
            Dollars to pay back (USDG)
            <input inputMode="decimal" value={back} onChange={(e) => setBack(e.target.value)} disabled={busy} />
          </label>
          {owed > 0n && (
            <button type="button" className="ghost" onClick={() => setBack(formatUnitsExact(owed < mine.dollars ? owed : mine.dollars, ld))} disabled={busy}>
              All I owe (a few cents of interest may stay)
            </button>
          )}
          <label className="field">
            {m.symbol} to take back
            <input inputMode="decimal" value={out} onChange={(e) => setOut(e.target.value)} disabled={busy} />
          </label>
          {repayProblem && <p className="hint">{repayProblem}</p>}
          <button type="button" onClick={press("repay")} disabled={busy || !repayReady} aria-busy={busy}>
            {phase ?? `Pay back and take back: ${confirmations(repayCount)}`}
          </button>
        </div>
      )}

      {done && (
        <p role="status">
          {done.what} in block {done.block.toString()}.{" "}
          <a href={`${STOCK_NETWORK.explorer}/tx/${done.hash}`} target="_blank" rel="noreferrer">
            Open it on the explorer
          </a>
          .{uniswap ? " Your dollars can earn too: put them into a pool of the hook on Uniswap from the money page." : ""}
        </p>
      )}
      <p className="muted">{account ? <>Connected: <code>{account}</code> on {STOCK_NETWORK.chainName}</> : "No wallet connected."}</p>
      {(problem || readProblem) && (
        <p role="alert" className="hint" data-kind="error">
          {problem ?? readProblem}
        </p>
      )}
      {readProblem && (
        <button type="button" className="ghost" onClick={() => void readAll()} disabled={busy}>
          Read again
        </button>
      )}
    </>
  );
}
