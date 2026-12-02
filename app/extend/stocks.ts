// JOIN WITH A STOCK TOKEN (owner, 2026-11-22: "once a tesla turns to usdg it should be turned to what the hook actually needs… needs so
// people dont go not want to continue signing"). A person holding Tesla, or any coin StockGate has a pinned route for, joins a Mandate pool
// on Robinhood Chain in as few confirmations as the wallet allows, with NO contract change (the main-network deploys are rehearsed and
// pinned): StockGate.enter routes the coin to the pool's coin under Chainlink's price less a band, StockDoor.joinOne swaps only the part
// the mix needs and joins, the shares come to the person and the rest comes back.
//
// Fewest confirmations:
//   1. the approval already covers the amount: ONE confirmation, the join;
//   2. the wallet sends calls together (EIP-5792 wallet_getCapabilities says atomic on 4663): ONE confirmation, the approval and the join
//      as one all-or-nothing batch (a join that fails keeps no approval behind);
//   3. the token answers EIP-2612 (the Tesla Stock Token does: DOMAIN_SEPARATOR, nonces and eip712Domain on 4663, read 2026-11-22): a
//      free signature and ONE transaction, StockGate.enterWithPermit (owner, 2026-11-22: "yes enter with permit"). No approval
//      transaction, so no second network fee; the wallet still asks twice, once to sign and once to send;
//   4. otherwise TWO transactions, said before anything is pressed: "Step 1 of 2: allow the hook to use your Tesla. Step 2 of 2: join."
//      One press runs both: after the approval lands, the page reads again and asks for the join.
//
// Every list of calls is run first on the chain (eth_simulateV1) from the person's own account with the minimum of shares the page showed:
// a list the chain would refuse, or a price that moved under that minimum, never reaches the wallet.

import type { Address, Hex } from "viem";
import { buildStockApprove, buildStockEnter, buildStockEnterWithPermit, type Built, type StockContext, type StockEnter } from "./calls";
import type { PoolKey, StockRecord } from "./deployment";
import type { StockRehearsal } from "./lens";
import { signPermit, type PermitDomain } from "./sign";
import { batchOutcome, batchRefused, sendStockBatch, sendStockCall, type Eip1193 } from "./wallet";

/** The minimum of shares is the rehearsed shares less this, in basis points: room for the Chainlink price and the pool to move a little
 *  between the reading and the block the join lands in. */
export const SLIPPAGE_BPS = 50n;
/** A join's deadline, from the chain's own time. */
export const STOCK_DEADLINE_SECONDS = 600n;

export const minSharesOf = (shares: bigint, slippageBps: bigint = SLIPPAGE_BPS): bigint => {
  if (shares <= 0n) return 0n;
  const m = (shares * (10_000n - slippageBps)) / 10_000n;
  return m > 0n ? m : 1n;
};

/** v4's native currency: the chain's own ETH, paid in as the call's value. */
export const isEth = (a: Address): boolean => a.toLowerCase() === "0x0000000000000000000000000000000000000000";

/** How the join reaches the wallet: what the approval and the wallet allow. ETH needs no approval: always the join alone. */
export type StockWay = "join" | "together" | "permit" | "two";
export function stockWay(allowance: bigint, amountIn: bigint, canBatch: boolean, canPermit = false): StockWay {
  if (allowance >= amountIn) return "join";
  if (canBatch) return "together";
  return canPermit ? "permit" : "two";
}

/** The confirmations a way needs. */
export const confirmationsOf = (way: StockWay): 1 | 2 => (way === "two" || way === "permit" ? 2 : 1);
/** The transactions a way sends (each pays a network fee). A permit's signature is not one. */
export const transactionsOf = (way: StockWay): 1 | 2 => (way === "two" ? 2 : 1);

/** What the page says up front, before the button is pressed: how many confirmations, and what each is. `coin` is the coin's own name. */
export function stockWayWords(way: StockWay, coin: string): string {
  if (way === "join") return coin === "ETH" || coin.endsWith("(ETH)") ? "One confirmation: join. Your ETH goes with the join itself: nothing to allow first." : `One confirmation: join. The hook may already use your ${coin}.`;
  if (way === "together") return `One confirmation: your wallet allows the hook to use your ${coin} and joins, together. If the join fails, nothing is kept.`;
  if (way === "permit") return `Step 1 of 2: sign to let the hook use your ${coin} (free: no network fee). Step 2 of 2: join, one transaction.`;
  return `Step 1 of 2: allow the hook to use your ${coin}. Step 2 of 2: join. Your wallet asks twice; one press here does both.`;
}

/** The button's words for a way. */
export const stockButton = (way: StockWay): string =>
  way === "two" ? "Allow, then join: two confirmations" : way === "permit" ? "Sign, then join: one transaction" : "Join: one confirmation";

/** What a refused rehearsal means, in words. Selectors from forge's build of StockGate and StockDoor. */
const REFUSALS: readonly [string, string][] = [
  ["0x1fc7e2e0", "The price moved since you read it: this would now give fewer shares than the minimum shown. Nothing was sent: read again."],
  ["0xc149905d", "Chainlink's price for this coin is not live right now (a Stock Token's price pauses while its market is shut). Nothing was sent."],
  ["0x1ff1b1fb", "The Uniswap route would give less than Chainlink's price less the hook's band right now. Nothing was sent: try a smaller amount or later."],
  ["0xdc4fdcaf", "A pool on the route cannot take this whole amount. Nothing was sent: type a smaller amount."],
  ["0x6586e129", "The hook has no Uniswap route for this coin yet. Nothing was sent."],
  ["0x324591dc", "The pool's price is too far from Chainlink's for new money right now. Nothing was sent."],
  ["0x203d82d8", "The request's time ran out. Nothing was sent: press again."],
  ["0xb78cb0dd", "The signature did not let the hook use this amount. Nothing was sent: press again to sign again."],
];
export function stockRefusalWords(r: Extract<StockRehearsal, { ok: false }>): string {
  const hay = `${r.revert ?? ""} ${r.message}`.toLowerCase();
  for (const [sel, words] of REFUSALS) if (hay.includes(sel.slice(2))) return words;
  return `The network would refuse this ${r.index === 0 ? "approval" : "join"} as it stands${r.message ? ` (${r.message.slice(0, 160)})` : ""}. Nothing was sent.`;
}

/** The calls of one join, built and paired with what each is checked against. The approval comes first, and only when it is needed. */
export function stockItems(rec: StockRecord, e: StockEnter, approve: boolean, code: string | null = null): { call: Built; ctx?: StockContext }[] {
  const enter = buildStockEnter(rec, e, code);
  if (isEth(e.tokenIn)) return [{ call: enter }]; // ETH goes with the call: nothing to approve
  const items: { call: Built; ctx?: StockContext }[] = [{ call: enter }];
  if (approve) items.unshift({ call: buildStockApprove(rec, e.tokenIn, e.amountIn, code), ctx: { forEnter: enter } });
  return items;
}

/** What the flow needs from outside: the wallet, and fresh reads of the chain at its head. Tests pass their own. */
/** A single transaction is sent with the node's estimate plus this much room (percent): nested calls through Uniswap v4 can need more
 *  than an estimate taken as it is. A limit is a cap, not a price: what is not used is not paid. */
export const GAS_ROOM_PERCENT = 30n;
export const gasWithRoom = (estimate: bigint): bigint => (estimate * (100n + GAS_ROOM_PERCENT) + 99n) / 100n;

export type StockDeps = {
  provider: Eip1193;
  rec: StockRecord;
  account: Address;
  /** The approval to the gate and the balance, read at the chain's head now; and the head's time. */
  fresh: () => Promise<{ allowance: bigint; balance: bigint; now: bigint; permit?: { domain: PermitDomain; nonce: bigint } | null }>;
  rehearse: (from: Address, calls: readonly { to: Address; data: Hex; value: bigint }[]) => Promise<StockRehearsal>;
  receipt: (hash: Hex) => Promise<{ status: "success" | "reverted"; block: bigint } | null>;
  /** The node's own gas estimate for one call from this account (eth_estimateGas: on Robinhood Chain it counts the L1 part too). */
  estimate?: (from: Address, call: { to: Address; data: Hex; value: bigint }) => Promise<bigint>;
  canBatch: boolean;
  /** Waits between looks at the network (tests pass 0). */
  pause?: (ms: number) => Promise<void>;
  onPhase?: (phase: "reading" | "wallet" | "network", step?: 1 | 2) => void;
  code?: string | null;
};

export type StockJoinAsk = { key: PoolKey; payIn0: boolean; tokenIn: Address; amountIn: bigint; minShares: bigint; coinName: string };
export type StockJoinDone = { way: StockWay; hashes: Hex[]; block: bigint };

const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

async function waitFor(d: StockDeps, hash: Hex): Promise<bigint> {
  const pause = d.pause ?? sleep;
  for (let i = 0; i < 90; i++) {
    const r = await d.receipt(hash);
    if (r) {
      if (r.status !== "success") throw new Error("The network refused it. Your coins did not move: check the transaction on the explorer.");
      return r.block;
    }
    await pause(2000);
  }
  throw new Error("The network has not included it after three minutes. Check your wallet's activity before sending again.");
}

async function rehearsed(d: StockDeps, items: readonly { call: Built }[]): Promise<void> {
  d.onPhase?.("reading");
  const r = await d.rehearse(d.account, items.map((i) => i.call));
  if (!r.ok) throw new Error(stockRefusalWords(r));
}

/**
 * The one button. Reads the approval and the balance again at the chain's head, picks the way with the fewest confirmations, rehearses the
 * exact calls with the minimum shown, and only then asks the wallet. A wallet that refuses to batch (EIP-5792 errors) sent nothing: the
 * flow says so and goes the two-step way at the next press.
 */
export async function joinWithStock(d: StockDeps, ask: StockJoinAsk): Promise<StockJoinDone> {
  if (ask.amountIn <= 0n) throw new Error("Type an amount first.");
  if (ask.minShares <= 0n) throw new Error("There is no minimum of shares yet: wait for the reading to finish.");
  const limit = async (call: { to: Address; data: Hex; value: bigint }) => (d.estimate ? gasWithRoom(await d.estimate(d.account, call)) : undefined);
  d.onPhase?.("reading");
  const f = await d.fresh();
  if (f.balance < ask.amountIn) throw new Error(`Your wallet holds less ${ask.coinName} than this. Nothing was sent: type a smaller amount.`);
  const e: StockEnter = { key: ask.key, payIn0: ask.payIn0, tokenIn: ask.tokenIn, amountIn: ask.amountIn, minShares: ask.minShares, deadline: f.now + STOCK_DEADLINE_SECONDS };
  const way = isEth(ask.tokenIn) ? "join" : stockWay(f.allowance, ask.amountIn, d.canBatch, Boolean(f.permit));
  const items = stockItems(d.rec, e, way !== "join", d.code ?? null);
  await rehearsed(d, items);

  if (way === "permit" && f.permit) {
    // Step 1 of 2: the signature, free. Step 2 of 2: the join that uses it, tried on the chain first, then the one transaction.
    d.onPhase?.("wallet", 1);
    const permit = await signPermit(d.provider, f.permit.domain, { owner: d.account, spender: d.rec.gate as Address, value: ask.amountIn, nonce: f.permit.nonce, deadline: e.deadline });
    const call = buildStockEnterWithPermit(d.rec, e, permit, d.code ?? null);
    await rehearsed(d, [{ call }]);
    d.onPhase?.("wallet", 2);
    const h = await sendStockCall(d.provider, d.rec, d.account, call, {}, await limit(call));
    d.onPhase?.("network", 2);
    const block = await waitFor(d, h);
    return { way, hashes: [h], block };
  }

  if (way === "together") {
    d.onPhase?.("wallet", 1);
    let id: string;
    try {
      id = await sendStockBatch(d.provider, d.rec, d.account, items);
    } catch (err) {
      if (batchRefused(err)) throw new Error("Your wallet cannot send these together here. Nothing was sent: press again to do it in two steps.");
      throw err;
    }
    d.onPhase?.("network");
    const pause = d.pause ?? sleep;
    for (let i = 0; i < 90; i++) {
      const o = await batchOutcome(d.provider, id);
      if (o) {
        if (!o.ok || !o.hash) throw new Error("Your wallet says the calls sent together did not go through. Nothing was kept: check your wallet's activity.");
        const block = await waitFor(d, o.hash);
        return { way, hashes: [o.hash], block };
      }
      await pause(2000);
    }
    throw new Error("Your wallet has not reported the calls sent together after three minutes. Check your wallet's activity before sending again.");
  }

  if (way === "two") {
    // Step 1 of 2: the approval, exactly the amount, to StockGate.
    d.onPhase?.("wallet", 1);
    const first = items[0]!;
    const h1 = await sendStockCall(d.provider, d.rec, d.account, first.call, first.ctx, await limit(first.call));
    d.onPhase?.("network", 1);
    await waitFor(d, h1);
    // Step 2 of 2: read again (the approval must be there now) and rehearse the join alone, then ask.
    d.onPhase?.("reading", 2);
    const g = await d.fresh();
    if (g.allowance < ask.amountIn) throw new Error("The approval is not on the chain yet. Press again: the next press asks only for the join.");
    const join = stockItems(d.rec, { ...e, deadline: g.now + STOCK_DEADLINE_SECONDS }, false, d.code ?? null);
    await rehearsed(d, join);
    d.onPhase?.("wallet", 2);
    const h2 = await sendStockCall(d.provider, d.rec, d.account, join[0]!.call, {}, await limit(join[0]!.call));
    d.onPhase?.("network", 2);
    const block = await waitFor(d, h2);
    return { way, hashes: [h1, h2], block };
  }

  d.onPhase?.("wallet", 1);
  const h = await sendStockCall(d.provider, d.rec, d.account, items[0]!.call, {}, await limit(items[0]!.call));
  d.onPhase?.("network", 1);
  const block = await waitFor(d, h);
  return { way, hashes: [h], block };
}
