// LEND DOLLARS, OR BRING A TOKEN AND BORROW AGAINST IT, ON THE TESTNETS (owner 11-30: "On eth sepolia and Robinhood sepolia we should run
// it e2e on chrome... then if it works e2e then we deploy updated mandate or any contract to mainnet"). The money of StockLend with no reads
// and no wallet: what lend shares are worth, how many shares a withdrawal burns, the minimum a call may accept; then the calls, in order,
// for one press. Each list is run first on the network from the person's own account (lens.ts rehearseLend) and only then handed to the
// wallet: together when the wallet sends calls together, else one by one, each tried again on the chain as it is after the one before.
//
// The formulas are StockLend's own (src/helpers/StockLend.sol): a share is worth (totalAssets + 1) / (totalSupply + 1e6) USDG, rounded
// down as withdraw rounds it.

import { decodeErrorResult, type Address, type Hex } from "viem";
import { batchOutcome, batchRefused, sendLendBatch, sendLendCall, type Eip1193 } from "./wallet";
import { LENDER_POT_ABI, STOCK_LEND_ABI, STOCK_STARTER_ABI, buildLendApprove, buildLendCall, type Built, type LendContext } from "./calls";
import type { LendPool, LendRecord } from "./deployment";
import type { Rehearsal } from "./lens";

/** StockLend's VIRTUAL: shares the pot counts beside the real ones, so the first lender cannot push a share's price around. */
export const VIRTUAL = 10n ** 6n;
export const ZERO: Address = "0x0000000000000000000000000000000000000000";

/** What `shares` of the pot pay out now: StockLend.withdraw's own formula, rounded down. */
export const valueOfShares = (shares: bigint, totalAssets: bigint, totalSupply: bigint): bigint => (shares * (totalAssets + 1n)) / (totalSupply + VIRTUAL);
/** The shares a withdrawal of `amount` USDG burns: the fewest that pay at least `amount`, never more than `held`. Taking all that
 *  `held` is worth burns every share: rounding the amount back up to shares would otherwise leave a few behind. */
export function sharesForAmount(amount: bigint, totalAssets: bigint, totalSupply: bigint, held: bigint): bigint {
  if (amount <= 0n) return 0n;
  if (amount >= valueOfShares(held, totalAssets, totalSupply)) return held;
  const num = amount * (totalSupply + VIRTUAL);
  const den = totalAssets + 1n;
  const up = (num + den - 1n) / den;
  return up > held ? held : up;
}
/** The minimum a real call accepts, from what its rehearsal just got: half a percent under, so a price that moves a little between the
 *  rehearsal and the block still goes through, and one that moves more is refused by the contract (TooFewShares, the gate's floor). */
export const floorOf = (got: bigint): bigint => got - got / 200n;
/** A call's deadline: twenty minutes from now. */
export const deadlineFrom = (nowSeconds: number): bigint => BigInt(Math.floor(nowSeconds)) + 1200n;
/** The rate a year, in basis points, as a percent with two decimals. */
export const percentOf = (bps: bigint): string => `${bps / 100n}.${(bps % 100n).toString().padStart(2, "0")}%`;

/** Keeps only the newest of overlapping reads: each read takes a ticket when it starts and shows what it got only if no read started
 *  after it. A network switch starts a new read, so the first network's answer, arriving late, is dropped instead of shown under the
 *  second network's coins (the Chrome e2e, 11-30). */
export function newestOnly(): { begin: () => number; current: (ticket: number) => boolean } {
  let last = 0;
  return { begin: () => ++last, current: (ticket) => ticket === last };
}

export type LendStep = { call: Built; ctx?: Omit<LendContext, "from"> };

const withApproval = (rec: LendRecord, call: Built, coin: Address, amount: bigint, allowance: bigint): LendStep[] =>
  allowance < amount ? [{ call: buildLendApprove(rec, coin, amount), ctx: { forCall: call } }, { call }] : [{ call }];

/** LEND: USDG straight in, or any coin the record lists through LEND WITH (ETH as the call's value). */
export function lendSteps(rec: LendRecord, who: Address, a: { coin: Address; amount: bigint; allowance: bigint; minUsdg: bigint; deadline: bigint }): LendStep[] {
  if (a.amount <= 0n) return [];
  if (a.coin === rec.usdg.address) return withApproval(rec, buildLendCall(rec, { name: "lendUsdg", amount: a.amount }, who), a.coin, a.amount, a.allowance);
  const call = buildLendCall(rec, { name: "lendWith", coin: a.coin, amount: a.amount, minUsdg: a.minUsdg, deadline: a.deadline }, who);
  return a.coin === ZERO ? [{ call }] : withApproval(rec, call, a.coin, a.amount, a.allowance);
}

export const withdrawSteps = (rec: LendRecord, who: Address, shares: bigint): LendStep[] =>
  shares > 0n ? [{ call: buildLendCall(rec, { name: "withdrawLend", shares }, who) }] : [];

/** START: the approval of the coin paid in, with the record's StockStarter as the spender (a fresh one each time: StockLend's allowance is
 *  another spender's), then the call that opens the stock's pool with its first deposit. */
export function startSteps(rec: LendRecord, who: Address, a: { pool: LendPool; tokenIn: Address; amount: bigint; minShares: bigint; deadline: bigint }): LendStep[] {
  if (a.amount <= 0n || !rec.starter) return [];
  const call = buildLendCall(rec, { name: "startPool", pool: a.pool, tokenIn: a.tokenIn, amount: a.amount, minShares: a.minShares, deadline: a.deadline }, who);
  return [{ call: buildLendApprove(rec, a.tokenIn, a.amount, undefined, rec.starter), ctx: { forCall: call } }, { call }];
}

/** STAKE: lend shares into the LenderPot (an approval of exactly that many to the pot first when the one there is short). */
export function stakeSteps(rec: LendRecord, who: Address, a: { shares: bigint; allowance: bigint }): LendStep[] {
  if (a.shares <= 0n) return [];
  const call = buildLendCall(rec, { name: "stakeLend", shares: a.shares }, who);
  return a.allowance < a.shares ? [{ call: buildLendApprove(rec, rec.stockLend, a.shares, undefined, rec.lenderPot), ctx: { forCall: call } }, { call }] : [{ call }];
}
export const unstakeSteps = (rec: LendRecord, who: Address, shares: bigint): LendStep[] =>
  shares > 0n ? [{ call: buildLendCall(rec, { name: "unstakeLend", shares }, who) }] : [];
export const claimStakeSteps = (rec: LendRecord, who: Address): LendStep[] => [{ call: buildLendCall(rec, { name: "claimStake" }, who) }];
export const splitPotSteps = (rec: LendRecord, who: Address): LendStep[] => [{ call: buildLendCall(rec, { name: "splitPot" }, who) }];

/** BRING: the token's approval first when the one there is short, then the call. */
export function bringSteps(rec: LendRecord, who: Address, a: { pool: LendPool; stockIn: bigint; maxBorrow: bigint; minShares: bigint; allowance: bigint; deadline: bigint }): LendStep[] {
  if (a.stockIn <= 0n) return [];
  const call = buildLendCall(rec, { name: "bring", pool: a.pool, stockIn: a.stockIn, maxBorrow: a.maxBorrow, minShares: a.minShares, deadline: a.deadline }, who);
  return withApproval(rec, call, a.pool.stock.address, a.stockIn, a.allowance);
}

export function repaySteps(rec: LendRecord, who: Address, a: { id: bigint; amount: bigint; allowance: bigint }): LendStep[] {
  if (a.amount <= 0n) return [];
  return withApproval(rec, buildLendCall(rec, { name: "repayLoan", id: a.id, amount: a.amount }, who), rec.usdg.address, a.amount, a.allowance);
}

export const exitSteps = (rec: LendRecord, who: Address, a: { id: bigint; min0: bigint; min1: bigint; deadline: bigint }): LendStep[] => [
  { call: buildLendCall(rec, { name: "exitLoan", id: a.id, min0: a.min0, min1: a.min1, deadline: a.deadline }, who) },
];

/** What a refused rehearsal means, in words: StockLend's own errors by name, then a coin's string errors. */
const ERRORS: Record<string, string> = {
  ShortCash: "The pot does not hold that much cash right now: the rest is lent out. Nothing was sent: withdraw less, or wait for borrowers to repay.",
  TooMuchDebt: "That loan is more than the pot lends against what you bring. Nothing was sent: borrow less or bring more.",
  NoPrice: "Chainlink's price for this pool is older than StockLend accepts. Nothing was sent: try again once the price is fresh.",
  TooFewShares: "The price moved since the page worked out your minimum. Nothing was sent: press again.",
  NothingIn: "That amount comes to nothing. Nothing was sent: type a larger amount.",
  NotHolder: "Only the position's holder can exit it. Nothing was sent.",
  NoPosition: "There is no such position. Nothing was sent.",
  NotUsdgPool: "That pool is not a USDG pool of the hook. Nothing was sent.",
  Expired: "The call's time ran out. Nothing was sent: press again.",
  Busy: "StockLend is in the middle of another call. Nothing was sent: press again.",
  TooSmall: "That is too little to open a pool: each side of the first deposit needs a little more. Nothing was sent: put in more.",
  SameCoin: "USDG has no pool against itself. Nothing was sent.",
  ShortArrival: "Less arrived than was sent (a coin that takes a fee on transfer). Nothing was sent.",
  NotHuman: "Only a wallet verified as a human (World ID) can stake. Nothing was sent: verify on the Verified humans page first.",
  TooMuch: "That is more than you have staked. Nothing was sent.",
  NativeIn: "START is paid in the stock or in USDG, not in ETH. Nothing was sent.",
};
const STRINGS: readonly [string, string][] = [
  ["transfer_from_failed", "Your wallet does not hold that much, or did not allow it. Nothing was sent."],
  ["transferfrom", "Your wallet does not hold that much, or did not allow it. Nothing was sent."],
  ["insufficient funds", "Your wallet does not hold that much ETH (the amount and the network's fee). Nothing was sent."],
];
export function lendRefusalWords(r: Extract<Rehearsal, { ok: false }>): string {
  if (r.revert) {
    try {
      const e = decodeErrorResult({ abi: [...STOCK_LEND_ABI, ...STOCK_STARTER_ABI, ...LENDER_POT_ABI], data: r.revert });
      const words = ERRORS[e.errorName];
      if (words) return words;
    } catch {
      // not one of StockLend's own errors: a coin's or the gate's
    }
  }
  const hay = `${r.message} ${r.revert ?? ""}`.toLowerCase();
  for (const [needle, words] of STRINGS) if (hay.includes(needle)) return words;
  return `The network would refuse this (${r.message.slice(0, 160) || "no reason given"}). Nothing was sent.`;
}

/**
 * WHY A BUTTON IS GREY: the words under Lend, Bring or Withdraw when nothing is wrong with what was typed but nothing can be sent yet, so a
 * greyed button never stands without its reason (owner, 2026-12-05: "i dont see anything. or conformation"). Null when there is nothing to
 * say: an amount is typed (the page's own checks speak then), or the wallet's holdings are not read yet (the button asks to connect).
 */
export function idleWords(a: { act: "lend" | "bring" | "withdraw"; symbol: string; chainName: string; held: bigint | null; typed: bigint }): string | null {
  if (a.typed > 0n || a.held === null) return null;
  if (a.held === 0n) {
    if (a.act === "withdraw") return "You have nothing lent in this pot to take back.";
    if (a.act === "lend") return `Your wallet holds no ${a.symbol} on ${a.chainName}. Pick a coin you hold under "With", or move ${a.symbol} to this wallet first.`;
    return `Your wallet holds no ${a.symbol} on ${a.chainName}: move some to this wallet first.`;
  }
  return a.act === "withdraw" ? `Type how much ${a.symbol} to take out, or press "All I can take now".` : `Type how much ${a.symbol} to ${a.act}.`;
}

export type LendDeps = {
  provider: Eip1193;
  rec: LendRecord;
  account: Address;
  canBatch: boolean;
  rehearse: (from: Address, calls: readonly { to: Address; data: Hex; value: bigint }[]) => Promise<Rehearsal>;
  receipt: (hash: Hex) => Promise<{ status: "success" | "reverted"; block: bigint } | null>;
  onPhase?: (p: "wallet" | "network", step: number, of: number) => void;
  pause?: (ms: number) => Promise<void>;
};
const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

async function waitFor(d: LendDeps, hash: Hex): Promise<bigint> {
  const pause = d.pause ?? sleep;
  for (let i = 0; i < 90; i++) {
    const r = await d.receipt(hash);
    if (r) {
      if (r.status !== "success") throw new Error("The network refused the transaction. Check it on the explorer; nothing else was sent.");
      return r.block;
    }
    await pause(2000);
  }
  throw new Error("The transaction is not in a block after three minutes. Check your wallet's activity before sending again.");
}

/** Sends a list of steps the way the wallet allows: together (one confirmation, all or nothing) or one by one, each tried first. */
export async function sendLendSteps(d: LendDeps, steps: readonly LendStep[]): Promise<{ hashes: Hex[]; block: bigint }> {
  if (steps.length === 0) throw new Error("Type an amount first.");
  const first = await d.rehearse(d.account, steps.map((s) => s.call));
  if (!first.ok) throw new Error(lendRefusalWords(first));
  if (d.canBatch && steps.length > 1) {
    d.onPhase?.("wallet", 1, 1);
    let id: string;
    try {
      id = await sendLendBatch(d.provider, d.rec, d.account, steps);
    } catch (err) {
      if (batchRefused(err)) throw new Error("Your wallet cannot send these together here. Nothing was sent: press again to do them one by one.");
      throw err;
    }
    d.onPhase?.("network", 1, 1);
    const pause = d.pause ?? sleep;
    for (let i = 0; i < 90; i++) {
      const o = await batchOutcome(d.provider, id);
      if (o) {
        if (!o.ok || !o.hash) throw new Error("Your wallet says the calls sent together did not go through. Nothing was kept: check your wallet's activity.");
        return { hashes: [o.hash], block: await waitFor(d, o.hash) };
      }
      await pause(2000);
    }
    throw new Error("Your wallet has not reported the calls sent together after three minutes. Check your wallet's activity before sending again.");
  }
  const hashes: Hex[] = [];
  let block = 0n;
  for (let i = 0; i < steps.length; i++) {
    if (i > 0) {
      const again = await d.rehearse(d.account, steps.slice(i).map((s) => s.call));
      if (!again.ok) throw new Error(`Step ${i + 1} of ${steps.length}: ${lendRefusalWords(again)}`);
    }
    d.onPhase?.("wallet", i + 1, steps.length);
    const h = await sendLendCall(d.provider, d.rec, d.account, steps[i]!.call, steps[i]!.ctx);
    d.onPhase?.("network", i + 1, steps.length);
    block = await waitFor(d, h);
    hashes.push(h);
  }
  return { hashes, block };
}
