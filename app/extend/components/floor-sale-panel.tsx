"use client";

// THE FLOOR SALE ON THE MONEY PAGE (plan 13 part M3c): NFTX trades each collection's floor token against flETH in its own Uniswap v4 pool.
// FloorToDollars sells exactly the amount typed there, unwraps the flETH to ETH and sells that ETH for dollars in a Mandate ETH pool, in one
// transaction, so that flow pays Mandate's providers. The floor pools are listed in the record (read from NFTX's hook at stage 2; none
// before), and one is offered only as FloorToDollars._check would take it: flETH (the helper's own flEth(), read in the record check) on
// exactly one side, and a token, not ETH, on the other. The number shown is FloorToDollars.quote at one block, and the sale is sent with that
// less half a percent as its minimum. Nothing of it is shown or pressable until the record check passed; extend/calls.ts refuses the sale
// and its approval without that check.
//
// THE BUY STEP before it (owner, 2026-12-06: the floor token is bought first, then sold): three calls from the connected wallet, one per
// press, the next one chosen from what the wallet holds: WRAP exactly the ETH typed into flETH (flETH's deposit(0), the ETH as the value),
// APPROVE exactly that flETH to the record's swap router, BUY: the router's swap in the floor pool, flETH in, exact input, its price limit
// 1% past the pool's price read when Buy is pressed. When the buy lands, the floor token it brought (its own Transfer logs in the receipt) is
// put in the Sell box, so the sale is of exactly what was bought. It opens at 0.00005 ETH, what the hook's main Ethereum pool had room for.

import { useEffect, useState } from "react";
import { getAddress, type Address, type Hex } from "viem";
import { Banner } from "../../components/kit/banner";
import { assertOurCall, buildApprove, buildFloorBuy, buildSell, buildWrapFlEth, builderCode, paysInEth, type Built, type Context, type FloorBuy } from "../calls";
import { fullKey, NETWORK, type FloorPool, type MandateRecord, type PoolKey } from "../deployment";
import { allowanceOf, balanceOf, floorQuoteOf, gasOf, head, isNative, receiptOf, receivedIn, slot0Of, tokenOf, type Reading } from "../lens";
import { poolIdOf } from "../math";
import { ZERO_ADDRESS } from "../record";
import { DEADLINE_SECONDS, minOutOf } from "../screens/human";
import { boxAmount, formatUnitsExact } from "../shares";
import { gasWithRoom } from "../stocks";
import { busyLabel, useAccount, useRunner, type Phase } from "../use-account";
import { partRSentence, usePartR, type PartRState } from "../use-partr";
import { sendOurCall, walletOrError } from "../wallet";
import { Source, WalletLine } from "./frame";

/** A listed floor pool as the helper would take it: its key, and the floor token (the side that is not flETH). */
export type FloorOffer = { label: string; key: PoolKey; floorToken: Address };
/** A Mandate pool the dollars may come from: an ETH pool of the record's hook; the dollar coin is its currency1. */
export type DollarPool = { label: string; key: PoolKey };
type Coin = { symbol: string; decimals: number };
/** What the panel read at one block: both coins, and the wallet's floor token and its approval to the helper (null with no wallet); for the
 *  Buy step, the wallet's ETH, its flETH and the flETH the router may take (null with no wallet, or where nothing can be bought). */
type Reads = {
  block: bigint;
  floorCoin: Coin;
  dollarCoin: Coin;
  balance: bigint | null;
  allowance: bigint | null;
  eth: bigint | null;
  flEthHeld: bigint | null;
  routerAllowance: bigint | null;
};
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
  if (rec.floorToDollars === null) return { live: false, tone: "info", words: `${rec.chainName}'s record names no floor sale: there is no sale here.` };
  const c = partRSentence(s, rec.chainName);
  if (!c.live) return c;
  if (floorOffers(rec, s.read?.floorToDollars?.flEth).length === 0)
    return { live: false, tone: "info", words: `No floor pool is listed on ${rec.chainName}: the record lists only pools read from NFTX's own.` };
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

// ---- the Buy step ----

/** The amount the Buy step opens with: 0.00005 ETH, what the hook's main Ethereum pool has room for (owner, 2026-12-06). The sale of what
 *  it buys was run whole at this amount on a fork of Ethereum (extend/tests/floor-buy.fork.test.ts). */
export const BUY_DEFAULT = "0.00005";
/** flETH and ETH both count in 18 decimals (flETH.decimals() read on Ethereum, 2026-12-06): what the Buy box holds, as wei; empty is 0. */
export const buyAmount = (text: string): bigint | null => boxAmount(text, 18);

export type BuyStep = "wrap" | "approve" | "buy";
/** The next of the three calls, from what the wallet holds at one block: wrap while it holds less flETH than the amount, approve while the
 *  router may take less of it, then buy. */
export function buyStep(s: { flEthHeld: bigint; routerAllowance: bigint; amount: bigint }): BuyStep {
  if (s.flEthHeld < s.amount) return "wrap";
  if (s.routerAllowance < s.amount) return "approve";
  return "buy";
}

/** The three calls of one buy, each with what extend/calls.ts checks it against, all from one plan: this pool, exactly `amountIn` of flETH,
 *  and the pool's price at one reading (its limit 1% past it). The approval is checked against the buy itself. */
export function buyCalls(rec: MandateRecord, offer: FloorOffer, flEth: Address, amountIn: bigint, sqrtPriceX96: bigint, partR: Context["partR"], code: string | null) {
  const plan: FloorBuy = { key: offer.key, amountIn, sqrtPriceX96 };
  const buy = buildFloorBuy(rec, plan, flEth, code);
  const base: Context = { partR, flEth, floorBuy: plan };
  return {
    plan,
    wrap: { call: buildWrapFlEth(rec, flEth, amountIn, code), ctx: base },
    approve: { call: buildApprove(rec, flEth, amountIn, code, "router"), ctx: { ...base, spender: "router" as const, forCall: buy } },
    buy: { call: buy, ctx: base },
  };
}

/** Why the Buy step cannot be pressed, the first missing thing only; null when it can (or a request is open). */
export function buyBlocker(s: { busy: boolean; account: string | null; typed: bigint | null; eth: bigint | null; step: BuyStep | null }): string | null {
  if (s.busy) return null;
  if (!s.account) return "Connect your wallet first.";
  if (s.typed === null) return "That is not an amount: type a plain number of ETH, with no more than 18 decimals.";
  if (s.typed === 0n) return "Type how much ETH to buy the floor token with.";
  if (s.eth === null || s.step === null) return "Reading what your wallet holds…";
  if (s.step === "wrap" && s.typed > s.eth) return "That is more ETH than your wallet holds; the network fee is paid in ETH too.";
  return null;
}

/** After a buy that succeeded: what it brought, from its own receipt's Transfer logs of the floor token to the wallet, and the Sell box's
 *  text for exactly that amount in the floor token's decimals (so the sale is of what was bought, not of the ETH typed). */
export async function afterBuy(hash: Hex, floorToken: Address, account: Address, decimals: number, read = receivedIn): Promise<{ bought: { amount: bigint; block: bigint }; sellText: string }> {
  const got = await read(hash, floorToken, account);
  return { bought: { amount: got.value, block: got.block }, sellText: formatUnitsExact(got.value, decimals) };
}

/** The gas limit the panel sends each of its calls with: the node's estimate plus stocks.ts gasWithRoom. The buy and the sale nest calls
 *  through Uniswap v4, where a wallet that takes the estimate as it is can fall short (measured 2026-12-06 on a fork of Ethereum: the sale
 *  reverted in 9 of 14 runs at anvil's estimate; each of the 5 traced ran out of gas in USDC's transfer at the end, 644,117 for 624,109
 *  used). A limit is a cap: gas not used is not paid, but the wallet must hold the limit times the fee before it sends. */
export async function gasFor(account: Address, call: Built, estimate: typeof gasOf = gasOf): Promise<bigint> {
  return gasWithRoom(await estimate(account, call));
}

/** What the Buy button says for the next call. */
export function buyLabel(step: BuyStep, amountText: string, floorSymbol: string): string {
  if (step === "wrap") return `1 of 3: Wrap ${amountText} ETH into flETH`;
  if (step === "approve") return `2 of 3: Approve exactly ${amountText} flETH to the swap router`;
  return `3 of 3: Buy ${floorSymbol} with ${amountText} flETH`;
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
  const [buyText, setBuyText] = useState(BUY_DEFAULT);
  const [bought, setBought] = useState<{ amount: bigint; block: bigint } | null>(null);
  const code = builderCode();
  const offer = offers[floor] ?? null;
  const pool = dollars[dollar] ?? null;
  // the Buy step needs the record's swap router and the floor sale's own flETH (read in the record check); without either it is not shown
  const router = rec.swapRouter;
  const canBuy = on && router !== null && flEth !== null && offer !== null;

  /** Both coins, the wallet's floor token and its approval to the helper, and for the Buy step its ETH, its flETH and the flETH the router
   *  may take, at one block (never older than `atLeast`). */
  const readAll = async (atLeast = 0n) => {
    if (!offer || !pool) return setReads(null);
    const h = (await head()).value.number;
    const block = h > atLeast ? h : atLeast;
    const who = account as Address | null;
    const buying = who && canBuy ? who : null;
    const [f, d, b, a, e, fl, ra] = await Promise.all([
      tokenOf(offer.floorToken, block),
      tokenOf(pool.key.currency1, block),
      who ? balanceOf(offer.floorToken, who, block) : null,
      who ? allowanceOf(offer.floorToken, who, helper, block) : null,
      buying ? balanceOf(ZERO_ADDRESS, buying, block) : null,
      buying ? balanceOf(flEth as Address, buying, block) : null,
      buying ? allowanceOf(flEth as Address, buying, router as Address, block) : null,
    ]);
    setReads({
      block,
      floorCoin: f.value,
      dollarCoin: d.value,
      balance: b?.value ?? null,
      allowance: a?.value ?? null,
      eth: e?.value ?? null,
      flEthHeld: fl?.value ?? null,
      routerAllowance: ra?.value ?? null,
    });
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

  /** Sends one call, checked first, with the node's estimate plus room as its gas limit (gasFor; a call the node says would fail stops
   *  here, before the wallet); waits for its receipt (two minutes at most) and reads again at its block; says how it ended, with its hash. */
  const send = async (call: Built, ctx: Context, what: string): Promise<{ hash: Hex; result: "success" | "reverted" | "unknown" }> => {
    if (!account) throw new Error("Connect your wallet first.");
    assertOurCall(rec, call, ctx);
    const gas = await gasFor(account as Address, call);
    setPhase("wallet");
    try {
      const hash = await sendOurCall(walletOrError(), rec, account as Address, call, ctx, gas);
      setPhase("network");
      setSent({ hash, what, result: "waiting" });
      for (let i = 0; i < 60; i++) {
        await new Promise((r) => setTimeout(r, 2000));
        const r = await receiptOf(hash);
        if (r) {
          setSent({ hash, what, result: r.status, block: r.block });
          await readAll(r.block);
          return { hash, result: r.status };
        }
      }
      setSent({ hash, what, result: "unknown" });
      return { hash, result: "unknown" };
    } finally {
      setPhase(null);
    }
  };

  const buyTyped = buyAmount(buyText);
  const step = reads && reads.flEthHeld !== null && reads.routerAllowance !== null && buyTyped !== null && buyTyped > 0n
    ? buyStep({ flEthHeld: reads.flEthHeld, routerAllowance: reads.routerAllowance, amount: buyTyped })
    : null;
  const buyBlock = buyBlocker({ busy, account, typed: buyTyped, eth: reads?.eth ?? null, step });
  // One press sends the next call. The pool's price is read at the head when Buy is pressed, so its limit is 1% past the price of now; the
  // wrap and the approval are planned from the same reading (the approval is checked against the buy it is for).
  const buyNext = run(async () => {
    if (!canBuy || !offer || !account || !reads || buyTyped === null || buyTyped === 0n || step === null || buyBlock !== null) throw new Error(buyBlock ?? "Type how much ETH to buy with first.");
    const floorDecimals = reads.floorCoin.decimals;
    const h = await head();
    const s0 = await slot0Of(rec.poolManager as Address, poolIdOf(offer.key), h.value.number);
    const x = buyCalls(rec, offer, flEth as Address, buyTyped, s0.value.sqrtPriceX96, pr.check, code);
    if (step === "wrap") return void (await send(x.wrap.call, x.wrap.ctx, "Wrap into flETH"));
    if (step === "approve") return void (await send(x.approve.call, x.approve.ctx, "Approval of flETH to the swap router"));
    const r = await send(x.buy.call, x.buy.ctx, "Buy");
    if (r.result !== "success") return;
    // what the buy brought, from its own receipt: exactly that goes in the Sell box
    const after = await afterBuy(r.hash, offer.floorToken, account as Address, floorDecimals);
    setBought(after.bought);
    setAmount(after.sellText);
  });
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
            the flETH to ETH and sells that ETH for dollars in a pool of the hook, in one transaction, so the sale pays this pool&apos;s providers like any swap.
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
          {canBuy && (
            <div className="stack">
              <h3>Buy the floor token first</h3>
              <p>
                Three calls from your wallet, one for each press: wrap exactly the ETH you type into NFTX&apos;s flETH, let the swap router take exactly
                that flETH, then buy {reads?.floorCoin.symbol ?? "the floor token"} with it in NFTX&apos;s own pool ({offer.label}). The buy&apos;s price
                limit is 1% past the pool&apos;s price when you press it, so a price that moved further stops it. What the buy brings is put in the Sell box
                below.
              </p>
              <label className="field">
                ETH to buy with
                <input inputMode="decimal" value={buyText} onChange={(e) => setBuyText(e.target.value)} disabled={busy} />
              </label>
              {reads && reads.eth !== null && reads.flEthHeld !== null && (
                <dl className="facts">
                  <dt>Your wallet holds</dt>
                  <dd className="num">
                    {formatUnitsExact(reads.eth, 18)} ETH and {formatUnitsExact(reads.flEthHeld, 18)} flETH (block {reads.block.toString()})
                  </dd>
                </dl>
              )}
              <button type="button" onClick={buyNext} disabled={busy || buyBlock !== null} aria-busy={busy}>
                {busyLabel(phase) ?? (step ? buyLabel(step, buyText.trim(), reads?.floorCoin.symbol ?? "the floor token") : "Buy")}
              </button>
              {buyBlock && <p className="hint">{buyBlock}</p>}
              {bought && reads && (
                <p role="status">
                  Bought {shown(bought.amount, reads.floorCoin)} in block {bought.block.toString()}: the Sell box below now holds exactly that.
                </p>
              )}
            </div>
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
