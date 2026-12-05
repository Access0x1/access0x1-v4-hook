"use client";

// THE MONEY PAGE: pick a pool, type ONE amount of one coin, and read in plain words what you pay, the most that can be taken, and the shares
// you get. The other coin's amount and the shares are worked out from the pool's own readings the way the hook prices a join (shares.ts
// quoteJoin, checked against a live join's receipt in extend/tests/quote.test.ts). ETH goes with the JOIN itself and the hook sends back, in
// the same transaction, what the shares did not cost; a token needs one approval first, for exactly the maximum shown, to the hook and
// nothing else. One primary action: the next step that is needed, worked out from the wallet's balances and approvals as read, and while a
// request is open it says what it waits for and cannot be pressed again. After a join the page reads everything again at one block and says
// what changed (extend/tests/after-wallet-test.test.ts holds what the live wallet test of 2026-11-21 found).
//
// NOTHING FAILS FROM DRIFT (owner, 2026-11-21: "make it so nothing fails"). The hook lets money in only while the pool is near Chainlink's
// price, and on a test network nobody trades it back when Chainlink moves. When the pool is more than half its limit away, the join first puts
// the price back with one swap whose price limit is Chainlink's (extend/restore.ts), in the same confirmation when the wallet can batch. On
// a press the page reads the pool and the wallet again at the chain's head, builds every call from that reading, and tries the whole list
// against the chain (eth_simulateV1, lens rehearseCalls) before the wallet is asked anything: a list the chain would refuse is never sent.

import { useEffect, useState } from "react";
import type { Address, Hex } from "viem";
import { ChoiceGroup } from "../../components/kit/choice";
import { SampleTag } from "../../components/kit/sample-tag";
import { ShareBar } from "../../components/kit/share";
import { buildApprove, buildJoin, buildRestore, builderCode, paysInEth, type Built, type Context, type RestoreCall } from "../calls";
import { coinWords } from "../coins";
import { BuilderCodeNote, EXIT_HREF, NetLine, PageFrame, ReadState, Source, WalletLine } from "../components/frame";
import { StepTracker, freeCoinLinks } from "../components/step-tracker";
import { FloorSalePanel } from "../components/floor-sale-panel";
import { StockJoinPanel } from "../components/stock-join-panel";
import { PUBLIC_URL } from "../components/site";
import { isTestChain, mandate, stocks, stocksReadable, type MandateRecord, type PoolKey } from "../deployment";
import { allowanceOf, balanceOf, head, holdingOf, receiptOf, rehearseCalls, type Reading, type Rehearsal } from "../lens";
import { joinBlocker, joinBlockerNow, joinInputs, priceAge, ticksAsPercent, type PoolView } from "../pool-view";
import { feeCeiling, restorePlan, restoredInputs, type RestoreSwap } from "../restore";
import { SAMPLE_SHARES } from "../sample";
import { formatAbout, formatUnitsExact, parseUnitsExact, partOfPool, quoteJoin, type JoinQuote } from "../shares";
import { busyLabel, problemOf, useAccount, useRunner, type Phase } from "../use-account";
import { usePool } from "../use-pool";
import { withNet, type NetKey } from "../net";
import { NetA, useLoadNet } from "../components/net-link";
import { LiveLine } from "../components/live-line";
import { Switch } from "../../components/kit/switch";
import { batchOutcome, batchRefused, batchSupport, injected, sendOurBatch, sendOurCall, walletOrError } from "../wallet";

const DEADLINE_SECONDS = 1200n;

/** What goes out when someone shares their join: the pool's pair and what the page is, no amounts (those are theirs to tell). */
export function joinedText(view: PoolView): string {
  return `I just put money into the ${view.token0.value.symbol}/${view.token1.value.symbol} pool on Access0x1 Hook: a Uniswap v4 pool whose range follows Chainlink's price, and I can take it out at any time.`;
}

export type JoinPlan = JoinQuote | { problem: string };

/** One typed amount of one coin, checked and turned into a join: the shares it pays for and the two maxima (shares.ts quoteJoin). With a
 *  swap that puts the price back first, the join is priced as the pool will stand after it (restore.ts restoredInputs). */
export function planJoin(view: PoolView, side: 0 | 1, amount: string, swap: RestoreSwap | null = null): JoinPlan {
  const coin = side === 0 ? view.token0.value : view.token1.value;
  if (!amount.trim()) return { problem: `Type how much ${coin.symbol} to put in.` };
  const typed = parseUnitsExact(amount, coin.decimals);
  if (typed === null) return { problem: `Type a plain amount of ${coin.symbol}, like 0.01, with at most ${coin.decimals} decimals.` };
  const q = quoteJoin(swap ? restoredInputs(view, swap) : joinInputs(view), side, typed);
  if ("problem" in q) return q;
  if (view.supply.value + q.shares > view.settings.value.capacity) return { problem: "That is more than the pool can take: type a smaller amount." };
  return q;
}

/** What the wallet holds and has approved, read at one block. An allowance is null for ETH: it is sent with the call, never approved.
 *  allowR0/allowR1 are the allowances to the record's swap router (null for ETH, or with no router). */
export type WalletState = {
  bal0: Reading<bigint>;
  bal1: Reading<bigint>;
  allow0: Reading<bigint> | null;
  allow1: Reading<bigint> | null;
  allowR0: Reading<bigint> | null;
  allowR1: Reading<bigint> | null;
};
export type BatchStep = "approveR" | "restore" | "approve0" | "approve1" | "join";
export type Step = "read" | "short0" | "short1" | BatchStep;
type Held = { bal0: bigint; bal1: bigint; allow0: bigint | null; allow1: bigint | null; allowR0?: bigint | null; allowR1?: bigint | null };

/** Every call a join still needs, in order, or the coin the wallet holds too little of. The swap that puts the price back goes first, with its
 *  own approval to the router when the coin it puts in is a token (null: ETH, sent with the swap; not read: approve), then the approvals to
 *  the hook, then the join. The wallet must hold the join's most AND the swap's most of the coin the swap puts in (what the swap gives back
 *  is not counted, so the check never lets through a list that runs short). */
export function joinSteps(w: Held, plan: { max0: bigint; max1: bigint }, swap: RestoreSwap | null = null): BatchStep[] | "short0" | "short1" {
  const in0 = swap && swap.zeroForOne ? swap.maxIn : 0n;
  const in1 = swap && !swap.zeroForOne ? swap.maxIn : 0n;
  if (w.bal0 < plan.max0 + in0) return "short0";
  if (w.bal1 < plan.max1 + in1) return "short1";
  const steps: BatchStep[] = [];
  if (swap) {
    const allowR = swap.zeroForOne ? w.allowR0 : w.allowR1;
    if (allowR !== null && (allowR ?? 0n) < swap.maxIn) steps.push("approveR");
    steps.push("restore");
  }
  if (w.allow0 !== null && w.allow0 < plan.max0) steps.push("approve0");
  if (w.allow1 !== null && w.allow1 < plan.max1) steps.push("approve1");
  steps.push("join");
  return steps;
}

/** The next step: read the wallet; then a coin it holds too little of; then the first call still needed. */
export function nextStep(w: Held | null, plan: { max0: bigint; max1: bigint }, swap: RestoreSwap | null = null): Step {
  if (!w) return "read";
  const s = joinSteps(w, plan, swap);
  return typeof s === "string" ? s : s[0];
}

/** Easy sign: every call still needed, to send together as one batch; null when there is nothing to put together (the join alone, the
 *  wallet holds too little, or it was not read yet). extend/tests/easy-sign.test.ts. */
export function batchSteps(w: Held | null, plan: { max0: bigint; max1: bigint }, swap: RestoreSwap | null = null): BatchStep[] | null {
  if (!w) return null;
  const s = joinSteps(w, plan, swap);
  return typeof s === "string" || s.length < 2 ? null : s;
}

/** The pre-flight's refusal in words: which call the chain would refuse, and the hook's reason when the revert carries one. */
export function rehearsalWords(r: Extract<Rehearsal, { ok: false }>, steps: readonly BatchStep[]): string {
  const what: Record<BatchStep, string> = {
    approveR: "the approval for the price swap",
    restore: "the swap that puts the price back",
    approve0: "the approval",
    approve1: "the approval",
    join: "the join",
  };
  const step = steps[r.index];
  const said = r.revert ? problemOf(r.revert) : null;
  if (said && said.startsWith("The hook refused it")) return said;
  return `Tried against the chain first, ${step ? what[step] : "a call"} would be refused${r.message ? ` (${r.message.split("\n")[0]})` : ""}. Nothing was sent: press again for a fresh reading.`;
}

/** What the pre-flight decides before the wallet is asked: null sends, words stop. A node without eth_simulateV1 gives no rehearsal (null)
 *  and does not stop the send (the wallet's own estimate still runs); a rehearsal the chain refused always stops it. */
export function preflightStop(tried: Rehearsal | null, steps: readonly BatchStep[]): string | null {
  return tried && !tried.ok ? rehearsalWords(tried, steps) : null;
}

/** The calls of a join, in the order joinSteps gave, each with what the call guard checks it against (calls.ts assertOurCall): the router
 *  approval and the swap carry the restore plan, the approvals their exact amounts, the join its pool. The money page sends these, and the
 *  fork proof (extend/tests/restore.fork.test.ts) sends the same ones on a copy of the chain. */
export function joinItems(
  rec: MandateRecord,
  key: PoolKey,
  steps: readonly BatchStep[],
  p: { shares: bigint; max0: bigint; max1: bigint },
  fresh: RestoreSwap | null,
  account: Address,
  deadline: bigint,
  code: string | null,
): { call: Built; ctx: Context }[] {
  const r: RestoreCall | undefined = fresh ? { zeroForOne: fresh.zeroForOne, maxIn: fresh.maxIn, limit: fresh.limit } : undefined;
  const join = buildJoin(rec, key, { shares: p.shares, max0: p.max0, max1: p.max1, to: account, deadline }, code);
  return steps.map((s): { call: Built; ctx: Context } => {
    if (s === "approveR" && r) {
      const coin = r.zeroForOne ? key.currency0 : key.currency1;
      return { call: buildApprove(rec, coin, r.maxIn, code, "router"), ctx: { key, exactApproval: r.maxIn, spender: "router", restore: r } };
    }
    if (s === "restore" && r) return { call: buildRestore(rec, key, r, code), ctx: { key, restore: r } };
    if (s === "approve0") return { call: buildApprove(rec, key.currency0, p.max0, code), ctx: { key, exactApproval: p.max0 } };
    if (s === "approve1") return { call: buildApprove(rec, key.currency1, p.max1, code), ctx: { key, exactApproval: p.max1 } };
    return { call: join, ctx: { key } };
  });
}

/** A holder's shares and the pool's total, read at one block (lens holdingOf). */
export type Holding = { shares: Reading<bigint>; supply: Reading<bigint> };

/** Your part of the pool, from two readings of ONE block. The pool view's total is read when the page opens: after a join it is the total
 *  before your shares, and the live test showed 41.8746% for a true 29.5152%. */
export function partHeld(h: Holding): string {
  if (h.shares.block !== h.supply.block) throw new Error("Your shares and the pool's total were read at different blocks.");
  return partOfPool(h.shares.value, h.supply.value).text;
}

/** What an approval to the swap router left: the swap was allowed its most and took only what put the price back. */
export function routerLeftoverText(left: bigint, decimals: number, symbol: string): string | null {
  if (left <= 0n) return null;
  return `${formatUnitsExact(left, decimals)} ${symbol} of your approval to the swap router was not needed and stays approved to it. Only swaps you send yourself can use it (the router takes coins from the account that calls it). To remove it, set it back to 0 in your wallet.`;
}

/** What an approval left after a join: the approval was for the most that could be taken, the join took what the shares cost. */
export function leftoverText(left: bigint, decimals: number, symbol: string): string | null {
  if (left <= 0n) return null;
  return `${formatUnitsExact(left, decimals)} ${symbol} of your approval was not needed and stays approved to the hook until a join uses it. To remove it, set it back to 0 in your wallet.`;
}

const plain = (w: WalletState | null): Held | null =>
  w
    ? { bal0: w.bal0.value, bal1: w.bal1.value, allow0: w.allow0?.value ?? null, allow1: w.allow1?.value ?? null, allowR0: w.allowR0?.value ?? null, allowR1: w.allowR1?.value ?? null }
    : null;
/** The line said when the wallet holds too little of a coin: free test coins only on a test network (the record's own, never this load's
 *  guess); on Base, Unichain or Ethereum the coins are real money and nothing is free. */
export const shortWords = (symbol: string | undefined, rec: { chainId: number }): string =>
  `Your wallet holds too little ${symbol ?? ""} for this amount. ${
    isTestChain(rec.chainId) ? "Type a smaller amount, or get some for free (see “Where to get the coins”)." : "Type a smaller amount, or add some to your wallet first."
  }`;
/** The link of "Share that you joined": the page's address on the network the person joined on (net.ts withNet). */
export const joinedLink = (net: NetKey): string => withNet(PUBLIC_URL, net);
const NO_METHOD = /-32601|method not found|not supported|does not exist|unknown method/i;

function CoinNote({ currency, symbol, chain }: { currency: Address; symbol: string; chain: { chainId: number; chainName: string } }) {
  const c = coinWords(currency, symbol, chain);
  return (
    <li>
      <strong>{c.name}</strong>: {c.what}{" "}
      {c.get.map((l, i) => (
        <span key={l.href}>
          {i > 0 && " or "}
          <a href={l.href} target="_blank" rel="noopener noreferrer">
            {l.label}
          </a>
        </span>
      ))}
    </li>
  );
}

export function MoneyPage({ rec = mandate }: { rec?: MandateRecord }) {
  const [index, setIndex] = useState(0);
  const { view, status, problem: readProblem, readAt, live: readsAgain, refresh } = usePool(rec, index);
  const { account, connect, problem: connectProblem } = useAccount(rec);
  const { problem, busy, run } = useRunner();
  const net = useLoadNet() ?? "test";
  const [held, setHeld] = useState<Holding | null>(null);
  const [phase, setPhase] = useState<Phase>(null);
  const [side, setSide] = useState<0 | 1>(0);
  const [amount, setAmount] = useState("");
  const [wallet, setWallet] = useState<WalletState | null>(null);
  const [sent, setSent] = useState<{ hash: Hex; call: Built; together?: boolean; restored?: boolean; result: "waiting" | "success" | "reverted" | "unknown"; block?: bigint } | null>(null);
  // Easy sign: what the wallet says it can do on this chain (asked without a prompt), and the person's choice, on by default.
  const [canBatch, setCanBatch] = useState<"ready" | "supported" | null>(null);
  const [together, setTogether] = useState(true);
  const code = builderCode();
  const live = status !== "sample";
  const entry = rec.pools[index] ?? null;

  // A new pool: what was read of the wallet for the old one (its coins, its approvals) no longer applies.
  useEffect(() => {
    setWallet(null);
    setSent(null);
    setHeld(null);
  }, [index]);

  const eth0 = view ? paysInEth(view.key) : false;
  const t0 = view?.token0.value;
  const t1 = view?.token1.value;
  // The swap that puts the price back first, when the pool is more than half its limit from Chainlink's (extend/restore.ts).
  const restore = view && !view.sample ? restorePlan(view, rec.swapRouter) : null;
  const swap = restore?.kind === "swap" ? restore.swap : null;
  const plan: JoinPlan = view ? planJoin(view, side, amount, swap) : { problem: "Nothing read yet." };
  const ok = "shares" in plan ? plan : null;
  const step: Step | "type" = ok ? nextStep(plain(wallet), ok, swap) : "type";
  const batchable = canBatch && ok ? batchSteps(plain(wallet), ok, swap) : null;
  const batch = together ? batchable : null;
  const age = view ? priceAge(view) : null;
  // The two rules the hook checks before it takes money (a live price, the pool near it), said before anyone presses (2026-11-21: a join
  // the hook would have refused reached the wallet, which could not work out its fee). A far pool with a swap planned is not blocked.
  const blocked = view && !view.sample ? joinBlocker(view, rec.swapRouter) : null;
  const swapIn = swap ? (swap.zeroForOne ? { coin: view?.key.currency0, eth: eth0 } : { coin: view?.key.currency1, eth: false }) : null;
  const fee = view && swap ? feeCeiling(view) : null;
  const fmt0 = (v: bigint) => `${formatUnitsExact(v, t0?.decimals ?? 18)} ${t0?.symbol ?? ""}`;
  const fmt1 = (v: bigint) => `${formatUnitsExact(v, t1?.decimals ?? 18)} ${t1?.symbol ?? ""}`;
  const about0 = (v: bigint) => `${formatAbout(v, t0?.decimals ?? 18)} ${t0?.symbol ?? ""}`;
  const about1 = (v: bigint) => `${formatAbout(v, t1?.decimals ?? 18)} ${t1?.symbol ?? ""}`;

  /** The wallet's coins and approvals (to the hook and to the swap router) and the holder's shares with the pool's total, all at one block
   *  (never older than `atLeast`). */
  const readAll = async (atLeast = 0n): Promise<WalletState> => {
    if (!account || !view || !rec.hook) throw new Error("Connect a wallet first.");
    const head_ = (await head()).value.number;
    const block = head_ > atLeast ? head_ : atLeast;
    const router = rec.swapRouter;
    const [bal0, bal1, allow0, allow1, allowR0, allowR1, h] = await Promise.all([
      balanceOf(view.key.currency0, account, block),
      balanceOf(view.key.currency1, account, block),
      eth0 ? Promise.resolve(null) : allowanceOf(view.key.currency0, account, rec.hook, block),
      allowanceOf(view.key.currency1, account, rec.hook, block),
      eth0 || !router ? Promise.resolve(null) : allowanceOf(view.key.currency0, account, router, block),
      router ? allowanceOf(view.key.currency1, account, router, block) : Promise.resolve(null),
      holdingOf(rec.hook, account, view.poolId, block),
    ]);
    const w = { bal0, bal1, allow0, allow1, allowR0, allowR1 };
    setWallet(w);
    setHeld(h);
    return w;
  };
  const reading = run(async () => {
    setPhase("reading");
    try {
      await readAll();
    } finally {
      setPhase(null);
    }
  });

  // A connected wallet (found on load, or just connected) is read at once: no button stands between a person and their own numbers.
  const livePool = view && !view.sample ? view.poolId : null;
  useEffect(() => {
    if (account && livePool) reading();
    // Only the account and the pool start a read: `reading` is a new function every render, and the runner starts nothing while one is open.
  }, [account, livePool]);

  // Easy sign: ask the wallet (no prompt) whether it sends several calls on this chain as one all-or-nothing batch.
  useEffect(() => {
    setCanBatch(null);
    const w = injected();
    if (!account || !w) return;
    let gone = false;
    void batchSupport(w, account, rec.chainId).then((s) => !gone && setCanBatch(s));
    return () => {
      gone = true;
    };
  }, [account, rec.chainId]);

  /** Waits for the network to include what was sent (up to two minutes), says how it ended, then reads everything again at or after
   *  that block. A join that landed also clears the amount and reads the pool again, so no number on the page is from before it. */
  const follow = async (hash: Hex, call: Built, together = false, restored = false) => {
    setPhase("network");
    setSent({ hash, call, together, restored, result: "waiting" });
    for (let i = 0; i < 60; i++) {
      await new Promise((r) => setTimeout(r, 2000));
      const r = await receiptOf(hash);
      if (r) {
        setSent({ hash, call, together, restored, result: r.status, block: r.block });
        if (call.name === "join" && r.status === "success") setAmount("");
        // a join or a swap moved the pool: read it again, so no number on the page is from before
        if ((call.name === "join" || call.name === "swap") && r.status === "success") refresh();
        await readAll(r.block);
        return;
      }
    }
    setSent({ hash, call, together, restored, result: "unknown" });
  };

  /** Waits for the wallet to report the batch's transaction (up to two minutes), then follows that hash on the chain like any other: the
   *  receipt, not the wallet's word, says how it ended. */
  const followBatch = async (id: string, call: Built, restored = false) => {
    setPhase("network");
    for (let i = 0; i < 60; i++) {
      await new Promise((r) => setTimeout(r, 2000));
      const o = await batchOutcome(walletOrError(), id);
      if (!o) continue;
      if (o.hash) return follow(o.hash, call, true, restored);
      if (!o.ok) throw new Error("Your wallet says the calls sent together did not go through. Nothing was kept: check your wallet's activity.");
      await readAll();
      return;
    }
    throw new Error("Your wallet has not reported the calls sent together after two minutes. Check your wallet's activity before sending again.");
  };

  /** The two rules read again at the chain's head, just before the wallet is asked for a join: a reading made when the page opened can be
   *  minutes old (extend/tests/after-wallet-test.test.ts, part 8). When they refuse, the page shows the fresh reading and sends nothing. */
  const mayJoin = async () => {
    setPhase("reading");
    try {
      const now = await joinBlockerNow(rec, index);
      if (now.blocked) {
        refresh();
        throw new Error(`${now.blocked} Nothing was sent.`);
      }
      return now;
    } finally {
      setPhase(null);
    }
  };

  const primary = run(async () => {
    if (!account || !view || !ok) throw new Error("Connect a wallet and type an amount first.");
    if (step === "read") {
      setPhase("reading");
      try {
        await readAll();
        return;
      } finally {
        setPhase(null);
      }
    }
    if (step === "short0" || step === "short1") return;
    // Everything again at the chain's head: the pool (is a join let in, does the price need putting back), then the wallet. Every call is
    // built from this reading, not from the one the page opened with.
    const now = await mayJoin();
    const fresh = now.restore.kind === "swap" ? now.restore.swap : null;
    if ((fresh === null) !== (swap === null)) refresh(); // the page then shows the plan the wallet is asked for
    const p = planJoin(now.view, side, amount, fresh);
    if ("problem" in p) throw new Error(`${p.problem} Nothing was sent.`);
    setPhase("reading");
    let w: WalletState;
    try {
      w = await readAll();
    } finally {
      setPhase(null);
    }
    const steps = joinSteps(plain(w)!, p, fresh);
    if (typeof steps === "string") {
      const coin = steps === "short0" ? now.view.token0.value.symbol : now.view.token1.value.symbol;
      throw new Error(`Your wallet holds too little ${coin} for this amount${fresh ? " and the swap that puts the price back" : ""}. Nothing was sent: type a smaller amount.`);
    }
    const key = now.view.key;
    const h = await head();
    const items = joinItems(rec, key, steps, p, fresh, account, h.value.timestamp + DEADLINE_SECONDS, code);
    // Tried against the chain first, the whole list from this account in one block (eth_simulateV1): a list the chain would refuse never
    // reaches the wallet. A node without the method skips the try; the wallet's own estimate still runs.
    setPhase("reading");
    try {
      const tried = await rehearseCalls(account, items.map((i) => i.call)).catch((e: unknown) => {
        if (NO_METHOD.test(String((e as { message?: unknown })?.message ?? e))) return null;
        throw e;
      });
      const stop = preflightStop(tried, steps);
      if (stop) {
        refresh();
        throw new Error(stop);
      }
    } finally {
      setPhase(null);
    }
    setPhase("wallet");
    try {
      if (canBatch && together && items.length > 1) {
        // Easy sign: every call still needed, in one confirmation, all or nothing.
        let id: string;
        try {
          id = await sendOurBatch(walletOrError(), rec, account, items);
        } catch (e) {
          if (!batchRefused(e)) throw e;
          setCanBatch(null);
          throw new Error("Your wallet cannot send these together here. Nothing was sent: press the button again to do them one at a time.");
        }
        await followBatch(id, items[items.length - 1].call, fresh !== null); // the join is always the last call (joinSteps)
        return;
      }
      // One at a time: the first call still needed; the next press reads everything again and sends the next.
      const first = items[0];
      const hash = await sendOurCall(walletOrError(), rec, account, first.call, first.ctx);
      await follow(hash, first.call);
    } finally {
      setPhase(null);
    }
  });

  const label: Record<Step | "type", string> = {
    type: "Join",
    read: "Check my wallet",
    short0: `Not enough ${t0?.symbol ?? "token0"}`,
    short1: `Not enough ${t1?.symbol ?? "token1"}`,
    approveR: swap ? `Approve ${swap.zeroForOne ? fmt0(swap.maxIn) : fmt1(swap.maxIn)} for the price swap` : "Approve",
    restore: "Put the price back first",
    approve0: ok ? `Approve ${fmt0(ok.max0)}` : "Approve",
    approve1: ok ? `Approve ${fmt1(ok.max1)}` : "Approve",
    join: "Join",
  };
  const sample = view?.sample ?? false;
  const shown = sample ? SAMPLE_SHARES : (held?.shares.value ?? null);
  const total = sample ? (view?.supply.value ?? null) : (held?.supply.value ?? view?.supply.value ?? null);
  const part = sample && view ? partOfPool(SAMPLE_SHARES, view.supply.value).text : held ? partHeld(held) : null;
  const after = ok && view ? partOfPool(ok.shares, view.supply.value + ok.shares).text : null;
  const joined = sent?.call.name === "join" && sent.result === "success";
  const needsWallet = live && !account;
  const leftovers = joined && wallet && t0 && t1
    ? [
        wallet.allow0 && leftoverText(wallet.allow0.value, t0.decimals, t0.symbol),
        wallet.allow1 && leftoverText(wallet.allow1.value, t1.decimals, t1.symbol),
        wallet.allowR0 && routerLeftoverText(wallet.allowR0.value, t0.decimals, t0.symbol),
        wallet.allowR1 && routerLeftoverText(wallet.allowR1.value, t1.decimals, t1.symbol),
      ].filter((x): x is string => !!x)
    : [];

  // The path (journey.ts) from what this page read: the wallet, its two balances and its shares, never from anything typed or stored.
  const path = { account, bal0: wallet?.bal0.value ?? null, bal1: wallet?.bal1.value ?? null, shares: held?.shares.value ?? null };
  const priceChip = age && (
    <span className="chip" data-state={age.live && !blocked ? "ok" : "bad"}>
      {!age.live
        ? "Price too old: a join would be refused"
        : blocked
          ? "Joining paused: the pool is away from Chainlink's price"
          : swap
            ? "Price live: your join puts the pool back on it first"
            : "Price live"}
    </span>
  );

  // The one press. With no wallet the next step is connecting it, so it does that, at the top of the panel (step 1 of the path); with a
  // wallet it is the join (step 3), under the amount it sends.
  const press = (
    <button
      type="button"
      data-primary="true"
      onClick={needsWallet ? connect : primary}
      disabled={needsWallet ? busy : !live || !ok || blocked !== null || step === "short0" || step === "short1" || busy}
      aria-busy={busy}
    >
      {busyLabel(phase) ?? (needsWallet ? "Connect wallet" : batch ? (swap ? "Put the price back and join: one confirmation" : "Approve and join: one confirmation") : label[step])}
    </button>
  );

  return (
    <PageFrame title="Put money in" lead="Type one amount. Get shares." reads={{ chain: rec.chainName, now: status === "reading" }}>
      <NetLine />
      <StepTracker reads={path} primaryDoes={[1, 3]} coinLinks={view && !view.sample ? freeCoinLinks(view, rec) : []} />
      <div className="panel stack act-panel">
        {view?.sample && <SampleTag />}
        {needsWallet && press}
        {rec.pools.length > 1 ? (
          <ChoiceGroup
            legend="Which pool"
            name="pool"
            options={rec.pools.map((p, i) => ({ id: String(i), name: p.label, detail: p.note ?? undefined }))}
            value={String(index)}
            onChange={(id) => setIndex(Number(id))}
          />
        ) : (
          entry && (
            <p>
              Pool: <strong>{entry.label}</strong> {priceChip}
            </p>
          )
        )}
        {rec.pools.length > 1 && priceChip && <p>{priceChip}</p>}
        {entry?.note && (
          <details>
            <summary>About this pool</summary>
            <p className="muted">{entry.note}</p>
          </details>
        )}

        {view && t0 && t1 && (
          <>
            <ChoiceGroup
              legend="Put in"
              name="side"
              options={[
                { id: "0", name: t0.symbol },
                { id: "1", name: t1.symbol },
              ]}
              value={String(side)}
              onChange={(id) => setSide(id === "1" ? 1 : 0)}
            />
            <label className="field">
              How much {side === 0 ? t0.symbol : t1.symbol}
              <input inputMode="decimal" placeholder={side === 0 ? "0.001" : "2"} value={amount} onChange={(e) => setAmount(e.target.value)} disabled={!live} />
            </label>
          </>
        )}

        {"problem" in plan && live && amount.trim() !== "" && <p className="hint">{plan.problem}</p>}
        {live && account && amount.trim() === "" && t0 && t1 && <p className="hint">Type how much {side === 0 ? t0.symbol : t1.symbol} to put in: the other coin is worked out for you.</p>}

        {ok && view && t0 && t1 && (
          <div className="stack" aria-live="polite">
            <p>
              You pay about <strong>{about0(ok.cost0)}</strong> and <strong>{about1(ok.cost1)}</strong>. You get <strong>{formatUnitsExact(ok.shares, 0)} shares</strong>,{" "}
              {after} of the pool.
            </p>
            <p className="muted">
              At most {fmt0(ok.max0)} and {fmt1(ok.max1)} can be taken.
            </p>
            <details>
              <summary>Why there is a most, and what needs approving</summary>
              <p>
                The pool takes only what your shares cost when the join lands; if that is more than these, nothing is taken and the join is refused. You can leave at
                any time on the <NetA href={EXIT_HREF}>exit page</NetA>.
              </p>
              {eth0 && <p>Your wallet sends {fmt0(ok.max0)} with the join, and the ETH your shares do not cost comes back to you in the same transaction.</p>}
              {(!eth0 || ok.max1 > 0n) && (
                <p>
                  {eth0 ? `${t1.symbol} needs one approval first` : "Each coin needs one approval first"}: it lets the hook take at most the amount above, exactly that
                  and nothing more.
                </p>
              )}
            </details>
            {swap && view && t0 && t1 && (
              <details>
                <summary>Your join puts the price back first</summary>
                <p data-restore="true">
                  The pool is {ticksAsPercent(swap.gap)}% from Chainlink&apos;s price, more than half of the {ticksAsPercent(view.settings.value.offsetMax)}% this
                  pool allows, so your join first puts it back: one swap of at most {swap.zeroForOne ? fmt0(swap.maxIn) : fmt1(swap.maxIn)} through Uniswap v4&apos;s
                  test swap router, with its price limit at Chainlink&apos;s price, so it stops there and takes only what that needs. You get{" "}
                  {swap.zeroForOne ? t1.symbol : t0.symbol} for what it takes, at the pool&apos;s price, less a fee of at most {fee === null ? "the pool's" : `${fee / 10_000}%`}.
                  {swapIn?.eth ? " The ETH it does not use comes back in the same transaction." : ""} Then the join goes in at Chainlink&apos;s price.
                </p>
              </details>
            )}
          </div>
        )}

        {wallet && t0 && t1 && (
          <>
            <p className="num">
              Your wallet holds {formatUnitsExact(wallet.bal0.value, t0.decimals)} {t0.symbol} and {formatUnitsExact(wallet.bal1.value, t1.decimals)} {t1.symbol}.
            </p>
            <Source r={wallet.bal0} />
          </>
        )}
        {(step === "short0" || step === "short1") && (
          <p className="hint" data-kind="error">
            {shortWords(step === "short0" ? t0?.symbol : t1?.symbol, rec)}
          </p>
        )}

        {!needsWallet && press}
        {blocked && !needsWallet && <p className="hint">{blocked}</p>}
        {batchable && (
          <>
            <Switch checked={together} onChange={setTogether} disabled={busy}>
              {swap
                ? "Confirm once: send the price swap, the approvals and the join together. If the join fails, none of them is kept."
                : "Confirm once: send the approval and the join together. If the join fails, the approval is not kept either."}
            </Switch>
            {together && canBatch === "supported" && (
              <p className="muted">
                Your wallet may first ask to use its smart account for this (the wallet&apos;s own feature). Saying no there sends nothing; turn this off to
                confirm them one at a time.
              </p>
            )}
          </>
        )}

        {sent && (
          <p role="status">
            {sent.together ? (sent.restored ? "Price swap and join" : "Approval and join") : sent.call.name === "join" ? "Join" : sent.call.name === "swap" ? "Price swap" : "Approval"}{" "}
            <code>{sent.hash}</code>:{" "}
            {sent.result === "waiting" && "sent, waiting for the network…"}
            {sent.result === "success" && `done in block ${sent.block?.toString()}.`}
            {sent.result === "reverted" && `refused by the chain in block ${sent.block?.toString()}: nothing was taken but the network fee.`}
            {sent.result === "unknown" && "not seen yet after two minutes: check it in your wallet before sending again."}
          </p>
        )}
        {joined && held && view && !view.sample && (
          <div className="stack" role="status">
            <h2>Done: you are in the pool</h2>
            <p>
              You hold <strong>{formatUnitsExact(held.shares.value, 0)} shares</strong>, {partHeld(held)} of the pool, read at block {held.shares.block.toString()}.
            </p>
            {leftovers.map((t) => (
              <p key={t} className="muted">
                {t}
              </p>
            ))}
            <p>
              To take money out, at any time: the <NetA href={EXIT_HREF}>exit page</NetA>.
            </p>
          </div>
        )}
        {joined && view && !view.sample && (
          <div className="stack">
            <h2>Tell someone</h2>
            <ShareBar text={joinedText(view)} link={joinedLink(net)} subject="Access0x1 Hook" label="Share that you joined" />
          </div>
        )}
        {(problem || connectProblem) && (
          <p role="alert" className="hint" data-kind="error">
            {problem ?? connectProblem}
          </p>
        )}

        {view && t0 && t1 && (
          <details id="coins">
            <summary>{isTestChain(rec.chainId) ? "Where to get the coins" : "The two coins"}</summary>
            <ul>
              <CoinNote currency={view.key.currency0} symbol={t0.symbol} chain={rec} />
              <CoinNote currency={view.key.currency1} symbol={t1.symbol} chain={rec} />
            </ul>
          </details>
        )}
        {view && (
          <details>
            <summary>How joining works</summary>
            <p>Putting money in needs a live price from Chainlink. Leaving needs none.</p>
            <p className="muted">The pool takes both coins in the proportion it holds them; the other amount is worked out for you.</p>
          </details>
        )}
        {ok && view && (
          <details>
            <summary>Exactly what is sent</summary>
            {batch && (
              <p>
                Sent together as one all-or-nothing request (EIP-5792): your wallet shows them once, and either every call
                below goes through or none does.
              </p>
            )}
            <p className="muted">Every call below is first tried against the chain from your account; a list the chain would refuse is never sent to your wallet.</p>
            <ol>
              {swap && swapIn && !swapIn.eth && (
                <li>
                  <code>approve({rec.swapRouter}, {swap.maxIn.toString()})</code> on {swapIn.coin}: the swap router may take at most this, from swaps you send.
                </li>
              )}
              {swap && (
                <li>
                  <code>
                    swap(key, ({String(swap.zeroForOne)}, -{swap.maxIn.toString()}, {swap.limit.toString()}), (false, false), 0x)
                  </code>
                  {swapIn?.eth ? ` with ${swap.maxIn.toString()} wei of ETH` : ""} to Uniswap v4&apos;s test swap router {rec.swapRouter}: exact input of at most{" "}
                  {swap.maxIn.toString()}, stopping at Chainlink&apos;s price ({swap.limit.toString()} as a square-root price).
                </li>
              )}
              {!eth0 && (
                <li>
                  <code>approve({rec.hook}, {ok.max0.toString()})</code> on {view.key.currency0}
                </li>
              )}
              {ok.max1 > 0n && (
                <li>
                  <code>approve({rec.hook}, {ok.max1.toString()})</code> on {view.key.currency1}
                </li>
              )}
              <li>
                <code>
                  join(key, {ok.shares.toString()}, {ok.max0.toString()}, {ok.max1.toString()}, you, deadline)
                </code>
                {eth0 ? ` with ${ok.max0.toString()} wei of ETH` : ""} to the hook {rec.hook}. What an approval is not used for stays approved: set it back to 0 in your
                wallet if you want it gone.
              </li>
            </ol>
            <BuilderCodeNote code={code} />
          </details>
        )}
      </div>

      <ReadState status={status} chainName={rec.chainName} problem={readProblem} retry={readsAgain ? refresh : undefined}>
        <LiveLine view={view} readAt={readAt} />
      </ReadState>

      {/* open once a wallet is seen; closed (one line) before, when it could only say "not read yet" or the sample */}
      {(account || view?.sample) && (
      <details className="panel" id="shares" open={account !== null}>
        <summary>
          <h2>Your shares</h2>
        </summary>
        <div className="stack">
          {view?.sample && <SampleTag />}
          <WalletLine account={account} chainName={rec.chainName} live={live} connect={connect} />
          <dl className="facts">
            <dt>Shares you hold</dt>
            <dd className="num">{shown === null ? "not read yet" : formatUnitsExact(shown, 0)}</dd>
            <dt>All shares of the pool</dt>
            <dd className="num">{total === null ? "not read yet" : formatUnitsExact(total, 0)}</dd>
            <dt>Your part of the pool</dt>
            <dd className="num">{part ?? "not read yet"}</dd>
          </dl>
          {held ? <Source r={held.shares} /> : view && <Source r={view.supply} sample={view.sample} />}
          {account && (
            <button type="button" onClick={reading} disabled={!live || busy}>
              Read again
            </button>
          )}
        </div>
      </details>
      )}
      {/* a part that does not run is not on the page: the Stock Token door only where its record is deployed, the floor sale only where the
          record names one */}
      {stocksReadable(stocks) && <StockJoinPanel />}
      {rec.floorToDollars !== null && <FloorSalePanel rec={rec} />}
    </PageFrame>
  );
}
