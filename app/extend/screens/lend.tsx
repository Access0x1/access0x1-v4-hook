"use client";

// LEND AND BRING: lend USDG (or any coin the gate routes to USDG) to StockLend's pot and earn what borrowers pay; or bring a
// token to its pool on the hook on Uniswap with USDG borrowed from the pot, and leave with both whenever you like. It runs on Ethereum Sepolia and
// Robinhood Chain testnet (test coins, the end-to-end test of 11-30) and on Robinhood Chain itself, real money (owner 2026-12-05). Every number is read from the
// chosen network at one block (extend/lens.ts lendReadOf); every call passes extend/calls.ts assertLendCall and is run first on the chain
// from the person's own account (lens.ts previewLend, rehearseLend) before the wallet is asked; a minimum the call carries comes from that
// run, never from a typed guess.

import { useEffect, useRef, useState } from "react";
import { type Address, type Hex } from "viem";
import { Banner } from "../../components/kit/banner";
import { PageFrame } from "../components/frame";
import { LEND_REAL, lend as records, type LendCoin, type LendPool, type LendRecord } from "../deployment";
import {
  bringSteps,
  startSteps,
  stakeSteps,
  unstakeSteps,
  claimStakeSteps,
  splitPotSteps,
  ZERO,
  deadlineFrom,
  exitSteps,
  floorOf,
  lendRefusalWords,
  lendSteps,
  newestOnly,
  percentOf,
  repaySteps,
  sendLendSteps,
  sharesForAmount,
  valueOfShares,
  withdrawSteps,
  type LendStep,
  idleWords,
} from "../lend";
import { lendHead, lendReadOf, lendReceiptOf, previewLend, previewLendExit, rehearseLend, type LendPosition, type LendRead } from "../lens";
import { formatAbout, formatUnitsExact, parseUnitsExact } from "../shares";
import { autoAccount, problemOf, useRunner } from "../use-account";
import { batchSupport, connectToLend, injected, walletOrError } from "../wallet";

const now = () => Date.now() / 1000;

export function LendPage({ recs = records }: { recs?: LendRecord[] }) {
  return (
    <PageFrame
      netSwitch={false}
      title="Lend and bring"
      lead="Lend dollars to the pot and earn what borrowers pay, or bring a token to its pool on the hook on Uniswap with dollars borrowed from the pot. On Robinhood Chain the coins are real money; on the two test networks they have none."
    >
      {recs.length ? <LendBody recs={recs} /> : <Banner tone="info">No network is set up for lending yet.</Banner>}
    </PageFrame>
  );
}

function LendBody({ recs }: { recs: LendRecord[] }) {
  const [net, setNet] = useState(0);
  const rec = recs[net]!;
  const [account, setAccount] = useState<Address | null>(null);
  const [read, setRead] = useState<{ value: LendRead; block: bigint } | null>(null);
  const [readProblem, setReadProblem] = useState<string | null>(null);
  const [canBatch, setCanBatch] = useState(false);
  const [coinAt, setCoinAt] = useState(0);
  const [amount, setAmount] = useState("");
  const [out, setOut] = useState("");
  const [poolAt, setPoolAt] = useState(0);
  const [startAt, setStartAt] = useState(0);
  const [startWith, setStartWith] = useState<Address | null>(null); // null: the stock itself
  const [startIn, setStartIn] = useState("");
  const [stakeIn, setStakeIn] = useState("");
  const [bringIn, setBringIn] = useState("");
  const [borrowIn, setBorrowIn] = useState("");
  const [repayIn, setRepayIn] = useState<Record<string, string>>({});
  const [phase, setPhase] = useState<string | null>(null);
  const [done, setDone] = useState<{ what: string; hash: Hex; block: bigint } | null>(null);
  const { problem, busy, run } = useRunner();
  const reads = useRef(newestOnly());

  const lendCoins: LendCoin[] = [rec.usdg, ...rec.coins];
  const coin = lendCoins[coinAt] ?? rec.usdg;

  // the test badge follows the network chosen here, not the address: Robinhood Chain is real money, the two testnets are not
  useEffect(() => {
    const h = document.documentElement;
    if (LEND_REAL.includes(rec.chainId)) h.removeAttribute("data-net-test");
    else h.setAttribute("data-net-test", "");
  }, [net]);

  useEffect(() => {
    setAccount(null);
    setRead(null);
    setCoinAt(0);
    setPoolAt(0);
    setStartAt(0);
    const w = injected();
    if (!w) return;
    let gone = false;
    void autoAccount(w, { chainId: rec.chainId }).then((a) => !gone && setAccount(a), () => undefined);
    return () => {
      gone = true;
    };
  }, [net]);

  useEffect(() => {
    setCanBatch(false);
    const w = injected();
    if (!w || !account) return;
    let gone = false;
    void batchSupport(w, account, rec.chainId).then((s) => !gone && setCanBatch(s !== null));
    return () => {
      gone = true;
    };
  }, [account, net]);

  const readAll = async () => {
    const ticket = reads.current.begin();
    setReadProblem(null);
    try {
      const h = await lendHead(rec);
      const r = await lendReadOf(rec, account, h.value.number);
      if (reads.current.current(ticket)) setRead({ value: r.value, block: h.value.number });
    } catch (e) {
      if (reads.current.current(ticket)) setReadProblem(`${rec.chainName} did not answer: ${problemOf(e)} Press Read again.`);
    }
  };
  useEffect(() => {
    void readAll();
    // a new account or network starts a read; readAll is a new function every render
  }, [account, net]);

  const r = read?.value ?? null;
  const mine = r?.mine ?? null;
  // the record lists every stock's pool; the hook's own settings, read at the same block, say which are open (BRING) and which are not (START)
  const openPools = r ? rec.pools.filter((_, i) => r.open[i]) : [];
  const closedPools = r ? rec.pools.filter((_, i) => !r.open[i]) : [];
  const pool: LendPool | null = openPools[poolAt] ?? null;
  const startPool: LendPool | null = closedPools[startAt] ?? null;
  // open on a stock the wallet already holds, once the wallet is read
  const heldStockAt = mine ? closedPools.findIndex((p) => (mine.pools.find((h) => h.coin === p.stock.address)?.balance ?? 0n) > 0n) : -1;
  useEffect(() => {
    if (heldStockAt > 0 && startAt === 0) setStartAt(heldStockAt);
  }, [heldStockAt]);
  const usdgRaw = (raw: bigint) => `${formatAbout(raw, rec.usdg.decimals, 2)} USDG`;
  const holdingOf = (c: LendCoin) =>
    c.address === rec.usdg.address ? mine?.usdg : mine?.coins.find((h) => h.coin === c.address) ?? mine?.pools.find((h) => h.coin === c.address);

  // LEND
  const amountRaw = amount.trim() === "" ? 0n : parseUnitsExact(amount, coin.decimals);
  const coinHeld = holdingOf(coin)?.balance ?? 0n;
  const lendProblem =
    amountRaw === null ? "Type the amount as a plain number." : mine && amountRaw > coinHeld ? `Your wallet holds ${formatUnitsExact(coinHeld, coin.decimals)} ${coin.symbol}: lend that or less.` : null;
  const lendReady = account !== null && r !== null && lendProblem === null && (amountRaw ?? 0n) > 0n;
  const lendIdle = account !== null && lendProblem === null ? idleWords({ act: "lend", symbol: coin.symbol, chainName: rec.chainName, held: mine ? coinHeld : null, typed: amountRaw ?? 0n }) : null;

  // WITHDRAW
  const myValue = r && mine ? valueOfShares(mine.lendShares, r.totalAssets, r.totalSupply) : 0n;
  const outRaw = out.trim() === "" ? 0n : parseUnitsExact(out, rec.usdg.decimals);
  const outShares = r && mine && outRaw ? sharesForAmount(outRaw, r.totalAssets, r.totalSupply, mine.lendShares) : 0n;
  const outProblem =
    outRaw === null
      ? "Type the amount as a plain number."
      : r && outRaw > myValue
        ? `Your lend shares are worth about ${usdgRaw(myValue)}: take that or less.`
        : r && outRaw > r.cash
          ? `The pot holds ${usdgRaw(r.cash)} in cash right now (the rest is lent out): take that or less.`
          : null;

  // BRING
  const stockRaw = pool && bringIn.trim() !== "" ? parseUnitsExact(bringIn, pool.stock.decimals) : 0n;
  const borrowRaw = borrowIn.trim() === "" ? 0n : parseUnitsExact(borrowIn, rec.usdg.decimals);
  const stockHeld = pool ? (holdingOf(pool.stock)?.balance ?? 0n) : 0n;
  const bringProblem =
    stockRaw === null || borrowRaw === null
      ? "Type the amounts as plain numbers."
      : pool && mine && stockRaw > stockHeld
        ? `Your wallet holds ${formatUnitsExact(stockHeld, pool.stock.decimals)} ${pool.stock.symbol}: bring that or less.`
        : r && borrowRaw > r.cash
          ? `The pot holds ${usdgRaw(r.cash)} in cash to lend right now: borrow that or less.`
          : null;
  const bringIdle =
    account !== null && pool && bringProblem === null ? idleWords({ act: "bring", symbol: pool.stock.symbol, chainName: rec.chainName, held: mine ? stockHeld : null, typed: stockRaw ?? 0n }) : null;
  const outIdle = r && mine && outProblem === null ? idleWords({ act: "withdraw", symbol: rec.usdg.symbol, chainName: rec.chainName, held: mine.lendShares, typed: outRaw ?? 0n }) : null;

  // START: paid in any token the wallet holds that the gate routes (the stock itself first, then USDG, then the rest); ETH is not taken
  const payable: LendCoin[] = startPool
    ? [startPool.stock, rec.usdg, ...rec.coins.filter((c) => c.address !== ZERO && c.address !== startPool.stock.address && c.address !== rec.usdg.address)]
    : [];
  const heldOf = (c: LendCoin) => (c.address === rec.usdg.address ? mine?.usdg.balance : (mine?.pools.find((h) => h.coin === c.address) ?? mine?.coins.find((h) => h.coin === c.address))?.balance) ?? 0n;
  const payChoices = mine ? payable.filter((c, i) => i === 0 || heldOf(c) > 0n) : payable.slice(0, 2);
  const startCoin: LendCoin | null = startPool ? (payChoices.find((c) => c.address === startWith) ?? startPool.stock) : null;
  const startRaw = startCoin && startIn.trim() !== "" ? parseUnitsExact(startIn, startCoin.decimals) : 0n;
  const startHeld = startCoin ? heldOf(startCoin) : 0n;
  const startProblem =
    startRaw === null
      ? "Type the amount as a plain number."
      : startCoin && mine && startRaw > startHeld
        ? `Your wallet holds ${formatUnitsExact(startHeld, startCoin.decimals)} ${startCoin.symbol}: put in that or less.`
        : null;

  // STAKE: typed in USDG of lend shares; turned into shares at the pot's own rate, never more than the wallet holds
  const stakeRaw = stakeIn.trim() === "" ? 0n : parseUnitsExact(stakeIn, rec.usdg.decimals);
  const stakeShares = r && mine && stakeRaw ? sharesForAmount(stakeRaw, r.totalAssets, r.totalSupply, mine.lendShares) : 0n;
  const stakeProblem = stakeRaw === null ? "Type the amount as a plain number." : r && mine && stakeRaw > myValue ? `Your lend shares are worth about ${usdgRaw(myValue)}: stake that or less.` : null;
  const worth = (shares: bigint) => (r ? usdgRaw(valueOfShares(shares, r.totalAssets, r.totalSupply)) : "…");
  const pct = (bps: number | bigint) => `${Number(bps) / 100}%`;
  const short = (a: Address) => `${a.slice(0, 6)}…${a.slice(-4)}`;

  const send = (what: string, steps: LendStep[]) =>
    sendLendSteps(
      {
        provider: walletOrError(),
        rec,
        account: account!,
        canBatch,
        rehearse: (from, calls) => rehearseLend(rec, from, calls),
        receipt: (hash) => lendReceiptOf(rec, hash),
        onPhase: (p, step, of) => setPhase(p === "wallet" ? (of > 1 ? `Step ${step} of ${of}: confirm in your wallet…` : "Confirm in your wallet…") : "Waiting for the network…"),
      },
      steps,
    )
      .finally(() => setPhase(null))
      .then(async (sent) => {
        setDone({ what, hash: sent.hashes.at(-1)!, block: sent.block });
        await readAll();
      });

  /** The calls, first run with the least minimum the table allows, to learn what the contract would give; then built again with half a
   *  percent under that as the real minimum. */
  const learn = async (steps: LendStep[]) => {
    const p = await previewLend(rec, account!, steps.map((s) => s.call));
    if (!p.ok) throw new Error(lendRefusalWords(p));
    return p;
  };

  const connectOr = (f: () => Promise<void>) =>
    run(async () => {
      if (!account) {
        setAccount(await connectToLend(walletOrError(), rec));
        return;
      }
      if (!r || !mine) throw new Error("Wait for the network to be read.");
      setDone(null);
      await f();
    });

  const pressLend = connectOr(async () => {
    const amt = amountRaw ?? 0n;
    const held = holdingOf(coin);
    const base = { coin: coin.address, amount: amt, allowance: held?.allowance ?? 0n, deadline: deadlineFrom(now()) };
    let minUsdg = 0n;
    if (coin.address !== rec.usdg.address) {
      const p = await learn(lendSteps(rec, account!, { ...base, minUsdg: 1n }));
      if (p.ok && p.usdgIn === null) throw new Error("The rehearsal did not say how much USDG would arrive. Nothing was sent.");
      minUsdg = floorOf(p.ok ? p.usdgIn! : 0n);
      if (minUsdg === 0n) throw new Error("That comes to less than one cent of USDG. Nothing was sent: lend more.");
    }
    await send("Lent", lendSteps(rec, account!, { ...base, minUsdg }));
    setAmount("");
  });

  const pressWithdraw = connectOr(async () => {
    await send("Withdrawn", withdrawSteps(rec, account!, outShares));
    setOut("");
  });

  const pressBring = connectOr(async () => {
    if (!pool) throw new Error("No pool to bring to on this network.");
    const held = holdingOf(pool.stock);
    const base = { pool, stockIn: stockRaw ?? 0n, maxBorrow: borrowRaw ?? 0n, allowance: held?.allowance ?? 0n, deadline: deadlineFrom(now()) };
    const p = await learn(bringSteps(rec, account!, { ...base, minShares: 1n }));
    if (!p.ok || !p.brought) throw new Error("The rehearsal did not say how many shares the pool would give. Nothing was sent.");
    await send("Brought", bringSteps(rec, account!, { ...base, minShares: floorOf(p.brought.shares) }));
    setBringIn("");
    setBorrowIn("");
  });

  const pressStart = connectOr(async () => {
    if (!startPool || !startCoin) throw new Error("Every stock's pool on this network is already open.");
    const base = { pool: startPool, tokenIn: startCoin.address, amount: startRaw ?? 0n, deadline: deadlineFrom(now()) };
    const p = await learn(startSteps(rec, account!, { ...base, minShares: 1n }));
    if (!p.ok || p.started === null) throw new Error("The rehearsal did not say how many shares the pool would give. Nothing was sent.");
    await send(`Opened the ${startPool.stock.symbol} pool`, startSteps(rec, account!, { ...base, minShares: floorOf(p.started) }));
    setStartIn("");
  });

  const pressStake = connectOr(async () => {
    await send("Staked", stakeSteps(rec, account!, { shares: stakeShares, allowance: mine!.potAllowance }));
    setStakeIn("");
  });
  const pressUnstake = connectOr(async () => {
    await send("Unstaked", unstakeSteps(rec, account!, mine!.staked));
  });
  const pressClaim = connectOr(async () => {
    await send("Claimed", claimStakeSteps(rec, account!));
  });
  const pressSplit = connectOr(async () => {
    await send("Split", splitPotSteps(rec, account!));
  });

  const pressRepay = (pos: LendPosition) =>
    connectOr(async () => {
      const raw = parseUnitsExact(repayIn[pos.id.toString()] ?? "", rec.usdg.decimals);
      if (!raw) throw new Error("Type the amount to repay as a plain number.");
      await send("Repaid", repaySteps(rec, account!, { id: pos.id, amount: raw > pos.debt ? pos.debt : raw, allowance: mine!.usdg.allowance }));
      setRepayIn((x) => ({ ...x, [pos.id.toString()]: "" }));
    });

  const pressExit = (pos: LendPosition) =>
    connectOr(async () => {
      const deadline = deadlineFrom(now());
      const ex = await previewLendExit(rec, pos.key, pos.shares, deadline, read!.block);
      await send("Exited", exitSteps(rec, account!, { id: pos.id, min0: floorOf(ex.value.out0), min1: floorOf(ex.value.out1), deadline }));
    });

  const label = phase ?? (account ? "Lend" : `Connect wallet on ${rec.chainName}`);
  const tokenOf = (key: { currency0: Address; currency1: Address }) => rec.pools.find((p) => p.key.currency0 === key.currency0 && p.key.currency1 === key.currency1)?.stock ?? null;

  return (
    <>
      <div className="panel stack">
        <label className="field">
          Network
          <select value={net} onChange={(e) => setNet(Number(e.target.value))} disabled={busy}>
            {recs.map((x, i) => (
              <option key={x.chainId} value={i}>
                {LEND_REAL.includes(x.chainId) ? `${x.chainName} (real money)` : `${x.chainName} (test coins)`}
              </option>
            ))}
          </select>
        </label>
        {r && (
          <dl className="facts">
            <dt>The pot</dt>
            <dd className="num">
              {usdgRaw(r.totalAssets)}, of which {usdgRaw(r.cash)} in cash
            </dd>
            <dt>Rate now</dt>
            <dd className="num">{percentOf(r.rateBps)} a year, paid by borrowers; it rises as more of the pot is lent</dd>
            {mine && (
              <>
                <dt>Your lending</dt>
                <dd className="num">about {usdgRaw(myValue)}</dd>
              </>
            )}
            <dt>Read at</dt>
            <dd className="num">block {read!.block.toString()}</dd>
          </dl>
        )}
      </div>

      <div className="panel stack">
        <h2>Lender: lend dollars</h2>
        <p className="muted">Why: your dollars earn the interest borrowers pay, and you can take them back whenever the pot has cash.</p>
        <label className="field">
          With
          <select value={coinAt} onChange={(e) => setCoinAt(Number(e.target.value))} disabled={busy}>
            {lendCoins.map((c, i) => (
              <option key={c.address} value={i}>
                {c.symbol}
                {c.address === rec.usdg.address ? "" : ", swapped to USDG on Uniswap, never far under Chainlink's price"}
              </option>
            ))}
          </select>
        </label>
        <label className="field">
          {coin.symbol} to lend
          <input inputMode="decimal" value={amount} onChange={(e) => setAmount(e.target.value)} disabled={busy} />
        </label>
        {mine && <p className="muted">Your wallet holds {formatAbout(coinHeld, coin.decimals)} {coin.symbol}.</p>}
        {lendProblem && <p className="hint">{lendProblem}</p>}
        {lendIdle && <p className="hint">{lendIdle}</p>}
        <button type="button" data-primary="true" onClick={pressLend} disabled={busy || (account !== null && !lendReady)} aria-busy={busy}>
          {label}
        </button>
      </div>

      {rec.starter && r && closedPools.length > 0 && startPool && (
        <div className="panel stack">
          <h2>Holder: start a stock&apos;s pool</h2>
          <p className="muted">
            Why: a stock with no pool on the hook yet cannot be brought. Anyone may open one: it opens at Chainlink&apos;s price with your first
            deposit, the shares are yours, and every swap through it pays its providers. {openPools.length} of {rec.pools.length} pools are open.
          </p>
          <label className="field">
            Stock
            <select value={startAt} onChange={(e) => { setStartAt(Number(e.target.value)); setStartWith(null); }} disabled={busy}>
              {closedPools.map((p, i) => (
                <option key={p.id} value={i}>
                  {p.stock.symbol} and USDG (not open yet)
                </option>
              ))}
            </select>
          </label>
          <label className="field">
            Pay with
            <select value={startCoin?.address ?? ""} onChange={(e) => setStartWith(e.target.value as Address)} disabled={busy}>
              {payChoices.map((c) => (
                <option key={c.address} value={c.address}>
                  {c.symbol}
                  {mine ? `, you hold ${formatAbout(heldOf(c), c.decimals)}` : ""}
                  {c.address === startPool.stock.address ? " (part is swapped to USDG on Uniswap)" : c.address === rec.usdg.address ? ` (part is swapped to ${startPool.stock.symbol} on Uniswap)` : ` (swapped to ${startPool.stock.symbol} and USDG on Uniswap)`}
                </option>
              ))}
            </select>
          </label>
          <label className="field">
            {startCoin?.symbol} to put in
            <input inputMode="decimal" value={startIn} onChange={(e) => setStartIn(e.target.value)} disabled={busy} />
          </label>
          {mine && startCoin && (
            <p className="muted">
              Your wallet holds {formatAbout(startHeld, startCoin.decimals)} {startCoin.symbol}.
            </p>
          )}
          <p className="muted">Needs Chainlink&apos;s price of the stock to be fresh: stock prices print while US markets trade, Sunday evening to Friday evening, New York time.</p>
          {startProblem && <p className="hint">{startProblem}</p>}
          {!account && <p className="hint">Connect a wallet on {rec.chainName} to start a pool.</p>}
          <button type="button" onClick={pressStart} disabled={busy || !account || startProblem !== null || (startRaw ?? 0n) === 0n} aria-busy={busy}>
            {phase ?? `Start the ${startPool.stock.symbol} pool`}
          </button>
        </div>
      )}

      {r && openPools.length === 0 && rec.pools.length > 0 && (
        <div className="panel stack">
          <h2>Holder: bring a token, borrow against it</h2>
          <p className="muted">No stock&apos;s pool is open on {rec.chainName} yet: start one above, then bring to it here.</p>
        </div>
      )}

      {openPools.length > 0 && pool && (
        <div className="panel stack">
          <h2>Holder: bring a token, borrow against it</h2>
          <p className="muted">Why: you keep your stock and still get dollars. It earns swap fees in its Uniswap pool while you borrow against it.</p>
          <label className="field">
            Pool
            <select value={poolAt} onChange={(e) => setPoolAt(Number(e.target.value))} disabled={busy}>
              {openPools.map((p, i) => (
                <option key={p.id} value={i}>
                  {p.stock.symbol} and USDG
                </option>
              ))}
            </select>
          </label>
          <label className="field">
            {pool.stock.symbol} to bring
            <input inputMode="decimal" value={bringIn} onChange={(e) => setBringIn(e.target.value)} disabled={busy} />
          </label>
          {mine && (
            <p className="muted">
              Your wallet holds {formatAbout(stockHeld, pool.stock.decimals)} {pool.stock.symbol}.
            </p>
          )}
          <label className="field">
            USDG to borrow from the pot, at most
            <input inputMode="decimal" value={borrowIn} onChange={(e) => setBorrowIn(e.target.value)} disabled={busy} />
          </label>
          <p className="muted">
            Both go into the {pool.stock.symbol}/USDG pool of the hook as one position that is yours; what the pool does not take comes back. A new position
            may borrow at most {percentOf(BigInt(rec.openBps))} of its value at Chainlink&apos;s price.
          </p>
          {bringProblem && <p className="hint">{bringProblem}</p>}
          {!account && <p className="hint">Connect a wallet on {rec.chainName} to bring a token.</p>}
          {bringIdle && <p className="hint">{bringIdle}</p>}
          <button type="button" onClick={pressBring} disabled={busy || !account || bringProblem !== null || (stockRaw ?? 0n) === 0n} aria-busy={busy}>
            {phase ?? "Bring"}
          </button>
        </div>
      )}

      {r && mine && (
        <div className="panel stack">
          <h2>Verified humans: stake your lend shares</h2>
          <p className="muted">
            Why: a tenth of the interest fee is streamed over seven days to lenders verified as humans with World ID, in proportion to what they
            stake. Your shares keep earning interest while staked, and you can take them back at any time.
          </p>
          <dl className="facts">
            <dt>You have staked</dt>
            <dd className="num">{worth(mine.staked)}</dd>
            <dt>Streamed to you, to claim</dt>
            <dd className="num">{worth(mine.earned)}</dd>
            <dt>Verified human</dt>
            <dd>{mine.human === null ? "could not be read" : mine.human ? "yes" : "not yet"}</dd>
          </dl>
          {mine.human === false && (
            <p className="hint">
              Only a verified wallet can stake. <a href="../human/">Verify with World ID</a>, then come back.
            </p>
          )}
          <label className="field">
            USDG of your lend shares to stake
            <input inputMode="decimal" value={stakeIn} onChange={(e) => setStakeIn(e.target.value)} disabled={busy} />
          </label>
          {stakeProblem && <p className="hint">{stakeProblem}</p>}
          <div className="row">
            <button type="button" onClick={pressStake} disabled={busy || !account || mine.human !== true || stakeProblem !== null || stakeShares === 0n}>
              {phase ?? "Stake"}
            </button>
            <button type="button" className="ghost" onClick={pressClaim} disabled={busy || mine.earned === 0n}>
              Claim
            </button>
            <button type="button" className="ghost" onClick={pressUnstake} disabled={busy || mine.staked === 0n}>
              Unstake all
            </button>
          </div>
        </div>
      )}

      {r && (
        <details className="panel">
          <summary>
            <h2>Who earns, read from the chain</h2>
          </summary>
          <ul className="stack">
            {r.earnings.poolShareBps !== null && (
              <li>
                Providers of each stock pool started here keep {pct(10_000 - r.earnings.poolShareBps)} of its swap fees; {pct(r.earnings.poolShareBps)} is
                shared: {r.earnings.poolShareTo.map((x) => `${short(x.to)} ${pct(x.bps)}`).join(", ")}. No curator fee: StockStarter is the curator, its fee cap 0.
              </li>
            )}
            <li>
              Lenders keep {pct(10_000n - r.earnings.feeBps)} of the interest borrowers pay; {pct(r.earnings.feeBps)} goes to the LenderPot.
            </li>
            <li>
              The LenderPot gives {r.earnings.owners.map((x) => `${short(x.to)} ${pct(x.bps)}`).join(", ")} of that, and streams the last 10% to verified
              humans who stake: {worth(r.earnings.totalStaked)} staked now, {worth(r.earnings.potHeld)} held for them.
            </li>
            <li>
              Arrived and not yet divided: {worth(r.earnings.unsplit)}.{" "}
              {r.earnings.unsplit > 0n && (
                <button type="button" className="ghost" onClick={pressSplit} disabled={busy || !account}>
                  Divide it now (anyone may)
                </button>
              )}
            </li>
          </ul>
        </details>
      )}

      {mine && mine.positions.length > 0 && (
        <div className="panel stack">
          <h2>Holder: your positions</h2>
          <p className="muted">Leaving repays the debt from the pool. Interest can come to a little more than the pool gives back, so keep a few cents of USDG in your wallet.</p>
          {mine.positions.map((pos) => {
            const t = tokenOf(pos.key);
            return (
              <div key={pos.id.toString()} className="stack">
                <dl className="facts">
                  <dt>Position {pos.id.toString()}</dt>
                  <dd className="num">{t ? `${t.symbol} and USDG` : "a pool of the hook"}</dd>
                  <dt>You owe</dt>
                  <dd className="num">{usdgRaw(pos.debt)}</dd>
                  <dt>Worth</dt>
                  <dd className="num">{pos.value === null ? "not known: Chainlink's price is too old to value it" : usdgRaw(pos.value)}</dd>
                </dl>
                {pos.debt > 0n && (
                  <>
                    <label className="field">
                      USDG to repay
                      <input
                        inputMode="decimal"
                        value={repayIn[pos.id.toString()] ?? ""}
                        onChange={(e) => setRepayIn((x) => ({ ...x, [pos.id.toString()]: e.target.value }))}
                        disabled={busy}
                      />
                    </label>
                    <button type="button" onClick={pressRepay(pos)} disabled={busy} aria-busy={busy}>
                      {phase ?? "Repay"}
                    </button>
                  </>
                )}
                <button type="button" className="ghost" onClick={pressExit(pos)} disabled={busy} aria-busy={busy}>
                  {phase ?? "Exit: repay from the pool and take the rest"}
                </button>
              </div>
            );
          })}
        </div>
      )}

      {mine && mine.lendShares > 0n && (
        <div className="panel stack">
          <h2>Lender: take dollars back</h2>
          <p className="muted">Why: your dollars and what they earned come back to your wallet, any time the pot has cash.</p>
          <label className="field">
            USDG to take out
            <input inputMode="decimal" value={out} onChange={(e) => setOut(e.target.value)} disabled={busy} />
          </label>
          {r && (
            <button
              type="button"
              className="ghost"
              onClick={() => setOut(formatUnitsExact(myValue < r.cash ? myValue : r.cash, rec.usdg.decimals))}
              disabled={busy}
            >
              All I can take now
            </button>
          )}
          {outProblem && <p className="hint">{outProblem}</p>}
          {outIdle && <p className="hint">{outIdle}</p>}
          <button type="button" onClick={pressWithdraw} disabled={busy || outProblem !== null || outShares === 0n} aria-busy={busy}>
            {phase ?? "Withdraw"}
          </button>
        </div>
      )}

      {done && (
        <p role="status">
          {done.what} in block {done.block.toString()}.{" "}
          <a href={`${rec.explorer}/tx/${done.hash}`} target="_blank" rel="noreferrer">
            Open it on the explorer
          </a>
          .
        </p>
      )}
      <p className="muted">
        {account ? (
          <>
            Connected: <code>{account}</code> on {rec.chainName}
          </>
        ) : (
          "No wallet connected."
        )}{" "}
        {LEND_REAL.includes(rec.chainId)
          ? "Real money: what you lend is USDG you hold on Robinhood Chain; the page never gives or buys any."
          : "Get test coins from the networks' faucets; the page never gives or buys any."}
      </p>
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
