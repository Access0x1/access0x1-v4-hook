"use client";

// THE CURATORS PAGE: the curator record of a pool (its settings, fixed at OPEN for ever, and the parts of its book a curator acts on), and the
// two ways the range moves: BY THE RULE (the hook itself, on the first swap of a block) and BY A SIGNED RANGE (the curator signs on the Sign
// page; anyone sends it here). The page checks a signed range against the bounds before anything is sent; the hook checks again.

import { at } from "../components/site";
import { useState } from "react";
import { getAddress, isAddress, isHex, zeroAddress, type Address, type Hex } from "viem";
import { SampleTag } from "../../components/kit/sample-tag";
import { buildSteer, builderCode, type Built } from "../calls";
import { BuilderCodeNote, NotDeployed, PageFrame, Source, WalletLine } from "../components/frame";
import { mandate, type MandateRecord } from "../deployment";
import { pipsToPercent } from "../fee";
import { bounds, inside } from "../math";
import { useAccount, useRunner } from "../use-account";
import { LiveLine } from "../components/live-line";
import { usePool } from "../use-pool";
import { sendOurCall, walletOrError } from "../wallet";
import { formatUnitsExact } from "../shares";

export type SteerCheck = { ok: true; lower: number; upper: number; sender: Address; deadline: bigint; signature: Hex } | { ok: false; problem: string };

export function checkSteer(
  lower: string,
  upper: string,
  deadline: string,
  sender: string,
  signature: string,
  ctx: { widthMin: number; widthMax: number; offsetMax: number; refTick: number | null; spacing: number; now: bigint; account?: Address | null },
): SteerCheck {
  if (!/^-?\d+$/.test(lower.trim()) || !/^-?\d+$/.test(upper.trim())) return { ok: false, problem: "Lower and upper are whole ticks." };
  if (!/^\d+$/.test(deadline.trim())) return { ok: false, problem: "The deadline is a time in unix seconds." };
  const who = sender.trim();
  if (who !== "" && !isAddress(who)) return { ok: false, problem: "The sender is the address the range was signed for, or blank if it names nobody." };
  const named = who === "" ? zeroAddress : getAddress(who);
  if (named !== zeroAddress && ctx.account && named !== getAddress(ctx.account))
    return { ok: false, problem: "This range was signed for another sender: the hook would refuse it from this wallet (NotSender)." };
  const sig = signature.trim();
  if (!isHex(sig) || sig.length < 4 || sig.length % 2 !== 0) return { ok: false, problem: "The signature is the 0x… text the Sign page gave." };
  const l = Number(lower.trim());
  const u = Number(upper.trim());
  const d = BigInt(deadline.trim());
  if (d < ctx.now) return { ok: false, problem: "That deadline has passed: the hook would refuse it (Expired)." };
  if (ctx.refTick === null) return { ok: false, problem: "There is no live price: the hook would refuse any range now." };
  if (!inside(ctx, l, u, ctx.refTick, ctx.spacing)) return { ok: false, problem: "That range is outside the pool's bounds around Chainlink's price: the hook would refuse it (OutOfBounds)." };
  return { ok: true, lower: l, upper: u, sender: named, deadline: d, signature: sig as Hex };
}

export function CuratorsPage({ rec = mandate }: { rec?: MandateRecord }) {
  const { view, status, problem: readProblem, readAt } = usePool(rec, 0);
  const { account, connect, problem: connectProblem } = useAccount(rec);
  const { problem, run } = useRunner();
  const [form, setForm] = useState({ lower: "", upper: "", deadline: "", sender: "", signature: "" });
  const [sent, setSent] = useState<{ hash: Hex; call: Built } | null>(null);
  const code = builderCode();
  const live = status !== "sample";
  const s = view?.settings.value;
  const book = view?.book.value;
  const b = view && view.refTick !== null && s ? bounds(s, view.refTick) : null;
  const check =
    view && s
      ? checkSteer(form.lower, form.upper, form.deadline, form.sender, form.signature, { ...s, refTick: view.refTick, spacing: view.key.tickSpacing, now: view.now.value, account })
      : ({ ok: false, problem: "Nothing read yet." } as const);

  const send = run(async () => {
    if (!account || !view || !check.ok) throw new Error("Connect a wallet and fill in a signed range that passes the check.");
    const call = buildSteer(rec, view.key, { lower: check.lower, upper: check.upper, sender: check.sender, deadline: check.deadline, signature: check.signature }, code);
    setSent({ hash: await sendOurCall(walletOrError(), rec, account, call), call });
  });
  const field = (name: keyof typeof form, label: string) => (
    <label className="field">
      {label}
      <input value={form[name]} onChange={(e) => setForm({ ...form, [name]: e.target.value })} disabled={!live} />
    </label>
  );

  return (
    <PageFrame title="Curators" lead="Who curates a pool, what they agreed to when it opened, and how its range moves: by the rule, or by a range the curator signed.">
      {status === "sample" && <NotDeployed chainName={rec.chainName} />}
      <LiveLine view={view} readAt={readAt} />
      {readProblem && (
        <p role="alert" className="hint" data-kind="error">
          Could not read: {readProblem}
        </p>
      )}
      {view && s && book && (
        <>
          <div className="panel stack">
            <h2>The curator record</h2>
            {view.sample && <SampleTag />}
            <p>Set once when the pool opened, and never changed: the hook has no owner, no pause and no way to edit them.</p>
            <dl className="facts">
              <dt>Curator</dt>
              <dd>
                <code>{s.curator}</code>
              </dd>
              <dt>Curator fee</dt>
              <dd className="num">{(s.feeCapBps / 100).toString()}% of the gain above the high-water mark (feeCapBps {s.feeCapBps}, at most 2,000)</dd>
              <dt>Fee released over</dt>
              <dd className="num">{s.vestPeriod} seconds ({(s.vestPeriod / 86_400).toFixed(2)} days)</dd>
              <dt>Oldest price that counts</dt>
              <dd className="num">{s.maxAge} seconds (maxAge)</dd>
              <dt>Price source</dt>
              <dd>
                <code>{s.source}</code> (on the hook&apos;s approved list when the pool opened)
              </dd>
              <dt>Range width</dt>
              <dd className="num">
                {s.widthMin} to {s.widthMax} ticks
              </dd>
              <dt>Centre at most this far from Chainlink</dt>
              <dd className="num">{s.offsetMax} ticks</dd>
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
              <dd className="num">{book.nonce.toString()}: the next signed range must name it</dd>
              <dt>Last move</dt>
              <dd className="num">block {book.movedBlock.toString()}</dd>
              <dt>High-water mark</dt>
              <dd className="num">{book.marks.hwm.toString()} (1e18 is the value of doing nothing)</dd>
              <dt>Curator fee not yet released</dt>
              <dd className="num">{book.marks.unvested.toString()} shares, until {book.marks.vestEnd.toString()} (unix seconds)</dd>
            </dl>
            <Source r={view.book} sample={view.sample} />
          </div>

          <div className="panel stack">
            <h2>Steer by the rule</h2>
            {view.sample && <SampleTag />}
            <p>
              On the first swap of each block the hook asks the rule: when the range is no longer inside the bounds around Chainlink&apos;s price, it is re-centred on that
              price, keeping its width. If the move fails for any reason the swap goes on with the old range and the hook logs RecentreSkipped with the reason. Nobody
              has to send anything for this.
            </p>
            {b && (
              <p className="num">
                Allowed now: any range of {s.widthMin} to {s.widthMax} ticks whose centre is between {b.centreLow} and {b.centreHigh}. The range now: {book.lower} to{" "}
                {book.upper}.
              </p>
            )}
          </div>

          <div className="panel stack">
            <h2>Steer by a signed range</h2>
            {view.sample && <SampleTag />}
            <p>
              The curator signs a range on the <a href={at("/sign/")}>Sign page</a>, for anyone to send or for one named sender; the hook checks the sender, the signature, the nonce, the deadline, one move per block,
              a live price and the bounds, and uses it once.
            </p>
            <WalletLine account={account} chainName={rec.chainName} live={live} connect={connect} />
            {field("lower", "Lower tick")}
            {field("upper", "Upper tick")}
            {field("deadline", "Deadline (unix seconds)")}
            {field("sender", "Sender the range was signed for (blank if it names nobody)")}
            {field("signature", "Signature (0x…)")}
            {live && !check.ok && <p className="hint">{check.problem}</p>}
            {check.ok && (
              <p>
                Will send: <code>steer(key, {check.lower}, {check.upper}, {check.sender}, {check.deadline.toString()}, signature)</code> to the hook.
              </p>
            )}
            <BuilderCodeNote code={code} />
            <button type="button" data-primary="true" onClick={send} disabled={!live || !account || !check.ok}>
              Send the signed range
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
