"use client";

// THE CURATORS PAGE: the curator record of a pool (its settings, fixed at OPEN for ever, and the parts of its book a curator acts on), and the
// two ways the range moves: BY THE RULE (the hook itself, on the first swap of a block, when the price has left the range) and BY A SIGNED
// WIDTH (the curator signs on the Sign page; anyone sends it here). Either way the hook places the range by what the pool holds (plan 16, D2).
// The page checks a signed width against the bounds before anything is sent; the hook checks again.

import { at } from "../components/site";
import { useState } from "react";
import { getAddress, isAddress, isHex, zeroAddress, type Address, type Hex } from "viem";
import { SampleTag } from "../../components/kit/sample-tag";
import { buildSteer, builderCode, type Built } from "../calls";
import { BuilderCodeNote, PageFrame, ReadState, Source, WalletLine } from "../components/frame";
import { NetA } from "../components/net-link";
import { mandate, type MandateRecord } from "../deployment";
import { pipsToPercent } from "../fee";
import { moveGap, widthAllowed } from "../math";
import { useAccount, useRunner } from "../use-account";
import { LiveLine } from "../components/live-line";
import { usePool } from "../use-pool";
import { sendOurCall, walletOrError } from "../wallet";
import { formatUnitsExact } from "../shares";

export type SteerCheck = { ok: true; width: number; sender: Address; deadline: bigint; signature: Hex } | { ok: false; problem: string };

export function checkSteer(
  width: string,
  deadline: string,
  sender: string,
  signature: string,
  ctx: { widthMin: number; widthMax: number; refTick: number | null; spacing: number; now: bigint; account?: Address | null },
): SteerCheck {
  if (!/^\d+$/.test(width.trim())) return { ok: false, problem: "The width is a whole number of ticks." };
  if (!/^\d+$/.test(deadline.trim())) return { ok: false, problem: "The deadline is a time in unix seconds." };
  const who = sender.trim();
  if (who !== "" && !isAddress(who)) return { ok: false, problem: "The sender is the address the width was signed for, or blank if it names nobody." };
  const named = who === "" ? zeroAddress : getAddress(who);
  if (named !== zeroAddress && ctx.account && named !== getAddress(ctx.account))
    return { ok: false, problem: "This width was signed for another sender: the hook would refuse it from this wallet (NotSender)." };
  const sig = signature.trim();
  if (!isHex(sig) || sig.length < 4 || sig.length % 2 !== 0) return { ok: false, problem: "The signature is the 0x… text the Sign page gave." };
  const w = Number(width.trim());
  const d = BigInt(deadline.trim());
  if (d < ctx.now) return { ok: false, problem: "That deadline has passed: the hook would refuse it (Expired)." };
  if (ctx.refTick === null) return { ok: false, problem: "There is no live price: the hook would refuse any move now (NoPrice)." };
  if (!widthAllowed(ctx, w, ctx.spacing))
    return { ok: false, problem: `That width is not one the pool allows (${ctx.widthMin} to ${ctx.widthMax} ticks, a multiple of ${ctx.spacing}): the hook would refuse it (OutOfBounds).` };
  return { ok: true, width: w, sender: named, deadline: d, signature: sig as Hex };
}

export function CuratorsPage({ rec = mandate }: { rec?: MandateRecord }) {
  const { view, status, problem: readProblem, readAt, live: readsAgain, refresh } = usePool(rec, 0);
  const { account, connect, problem: connectProblem } = useAccount(rec);
  const { problem, run } = useRunner();
  const [form, setForm] = useState({ width: "", deadline: "", sender: "", signature: "" });
  const [sent, setSent] = useState<{ hash: Hex; call: Built } | null>(null);
  const code = builderCode();
  const live = status !== "sample";
  const s = view?.settings.value;
  const book = view?.book.value;
  const gapLimit = view && s ? moveGap(view.key.fee, s.feeBase) : null;
  const gapNow = view && view.refTick !== null ? Math.abs(view.slot0.value.tick - view.refTick) : null;
  const check =
    view && s
      ? checkSteer(form.width, form.deadline, form.sender, form.signature, { ...s, refTick: view.refTick, spacing: view.key.tickSpacing, now: view.now.value, account })
      : ({ ok: false, problem: "Nothing read yet." } as const);

  const send = run(async () => {
    if (!account || !view || !check.ok) throw new Error("Connect a wallet and fill in a signed width that passes the check.");
    const call = buildSteer(rec, view.key, { width: check.width, sender: check.sender, deadline: check.deadline, signature: check.signature }, code);
    setSent({ hash: await sendOurCall(walletOrError(), rec, account, call), call });
  });
  const field = (name: keyof typeof form, label: string) => (
    <label className="field">
      {label}
      <input value={form[name]} onChange={(e) => setForm({ ...form, [name]: e.target.value })} disabled={!live} />
    </label>
  );

  return (
    <PageFrame title="Curators" lead="Who curates a pool, what they agreed to, and how its range moves." reads={{ chain: rec.chainName, now: status === "reading" }}>
      <ReadState status={status} chainName={rec.chainName} problem={readProblem} retry={readsAgain ? refresh : undefined}>
        <LiveLine view={view} readAt={readAt} />
      </ReadState>
      {view && s && book && (
        <>
          <div className="panel stack">
            <h2>The curator record</h2>
            {view.sample && <SampleTag />}
            <p>Set once when the pool opened. No one can change it.</p>
            <dl className="facts">
              <dt>Curator</dt>
              <dd>
                <code>{s.curator}</code>
              </dd>
              <dt>Curator fee</dt>
              <dd className="num">{(s.feeCapBps / 100).toString()}% of the gain above the high-water mark</dd>
              <dt>Range width</dt>
              <dd className="num">
                {s.widthMin} to {s.widthMax} ticks
              </dd>
            </dl>
            <details>
              <summary>The full record</summary>
            <dl className="facts">
              <dt>Curator fee, as stored</dt>
              <dd className="num">feeCapBps {s.feeCapBps}, at most 2000</dd>
              <dt>Fee released over</dt>
              <dd className="num">{s.vestPeriod} seconds ({(s.vestPeriod / 86_400).toFixed(2)} days)</dd>
              <dt>Oldest price that counts</dt>
              <dd className="num">{s.maxAge} seconds (maxAge)</dd>
              <dt>Price source</dt>
              <dd>
                <code>{s.source}</code> (on the hook&apos;s approved list when the pool opened)
              </dd>
              <dt>A join&apos;s price at most this far from Chainlink</dt>
              <dd className="num">{s.offsetMax} ticks (offsetMax)</dd>
              <dt>A move&apos;s price at most this far from Chainlink</dt>
              <dd className="num">{gapLimit} ticks (the base fee in pips / 50)</dd>
              <dt>Capacity</dt>
              <dd className="num">{formatUnitsExact(s.capacity, 0)} shares</dd>
              <dt>Swap fee curve</dt>
              <dd className="num">
                {s.feeCap === 0 ? "none: a fixed fee" : `base ${pipsToPercent(s.feeBase)}, cap ${pipsToPercent(s.feeCap)}, gapSlope ${s.gapSlope}, moveSlope ${s.moveSlope} pips per tick`}
              </dd>
            </dl>
            <Source r={view.settings} sample={view.sample} />
            <dl className="facts">
              <dt>Signing number (nonce)</dt>
              <dd className="num">{book.nonce.toString()}: the next signed width must name it</dd>
              <dt>Last move</dt>
              <dd className="num">block {book.movedBlock.toString()}</dd>
              <dt>High-water mark</dt>
              <dd className="num">{book.marks.hwm.toString()} (1e18 is the value of doing nothing)</dd>
              <dt>Curator fee not yet released</dt>
              <dd className="num">{book.marks.unvested.toString()} shares, until {book.marks.vestEnd.toString()} (unix seconds)</dd>
            </dl>
            <Source r={view.book} sample={view.sample} />
            </details>
          </div>

          <div className="panel stack">
            <h2>The range moves by the rule</h2>
            {view.sample && <SampleTag />}
            <p className="num">
              The range now: {book.lower} to {book.upper} ({book.upper - book.lower} ticks wide).
              {gapNow !== null && ` The pool's price is ${gapNow} ticks from Chainlink's.`}
            </p>
            <details>
              <summary>How the rule moves it</summary>
            <p>
              On the first swap of each block the hook asks the rule. While the price is inside the range, or the range is next to it, nothing moves. When the price
              has left the range by a grid step or more, the hook takes the range out and puts it back at the price with everything the pool holds, keeping its width.
              A pool that floats (no liquidity at its price) is first set to Chainlink&apos;s price by the hook&apos;s own one-unit swap, and the pool&apos;s price
              must be within {gapLimit} ticks of Chainlink&apos;s. A pool that holds one coin is placed on that coin&apos;s side of both prices, with no price check.
              If the move fails for any reason the swap goes on with the old range and the hook logs RecentreSkipped with the reason. With the fee curve on, the fees a move takes out arrive in both coins, so the pool counts as two coins, and the reset is refused (PoolPriceOff) when the asking swap&apos;s limit is at or short of Chainlink&apos;s price, which every arbitrage swap&apos;s limit is: on arbitrage flow alone the range does not move. It moves on a block&apos;s first swap whose limit lies past Chainlink&apos;s price, or by your signed width.
            </p>
            </details>
          </div>

          <div className="panel stack">
            <h2>A width the curator signed</h2>
            {view.sample && <SampleTag />}
            <p>
              The curator signs a width on the <NetA href={at("/sign/")}>Sign page</NetA>; it is sent here.
            </p>
            <details>
              <summary>What the hook checks</summary>
            <p>
              A width is signed for anyone to send or for one named sender; the hook checks the sender, the signature, the nonce, the deadline, one move per block,
              a live price and the width, uses it once, and places the range of that width by what the pool holds. The curator chooses how wide, never where.
            </p>
            </details>
            <WalletLine account={account} chainName={rec.chainName} live={live} connect={connect} />
            {field("width", "Width in ticks")}
            {field("deadline", "Deadline (unix seconds)")}
            {field("sender", "Sender the width was signed for (blank if it names nobody)")}
            {field("signature", "Signature (0x…)")}
            {live && !check.ok && <p className="hint">{check.problem}</p>}
            {check.ok && (
              <p>
                Will send: <code>steer(key, {check.width}, {check.sender}, {check.deadline.toString()}, signature)</code> to the hook.
              </p>
            )}
            <details>
              <summary>Builder code</summary>
              <BuilderCodeNote code={code} />
            </details>
            <button type="button" data-primary="true" onClick={send} disabled={!live || !account || !check.ok}>
              Send the signed width
            </button>
            {sent && (
              <p role="status">
                Your wallet returned transaction <code>{sent.hash}</code>. Check its receipt for status 1 and a Moved event with bySignature true.
              </p>
            )}
            {(problem || connectProblem) && (
              <p role="alert" className="hint" data-kind="error">
                {problem ?? connectProblem}
              </p>
            )}
          </div>
        </>
      )}
    </PageFrame>
  );
}
