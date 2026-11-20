"use client";

// THE EXIT PAGE (LEAVE): a provider takes their money out with their own wallet and nothing else. It needs no server (it is part of the static
// export), no price (the hook's exit reads none, and this page reads none: extend/tests/gates.test.ts fails the build if it ever does), and
// no gate (there is no gate on an exit in the hook, and there is none here). It reads three things through the one read client: the
// holder's shares, the pool's total shares, and what the hook's own exit returns when run as a read from the holder's account. Those two
// amounts become the exit's minimums, so the exit pays at least what was shown, or reverts and the shares stay where they are.

import { useState } from "react";
import { isAddress, type Address, type Hex } from "viem";
import { SampleTag } from "../../components/kit/sample-tag";
import { Banner } from "../../components/kit/banner";
import { buildExit, builderCode, type Built } from "../calls";
import { NETWORK, fullKey, mandate, readable, type MandateRecord, type PoolKey } from "../deployment";
import { head, previewExit, sharesOf, supplyOf, type Reading } from "../lens";
import { poolIdOf } from "../math";
import { SAMPLE_EXIT, SAMPLE_SHARES, SAMPLE_SUPPLY } from "../sample";
import { formatUnitsExact, partOfPool } from "../shares";
import { connectTo, sendOurCall, walletOrError } from "../wallet";
import { BuilderCodeNote, NotDeployed, PageFrame, Source } from "../components/frame";

const DEADLINE_SECONDS = 1200n;

type Reads = { block: bigint; timestamp: bigint; shares: Reading<bigint>; supply: Reading<bigint> };

/** The cast line that does the same exit from a terminal, so leaving never depends on this page either. */
export function castLine(key: PoolKey, shares: bigint, min0: bigint, min1: bigint, to: string, deadline: bigint): string {
  const k = `(${key.currency0},${key.currency1},${key.fee},${key.tickSpacing},${key.hooks})`;
  return `cast send ${key.hooks} "exit((address,address,uint24,int24,address),uint256,uint256,uint256,address,uint256)" "${k}" ${shares} ${min0} ${min1} ${to} ${deadline} --rpc-url ${NETWORK.rpcUrls[0]} --chain ${NETWORK.chainId} --account <your-keystore-name>`;
}

export function ExitPage({ rec = mandate }: { rec?: MandateRecord }) {
  const live = readable(rec);
  const [pool, setPool] = useState(0);
  const [account, setAccount] = useState<Address | null>(null);
  const [reads, setReads] = useState<Reads | null>(null);
  const [amount, setAmount] = useState("");
  const [preview, setPreview] = useState<{ r: Reading<{ out0: bigint; out1: bigint }>; shares: bigint; deadline: bigint } | null>(null);
  const [sent, setSent] = useState<{ hash: Hex; call: Built } | null>(null);
  const [problem, setProblem] = useState<string | null>(null);
  const code = builderCode();

  const entry = rec.pools[pool];
  const key = live && entry ? fullKey(rec, entry.key) : null;
  const poolId = key ? poolIdOf(key) : null;

  const run = (f: () => Promise<void>) => () => {
    setProblem(null);
    f().catch((e: unknown) => setProblem(e instanceof Error ? e.message : String(e)));
  };

  const connect = run(async () => setAccount(await connectTo(walletOrError(), rec)));
  const readShares = run(async () => {
    if (!account || !key || !poolId || !rec.hook) throw new Error("Connect a wallet and pick a pool first.");
    const h = await head();
    const [shares, supply] = await Promise.all([sharesOf(rec.hook, account, poolId, h.value.number), supplyOf(rec.hook, poolId, h.value.number)]);
    setReads({ block: h.value.number, timestamp: h.value.timestamp, shares, supply });
    setAmount(shares.value.toString());
    setPreview(null);
  });
  const showPreview = run(async () => {
    if (!account || !key || !rec.hook || !reads) throw new Error("Read your shares first.");
    const shares = BigInt(amount || "0");
    if (shares <= 0n || shares > reads.shares.value) throw new Error("Choose a number of shares between 1 and what you hold.");
    const h = await head();
    const deadline = h.value.timestamp + DEADLINE_SECONDS;
    setPreview({ r: await previewExit(rec.hook, key, account, shares, deadline, h.value.number), shares, deadline });
  });
  const exit = run(async () => {
    if (!account || !key || !preview) throw new Error("Show what you get first: the exit is sent with exactly those amounts as its minimums.");
    const call = buildExit(rec, key, { shares: preview.shares, min0: preview.r.value.out0, min1: preview.r.value.out1, to: account, deadline: preview.deadline }, code);
    setSent({ hash: await sendOurCall(walletOrError(), rec, account, call), call });
  });

  const shown = live
    ? { shares: reads?.shares.value ?? null, supply: reads?.supply.value ?? null, out: preview?.r.value ?? null }
    : { shares: SAMPLE_SHARES, supply: SAMPLE_SUPPLY, out: SAMPLE_EXIT };

  return (
    <PageFrame
      title="Withdraw my money"
      lead="Take your money out with your own wallet: hand back your shares and get your part of both coins. No exit fee, no waiting, no one's permission, whatever state the pool is in. If the pool's curator has earned a fee on gains so far, it is settled first, the same for everyone."
    >
      <Banner tone="info" title="This page sends nothing until you press Exit">
        Connecting and reading are reads. The only transaction this page can send is the exit below, and only when you press Exit and approve it in your wallet.
      </Banner>
      {!live && <NotDeployed chainName={rec.chainName} />}

      <div className="panel stack">
        <h2>1. Your wallet and your pool</h2>
        <p>
          {account ? (
            <>
              Connected: <code>{account}</code> on {rec.chainName}
            </>
          ) : (
            "No wallet connected."
          )}
        </p>
        <button type="button" onClick={connect} disabled={!live}>
          Connect wallet
        </button>
        {live && rec.pools.length > 0 && (
          <label className="field">
            Pool
            <select value={pool} onChange={(e) => setPool(Number(e.target.value))}>
              {rec.pools.map((p, i) => (
                <option key={p.id} value={i}>
                  {p.label}
                </option>
              ))}
            </select>
          </label>
        )}
        {live && rec.pools.length === 0 && <p>The record lists no pools yet. If you know your pool's key, the terminal line at the bottom works with it.</p>}
      </div>

      <div className="panel stack">
        <h2>2. Your shares</h2>
        {!live && <SampleTag />}
        <dl className="facts">
          <dt>Shares you hold</dt>
          <dd className="num">{shown.shares === null ? "not read yet" : formatUnitsExact(shown.shares, 0)}</dd>
          <dt>All shares of the pool</dt>
          <dd className="num">{shown.supply === null ? "not read yet" : formatUnitsExact(shown.supply, 0)}</dd>
          <dt>Your part of the pool</dt>
          <dd className="num">{shown.shares !== null && shown.supply !== null ? partOfPool(shown.shares, shown.supply).text : "not read yet"}</dd>
        </dl>
        {live ? reads && <Source r={reads.shares} /> : <Source sample />}
        <button type="button" onClick={readShares} disabled={!live || !account}>
          Read my shares
        </button>
        <label className="field">
          Shares to exit
          <input inputMode="numeric" value={live ? amount : SAMPLE_SHARES.toString()} onChange={(e) => setAmount(e.target.value.replace(/\D/g, ""))} disabled={!live || !reads} />
        </label>
      </div>

      <div className="panel stack">
        <h2>3. Exactly what you get</h2>
        {!live && <SampleTag />}
        <dl className="facts">
          <dt>Token0 (smallest units)</dt>
          <dd className="num">{shown.out ? shown.out.out0.toString() : "not read yet"}</dd>
          <dt>Token1 (smallest units)</dt>
          <dd className="num">{shown.out ? shown.out.out1.toString() : "not read yet"}</dd>
        </dl>
        {!live && (
          <p className="muted">
            In whole units at 18 decimals: {formatUnitsExact(SAMPLE_EXIT.out0, 18)} and {formatUnitsExact(SAMPLE_EXIT.out1, 18)}.
          </p>
        )}
        {live ? preview && <Source r={preview.r} /> : <Source sample />}
        <p>
          These are what the hook&apos;s own exit returns when it is run as a read from your account. They are sent as the exit&apos;s minimums: it pays at least these,
          or it reverts (Slippage) and your shares stay yours. If the pool moves before your exit lands, show the amounts again.
        </p>
        <button type="button" onClick={showPreview} disabled={!live || !reads}>
          Show what I get
        </button>
      </div>

      <div className="panel stack">
        <h2>4. Exit</h2>
        <p>No price is read for this: the hook&apos;s exit needs none, and keeps working when the price is old or missing.</p>
        <BuilderCodeNote code={code} />
        <button type="button" data-primary="true" onClick={exit} disabled={!live || !preview}>
          Exit
        </button>
        {sent && (
          <p role="status">
            Your wallet returned transaction <code>{sent.hash}</code>. That is a submission, not yet a result:{" "}
            <a href={`${NETWORK.explorer}/tx/${sent.hash}`} target="_blank" rel="noreferrer">
              open it on the explorer
            </a>{" "}
            and look for status Success and an Exited event.
          </p>
        )}
        {problem && (
          <p role="alert" className="hint" data-kind="error">
            {problem}
          </p>
        )}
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
              The same exit from a terminal, with your own keystore. It carries your shares, the two minimums shown above and the deadline once you pressed Show
              what I get; until then they are 0. Minimums of 0 accept any amount: use them only when no page can read the pool for you.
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
      </details>
    </PageFrame>
  );
}
