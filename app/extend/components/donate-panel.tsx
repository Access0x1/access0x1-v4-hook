"use client";

// DONATE ON THE POOL PAGE (plan 13 part M3c): the tip jar's donate gives both of a Mandate pool's coins, in any amounts, to the liquidity in
// range at that moment, with the PoolManager's donate; the range earns it like a swap fee, and nothing comes back to the giver. It needs no
// draw: a jar with no coordinator still takes donations. Nothing of it is shown or pressable until every part R contract the record names
// was checked on the chain at one block (use-partr.ts), and extend/calls.ts refuses the donation and its approvals without that check.

import { useEffect, useState } from "react";
import { type Address, type Hex } from "viem";
import { Banner } from "../../components/kit/banner";
import { buildApprove, buildDonate, builderCode, type Built, type Context } from "../calls";
import { NETWORK, type MandateRecord, type PoolKey } from "../deployment";
import { allowanceOf, balanceOf, head, isNative, receiptOf } from "../lens";
import { formatUnitsExact, parseUnitsExact } from "../shares";
import { busyLabel, useAccount, useRunner, type Phase } from "../use-account";
import { partRSentence, usePartR, type PartRState } from "../use-partr";
import { sendOurCall, walletOrError } from "../wallet";
import { WalletLine } from "./frame";

type Coin = { address: Address; symbol: string; decimals: number };
/** What the wallet holds of each coin and has approved to the jar, at one block; the allowance is null for the network's own coin. */
type Held = { block: bigint; balance: [bigint, bigint]; allowance: [bigint | null, bigint | null] };

/** The panel's sentence: the record check's, or that this network's record names no jar. */
export function donateSentence(s: PartRState, rec: MandateRecord): { live: boolean; tone: "info" | "warn"; words: string } {
  // nothing of its own is named here: said at once, with nothing to wait for (the record check reads only what is named)
  if (rec.tipJar === null) return { live: false, tone: "info", words: `Not on ${rec.chainName} yet: this network's record names no tip jar, so there is nothing to press here.` };
  const c = partRSentence(s, rec.chainName);
  if (!c.live) return c;
  return c;
}

/** The approvals a donation needs: one per token side it takes something of (never the network's own coin), each for exactly that side's
 *  amount, to the jar, checked against the donation itself. */
export function donateApprovals(rec: MandateRecord, key: PoolKey, amounts: [bigint, bigint], code: string | null): { side: 0 | 1; call: Built; forCall: Built }[] {
  const forCall = buildDonate(rec, key, { amount0: amounts[0], amount1: amounts[1] }, code);
  const sides: { side: 0 | 1; coin: Address; amount: bigint }[] = [
    { side: 0, coin: key.currency0, amount: amounts[0] },
    { side: 1, coin: key.currency1, amount: amounts[1] },
  ];
  return sides.filter((s) => s.amount > 0n && !isNative(s.coin)).map((s) => ({ side: s.side, call: buildApprove(rec, s.coin, s.amount, code, "tipJar"), forCall }));
}

/** Why Donate cannot be pressed, the first missing thing only; null when it can (or a request is open). */
export function donateBlocker(s: { busy: boolean; account: string | null; amounts: [bigint | null, bigint | null]; held: Held | null; needsApproval: boolean }): string | null {
  if (s.busy) return null;
  if (!s.account) return "Connect your wallet first.";
  const [a0, a1] = s.amounts;
  if (a0 === null || a1 === null) return "That is not an amount: type a plain number, with no more decimals than the coin has (0 or empty for none).";
  if (a0 === 0n && a1 === 0n) return "Type how much of either coin to give.";
  if (!s.held) return "Reading what your wallet holds…";
  if (a0 > s.held.balance[0] || a1 > s.held.balance[1]) return "That is more than your wallet holds.";
  if (s.needsApproval) return "Approve exactly these amounts to the jar first.";
  return null;
}

/** An empty box is nothing of that coin; anything else must be an exact amount. */
export const boxAmount = (text: string, decimals: number): bigint | null => (text.trim() === "" ? 0n : parseUnitsExact(text, decimals));

export function DonatePanel({ rec, poolKey, coins }: { rec: MandateRecord; poolKey: PoolKey; coins: [Coin, Coin] }) {
  const pr = usePartR(rec);
  const sentence = donateSentence(pr, rec);
  const on = sentence.live && rec.tipJar !== null;
  const jar = rec.tipJar?.address as Address;
  const { account, connect, problem: connectProblem } = useAccount(rec);
  const { problem, busy, run } = useRunner();
  const [phase, setPhase] = useState<Phase>(null);
  const [text, setText] = useState<[string, string]>(["", ""]);
  const [held, setHeld] = useState<Held | null>(null);
  const [sent, setSent] = useState<{ hash: Hex; what: string; result: "waiting" | "success" | "reverted" | "unknown"; block?: bigint } | null>(null);
  const code = builderCode();

  /** What the wallet holds of both coins and has approved to the jar, at one block (never older than `atLeast`). */
  const readHeld = async (atLeast = 0n) => {
    if (!account) return setHeld(null);
    const h = (await head()).value.number;
    const block = h > atLeast ? h : atLeast;
    const who = account as Address;
    const [b0, b1, a0, a1] = await Promise.all([
      balanceOf(coins[0].address, who, block),
      balanceOf(coins[1].address, who, block),
      isNative(coins[0].address) ? null : allowanceOf(coins[0].address, who, jar, block),
      isNative(coins[1].address) ? null : allowanceOf(coins[1].address, who, jar, block),
    ]);
    setHeld({ block, balance: [b0.value, b1.value], allowance: [a0?.value ?? null, a1?.value ?? null] });
  };
  const read = run(async () => {
    setPhase("reading");
    try {
      await readHeld();
    } finally {
      setPhase(null);
    }
  });

  // Read once the check passed, and again when the wallet changes.
  useEffect(() => {
    if (on) read();
    // Only these start a read: `read` is a new function every render, and the runner starts nothing while one is open.
  }, [on, account]);

  const amounts: [bigint | null, bigint | null] = [boxAmount(text[0], coins[0].decimals), boxAmount(text[1], coins[1].decimals)];
  const exact = amounts[0] !== null && amounts[1] !== null ? ([amounts[0], amounts[1]] as [bigint, bigint]) : null;
  const approvals = on && exact && (exact[0] > 0n || exact[1] > 0n) ? donateApprovals(rec, poolKey, exact, code) : [];
  const missing = approvals.filter((x) => (held?.allowance[x.side] ?? 0n) < (exact as [bigint, bigint])[x.side]);
  const blocker = donateBlocker({ busy, account, amounts, held, needsApproval: missing.length > 0 });
  const shown = (v: bigint, side: 0 | 1) => `${formatUnitsExact(v, coins[side].decimals)} ${coins[side].symbol}`;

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
          await readHeld(r.block);
          return;
        }
      }
      setSent({ hash, what, result: "unknown" });
    } finally {
      setPhase(null);
    }
  };
  const approve = (x: (typeof approvals)[number]) =>
    run(async () => send(x.call, { partR: pr.check, spender: "tipJar", forCall: x.forCall }, `Approval of ${coins[x.side].symbol}`))();
  const donate = run(async () => {
    if (!exact || blocker !== null) throw new Error(blocker ?? "Type the amounts first.");
    await send(buildDonate(rec, poolKey, { amount0: exact[0], amount1: exact[1] }, code), { partR: pr.check }, "Donation");
  });

  return (
    <div className="panel stack">
      <h2>Donate to this pool</h2>
      <Banner tone={sentence.tone}>{sentence.words}</Banner>
      {on && (
        <>
          <p>
            A donation is added at once to the fees of the liquidity in range (the PoolManager&apos;s donate). In a Mandate pool that liquidity is the hook&apos;s range,
            so the pool earns it like a swap fee. Nothing comes back to you.
          </p>
          <WalletLine account={account} chainName={rec.chainName} live={on} connect={connect} />
          {([0, 1] as const).map((side) => (
            <label key={side} className="field">
              Amount of {coins[side].symbol}
              <input
                inputMode="decimal"
                value={text[side]}
                onChange={(e) => setText(side === 0 ? [e.target.value, text[1]] : [text[0], e.target.value])}
                disabled={busy}
              />
            </label>
          ))}
          {held && (
            <dl className="facts">
              <dt>Your wallet holds</dt>
              <dd className="num">
                {shown(held.balance[0], 0)}, {shown(held.balance[1], 1)} (block {held.block.toString()})
              </dd>
            </dl>
          )}
          {held &&
            missing.map((x) => (
              <button key={`approve-${x.side}`} type="button" onClick={() => approve(x)} disabled={busy}>
                {`Approve exactly ${shown((exact as [bigint, bigint])[x.side], x.side)} to the jar`}
              </button>
            ))}
          <button type="button" onClick={donate} disabled={busy || blocker !== null} aria-busy={busy}>
            {busyLabel(phase) ?? "Donate"}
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
