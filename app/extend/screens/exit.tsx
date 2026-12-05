"use client";

// THE EXIT PAGE (LEAVE): a provider takes their money out with their own wallet and nothing else. It needs no server (it is part of the static
// export), no price (the hook's exit reads none, and this page reads none: extend/tests/gates.test.ts fails the build if it ever does), and
// no gate (there is no gate on an exit in the hook, and there is none here). It reads, through the one read client: the holder's shares and
// the pool's total at one block, the two coins' names, and what the hook's own exit returns when run as a read from the holder's account.
// Those two amounts become the exit's minimums, so the exit pays at least what was shown, or reverts and the shares stay where they are.
// A wallet the browser already connected is found on load and read at once; a part of the shares is chosen with one press (25%, 50%, 75%,
// All), and what it pays is shown in coins (extend/tests/after-wallet-test.test.ts holds what the live wallet test of 2026-11-21 found).

import { useEffect, useState } from "react";
import { isAddress, type Hex } from "viem";
import { SampleTag } from "../../components/kit/sample-tag";
import { buildExit, builderCode, type Built } from "../calls";
import { NETWORK, fullKey, isTestChain, mandate, readable, type MandateRecord, type PoolKey } from "../deployment";
import { head, holdingOf, previewExit, receiptOf, tokenOf, type Reading } from "../lens";
import { poolIdOf } from "../math";
import { SAMPLE_EXIT, SAMPLE_SHARES, SAMPLE_SUPPLY, SAMPLE_TOKENS } from "../sample";
import { formatUnitsExact, partOfPool } from "../shares";
import { busyLabel, useAccount, useRunner, type Phase } from "../use-account";
import { sendOurCall, walletOrError } from "../wallet";
import { BuilderCodeNote, NetLine, NotDeployed, PageFrame, Source, WalletLine } from "../components/frame";
import { StepTracker } from "../components/step-tracker";
import { useJourney } from "../use-journey";

const DEADLINE_SECONDS = 1200n;

/** What the terminal command's zeros mean where the coins are real: a minimum of 0 lets the exit pay any amount, so on Base,
 *  Unichain or Ethereum the person is told to put their own minimums in before sending it. Said only while the command carries zeros
 *  (`zeros`: no amounts were read yet); once the read filled real minimums there are no zeros to replace. Nothing on the test network. */
export const zeroNote = (test: boolean, chainName: string, zeros: boolean): string =>
  test || !zeros ? "" : ` On ${chainName} the coins are real money: before you send this command, put the least you will accept of each coin in place of the two zeros.`;
const PARTS = [25, 50, 75, 100] as const;

type Coin = { symbol: string; decimals: number };
type Reads = { block: bigint; shares: Reading<bigint>; supply: Reading<bigint>; coin0: Coin; coin1: Coin };
type Preview = { r: Reading<{ out0: bigint; out1: bigint }>; shares: bigint; deadline: bigint };

/** The cast line that does the same exit from a terminal, so leaving never depends on this page either. */
export function castLine(key: PoolKey, shares: bigint, min0: bigint, min1: bigint, to: string, deadline: bigint): string {
  const k = `(${key.currency0},${key.currency1},${key.fee},${key.tickSpacing},${key.hooks})`;
  return `cast send ${key.hooks} "exit((address,address,uint24,int24,address),uint256,uint256,uint256,address,uint256)" "${k}" ${shares} ${min0} ${min1} ${to} ${deadline} --rpc-url ${NETWORK.rpcUrls[0]} --chain ${NETWORK.chainId} --account <your-keystore-name>`;
}

/** A part of what is held, in whole shares, rounded down; 100 is every share. */
export const sharesForPercent = (held: bigint, percent: number): bigint => (held * BigInt(percent)) / 100n;

/** A chosen part of what is held, to the nearest hundredth of a percent: pressing 25% says 25%, though the shares round down. */
export function shareOfHolding(part: bigint, held: bigint): string {
  if (held === 0n) return "0%";
  const hundredths = (part * 10_000n + held / 2n) / held;
  const whole = hundredths / 100n;
  const rest = String(hundredths % 100n).padStart(2, "0").replace(/0+$/, "");
  return rest ? `${whole}.${rest}%` : `${whole}%`;
}

/** Why Exit cannot be pressed yet, the first missing thing only; null when it can (or when nothing is live, or a request is open and the
 *  button already says what it waits for). A dead button with no reason was what a phone showed. */
export function exitBlocker(s: { live: boolean; busy: boolean; account: string | null; held: bigint | null; typed: bigint; previewed: boolean }): string | null {
  if (!s.live || s.busy) return null;
  if (!s.account) return "Connect your wallet first (step 1).";
  if (s.held === null) return "Reading your shares…";
  if (s.held === 0n) return "This wallet holds no shares of this pool: there is nothing to take out.";
  if (s.typed === 0n) return "Choose how much to take out (step 2).";
  if (s.typed > s.held) return "That is more than you hold: choose a smaller part (step 2).";
  if (!s.previewed) return "Reading exactly what you get (step 3)…";
  return null;
}

/** What an exit pays, in each coin's own units: "0.175145 USDC", never a count of smallest units. */
export function exitAmountsText(out: { out0: bigint; out1: bigint }, coin0: Coin, coin1: Coin): [string, string] {
  return [`${formatUnitsExact(out.out0, coin0.decimals)} ${coin0.symbol}`, `${formatUnitsExact(out.out1, coin1.decimals)} ${coin1.symbol}`];
}

export function ExitPage({ rec = mandate }: { rec?: MandateRecord }) {
  const live = readable(rec);
  const [pool, setPool] = useState(0);
  const { account, connect, problem: connectProblem } = useAccount(rec);
  const { problem, busy, run } = useRunner();
  const [phase, setPhase] = useState<Phase>(null);
  const [reads, setReads] = useState<Reads | null>(null);
  const [amount, setAmount] = useState("");
  const [preview, setPreview] = useState<Preview | null>(null);
  const [sent, setSent] = useState<{ hash: Hex; call: Built; result: "waiting" | "success" | "reverted" | "unknown"; block?: bigint } | null>(null);
  const code = builderCode();

  const entry = rec.pools[pool];
  const key = live && entry ? fullKey(rec, entry.key) : null;
  const poolId = key ? poolIdOf(key) : null;

  /** Shares, total and the coins' names at one block (never older than `atLeast`); every share is offered until a part is chosen. */
  const readAll = async (atLeast = 0n) => {
    if (!account || !key || !poolId || !rec.hook) throw new Error("Connect a wallet and pick a pool first.");
    const head_ = (await head()).value.number;
    const block = head_ > atLeast ? head_ : atLeast;
    const [h, c0, c1] = await Promise.all([holdingOf(rec.hook, account, poolId, block), tokenOf(key.currency0, block), tokenOf(key.currency1, block)]);
    setReads({ block, shares: h.shares, supply: h.supply, coin0: c0.value, coin1: c1.value });
    setAmount(h.shares.value > 0n ? h.shares.value.toString() : "");
    setPreview(null);
  };
  const readShares = run(async () => {
    setPhase("reading");
    try {
      await readAll();
    } finally {
      setPhase(null);
    }
  });

  // A connected wallet is read at once, and read again when the account or the pool changes.
  useEffect(() => {
    if (account && poolId) readShares();
    // Only the account and the pool start a read: `readShares` is a new function every render, and the runner starts nothing while one is open.
  }, [account, poolId]);

  const typed = /^\d+$/.test(amount) ? BigInt(amount) : 0n;
  const valid = reads !== null && typed > 0n && typed <= reads.shares.value;

  const showPreview = run(async () => {
    if (!account || !key || !rec.hook || !reads) throw new Error("Read your shares first.");
    if (!valid) throw new Error("Choose a number of shares between 1 and what you hold.");
    const h = await head();
    const deadline = h.value.timestamp + DEADLINE_SECONDS;
    setPreview({ r: await previewExit(rec.hook, key, account, typed, deadline, h.value.number), shares: typed, deadline });
  });

  // What a chosen part pays is read by itself, a moment after the choice settles: no button stands between the choice and the amounts.
  useEffect(() => {
    if (!valid || (preview && preview.shares === typed)) return;
    const t = setTimeout(showPreview, 400);
    return () => clearTimeout(t);
    // The choice and the reading start it; `showPreview` is a new function every render.
  }, [amount, reads?.block]);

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

  const exit = run(async () => {
    if (!account || !key || !preview) throw new Error("Wait for the amounts: the exit is sent with exactly those amounts as its minimums.");
    const call = buildExit(rec, key, { shares: preview.shares, min0: preview.r.value.out0, min1: preview.r.value.out1, to: account, deadline: preview.deadline }, code);
    setPhase("wallet");
    try {
      await follow(await sendOurCall(walletOrError(), rec, account, call), call);
    } finally {
      setPhase(null);
    }
  });

  const shown = live
    ? { shares: reads?.shares.value ?? null, supply: reads?.supply.value ?? null, out: preview && preview.shares === typed ? preview.r.value : null }
    : { shares: SAMPLE_SHARES, supply: SAMPLE_SUPPLY, out: SAMPLE_EXIT };
  const coins: [Coin, Coin] | null = live ? (reads ? [reads.coin0, reads.coin1] : null) : [SAMPLE_TOKENS.token0, SAMPLE_TOKENS.token1];
  const paid = shown.out && coins ? exitAmountsText(shown.out, coins[0], coins[1]) : null;
  const ready = live && !busy && preview !== null && preview.shares === typed;
  const blocker = exitBlocker({ live, busy, account, held: reads?.shares.value ?? null, typed, previewed: preview !== null && preview.shares === typed });
  const left = sent?.call.name === "exit" && sent.result === "success";

  // The path (journey.ts): the wallet, its two balances (read by useJourney) and its shares (this page's own reading when it has one).
  const seen = useJourney(live ? rec.hook : null, account, key ? [key.currency0, key.currency1] : null, poolId, sent?.block ? Number(sent.block) : 0);
  const path = { ...seen, shares: reads ? reads.shares.value : seen.shares };
  const amounts = (i: 0 | 1) => (paid ? paid[i] : phase === "reading" || (valid && !shown.out) ? "reading…" : "not read yet");

  // The one press: under the wallet line until a wallet is connected (it then says why it waits), under the amounts it sends after.
  const press = (
    <button type="button" data-primary="true" onClick={exit} disabled={!ready} aria-busy={busy}>
      {busyLabel(phase) ?? "Exit"}
    </button>
  );

  return (
    <PageFrame
      title="Withdraw my money"
      lead="Your part of both coins: it needs no price, no exit fee, no waiting and no permission."
      reads={{ chain: rec.chainName, now: false }}
    >
      <NetLine />
      {!live && <NotDeployed chainName={rec.chainName} />}
      <StepTracker reads={path} primaryDoes={[5]} />

      <div className="panel stack act-panel">
        <h2>Take money out</h2>
        {!live && <SampleTag />}
        <WalletLine account={account} chainName={rec.chainName} live={live} connect={connect} />
        {!account && press}
        {!account && blocker && <p className="hint">{blocker}</p>}
        {live && rec.pools.length > 1 && (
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
        {live && rec.pools.length === 1 && entry && (
          <p>
            Pool: <strong>{entry.label}</strong>
          </p>
        )}
        {live && rec.pools.length === 0 && <p>The record lists no pools yet. If you know your pool&apos;s key, the terminal line at the bottom works with it.</p>}
        {live && reads && reads.shares.value === 0n && <p>This wallet holds no shares of this pool.</p>}

        <div className="action-row" role="group" aria-label="Part of your shares">
          {PARTS.map((p) => (
            <button
              key={p}
              type="button"
              aria-pressed={reads !== null && typed === sharesForPercent(reads.shares.value, p)}
              onClick={() => reads && setAmount(sharesForPercent(reads.shares.value, p).toString())}
              disabled={!live || !reads || reads.shares.value === 0n || busy}
            >
              {p === 100 ? "All" : `${p}%`}
            </button>
          ))}
        </div>
        {live && reads && typed > 0n && (
          <p className="muted">{valid ? `That is ${shareOfHolding(typed, reads.shares.value)} of your shares.` : "That is more than you hold."}</p>
        )}

        <dl className="facts">
          <dt>{coins ? coins[0].symbol : "First coin"}</dt>
          <dd className="num">{amounts(0)}</dd>
          <dt>{coins ? coins[1].symbol : "Second coin"}</dt>
          <dd className="num">{amounts(1)}</dd>
        </dl>
        {live ? preview && <Source r={preview.r} /> : <Source sample />}

        {account && press}
        {account && blocker && <p className="hint">{blocker}</p>}
        {sent && (
          <p role="status">
            Exit <code>{sent.hash}</code>:{" "}
            {sent.result === "waiting" && "sent, waiting for the network…"}
            {sent.result === "success" && `done in block ${sent.block?.toString()}.`}
            {sent.result === "reverted" && `refused by the chain in block ${sent.block?.toString()}: your shares stay yours, only the network fee was spent.`}
            {sent.result === "unknown" && "not seen yet after two minutes: check it in your wallet before sending again."}{" "}
            <a href={`${NETWORK.explorer}/tx/${sent.hash}`} target="_blank" rel="noreferrer">
              Open it on the explorer
            </a>
            .
          </p>
        )}
        {left && reads && (
          <p role="status">
            Done: your wallet got at least the amounts shown above. You now hold {formatUnitsExact(reads.shares.value, 0)} shares, read at block {reads.block.toString()}.
          </p>
        )}
        {(problem || connectProblem) && (
          <p role="alert" className="hint" data-kind="error">
            {problem ?? connectProblem}
          </p>
        )}

        <details>
          <summary>This page sends nothing until you press Exit</summary>
          <p>Connecting and reading are reads. The only transaction this page can send is the exit above, and only when you press Exit and approve it in your wallet.</p>
        </details>
        <details>
          <summary>Your shares, exactly</summary>
          <dl className="facts">
            <dt>Shares you hold</dt>
            <dd className="num">{shown.shares === null ? "not read yet" : formatUnitsExact(shown.shares, 0)}</dd>
            <dt>All shares of the pool</dt>
            <dd className="num">{shown.supply === null ? "not read yet" : formatUnitsExact(shown.supply, 0)}</dd>
            <dt>Your part of the pool</dt>
            <dd className="num">{shown.shares !== null && shown.supply !== null ? partOfPool(shown.shares, shown.supply).text : "not read yet"}</dd>
          </dl>
          {live ? reads && <Source r={reads.shares} /> : <Source sample />}
          <label className="field">
            Shares to take out (a whole number)
            <input inputMode="numeric" value={live ? amount : SAMPLE_SHARES.toString()} onChange={(e) => setAmount(e.target.value.replace(/\D/g, ""))} disabled={!live || !reads || busy} />
          </label>
          {account && (
            <button type="button" onClick={readShares} disabled={!live || busy}>
              Read again
            </button>
          )}
        </details>
        <details>
          <summary>How the amounts are set</summary>
          <p>
            These are what the hook&apos;s own exit returns when it is run as a read from your account. They are sent as the exit&apos;s minimums: it pays at least these,
            or it reverts (Slippage) and your shares stay yours. If the pool moves before your exit lands, read the amounts again.
          </p>
          <p>No price is read for this: the hook&apos;s exit needs none, and keeps working when the price is old or missing.</p>
          <p>If the pool&apos;s curator has earned a fee on gains so far, it is settled first, the same for everyone.</p>
          {account && (
            <button type="button" onClick={showPreview} disabled={!live || !valid || busy}>
              Read the amounts again
            </button>
          )}
          {account && live && !valid && !busy && reads !== null && (
            <p className="hint">{reads.shares.value === 0n ? "This wallet holds no shares of this pool, so there are no amounts to read." : "Choose how much to take out first: the amounts are read for that part."}</p>
          )}
        </details>
      </div>

      <details className="panel" open={problem !== null}>
        <summary>If this page fails: leave without it</summary>
        <p>Your money does not depend on this page. These are all you need, from any wallet or terminal:</p>
        <dl className="facts">
          <dt>Network</dt>
          <dd>
            {NETWORK.chainName}, chain {NETWORK.chainId}
          </dd>
          <dt>Network addresses</dt>
          <dd>
            <code>{NETWORK.rpcUrls[0]}</code> or <code>{NETWORK.rpcUrls[1]}</code>
          </dd>
          <dt>Explorer</dt>
          <dd>
            <code>{NETWORK.explorer}</code>
          </dd>
          <dt>The hook (where exit is sent)</dt>
          <dd>{key ? <code>{key.hooks}</code> : "not deployed yet"}</dd>
        </dl>
        {key ? (
          <>
            <p>
              The same exit from a terminal, with your own keystore. It carries your shares, the two minimums shown above (in the coins&apos; smallest units) and the
              deadline once the amounts were read; until then they are 0. Minimums of 0 accept any amount: use them only when no page can read the pool for you.
              {zeroNote(isTestChain(rec.chainId), rec.chainName, preview === null)}
            </p>
            <pre>
              {castLine(
                key,
                preview?.shares ?? 0n,
                preview?.r.value.out0 ?? 0n,
                preview?.r.value.out1 ?? 0n,
                account && isAddress(account) ? account : "<your-address>",
                preview?.deadline ?? 0n,
              )}
            </pre>
          </>
        ) : (
          <p className="muted">The terminal line appears here once a pool is deployed and listed; it is never shown with a made-up pool key.</p>
        )}
        <BuilderCodeNote code={code} />
      </details>
    </PageFrame>
  );
}
