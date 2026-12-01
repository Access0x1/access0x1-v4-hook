"use client";

// THE VERIFY PANEL (WORLD-PLAN G-J3): a person proves with World ID that they are a human, once, and their own wallet claims the badge the
// pot's human check counts. Four steps, each one the person sees happen:
//  1. this page asks the host site (access0x1.com/api/hook/human/voucher) for the wallet's voucher with no proof: a wallet the site already
//     counted gets it at once; only the site's "bad-proof" (not counted yet) goes on to the request World's widget needs
//     (/api/hook/human/request), made FOR this wallet: the wallet is the request's signal, so the proof can only ever be used for it;
//  2. World's widget shows a code; the person's World App answers it with a Proof of Human (production World only, no legacy proofs);
//  3. the site asks World whether the proof is real, spends World's one-per-person number for this wallet, and signs a badge voucher;
//  4. the claim call it answers with is checked here (extend/calls.ts assertClaimCall) and the person's wallet sends it, paying the gas.
// Then the check itself is read at the claim's block. Shown only where the record names real badges and the check (extend/calls.ts verifyOpen).
//
// THE SAME PANEL FOR THE DAILY DRAW ON ETHEREUM (plan 08 R4, gate G-D4), given the draw record: both routes carry chainId 1, every read
// and the claim are on Ethereum. Every answer must name chain 1 AND the draw record's badges, or nothing is claimed. The pot's path on
// Unichain Sepolia (a Mandate record) sends its bodies as before, with no chainId: {wallet}, then {wallet} to the request, {wallet, proof}.
//
// WHY THE VOUCHER IS ASKED FIRST ON BOTH PATHS (re-review of G-D4, 2026-11-24): World counts a person once per action and refuses a second
// proof (IDKit's "nullifier_replayed"), so a wallet whose claim was refused, or whose voucher ran out, can only get a new voucher from the
// site's ledger, never from World again.
//
// A VOUCHER IS SENT ONLY WHILE IT CAN STILL BE CLAIMED (review of G-D4, 2026-11-24): before the wallet is asked, the voucher's own deadline
// (decoded from the claim) must be more than VOUCHER_MARGIN_SECONDS after the chain's time, and on Ethereum the badges must say its number
// was never used (CredentialSbt.isNonceUsed). A used number is first held against the check: a wallet it counts has its badge (a claim that
// landed late, or under a wallet's sped-up hash). A claim the chain refused drops its voucher and goes back to Verify. A claim not seen
// after the watch keeps its hash: the panel offers Check again, never the same claim, until a receipt, the check, or the person says.
//
// WORLD'S WIDGET DROPS handleVerify's ERROR (@worldcoin/idkit 4.6.0 dist/index.js startHostVerify: `.catch(() => setHostVerifyResult("failed"))`)
// and then calls onError("failed_by_host_app"). So the panel holds the site's words itself before it throws, and onError keeps them.
//
// A WALLET SWITCH MID-FLOW (third review of G-D4, 2026-11-24): the component keeps one store for every account, so each flow is tied to the
// account it started for. Every write to the store, and onDone, goes through a guard that drops it once the panel's account (deps.current,
// read at once from a ref) is another one; the claim watch stops then too, and no claim is sent for the old account. A CLAIM IS KEPT
// OUTSIDE THE PANEL, IN THE ONE LEDGER OF SENDS (extend/sends.ts, seventh review of G-D4, 2026-11-24), shared with the draw page and
// mirrored into localStorage: an entry of its own, with an id, from the moment its voucher is read to its final receipt or the person's
// unlock of THAT claim. Every write goes by that id, so a stale flow (an orphaned watch, a wallet that answers late, a first claim refused
// after a second was sent) only ever changes its own claim, and a hash that arrives after an unlock holds the claim again, said plainly.
// A panel that mounts again (a disconnect, a switch to a wallet the jar counts, a reload, another tab) shows that claim, read first, never
// Verify or a second claim. Nothing is inferred from the wallet's nonce; only a receipt for the claim's own hash (read twice, a few seconds
// apart, before "not seen"), the check counting the wallet, the voucher's OWN number used (a fact about this claim), or the person's unlock
// ends it. A claim the wallet was asked for before a reload, or in another tab whose heartbeat is stale (a hint for words only: ninth
// review of G-D4, 2026-11-24), is said truly (the wallet may still show it), its unlock offered only once ASK_UNLOCK_MS has passed since
// its ask, its last fact and its last heartbeat, stored facts only (sends.ts unlockable), and that voucher's number and the check are watched until one shows
// the claim landed. In the page life that asked, the unlock waits ASK_UNLOCK_MS after the ask, and that page shows its own open request
// whatever another tab did. A wallet error other than the person's refusal leaves the claim pending, said so. The proof's POST waits
// PROOF_WAIT_MS at most. CLOSING WORLD'S WINDOW (its X, the backdrop, Escape): IDKit 4.6.0 calls only
// onOpenChange(false) there, never onError, so setOpen(false) while the step is still "world" brings Verify back (or Claim, when the site's
// voucher already came back). Once handleVerify began (IDKit's "Transmitting verification to host app") the step is "verifying": the site
// has the proof, so a close says the site is checking it, Verify stays disabled, and the site's answer decides (Claim, or its words).
//
// The flows are panelActions (a store in, the page's reads, site and wallet given), and the panel as drawn is PanelView: the component only
// keeps the store. extend/tests/world-verify.test.ts drives the same actions with a made-up site, chain and wallet.

import { useEffect, useMemo, useRef, useState } from "react";
import { IDKitRequestWidget, proofOfHuman, type IDKitResult, type RpContext } from "@worldcoin/idkit";
import { getAddress, isAddress, type Address, type Hex } from "viem";
import { decodeFunctionData } from "viem";
import { CREDENTIAL_ABI, verifyOpen } from "../calls";
import { DRAW_NETWORK, NETWORK, NETWORKS, draw as drawOfRecord, isTestChain, networkOfChain, type DrawRecord, type MandateRecord } from "../deployment";
import { drawCanRun } from "../draw-runs.mjs";
import { checkHumanOf, drawClient, head, humanRequest, humanVoucher, lensClient, nonceUsedOf, receiptOf, type Fetcher, type Reader, type Reading } from "../lens";
import { ASK_UNLOCK_MS, SENDS, SENDS_PREFIX, answerText, isRefusal, isTxHash, sendLedger, type ClaimEntry, type Ledger, type SendEnd, type SendEntry, type StorageFault, type UnlockAnswer, type Voucher } from "../sends";
import { problemOf } from "../use-account";
import { sendClaim, sendDrawClaim, tracked, walletOrError, type Eip1193 } from "../wallet";
import { Source } from "./frame";
import { NetA, useLoadNet } from "./net-link";
import { at, humanNets } from "./site";
import { withNet, type NetKey } from "../net";

type Request = { ok: true; app_id: `app_${string}`; action: string; signal: string; rp_context: RpContext; chainId: number };

/** One World ID, one wallet: said beside the draw's Verify. */
export const ONE_WALLET_WORDS =
  "One World ID counts for one wallet. If you verified before, here or on the test network, use that same wallet here: another wallet cannot be verified with the same World ID.";
/** The same rule, said on the test network's panel: the site keeps one ledger of people for every network, so the wallet verified there is
 *  the only one that World ID can ever verify for the draw on Ethereum. Words only: nothing the panel sends changes. */
export const TEST_WALLET_WORDS =
  "The wallet you verify here is the one wallet this World ID can use for the daily draw on Ethereum, which uses real ETH: verify with the wallet you mean to keep.";
/** TWENTY-FOURTH REVIEW: those words only while the daily draw can run (draw-runs.mjs, the one rule): until then nothing about the draw or
 *  real ETH, only the rule itself (the site keeps one ledger of people for every network). */
export const TEST_WALLET_CLOSED_WORDS = "The wallet you verify here is the one wallet this World ID can use on every network this site verifies for: verify with the wallet you mean to keep.";
export const testWalletWords = (d: Parameters<typeof drawCanRun>[0]): string => (drawCanRun(d) ? TEST_WALLET_WORDS : TEST_WALLET_CLOSED_WORDS);
/** Whether a badge claim on this chain is asked only over a storage that holds the ledger: every chain but a named test chain (real money). */
export const claimNeedsLedger = (chainId: number): boolean => !isTestChain(chainId);
/** The panel's wallet words by the network of the record it is drawn for: the test network's words only on a named test chain
 *  (deployment.ts isTestChain); on Ethereum, Base or Unichain, where the coins are real, the one-wallet rule. */
export const walletWordsFor = (chainId: number, d: Parameters<typeof drawCanRun>[0] = drawOfRecord): string => (isTestChain(chainId) ? testWalletWords(d) : ONE_WALLET_WORDS);
/** Added on the draw path to World's "rejected": World refuses a second proof for the same person, which is how a second wallet ends. */
export const ONE_WALLET_REJECTED = "If this World ID already verified another wallet, only that wallet can enter: trying again with this wallet will not work, so connect that wallet.";

const isDrawRecord = (rec: MandateRecord | DrawRecord): rec is DrawRecord => !("deployed" in rec);

/** The site's own words for a refusal: the panel shows them as they are (anything else thrown is said as "could not reach the site"). */
class SiteSaid extends Error {}

/** A voucher answer this record may use: ok, for the record's network, naming exactly the record's badges, and a claim TO those badges
 *  (tenth review: a claim to anything else could never be sent, so it is refused at the answer, like other badges). */
export function voucherFits(body: unknown, rec: { chainId: number; badges: Address | null }): body is Voucher {
  const b = body as { ok?: unknown; chainId?: unknown; badges?: unknown; step?: { to?: unknown } | null } | null;
  if (!b || b.ok !== true || b.chainId !== rec.chainId || rec.badges === null) return false;
  if (typeof b.badges !== "string" || !isAddress(b.badges, { strict: false }) || getAddress(b.badges) !== getAddress(rec.badges)) return false;
  if (typeof b.step !== "object" || b.step === null) return false;
  return typeof b.step.to === "string" && isAddress(b.step.to, { strict: false }) && getAddress(b.step.to) === getAddress(rec.badges);
}
/** The test network's voucher answer: ok, no other network named, and a claim TO the record's badges (eleventh review: as the draw's
 *  voucherFits, a claim to anything else could never be sent, so it is refused at the answer). */
const potFits = (body: unknown, rec: MandateRecord): body is Voucher => {
  // a main network's answer (second review of the switch): for that network by its chain id, naming exactly its badges, as the draw's
  if (!isTestChain(rec.chainId)) return voucherFits(body, rec);
  const b = body as { ok?: unknown; chainId?: unknown; step?: { to?: unknown } | null } | null;
  if (!b || b.ok !== true || !(b.chainId === undefined || b.chainId === rec.chainId) || rec.badges === null) return false;
  if (typeof b.step !== "object" || b.step === null) return false;
  return typeof b.step.to === "string" && isAddress(b.step.to, { strict: false }) && getAddress(b.step.to) === getAddress(rec.badges);
};
const wrongAnswer = (rec: { chainName: string }) => `The site answered for another network or other badges than ${rec.chainName}'s record: nothing is claimed.`;
/** The site's refusal on the draw path: its words, and for World's "rejected" the one-wallet rule too. */
function drawProblem(status: number, body: unknown): string {
  const words = verifyProblem(status, body);
  return (body as { reason?: unknown } | null)?.reason === "rejected" ? `${words} ${ONE_WALLET_REJECTED}` : words;
}
const answered = (body: unknown): boolean => (body as { ok?: unknown } | null)?.ok === true;

/** A request answer for another network, or one that names none (an older site): which, in words, never "chain undefined". */
const otherChain = (chainId: unknown, here: string): string =>
  typeof chainId === "number" ? `The site verifies for chain ${chainId}, ${here}: nothing was asked.` : `The site did not say which network it verifies for, and ${here}: nothing was asked.`;

export type DrawStart = { kind: "voucher"; voucher: Voucher } | { kind: "world"; request: Request } | { kind: "problem"; words: string };

/** The draw's first step: the voucher with no proof (a wallet World already counted gets it at once); on "bad-proof" only, the request
 *  World's widget needs, for chain 1. */
export async function startDrawVerify(account: string, rec: DrawRecord, f?: Fetcher): Promise<DrawStart> {
  const first = await humanVoucher(account, undefined, f, rec.chainId);
  if (first.status === 200 && answered(first.body)) return voucherFits(first.body, rec) ? { kind: "voucher", voucher: first.body } : { kind: "problem", words: wrongAnswer(rec) };
  const reason = (first.body as { reason?: unknown } | null)?.reason;
  if (first.status !== 400 || reason !== "bad-proof") return { kind: "problem", words: drawProblem(first.status, first.body) };
  const r = await humanRequest(account, f, rec.chainId);
  const body = r.body as Request | null;
  if (r.status !== 200 || !body?.ok) return { kind: "problem", words: drawProblem(r.status, r.body) };
  if (body.chainId !== rec.chainId) return { kind: "problem", words: otherChain(body.chainId, `this step is on ${rec.chainName}`) };
  return { kind: "world", request: body };
}

/** The network a pot's bodies name (second review of the switch): none on the test network, its bodies as before; on Base, Unichain or
 *  Ethereum the record's chain id, so the site answers for that network's badges and check, never the test network's. */
export const potChain = (rec: Pick<MandateRecord, "chainId">): number | undefined => (isTestChain(rec.chainId) ? undefined : rec.chainId);

/** The test network's first step, the same order with the same bodies as before (no chainId): the voucher with no proof, and on
 *  "bad-proof" only, the request World's widget needs. */
export async function startPotVerify(account: string, rec: MandateRecord, f?: Fetcher): Promise<DrawStart> {
  const first = await humanVoucher(account, undefined, f, potChain(rec));
  if (first.status === 200 && answered(first.body)) return potFits(first.body, rec) ? { kind: "voucher", voucher: first.body } : { kind: "problem", words: wrongAnswer(rec) };
  const reason = (first.body as { reason?: unknown } | null)?.reason;
  if (first.status !== 400 || reason !== "bad-proof") return { kind: "problem", words: verifyProblem(first.status, first.body) };
  const r = await humanRequest(account, f, potChain(rec));
  const body = r.body as Request | null;
  if (r.status !== 200 || !body?.ok) return { kind: "problem", words: verifyProblem(r.status, r.body) };
  if (body.chainId !== rec.chainId) return { kind: "problem", words: otherChain(body.chainId, `this page is on ${rec.chainName}`) };
  return { kind: "world", request: body };
}

/** World's proof, sent with chain 1; the voucher it answers with is held to chain 1 and the record's badges too. */
export async function drawProofVoucher(account: string, proof: unknown, rec: DrawRecord, f?: Fetcher): Promise<Voucher> {
  const r = await humanVoucher(account, proof, f, rec.chainId);
  if (r.status !== 200 || !answered(r.body)) throw new SiteSaid(drawProblem(r.status, r.body));
  if (!voucherFits(r.body, rec)) throw new SiteSaid(wrongAnswer(rec));
  return r.body;
}

/** World's proof on the test network, sent as before ({wallet, proof}). */
export async function potProofVoucher(account: string, proof: unknown, rec: MandateRecord, f?: Fetcher): Promise<Voucher> {
  const r = await humanVoucher(account, proof, f, potChain(rec));
  if (r.status !== 200 || !answered(r.body)) throw new SiteSaid(verifyProblem(r.status, r.body));
  if (!potFits(r.body, rec)) throw new SiteSaid(wrongAnswer(rec));
  return r.body;
}

/** A voucher is not sent when it runs out within this many seconds of the chain's time: the wallet, the person and the block take time. */
export const VOUCHER_MARGIN_SECONDS = 120n;

/** The voucher's issuer, number and deadline, decoded from the claim the site answered with (CredentialSbt.claim's own arguments). */
export function voucherTerms(step: { to: string; data: Hex }): { issuer: Address; nonce: bigint; deadline: bigint } {
  let args: readonly unknown[];
  try {
    args = decodeFunctionData({ abi: CREDENTIAL_ABI, data: step.data }).args ?? [];
  } catch {
    throw new Error("The site's answer is not a badge claim: nothing was sent.");
  }
  return { issuer: getAddress(args[0] as string), nonce: args[5] as bigint, deadline: args[6] as bigint };
}

/** Why a voucher is not sent: the words, whether the voucher is dropped (it can never be claimed), and, when its number was used and the
 *  check counts the wallet, that reading (the badge is in). */
export type Stop = { words: string; drop: boolean; human?: Reading<boolean> };

/** Why this voucher must not be sent, or null when it may. Read at the head of the record's own chain: the deadline against the chain's
 *  time plus VOUCHER_MARGIN_SECONDS; on Ethereum also the badges' isNonceUsed, and for a used number the check at the same block FIRST
 *  (a claim that landed late is a badge, not a dead voucher). A failed read sends nothing, in plain words. */
export async function voucherProblem(voucher: Voucher, rec: MandateRecord | DrawRecord, c: Reader, account: string): Promise<Stop | null> {
  let t: ReturnType<typeof voucherTerms>;
  try {
    t = voucherTerms(voucher.step);
  } catch {
    return { words: "The site's answer is not a badge claim: nothing was sent. Press Verify with World ID to ask again.", drop: true };
  }
  const unread = `${rec.chainName} could not be read just now: nothing was sent. Press Claim again in a moment.`;
  let h: { number: bigint; timestamp: bigint };
  try {
    h = (await head(c)).value;
  } catch {
    return { words: unread, drop: false };
  }
  if (t.deadline <= h.timestamp + VOUCHER_MARGIN_SECONDS) {
    return { words: "This voucher runs out in under two minutes, or already has: it is not sent. Press Verify with World ID to ask for a new one.", drop: true };
  }
  if (!isDrawRecord(rec)) return null;
  let used: boolean;
  try {
    used = (await nonceUsedOf(rec.badges as Address, t.issuer, t.nonce, h.number, c)).value;
  } catch {
    return { words: `Whether this voucher was already used could not be read on ${rec.chainName}: nothing was sent. Try again in a moment.`, drop: false };
  }
  if (!used) return null;
  const check = rec.humanCheck as Address;
  let human: Reading<boolean>;
  try {
    human = await checkHumanOf(check, account as Address, h.number, c);
  } catch {
    return { words: unread, drop: false };
  }
  if (human.value) return { words: `Your badge is in: the check on ${rec.chainName} counts this wallet as a verified human. Nothing more to send.`, drop: true, human };
  return {
    words: `This person's badge voucher was already used on ${rec.chainName}: a claim with it can only be refused, so nothing was sent. A badge that ran out after 365 days cannot be renewed here yet.`,
    drop: true,
  };
}

/** How a claim the chain answered ends: done, or refused, which drops the voucher and goes back to Verify (it is never offered again). */
export function claimEnd(got: { status: "success" | "reverted"; block: bigint }): { step: Step; clearVoucher: boolean; msg: string | null } {
  if (got.status === "success") return { step: "done", clearVoucher: false, msg: null };
  return {
    step: "idle",
    clearVoucher: true,
    msg: `The chain refused the claim in block ${got.block.toString()}: nothing moved except the network fee. That voucher is not offered again: press Verify with World ID to ask for a new one.`,
  };
}

/** What each refusal from the site means to the person; anything else gets the plain fallback. */
export const VERIFY_WORDS: Record<string, string> = {
  off: "Verification is off for this network on this site.",
  "bad-wallet": "Connect your wallet first.",
  "signing-not-set": "Verification is paused on this site: it cannot sign a badge.",
  taken:
    "This World ID is already counted for another wallet. One person, one badge: trying again with this wallet will not work. Only the wallet this World ID verified first can claim its badge, so connect that wallet.",
  "wrong-credential": "That proof is not a World ID Proof of Human.",
  "wrong-signal": "That proof was made for a different wallet.",
  "wrong-action": "That proof was made for another app.",
  "bad-action": "That proof was made for another app.",
  "bad-proof": "World's answer did not arrive whole. Try again.",
  "bad-nullifier": "World's answer did not arrive whole. Try again.",
  rejected: "World did not accept that proof.",
  unreachable: "World could not be reached. Try again in a moment.",
  "slow-down": "Too many tries. Wait a few minutes and try again.",
  "cross-site": "Open this page on access0x1.com to verify.",
  "too-large": "World's answer was too large to read.",
  "bad-chain": "This site does not verify for this network, so trying again will not help.",
};
export const VERIFY_FALLBACK = "That did not work. Try again in a moment.";

/** The site's answer as the person reads it: the reason's words, or the fallback (a 404 from a copy served elsewhere is "not open"). */
export function verifyProblem(status: number, body: unknown): string {
  const reason = body && typeof body === "object" ? (body as { reason?: unknown }).reason : undefined;
  if (typeof reason === "string" && Object.hasOwn(VERIFY_WORDS, reason)) return VERIFY_WORDS[reason]!; // own keys only: "toString" is no reason
  return status === 404 ? VERIFY_WORDS.off : VERIFY_FALLBACK;
}

/** What the panel says when World's widget ends with an error: the site's own words when the panel already holds them (IDKit dropped
 *  them), else World's reading of its own code. */
export function worldErrorWords(code: string | undefined, held: string | null): string {
  if (held) return held;
  if (code === "user_rejected" || code === "cancelled") return "You closed World's check before it finished: nothing was asked. Press Verify with World ID to start again.";
  if (code === "nullifier_replayed")
    return "World says this World ID already verified for this check, and the site does not count it for this wallet: trying again with this wallet will not work. Only the wallet this World ID verified first can claim its badge, so connect that wallet.";
  return "The check did not finish. You can try again.";
}

const UNSEEN_WORDS =
  "Your claim is not seen yet after two minutes. It may still land: press Check again, which reads the check and the claim, or Unlock: I checked my wallet, which reads them first too.";
/** A claim this wallet sent before the panel last showed it, shown again (read first) when it comes back: never a second claim while it may
 *  land. Said only beside the Check again button. */
export const BACK_WORDS = "This wallet's claim was sent before and is not seen yet: press Check again. No second claim is sent while it may still land.";
/** A claim the person unlocked whose hash the wallet gave after all (seventh review of G-D4, 2026-11-24): held again, said plainly. */
export const REOPENED_WORDS =
  "Your wallet sent it after all: this claim was unlocked on your word, and then your wallet gave its hash. It is held again until it is seen: press Check again. No second claim is sent while it may still land.";
/** The normal wait while this page's own wallet request is open: a status, never an error. */
export const IN_WALLET_WORDS = "Your wallet was asked to confirm this wallet's claim: confirm or reject it there. No second claim is sent meanwhile.";
/** A send the wallet was asked for whose heartbeat is stale or gone (another tab, or an earlier visit): the panel's and the draw page's
 *  words. A heartbeat is only a hint, so they are true and uncertain (ninth review of G-D4, 2026-11-24). Each of these three is followed by
 *  `unlockWords`, which never promises an unlock that is not drawn (tenth review). */
export const LOST_WORDS = "Your wallet may still show this request, from another tab or an earlier visit. Approve or reject it there.";
/** A send whose wallet gave an error other than the person's refusal after it was asked: whether it sent cannot be told. */
export const ERRED_WORDS = "Your wallet gave an error, so we cannot tell if it sent. Check the activity in your wallet: if this send is there, wait until it is done.";
/** A claim whose voucher read no page holds any more (its tab, or an earlier visit, went away before or while the wallet was asked). */
export const ORPHAN_WORDS = "A claim was being prepared in another tab or an earlier visit. Check your wallet: if it shows a request, approve or reject it there.";
/** The unlock's words after those: "you can unlock it" only while its button is drawn (`offered`); before that, when it appears (`left`,
 *  ms), counted down. */
export function unlockWords(offered: boolean, left: number | null): string {
  if (offered) return "If your wallet shows nothing, you can unlock it.";
  if (left === null || left <= 0) return "If your wallet shows nothing, an unlock appears here in a moment.";
  return `If your wallet shows nothing, an unlock appears here in ${Math.ceil(left / 1000)} s.`;
}
/** A wallet error after the wallet was asked that is not the person's refusal: the wallet's own words, quoted short, never "nothing was
 *  sent" (tenth review of G-D4, 2026-11-25). A message that reads like a rejection with no rejection code (4001, 5000) is said as that. */
export function walletSaid(e: unknown): string {
  // a wallet that answered with something that is not a transaction hash (eighteenth review): said as that, its answer quoted
  const bad = (e as { notAHash?: unknown } | null)?.notAHash;
  if (typeof bad === "string") return `${BAD_ANSWER_HEAD} (${bad.length > 140 ? `${bad.slice(0, 140).trimEnd()}…` : bad}).`;
  const o = e as { shortMessage?: unknown; message?: unknown; cause?: { message?: unknown } } | null;
  const raw = typeof e === "string" ? e : [o?.shortMessage, o?.message, o?.cause?.message].find((m): m is string => typeof m === "string" && m.trim() !== "") ?? "";
  if (/user (rejected|denied|cancel)|rejected the request|you rejected|request rejected|denied (transaction|message)/i.test(raw))
    return "Your wallet said it was rejected, but gave no rejection code, so we cannot be sure; check your wallet's activity before you unlock it.";
  const text = raw.replace(/\s+/g, " ").trim();
  if (!text) return "Your wallet gave no reason.";
  return `Your wallet said: ${text.length > 140 ? `${text.slice(0, 140).trimEnd()}…` : text}`;
}
/** A wallet's answer to eth_sendTransaction that is not a 0x-prefixed 32-byte hash (seventeenth review): never stored as a hash; thrown as
 *  an error after the wallet was asked, so the send stays held (erred) and the wallet's own answer is quoted by `walletSaid`: as an answer
 *  that is not a transaction hash, never as an error (eighteenth review). */
export function notAHash(answer: unknown): Error {
  // the text the ledger stores (nineteenth review): plain, at most 200 characters
  const text = answerText(answer);
  return Object.assign(new Error(`${text} (not a transaction hash)`), { name: "NotAHashError", notAHash: text });
}
/** The words of a send whose wallet answered with something that is not a transaction hash (eighteenth review): its answer quoted, then
 *  what to check, reconciled with the only way out, the person's unlock (nineteenth review: no hash is ever learned, so a send the wallet
 *  shows done, or none at all, is unlocked; one it shows pending is waited for there first); "you can unlock it" only while its unlock is
 *  drawn (`offered`), before that when it appears (`left`, ms). */
export const BAD_ANSWER_HEAD = "Your wallet answered with something that is not a transaction hash";
export const isBadAnswer = (said: string | null | undefined): said is string => typeof said === "string" && said.startsWith(BAD_ANSWER_HEAD);
export function badAnswerWords(said: string, offered: boolean, left: number | null): string {
  const way = offered ? "you can unlock it" : left === null || left <= 0 ? "an unlock appears here in a moment" : `an unlock appears here in ${Math.ceil(left / 1000)} s`;
  return `${said} Check your wallet's activity. If it shows this send still pending, wait for it there first. If it shows the send done, or shows nothing, ${way}.`;
}
/** The unlock of that send: the person's word that they checked their wallet's activity (twenty-first review: true for both cases its words
 *  allow, done or nothing; its own label, never the hashed send's receipt-first CHECKED_UNLOCK nor NO_REQUEST_UNLOCK, so a page and its
 *  tests tell the three presses apart). */
export const BAD_ANSWER_UNLOCK = "Unlock: I checked my wallet's activity";
/** The answer that is not a transaction hash an error carries (`notAHash`), as the ledger stores it, or undefined for any other error. */
export const badAnswerOf = (e: unknown): string | undefined => {
  const bad = (e as { notAHash?: unknown } | null)?.notAHash;
  return typeof bad === "string" ? bad : undefined;
};
/** Thrown right before eth_sendTransaction when the send's own entry was unlocked meanwhile (a long network switch): nothing goes out. Said
 *  only when an unlock fact exists (eleventh review). */
export const UNLOCKED_BEFORE_SEND = "This send was unlocked before your wallet was asked to send it: nothing was sent.";
/** A claim whose entry is gone or was pruned into a tombstone while it waited (a page frozen more than a day): nothing goes out (eleventh
 *  review; said only then, twelfth review, naming the button by its label). */
export const WAITED_WORDS = "This claim waited more than a day. Press Claim my badge to start it again.";
/** A draw send stopped right before eth_sendTransaction with no unlock fact (another tab pruned it, or it was cancelled): nothing goes out. */
export const STOPPED_BEFORE_SEND = "This send was stopped before your wallet was asked to send it: nothing was sent.";
/** What failed in the storage, by its cause (eighteenth review): site data full (a quota), blocked (no storage, or any other refusal), or a
 *  write that did not read back as written. Never a cause the ledger did not see. */
export function storageCause(f: StorageFault | null): string {
  if (f === "full") return "site data for access0x1.com is full";
  if (f === "unwritten") return "a record written to site data for access0x1.com did not read back as written";
  return "site data for access0x1.com is blocked";
}
const NOT_SAVED_FIX: Record<StorageFault, string> = { full: "Free some site data and reload.", blocked: "Allow site data and reload.", unwritten: "Reload and try again." };
/** The same while this page holds a send it could not save (twenty-first review): never "reload", which would lose that send's facts.
 *  TWENTY-SECOND REVIEW: ONE STORAGE INSTRUCTION AT A TIME: never "free" or "clear" site data either (the quota is the whole origin's, and
 *  freeing it means clearing the site data that holds that send's record, which its own line forbids): finish or check that send first. */
/** TWENTY-THIRD REVIEW: NO "FREE SITE DATA" WHILE A SEND IS HELD, ANYWHERE: not even "free space only after…" or "change the setting only
 *  after…": while this page holds a send it could not save, every line says only to keep this tab open (the send is kept here, and its
 *  record is no longer needed once it ends); the storage remedy is said once nothing is held. */
export const HOLD_KEEP_WORDS = "Keep this tab open: the send it could not save is kept here, and its record is no longer needed once it ends.";
const NOT_SAVED_HOLD_FIX: Record<StorageFault, string> = {
  full: `${HOLD_KEEP_WORDS} Finish or check that send first. Do not reload meanwhile.`,
  blocked: `${HOLD_KEEP_WORDS} Finish or check that send first. Do not reload meanwhile.`,
  unwritten: `${HOLD_KEEP_WORDS} Finish or check that send first. Do not reload meanwhile.`,
};
/** TWENTY-FOURTH REVIEW: HELD MEANS EVERY PENDING SEND, NOT ONLY THE UNSAVED ONES. While any send is pending in the ledger (every wallet,
 *  kind and network, saved or not: `Ledger.anyPending`), freeing or clearing site data would erase its record and release it with no
 *  receipt and no unlock, so no line says to: it says keep this tab open and finish or check that send first; the storage remedy is said
 *  once nothing is pending. */
/** TWENTY-FIFTH REVIEW: THE HOLD LINE NAMES WHAT IT HOLDS: the sends are named one per line below it (`HeldSends`), and "keep this tab open"
 *  is said only beside a send this tab holds live. */
export const PENDING_HOLD_WORDS = "A send is still pending, held by its record in site data: finish or unlock each one first (named below). Once it has ended, this line says what to do about site data.";
/** What a held send is, by its kind and call (twenty-fifth review). */
const HELD_WHAT: Partial<Record<string, string>> = { tip: "Tip", enter: "Enter", close: "Close", expire: "Expire", claimPrize: "Prize claim", approve: "Approval", donate: "Donation" };
export const heldWhat = (e: Pick<SendEntry, "kind"> & { call?: { name?: string } }): string => (e.kind === "claim" ? "Badge claim" : (HELD_WHAT[e.call?.name ?? ""] ?? "Send"));
/** The network a held send is on, as the person knows it: Ethereum, or the record's test network. */
export const heldNetwork = (chainId: number): string => {
  if (chainId === DRAW_NETWORK.chainId) return DRAW_NETWORK.chainName;
  const name = Object.values(NETWORKS).find((n) => n.chainId === chainId)?.chainName;
  // "test network" only for a named test chain (deployment.ts isTestChain): Base and Unichain are real money
  return name ? (isTestChain(chainId) ? `the ${name} test network` : name) : `network ${chainId}`;
};
const shortWallet = (a: string): string => (a.length > 12 ? `${a.slice(0, 6)}…${a.slice(-4)}` : a);
/** The page that shows, checks and unlocks a held send (twenty-sixth review: BY ITS NETWORK, never by its kind alone): every Ethereum send,
 *  a jar send or a badge claim, is finished inside the draw page (its badge panel runs there with the draw record), and only where that
 *  page is in the export (`drawPage`); a badge claim on a network where Verified humans runs (Base, Unichain, Ethereum: a pot named) on
 *  that page with that network named (?net=), an Ethereum claim there only where the draw page is not; anything else on no page of this
 *  site. */
export type HeldPage = "draw" | "human";
/** The switch's network where Verified humans runs on this chain (its record names a pot: site.ts humanNets), or null (second review of
 *  the switch: the page is in the export for those networks only, and a link to it names that network, never this load's). */
export const humanNetOf = (chainId: number): NetKey | null => humanNets().find((k) => NETWORKS[k].chainId === chainId) ?? null;
export const heldPage = (e: Pick<SendEntry, "kind" | "chainId">, drawPage: boolean): HeldPage | null =>
  e.chainId === DRAW_NETWORK.chainId && drawPage ? "draw" : e.kind === "claim" && humanNetOf(e.chainId) !== null ? "human" : null;
const HELD_LINK: Record<HeldPage, { path: string; label: string }> = {
  draw: { path: "/draw/", label: "the Daily draw page" },
  human: { path: "/human/", label: "the Verified humans page" },
};
/** THE HELD SENDS, ONE LINE EACH (twenty-fifth review): what it is, its wallet, its network, and the page that finishes it.
 *  TWENTY-SIXTH REVIEW: the page is chosen by the send's network (`heldPage`); on that page itself (`here`) the line says "on this page"
 *  and links nowhere; a send this tab holds live gets NO link at all (following one is a navigation, which drops this tab's hold on it as a
 *  reload would): it says only that this tab holds it and to keep the tab open. `unread`: records of sends this page cannot read, which
 *  hold the storage remedy back too: with nothing else held, the one line says so, so the hold words never point at an empty list. */
export function HeldSends({ sends, live, drawPage, here = null, unread = 0 }: { sends: SendEntry[]; live: (id: string) => boolean; drawPage: boolean; here?: HeldPage | null; unread?: number }) {
  // "on this page" for Verified humans only when the send is on this load's network: that page reads its own network only
  const loadNet = useLoadNet() ?? "test";
  if (sends.length === 0 && unread === 0) return null;
  return (
    <ul className="hint" data-held-sends="true">
      {sends.map((e) => {
        const head = `${heldWhat(e as SendEntry & { call?: { name?: string } })} from ${shortWallet(e.account)} on ${heldNetwork(e.chainId)}: `;
        if (live(e.id)) return <li key={e.id}>{`${head}this tab holds it. Keep this tab open until it ends.`}</li>;
        const page = heldPage(e, drawPage);
        const humanNet = page === "human" ? humanNetOf(e.chainId) : null;
        const onThisPage = page !== null && page === here && (page !== "human" || humanNet === loadNet);
        return (
          <li key={e.id}>
            {page === null ? (
              `${head}the page that finishes it is not on this site now; it stays held until it ends.`
            ) : onThisPage ? (
              `${head}finish or unlock it with that wallet on this page.`
            ) : (
              <>
                {`${head}finish or unlock it with that wallet on `}
                {humanNet !== null ? <a href={withNet(at(HELD_LINK.human.path), humanNet)}>{HELD_LINK.human.label}</a> : <NetA href={at(HELD_LINK[page].path)}>{HELD_LINK[page].label}</NetA>}
                {"."}
              </>
            )}
          </li>
        );
      })}
      {unread > 0 && (
        <li key="unread">{`${unread === 1 ? "A record" : `${unread} records`} of a send in site data cannot be read: forget ${unread === 1 ? "it" : "them"} where this page shows ${unread === 1 ? "it" : "them"}.`}</li>
      )}
    </ul>
  );
}
/** On Ethereum, a storage that cannot hold the ledger of sends (eleventh review): the pages ask no wallet to send, said by what failed
 *  NOW (eighteenth review); for the badge claim, which carries no value (twelfth review), never "real ETH"; `hold`: this page holds a send
 *  it could not save, so never "reload" (twenty-first review); `pending`: a send is pending anywhere in the ledger (twenty-fourth review),
 *  so never "free" or "allow" site data, nor "reload". */
export const notSavedWords = (f: StorageFault | null, claim = false, hold = false, pending = false): string =>
  `This page cannot save what it sends here (${storageCause(f)}), so it will not ask your wallet to send ${claim ? "the claim" : "real ETH"}. ${hold ? NOT_SAVED_HOLD_FIX[f ?? "blocked"] : pending ? PENDING_HOLD_WORDS : NOT_SAVED_FIX[f ?? "blocked"]}`;
/** What failed at the press, in the past (twenty-second review): a refusal kept on the page once a fresh probe passes and nothing this page
 *  holds is unsaved, when "cannot save … is full" may no longer be true (the person freed or allowed site data since). */
const NOT_SENT_CAUSE: Record<StorageFault, string> = {
  full: "site data for access0x1.com was full",
  blocked: "site data for access0x1.com was blocked",
  unwritten: "a record written to site data for access0x1.com did not read back as written",
};
// TWENTY-FOURTH REVIEW: "If site data is still full": the person may have freed it since the press (no write lands until they press again)
const NOT_SENT_FIX: Record<StorageFault, string> = { full: "If site data is still full, free some, then press again.", blocked: "Allow site data, then press again.", unwritten: "Press again." };
/** TWENTY-THIRD REVIEW: drawn only while nothing is held and a fresh probe passes; `gone`: the cause is gone (`causeGone`: the probe
 *  passes, so site data is not blocked now, and the last write that did not land was not a quota error), so the words give no "free" or
 *  "allow" step, only "Press again."; while a quota error is still this page's last word (the probe fits, a record may not: quota.ts),
 *  its remedy. Never "your wallet was asked nothing": it may have been asked to switch networks and for its accounts before the last gate
 *  refused; it was not asked to send. */
export const notSentWords = (f: StorageFault | null, claim = false, gone = true, pending = false): string =>
  `${claim ? "Your claim was not sent" : "Nothing was sent"}: this page could not save its record when you pressed (${NOT_SENT_CAUSE[f ?? "blocked"]}), so your wallet was not asked to send. ${pending ? PENDING_HOLD_WORDS : gone ? "Press again." : NOT_SENT_FIX[f ?? "blocked"]}`;
/** A refusal for storage as the draw page says it (twenty-second review): in the present while the storage fails a fresh probe NOW or this
 *  page holds a send it could not save (`now`), else in the past. */
/** The cause of a refusal is gone (twenty-third review): with a fresh probe passing (the only time the past tense is drawn), every cause
 *  but a quota error the ledger still has as its last write (`fault()`). */
export const causeGone = (ledger: Pick<Ledger, "fault"> | undefined): boolean => (typeof ledger?.fault === "function" ? ledger.fault() !== "full" : true);
/** `pending` (twenty-fourth review): a send is pending anywhere in the ledger (`Ledger.anyPending`): no free or allow step, present or past. */
export const refusedWords = (f: StorageFault | null, claim: boolean, now: boolean, hold: boolean, gone = true, pending = false): string =>
  now || hold ? notSavedWords(f, claim, hold, pending) : notSentWords(f, claim, gone, pending || hold);
/** The cause those words name (twenty-first review: a refused press keeps its cause once the storage's own measure no longer has one). */
export function notSavedCause(m: string | null | undefined): StorageFault | null {
  if (!isNotSavedWords(m)) return null;
  for (const f of ["full", "blocked", "unwritten"] as const) if (m!.startsWith(`This page cannot save what it sends here (${storageCause(f)})`)) return f;
  return null;
}
/** Those words, whatever their cause: the claim's (`claim` true), the real-ETH send's (false), or either (undefined). */
export function isNotSavedWords(m: string | null | undefined, claim?: boolean): boolean {
  if (typeof m !== "string" || !m.startsWith("This page cannot save what it sends here (")) return false;
  const isClaim = m.includes("so it will not ask your wallet to send the claim.");
  return claim === undefined || claim === isClaim;
}
/** After a send whose facts could not be saved (its hash in this page's memory only, twelfth review): never "will not ask your wallet", never
 *  "reload", which would forget the only copy of the hash. While a watch of this page reads its receipt: keep this tab open. */
export const NOT_SAVED_AFTER_TAIL = "but this page could not save it. Keep this tab open until it is seen on the chain; do not reload or clear site data.";
/** The same once no watch runs for it (fourteenth review: the watch gave up, or it is not the connected wallet's send): its own Check again. */
export const NOT_SAVED_CHECK_TAIL = "but this page could not save it. Press Check again to read it on the chain; do not reload or clear site data until it is seen.";
/** Each send by name (fourteenth review: a line said page-wide names the send, never a bare "this"). */
const SEND_NAMES: Record<string, string> = { approve: "approval", tip: "tip", enter: "entry", close: "close", expire: "expire", claimPrize: "prize claim" };
export const sendName = (e: Pick<SendEntry, "kind"> & { call?: { name: string } }): string => (e.kind === "claim" ? "badge claim" : (SEND_NAMES[e.call?.name ?? ""] ?? e.call?.name ?? "send"));
export const notSavedAfterWords = (hash: Hex, what: string, account: string, watched = true): string =>
  `The wallet ${account} sent this ${what} (hash ${hash}), ${watched ? NOT_SAVED_AFTER_TAIL : NOT_SAVED_CHECK_TAIL}`;
/** Those words as drawn: the wallet that sent it and the send's name (said page-wide, whatever wallet is connected now), its hash with its
 *  link on Etherscan (only Ethereum's sends are said so); with no watch running, "Check again" for THAT send (`checkAgain`: drawn here
 *  unless the page already offers it beside the same send, `own`). */
const ETHERSCAN = DRAW_NETWORK.explorer;
export function NotSavedAfter({
  hash,
  what,
  account,
  watched,
  checkAgain,
  own = false,
  busy = false,
  none = false,
  failed = false,
  unlock,
  repair,
  repairFailed = null,
  locks,
  repairOwn = false,
}: {
  hash: Hex;
  what: string;
  account: string;
  watched: boolean;
  checkAgain?: () => void;
  own?: boolean;
  busy?: boolean;
  /** Check again found no receipt yet */
  none?: boolean;
  /** Check again could not read the chain (fifteenth review: never "not seen") */
  failed?: boolean;
  /** the unlock of THAT send, drawn only while it is offered (sixteenth review: after its own Check again read the receipt twice and found
   *  none, and never for a kept copy whose key is spoiled), with UNLOCK_WORDS beside it */
  unlock?: () => void;
  /** "Repair that record" of a kept copy whose key is spoiled (sixteenth review), with REPAIR_WORDS beside it */
  repair?: () => void;
  /** its last Repair could not write, by its cause (seventeenth and eighteenth reviews) */
  repairFailed?: StorageFault | null;
  /** what this kept copy locks in this tab (eighteenth review), said beside its Repair */
  locks?: string;
  /** the Repair is of this tab's own send (twenty-first review): OWN_REPAIR_WORDS beside it */
  repairOwn?: boolean;
}) {
  return (
    <>
      <p role="alert" className="hint" data-kind="error">
        The wallet <code>{account}</code> sent this {what} (hash <code>{hash}</code>,{" "}
        <a href={`${ETHERSCAN}/tx/${hash}`} target="_blank" rel="noreferrer">
          open it on Etherscan
        </a>
        ), {watched ? NOT_SAVED_AFTER_TAIL : NOT_SAVED_CHECK_TAIL}
        {!watched && (failed ? ` ${CHECK_FAILED_WORDS}` : none ? " Not seen on the chain yet." : "")}
      </p>
      {!watched && !own && checkAgain && (
        <button type="button" onClick={checkAgain} disabled={busy}>
          Check again
        </button>
      )}
      {unlock && (
        <>
          <button type="button" onClick={unlock} disabled={busy}>
            {CHECKED_UNLOCK}
          </button>
          <p className="hint">{UNLOCK_WORDS}</p>
        </>
      )}
      {repair && <RepairLine repair={repair} busy={busy} failed={repairFailed} locks={locks} own={repairOwn} />}
    </>
  );
}
/** A send that ended (its final receipt read here) whose record this page could not save, its key holding text this page cannot read
 *  (twentieth review): said page-wide as ended, never "keep this tab open" or Check again; a kept copy with its Repair, else with the
 *  Forget of that record beside it. */
export const endedNotSavedWords = (e: Pick<SendEntry, "kind" | "account"> & { call?: { name: string }; end?: SendEnd }, hash: Hex | null, kept: boolean): string =>
  `The wallet ${e.account}'s ${sendName(e)}${hash ? ` (hash ${hash})` : ""} ${e.end?.status === "success" ? "is done" : e.end?.status === "reverted" ? "ended (it reverted, only the network fee was spent)" : "ended"}: its final receipt was read here, but this page could not save that, because its record cannot be read. ${kept ? "Repair that record to write it back, or forget that record to send again." : "Forget that record below to send again."}`;
/** A kept copy whose key is spoiled (sixteenth review): never an unlock, only its repair, which writes back what this page knows of it. */
export const REPAIR_UNLOCK = "Repair that record";
export const REPAIR_WORDS = "The record of this send could not be read: repairing writes back what this page knows of it.";
/** Beside the Repair of this tab's own send whose key spoiled (twenty-first review): until it is repaired its facts live in this page only. */
export const OWN_REPAIR_WORDS = "This page could not save the record of this send: keep this page open until it is repaired.";
/** A Repair whose write did not reach the storage (seventeenth review): the record stays as it was, unreadable and held; never "reload";
 *  said by its cause (eighteenth review): site data full, blocked, or a write that did not read back. */
export function repairFailedWords(f: StorageFault): string {
  // TWENTY-THIRD REVIEW: a Repair line is drawn only beside a send this page holds and could not save: never "free" or "allow" site data
  // (freeing it erases the record), only keep this tab open
  const why =
    f === "full"
      ? "site data for access0x1.com is full, so this page could not write it back"
      : f === "blocked"
        ? "site data for access0x1.com is blocked, so this page could not write it back"
        : "the record could not be written back (site data for access0x1.com did not read back what this page wrote)";
  return `The record could not be repaired: ${why}. It stays held. ${HOLD_KEEP_WORDS} Press Repair that record again later; do not reload until it is repaired or it has ended.`;
}
/** A Repair that wrote the record back and read it back equal (eighteenth review). */
export const REPAIRED_WORDS = "That record is repaired.";
/** What a kept copy locks in the tab that keeps it (eighteenth review): only its own wallet's sends of its kind on this network; a tab that
 *  reads the spoiled record afresh cannot tell what it is, so it sends nothing at all until it is repaired. */
/** TWENTY-SECOND REVIEW: named by what the last gate holds, which is keyed by kind: a draw send (kind 'jar') holds EVERY draw send of that
 *  wallet, never only another one of its name. */
const JAR_SENDS = ["tip", "enter", "close", "expire", "claimPrize", "approve"].map((name) => sendName({ kind: "jar", call: { name } }));
export const keptLocksWords = (e: Pick<SendEntry, "kind" | "account"> & { call?: { name: string } }): string => {
  const what = e.kind === "jar" ? `none of the draw's sends (${JAR_SENDS.slice(0, -1).join(", ")} or ${JAR_SENDS[JAR_SENDS.length - 1]})` : `no other ${sendName(e)}`;
  return `Until it is repaired, this page sends ${what} from wallet ${e.account}; a new tab cannot read the record and sends nothing at all.`;
};
export function RepairLine({ repair, busy, failed = null, locks, own = false }: { repair: () => void; busy: boolean; failed?: StorageFault | null; locks?: string; own?: boolean }) {
  return (
    <>
      <button type="button" onClick={repair} disabled={busy}>
        {REPAIR_UNLOCK}
      </button>
      <p className="hint">{REPAIR_WORDS}</p>
      {own && (
        <p role="alert" className="hint" data-kind="error">
          {OWN_REPAIR_WORDS}
        </p>
      )}
      {locks && <p className="hint">{locks}</p>}
      {failed && (
        <p role="alert" className="hint" data-kind="error">
          {repairFailedWords(failed)}
        </p>
      )}
    </>
  );
}
/** Check again of an unsaved send whose receipt read failed (fifteenth review). */
export const CHECK_FAILED_WORDS = "Could not read the chain; press Check again.";
/** The unlock of a send with a hash, on the person's word. */
export const CHECKED_UNLOCK = "Unlock: I checked my wallet";
const article = (what: string) => (/^[aeiou]/i.test(what) ? "An" : "A");
/** A send held only in this page's memory with no hash (fourteenth review), said page-wide for every wallet, by the entry's ACTUAL state
 *  (fifteenth review), naming the send (tip, entry, close, badge claim): not asked yet (its wallet is got ready or asked to switch
 *  networks); asked, with this page holding the wallet's promise ("switch back" only while another wallet is connected); the wallet answered
 *  with an error (the ERRED words, its own reason quoted, and the unlock); or asked by another tab or an earlier visit (a copy only read
 *  here, the LOST words and the unlock). Never "waiting" or "answer it" for a request that ended. */
export function unsavedAskWords(
  e: Pick<SendEntry, "kind" | "account" | "askedAt"> & { erred?: true; call?: { name: string } },
  o: { here: boolean; held: boolean; said?: string | null; offered?: boolean; left?: number | null; kept?: boolean },
): string {
  const what = sendName(e);
  const a = `${article(what)} ${what} from wallet ${e.account}`;
  // never asked (sixteenth review): the last gate never sends an entry whose own record does not read back (twentieth review: measured at
  // the moment of asking), so it is said as stopped, never "finish" or "being prepared"
  if (e.askedAt === null)
    return `${a} was stopped before your wallet was asked to send it, because this page could not save it. Nothing was sent; if your wallet shows a network prompt, cancel it.`;
  // a kept copy whose key is spoiled (sixteenth review): no unlock is offered, its record is repaired first (said beside its button)
  const unlock = o.kept ? "" : ` ${unlockWords(!!o.offered, o.left ?? null)}`;
  // a wallet that answered with something that is not a transaction hash (eighteenth review): said as that, never "gave an error"
  if (e.erred && isBadAnswer(o.said)) return `${a} was asked, and this page could not save it. ${o.kept ? o.said : badAnswerWords(o.said, !!o.offered, o.left ?? null)}`;
  // the wallet's own reason, quoted, ends its sentence before the next one (sixteenth review)
  const said = o.said ? ` ${/[.!?…"”]$/.test(o.said) ? o.said : `${o.said}.`}` : "";
  if (e.erred) return `${a} was asked, and this page could not save it. ${ERRED_WORDS}${said}${unlock}`;
  if (o.held)
    return `${a} is waiting in your wallet, and this page could not save it. Answer it in your wallet${o.here ? "" : ` (switch back to ${e.account} to see it here)`}; do not reload until it is answered.`;
  return `${a} was asked by another tab or an earlier visit, and this page could not save it. ${LOST_WORDS}${unlock}`;
}
export function UnsavedAskLine({
  words,
  unlock,
  label = NO_REQUEST_UNLOCK,
  repair,
  repairFailed = null,
  locks,
  repairOwn = false,
  busy = false,
}: {
  words: string;
  unlock?: () => void;
  /** the unlock's label (eighteenth review: a wallet's answer that is not a hash is unlocked as "no such send") */
  label?: string;
  repair?: () => void;
  repairFailed?: StorageFault | null;
  locks?: string;
  repairOwn?: boolean;
  busy?: boolean;
}) {
  return (
    <>
      <p role="alert" className="hint" data-kind="error">
        {words}
      </p>
      {unlock && (
        <>
          <button type="button" onClick={unlock} disabled={busy}>
            {label}
          </button>
          <p className="hint">{UNLOCK_WORDS}</p>
        </>
      )}
      {repair && <RepairLine repair={repair} busy={busy} failed={repairFailed} locks={locks} own={repairOwn} />}
    </>
  );
}
/** What the unsaved lines read of the ledger: who holds a send's promise, its unlock on the 60 s rule of stored facts, and whether it is a
 *  kept copy whose key is spoiled (with that key's text as shown, for its repair). */
type LineLedger = Pick<Ledger, "isLive" | "unlockable" | "unlockAt"> & Partial<Pick<Ledger, "kept" | "repairable" | "unreadText" | "repairFailed">>;
/** The page-wide lines of every send this page holds whose facts could not be saved: a hash with its Check again once no watch runs, or no
 *  hash yet, said by its state (fourteenth and fifteenth reviews). The unlock of THAT send, with UNLOCK_WORDS beside it (sixteenth review),
 *  is drawn only where the ledger offers it: with no hash, on the 60 s rule (`unlockable`); with a hash, once its own Check again read the
 *  receipt twice, 3 s apart, and found none (as SentLine's release), no watch running; and never where the page already offers it beside
 *  the same send (`ownUnlock`). A kept copy whose key is spoiled gets no unlock, only "Repair that record" (drawn here only). */
export function UnsavedLines({
  sends,
  connected,
  checkAgain,
  checking,
  none,
  failed,
  ownCheck,
  ledger,
  unlock,
  ownUnlock,
  repair,
  forget,
  now = Date.now,
}: {
  sends: SendEntry[];
  connected: string | null;
  checkAgain: (id: string) => void;
  checking: string | null;
  none: ReadonlySet<string>;
  failed?: ReadonlySet<string>;
  ownCheck?: (id: string) => boolean;
  ledger?: LineLedger;
  unlock?: (id: string, hash: Hex | null) => void;
  ownUnlock?: (id: string) => boolean;
  /** "Repair that record" of a kept copy, with the spoiled text as this line showed it */
  repair?: (id: string, shown: string) => void;
  /** TWENTY-FOURTH REVIEW: the Forget of an ENDED kept copy's record (its send ended here by its final receipt, so its record is no longer
   *  needed): with the spoiled text as this line showed it; the ledger removes it only while it still holds that text */
  forget?: (id: string, shown: string) => void;
  now?: () => number;
}) {
  const kept = (id: string) => !!ledger?.kept?.(id);
  const offered = (id: string, hash: Hex | null) =>
    !!ledger && !!unlock && !kept(id) && (hash === null ? ledger.unlockable(id) : none.has(id) && !failed?.has(id) && !isWatched(id));
  const drawn = (id: string, hash: Hex | null) => offered(id, hash) && !ownUnlock?.(id);
  // THE REPAIR BUTTON IS DRAWN WHEREVER ITS WORDS ARE, for a kept copy and for this tab's own pending send whose key spoiled (twenty-first
  // review: its facts, a hash among them, live in this page's memory only until it is repaired)
  const repairable = (id: string) => (typeof ledger?.repairable === "function" ? ledger.repairable(id) : kept(id));
  const ownSpoiled = (id: string) => repairable(id) && !kept(id);
  // the spoiled text as drawn now: the repair writes over it only while it still holds exactly this
  const repairOf = (id: string) => {
    const shown = repairable(id) && repair ? (ledger?.unreadText?.(`${SENDS_PREFIX}${id}`) ?? null) : null;
    return shown === null ? undefined : () => repair!(id, shown);
  };
  // an ended kept copy's Forget (twenty-fourth review), with the spoiled text as drawn now
  const forgetOf = (id: string) => {
    const shown = forget ? (ledger?.unreadText?.(`${SENDS_PREFIX}${id}`) ?? null) : null;
    return shown === null ? undefined : () => forget!(id, shown);
  };
  return (
    <>
      {sends.map((e) => {
        // ended here, its record unreadable (twentieth review): said as ended, with its Repair when kept (and, twenty-fourth review, its
        // Forget: the send ended, so its record is no longer needed)
        if (e.status !== "pending")
          return (
            <span key={e.id}>
              <p role="alert" className="hint" data-kind="error">
                {endedNotSavedWords(e, e.hash, kept(e.id))}
              </p>
              {repairOf(e.id) && <RepairLine repair={repairOf(e.id)!} busy={checking !== null} failed={ledger?.repairFailed?.(e.id) ?? null} />}
              {kept(e.id) && forgetOf(e.id) && (
                <button type="button" onClick={forgetOf(e.id)} disabled={checking !== null}>
                  {FORGET_UNLOCK}
                </button>
              )}
            </span>
          );
        if (e.hash) {
          const hash = e.hash;
          return (
            <NotSavedAfter
              key={e.id}
              hash={hash}
              what={sendName(e)}
              account={e.account}
              watched={isWatched(e.id)}
              checkAgain={() => checkAgain(e.id)}
              own={!!ownCheck?.(e.id)}
              busy={checking !== null}
              none={none.has(e.id)}
              failed={!!failed?.has(e.id)}
              unlock={drawn(e.id, hash) ? () => unlock!(e.id, hash) : undefined}
              repair={repairOf(e.id)}
              repairFailed={ledger?.repairFailed?.(e.id) ?? null}
              locks={repairable(e.id) ? keptLocksWords(e) : undefined}
              repairOwn={ownSpoiled(e.id)}
            />
          );
        }
        const at = ledger?.unlockAt(e.id) ?? null;
        const said = saidOf(e, true);
        const words = unsavedAskWords(e, {
          here: !!connected && connected.toLowerCase() === e.account,
          held: !!ledger?.isLive(e.id),
          said,
          offered: offered(e.id, null),
          left: at === null ? null : at - now(),
          kept: kept(e.id),
        });
        return (
          <UnsavedAskLine
            key={e.id}
            words={words}
            unlock={drawn(e.id, null) ? () => unlock!(e.id, null) : undefined}
            label={e.erred && isBadAnswer(said) ? BAD_ANSWER_UNLOCK : NO_REQUEST_UNLOCK}
            repair={repairOf(e.id)}
            repairFailed={ledger?.repairFailed?.(e.id) ?? null}
            locks={repairable(e.id) ? keptLocksWords(e) : undefined}
            repairOwn={ownSpoiled(e.id)}
            busy={checking !== null}
          />
        );
      })}
    </>
  );
}
/** The watches of this page life that read a send's receipt now, by entry id: while one runs, its unsaved line says keep this tab open. */
const WATCHED = new Set<string>();
const WATCH_FNS = new Set<() => void>();
export function watchingSend(id: string, on: boolean): void {
  if (on) WATCHED.add(id);
  else WATCHED.delete(id);
  for (const f of [...WATCH_FNS]) {
    try {
      f();
    } catch {
      // one listener's failure is its own
    }
  }
}
export const isWatched = (id: string): boolean => WATCHED.has(id);
export const onWatchChange = (fn: () => void): (() => void) => {
  WATCH_FNS.add(fn);
  return () => void WATCH_FNS.delete(fn);
};
/** "Check again" for one send by its id, page-wide (fourteenth review): its hash's receipt read twice, RECEIPT_AGAIN_MS apart; a final
 *  receipt ends that send (its own fact), none keeps it. Answers whether it is resolved. */
export async function recheckById(sends: Ledger, id: string, reader: Reader, wait: (ms: number) => Promise<void> = (ms) => new Promise((r) => setTimeout(r, ms))): Promise<boolean> {
  const e = sends.get(id);
  const hash = e?.hash;
  if (!e || !hash || e.status !== "pending") return true;
  let r = await receiptOf(hash, reader);
  if (!r) {
    await wait(RECEIPT_AGAIN_MS);
    r = await receiptOf(hash, reader);
  }
  if (!r) return false;
  sends.resolve(id, r.status === "success" ? "landed" : "refused", { status: r.status, block: r.block });
  return true;
}
/** THE ACCOUNT PIN (fourteenth review), right before eth_sendTransaction, before the last gate: the wallet's account read again
 *  (eth_accounts); anything but this send's own account (another one, none, or no answer) sends nothing, and the send is dropped (its
 *  wallet was never asked to send). `button`: the button to press again. */
export const movedWords = (to: string | null, account: string, button: string): string =>
  to
    ? `Your wallet moved to ${to} before the send was asked, so nothing was sent. Press ${button} again.`
    : `Your wallet did not show the account ${account} before the send was asked, so nothing was sent. Press ${button} again.`;
export async function pinAccount(provider: Eip1193, account: string, sends: Ledger, id: string, button: string): Promise<void> {
  let to: string | null = null;
  try {
    const got = (await provider.request({ method: "eth_accounts" })) as unknown;
    to = Array.isArray(got) && typeof got[0] === "string" ? got[0] : null;
  } catch {
    to = null;
  }
  if (to !== null && to.toLowerCase() === account.toLowerCase()) return;
  sends.drop(id);
  sends.shown(id);
  throw new Error(movedWords(to, account, button));
}
/** Said when the ledger holds a send of this wallet that the page's own last send does not show (another tab's, one this page cannot
 *  follow, a hash that came late to a send unlocked meanwhile, or a record it cannot read): the wallet is never asked. It names no cause it
 *  cannot know (eighth review of G-D4). */
export const HELD_WORDS = "A send of this wallet has not resolved yet: nothing else is sent until it lands, is refused, or you unlock it.";
/** This page holds a send whose wallet is not asked yet (its network or the jar read through the wallet, or the voucher read, twelfth
 *  review): never "asked to confirm". Cancel is offered READY_CANCEL_MS after it began (at once while the wallet is asked to switch). */
export const READY_WORDS = "Getting your wallet ready…";
export const READY_CANCEL_MS = 10_000;
/** Another tab (or an earlier visit) asked its wallet to switch networks for this send (its mirrored `switching` fact, twelfth review). */
export const SWITCH_THERE_WORDS = "Another tab or an earlier visit of this page asked your wallet to switch networks for this: approve or reject it there. Nothing is sent meanwhile.";
/** Another tab (or an earlier visit) holds a send whose wallet is not asked yet and is not switching networks (thirteenth review): it is
 *  getting its wallet ready, never "waiting for your wallet to confirm". */
export const READY_THERE_WORDS = "Another tab or an earlier visit is getting your wallet ready for a send. Wait for it there, or press Cancel there if it does not move on.";
/** Inside the draw page, on a storage that cannot hold the ledger: why Verify is not offered (thirteenth review), never "reload". */
export const VERIFY_HELD_WORDS = "Verify with World ID is not offered while site data for access0x1.com cannot be saved.";

/** TWENTY-FOURTH REVIEW: THE LAST GATE SETTLES ACROSS TABS: another tab holds this wallet's send lock (sends.ts `sendLock`, Web Locks). */
/** TWENTY-FIFTH REVIEW (5a): never blames a tab that may not exist (this tab's own send may still be settling, or a frozen tab holds it). */
export const SENDING_ELSEWHERE_WORDS = "A send from this wallet is still settling here or open in another tab. Wait a moment and press again; if it stays, finish that send there or close that tab.";
/** The send lock of this entry's wallet, network and kind, taken right before the last gate (the pages' `prepare`, after the account pin):
 *  another tab holds it, so nothing is sent (the entry dropped, the wallet never asked to send) and the words say so. */
export async function takeSendLock(sends: Ledger, id: string): Promise<void> {
  const got = typeof sends.sendLock === "function" ? await sends.sendLock(id) : "none";
  if (got !== "busy") return;
  sends.drop(id);
  sends.shown(id);
  throw new Error(SENDING_ELSEWHERE_WORDS);
}
/** THE LAST GATE (twelfth review), shared by the jar sends and the badge claim, right before eth_sendTransaction: sends.ts lastGate, or
 *  nothing is sent and the words say exactly why (the entry is dropped: the wallet was never asked to send). `durable`: the storage must
 *  hold the ledger (every send on Ethereum). */
export function passLastGate(sends: Ledger, id: string, o: { durable: boolean; claim: boolean; button?: string }): void {
  const why = sends.lastGate(id, { durable: o.durable });
  if (why === "ok") return;
  // opened more than a day ago in this page life (fifteenth review): a page frozen for days asks nothing
  if (why === "waited") throw new Error(waitedWords(o.button ?? (o.claim ? "Claim my badge" : "the button")));
  if (why === "unlocked") throw new Error(UNLOCKED_BEFORE_SEND);
  if (why === "other") throw new Error(HELD_WORDS);
  // twenty-fourth review: another tab holds this wallet's send lock (or none was taken)
  if (why === "busy") throw new Error(SENDING_ELSEWHERE_WORDS);
  // a record this page cannot read (thirteenth review): its own words, said with its Forget
  if (why === "unread") throw new Error(UNREAD_WORDS);
  // by what failed now (eighteenth review)
  if (why === "unsaved") throw new Error(notSavedWords(sends.fault?.() ?? null, o.claim));
  throw new Error(why === "gone" && o.claim ? WAITED_WORDS : STOPPED_BEFORE_SEND);
}
/** A send opened more than a day ago in this page life (fifteenth review): nothing is sent; `button`, the button to press again. */
export const waitedWords = (button: string): string => `This page waited too long; press ${button} again.`;
/** While the wallet is asked to SWITCH to Ethereum, before any send is asked (eleventh review): no unlock, only Cancel. */
export const SWITCH_WORDS = "Your wallet is asked to switch to Ethereum: approve or reject it there, or press Cancel. Nothing is sent until it is on Ethereum.";
/** The button beside SWITCH_WORDS: the send is dropped (its wallet was never asked to send it). */
export const CANCEL_SWITCH = "Cancel";

/** The wallet's own words for an erred send, by its entry id, for this page life (eleventh review): a panel or page mounted again shows them;
 *  forgotten once the entry is no longer pending, and on reload. */
const SAID = new Map<string, string>();
export const keepSaid = (id: string, words: string): void => void SAID.set(id, words);
/** The wallet's words for an erred entry while it is pending (nineteenth review): an answer that is not a hash from its stored fact (the same
 *  after a reload and in another tab), else this page life's words; none once it is not pending. */
export function saidOf(e: Pick<SendEntry, "id"> & { badAnswer?: string }, pending: boolean): string | null {
  const here = saidFor(e.id, pending);
  if (!pending) return null;
  return e.badAnswer !== undefined ? walletSaid({ notAHash: e.badAnswer }) : here;
}
/** Those words for an entry while it is pending; forgotten when it is not. */
export function saidFor(id: string, pending: boolean): string | null {
  if (!pending) {
    SAID.delete(id);
    return null;
  }
  return SAID.get(id) ?? null;
}
/** A send whose wallet promise another tab of this page, or an earlier visit in this tab (the back/forward cache), still holds (its
 *  heartbeat is current): no unlock here. */
export const OTHER_TAB_WORDS = "Another tab or an earlier visit of this page is waiting for your wallet to confirm this. Finish it there.";
/** A key of the ledger this page cannot read (a spoiled text, or an older page's one blob): it counts as a lock until its own unlock. */
export const UNREAD_WORDS =
  "This browser holds a record of an earlier send this page cannot read, so nothing is sent from this page until you unlock it: check your wallet's activity first.";
/** The unlock of that record: it removes that record only. */
export const FORGET_UNLOCK = "Unlock: forget that record";
/** A claim whose voucher is being read on the chain, before the wallet is asked, seen by a panel that mounted again meanwhile. */
const READING_WORDS = "This wallet's claim is being read on the chain before your wallet is asked: no second claim is sent meanwhile.";
/** A claim with no hash here, found landed by the voucher's own number on the chain (the check read with it is shown as it is). */
export const NUMBER_USED_WORDS = "Your claim landed: this voucher's number is used on the chain. Nothing more to send.";
/** The unlock of a claim the wallet was asked for and gave no hash for. */
export const NO_REQUEST_UNLOCK = "Unlock: my wallet shows no request";
/** In the page life that asked the wallet, its "no request" unlock waits this long after the ask: the wallet's own window may still come
 *  (sends.ts: for another tab's ask, after its last stored fact and heartbeat too). */
export { ASK_UNLOCK_MS };
/** How often a claim this page cannot follow is looked for on the chain (the voucher's own number and the check), and how many times. */
export const LOST_WATCH_MS = 5000;
const LOST_WATCH_TRIES = 720;
/** How long the panel waits for the site's answer to World's proof. */
export const PROOF_WAIT_MS = 30_000;
export const NO_ANSWER_WORDS =
  "The site did not answer within 30 seconds. Press Verify with World ID to try again: the site is asked first whether it already counts this wallet.";
/** World's window closed after the site got the proof (handleVerify began): no more than the time limit is promised. */
export const CHECKING_WORDS = "World's window is closed and the site is checking your proof. If it has not answered within 30 seconds, this panel says so and you can try again.";
export const UNLOCKED_WORDS = "Unlocked on your word that you checked your wallet. Claim reads the voucher on the chain again before anything is sent.";
/** Words that tell a good outcome or a plain state, drawn as a status, never as an error alert. */
const isGood = (msg: string): boolean => msg.startsWith("Your badge is in") || [NUMBER_USED_WORDS, REOPENED_WORDS, BACK_WORDS, UNLOCKED_WORDS].includes(msg);
/** Said where a kept claim's unlock would be (sixteenth review): its record is repaired first, by the page-wide line's button. */
export const REPAIR_FIRST_WORDS = "This page cannot read the record of this send: press Repair that record first.";
/** TWENTY-THIRD REVIEW: AN UNLOCK SETTLES BEFORE IT RELEASES. Said while a press settles (the ledger asks this page's other open tabs for
 *  their facts of that send and reads its record again before it unlocks anything). */
export const UNLOCK_CHECKING_WORDS = "Checking… this page asks its other open tabs about this send before it unlocks it.";
/** A settled press that did not unlock, by why: another open tab holds the send's wallet request, or a fact of it arrived meanwhile. */
/** TWENTY-FOURTH REVIEW: "changed" names no tab as its cause (this tab's own wallet may have answered meanwhile); when the change is
 *  another tab's unlock of the same send (`status` unlocked after the press), the line says it is unlocked. */
export function unlockRefusedWords(why: "held" | "changed", status?: SendEntry["status"]): string {
  if (why === "held")
    return "Not unlocked: another open tab of this page holds this send's wallet request. Answer or unlock it there, or close that tab and press again.";
  if (status === "unlocked") return "Unlocked: another tab unlocked this send while this page checked it. You can send again.";
  return "Not unlocked: this send's record changed while this page checked it (its wallet answered, or another tab wrote to it). It is shown as it stands now.";
}
/** Said beside every "Unlock: I checked my wallet", the badge panel's and the draw page's. */
export const UNLOCK_WORDS = "If your wallet sped up or cancelled this send, check its activity first: unlocking lets you send again.";
/** How long Check again waits between its two receipt reads (a load-balanced node can answer from a backend a block behind). */
export const RECEIPT_AGAIN_MS = 3000;

type Step = "idle" | "asking" | "world" | "verifying" | "claim" | "sending" | "unseen" | "checking" | "done";
/** What a claim with no hash waits on: its voucher read before the wallet is asked (here, or in another tab with a current heartbeat); this
 *  page's own wallet request; another tab's request (its heartbeat current); a voucher read whose heartbeat is stale or gone ("orphan"); a
 *  wallet that gave an error ("erred"); or a request whose heartbeat is stale or gone ("lost"). */
export type Waiting = "reading" | "ready" | "switch" | "switching" | "wallet" | "elsewhere" | "orphan" | "erred" | "lost";
/** What another tab's hold is said as, with no unlock offered here: its voucher read, its switch prompt, its wallet request. */
const QUIET_WAITS: readonly Waiting[] = ["reading", "switching", "elsewhere"];

export type PanelState = {
  human: Reading<boolean> | null;
  req: Request | null;
  open: boolean;
  voucher: Voucher | null;
  step: Step;
  msg: string | null;
  tx: Hex | null;
  /** the site's words for a refused proof, held for onError (World's widget drops the error it was thrown) */
  held: string | null;
  /** the ledger entry of the claim the panel shows, or null */
  id: string | null;
  /** a claim with no hash: what it waits on (said as a status, never an error) */
  wait: Waiting | null;
  /** "Unlock: my wallet shows no request" is offered */
  noRequest: boolean;
  /** when that unlock is offered (ms), for the words that count it down; null when not known or not for a lost, orphaned or erred claim */
  unlockAt: number | null;
  /** a record of an earlier send this page cannot read (its key): nothing is asked until its own unlock */
  unread: string | null;
  /** that record's text as the panel showed it: its unlock removes it only while it still holds this text */
  unreadText: string | null;
  /** Cancel is offered for this page's claim not asked yet ("ready": READY_CANCEL_MS after it began) */
  cancel: boolean;
  /** an unsaved send whose Check again runs now, and those it found no receipt for (fourteenth review) */
  unsavedChecking?: string | null;
  unsavedNone?: string[];
  /** those whose receipt read failed (fifteenth review: "could not read the chain", never "not seen") */
  unsavedFailed?: string[];
  /** the record the last Repair pressed here wrote back (eighteenth review): "That record is repaired.", drawn while its send is pending;
   *  cleared by a wallet change (the store starts again) and by the next action (nineteenth review) */
  repaired?: string | null;
  /** an unlock press settles now (twenty-third review): "Checking…", and the unlock buttons wait */
  unlocking?: boolean;
  /** why the last settled press did not unlock (another tab holds the send, or its record changed), until the next action */
  unlockSaid?: string | null;
};
export const PANEL_START: PanelState = {
  human: null,
  req: null,
  open: false,
  voucher: null,
  step: "idle",
  msg: null,
  tx: null,
  held: null,
  id: null,
  wait: null,
  noRequest: false,
  unlockAt: null,
  unread: null,
  unreadText: null,
  cancel: false,
  repaired: null,
};
export type PanelStore = { get(): PanelState; set(patch: Partial<PanelState>): void };
export type PanelDeps = {
  rec: MandateRecord | DrawRecord;
  account: string | null;
  /** the panel's account NOW (the component's ref): a flow whose account it no longer is writes nothing */
  current?: () => string | null;
  /** the record's own network's reads: Ethereum's for the draw, Unichain Sepolia's for the pot */
  reader: Reader;
  connect: () => void;
  onDone?: () => void;
  f?: Fetcher;
  wallet?: () => Eip1193;
  wait?: (ms: number) => Promise<void>;
  /** the ledger of sends (the component's is SENDS, which outlives the panel); a ledger of its own when none is given */
  claims?: Ledger;
  /** how long the site's answer to World's proof is waited for (PROOF_WAIT_MS) */
  proofWaitMs?: number;
  /** the clock (ms), for how long ago the wallet was asked */
  now?: () => number;
};

/** The claim of a wallet the panel shows first (sixteenth review: the draw page leaves Check again and the unlock to the panel only for
 *  THIS claim): one whose hash came after its unlock, then the latest with a hash, then the latest. */
export function claimShown(sends: Pick<Ledger, "pending">, chainId: number, account: string): ClaimEntry | undefined {
  const all = sends.pending(chainId, account, "claim") as ClaimEntry[];
  return all.find((e) => e.reopened) ?? [...all].reverse().find((e) => e.hash) ?? all.at(-1);
}

/** The lost claims each panel's store is watching now: one watch per claim and panel. */
const WATCHING = new WeakMap<PanelStore, Set<string>>();
/** When each panel's store first showed a claim of its own as "ready" (not asked yet), by id: its Cancel READY_CANCEL_MS later. */
const READY_SINCE = new WeakMap<PanelStore, Map<string, number>>();

/** Everything the panel does, on its store. */
export function panelActions(store: PanelStore, deps: PanelDeps) {
  const { rec, account, reader, connect, onDone } = deps;
  const check = rec.humanCheck as Address;
  const wallet = deps.wallet ?? walletOrError;
  const wait = deps.wait ?? ((ms: number) => new Promise<void>((r) => setTimeout(r, ms)));
  const clock = deps.now ?? Date.now;
  const sends = deps.claims ?? sendLedger();
  // real ETH: on any network that is not a named test chain (Ethereum, Base, Unichain) a claim is asked only over a storage that holds the
  // ledger (eleventh review); a test network works in memory
  const realEth = claimNeedsLedger(rec.chainId);
  const durable = () => !realEth || sends.durable();
  /** the first record this page cannot read, and its text as shown */
  const unreadNow = (): { unread: string | null; unreadText: string | null } => {
    const unread = sends.unreadable()[0] ?? null;
    return { unread, unreadText: unread === null ? null : sends.unreadText(unread) };
  };
  // the account this flow started for is still the panel's: else every write is dropped (a switch mid-flow never mixes two wallets)
  const mine = () => !deps.current || (deps.current() ?? "").toLowerCase() === (account ?? "").toLowerCase();
  const set = (patch: Partial<PanelState>) => {
    if (mine()) store.set(patch);
  };
  const done = () => {
    if (mine()) onDone?.();
  };
  /** this account's claim entry by id, or undefined */
  const entry = (id: string | null | undefined): ClaimEntry | undefined => {
    const e = sends.get(id);
    return e?.kind === "claim" && account && e.chainId === rec.chainId && e.account === account.toLowerCase() ? e : undefined;
  };
  /** what a claim with no hash waits on: its voucher read (here or in a live tab), this tab's wallet request, another tab's, a read or a
   *  request whose heartbeat is stale or gone, or a wallet error */
  const waitOf = (e: ClaimEntry): Waiting => {
    const here = sends.isLive(e.id);
    const there = sends.liveElsewhere(e.id);
    if (e.askedAt === null) return here ? (sends.isSwitching(e.id) ? "switch" : "ready") : there ? (sends.switchingElsewhere(e.id) ? "switching" : "reading") : "orphan";
    return here ? "wallet" : there ? "elsewhere" : e.erred ? "erred" : "lost";
  };
  /** "Unlock: my wallet shows no request" is offered: for this tab's own request ASK_UNLOCK_MS after the ask; for any other only when the
   *  ledger says it may be (a stale heartbeat, and a minute past the ask, its last fact and its last heartbeat, all stored) */
  const noRequestOf = (e: ClaimEntry, wait: Waiting): boolean =>
    wait === "wallet" ? clock() - (e.askedAt ?? clock()) >= ASK_UNLOCK_MS : wait === "ready" || wait === "switch" || QUIET_WAITS.includes(wait) ? false : sends.unlockable(e.id);
  /** this account's pending claims, the one to show first: one whose hash came after its unlock, then one with a hash, then the latest (a
   *  voucher read no page holds any more included: it is said and unlocked as a lost ask, never left frozen) */
  const pendingNow = (): ClaimEntry | undefined => (account ? claimShown(sends, rec.chainId, account) : undefined);
  // a flow writes the panel only while the panel shows ITS claim (or, for its hash and watch, shows no claim at all and is not done)
  const shows = (id: string | null) => mine() && store.get().id === id;
  const may = (id: string) => shows(id) || (mine() && store.get().id === null && store.get().step !== "done" && !(pendingNow() && pendingNow()!.id !== id));

  // the receipt of this claim's own hash, read once more RECEIPT_AGAIN_MS later before it is said as not seen
  const receiptTwice = async (hash: Hex) => {
    const r = await receiptOf(hash, reader);
    if (r) return r;
    await wait(RECEIPT_AGAIN_MS);
    return receiptOf(hash, reader);
  };

  // "Unlock: my wallet shows no request" for this page's own request: ASK_UNLOCK_MS after the wallet was asked (another tab's: when the
  // ledger says, see noRequestOf)
  const armUnlock = (e: ClaimEntry) => {
    if (!sends.isLive(e.id)) return;
    const left = ASK_UNLOCK_MS - (clock() - (e.askedAt ?? clock()));
    void wait(Math.max(0, left)).then(() => {
      const now = entry(e.id);
      if (now && now.status === "pending" && !now.hash && shows(e.id)) store.set({ noRequest: true });
    });
  };

  // this page's own claim not asked yet: when the panel first showed it so, and Cancel READY_CANCEL_MS later (drawn again then)
  const readySince = (id: string): number => {
    let m = READY_SINCE.get(store);
    if (!m) READY_SINCE.set(store, (m = new Map()));
    if (!m.has(id)) {
      m.set(id, clock());
      // the page's own timer (never deps.wait, which paces the claim's watch)
      setTimeout(() => {
        const now = entry(id);
        if (now && now.status === "pending" && now.askedAt === null && !now.hash && sends.isLive(id) && shows(id) && store.get().wait === "ready") store.set({ cancel: true });
      }, READY_CANCEL_MS);
    }
    return m.get(id)!;
  };
  const readyPassed = (id: string) => clock() - readySince(id) >= READY_CANCEL_MS;

  // a claim this account holds, shown as it is (never Verify or Claim beside it): its hash with Check again, or what it waits on
  const showHeld = (e: ClaimEntry) => {
    if (e.status !== "pending") return showEnded(e);
    const base = { id: e.id, voucher: e.voucher, open: false, req: null };
    if (e.hash) {
      const s = store.get();
      if (s.id === e.id && s.tx === e.hash && (!e.reopened || s.msg === REOPENED_WORDS)) return;
      return set({ ...base, tx: e.hash, step: "unseen", msg: e.reopened ? REOPENED_WORDS : BACK_WORDS, wait: null, noRequest: false });
    }
    const wait = waitOf(e);
    // not asked yet: this page's own (Cancel at once while its wallet is asked to switch, else READY_CANCEL_MS after it began), or another
    // tab's read or switch prompt (no unlock here)
    if (wait === "ready" || wait === "switch" || wait === "reading" || wait === "switching")
      return set({ ...base, tx: null, step: "sending", msg: null, wait, noRequest: false, unlockAt: null, cancel: wait === "switch" || (wait === "ready" && readyPassed(e.id)) });
    // this tab's request: the unlock ASK_UNLOCK_MS after the ask; another tab's with a current heartbeat: none here; a stale or gone one, or a
    // wallet error: when the ledger allows it (it tells then), and the chain is watched for it. A wallet error's own words, said beside it,
    // stay while that claim is pending, in this page life (a panel mounted again included: eleventh review).
    const msg = wait === "erred" ? saidOf(e, true) : null;
    const unlockAt = wait === "lost" || wait === "orphan" || wait === "erred" ? sends.unlockAt(e.id) : null;
    set({ ...base, tx: null, step: "sending", msg, wait, noRequest: noRequestOf(e, wait), unlockAt });
    if (wait === "wallet") armUnlock(e);
    else if (wait !== "elsewhere") void watchLost(e.id);
  };

  // a claim that ended elsewhere (another panel's flow, another tab): its final receipt, or the refusal or unlock, shown here
  function showEnded(e: ClaimEntry) {
    saidFor(e.id, false);
    if (e.end) return void ended(e.id, e.end);
    if (!shows(e.id)) return;
    set({ id: null, wait: null, noRequest: false, tx: null, step: store.get().voucher ? "claim" : "idle", msg: e.status === "unlocked" ? UNLOCKED_WORDS : null });
    sends.shown(e.id);
  }

  const readCheck = async (atLeast = 0n) => {
    if (!account || !verifyOpen(rec)) return;
    const h = (await head(reader)).value.number;
    set({ human: await checkHumanOf(check, account as Address, h > atLeast ? h : atLeast, reader) });
  };

  // the check counts this wallet: the claim this flow is about (if any) has landed, by that fact
  // (the panel moves off the claim before its entry is written, so this panel's own subscription never shows it a second time)
  const counted = (human: Reading<boolean>, msg: string | null, id: string | null = null) => {
    set({ human, voucher: null, step: "done", msg, tx: null, id: null, wait: null, noRequest: false });
    if (id) {
      sends.resolve(id, "landed", { status: "success", block: human.block });
      if (mine()) sends.shown(id);
    }
    done();
  };

  // a claim the chain answered: its own entry ends (whichever panel or page shows it hears it from the ledger); this panel shows it when
  // it shows that claim
  const settle = async (id: string | null, got: SendEnd) => {
    if (id) sends.resolve(id, got.status === "success" ? "landed" : "refused", got);
    if (!shows(id)) return;
    return ended(id, got);
  };
  // a final receipt this panel shows: done (the check read at its block), or refused (its voucher dropped)
  async function ended(id: string | null, got: SendEnd) {
    if (!shows(id)) return;
    const end = claimEnd(got);
    set({ id: null, wait: null, noRequest: false });
    sends.shown(id);
    if (end.clearVoucher) set({ voucher: null });
    if (end.step !== "done") return set({ step: end.step, msg: end.msg, tx: null });
    try {
      await readCheck(got.block);
    } catch {
      // the claim is in; the check is read again on the next load
    }
    done();
    set({ step: "done", msg: null });
  }

  // the facts about one claim with no hash: the check, and on Ethereum the voucher's OWN number (never the wallet's nonce)
  async function factsOf(e: ClaimEntry): Promise<{ human: Reading<boolean>; used: boolean; block: bigint }> {
    const block = (await head(reader)).value.number;
    const human = await checkHumanOf(check, account as Address, block, reader);
    if (human.value || !isDrawRecord(rec)) return { human, used: false, block };
    const t = voucherTerms(e.voucher.step);
    return { human, used: (await nonceUsedOf(rec.badges as Address, t.issuer, t.nonce, block, reader)).value, block };
  }
  // a claim with no hash found landed by those facts: resolved as landed, and the truth shown
  const landedBy = (id: string, f: { human: Reading<boolean>; used: boolean; block: bigint }) => {
    if (f.human.value) return counted(f.human, null, id);
    const here = shows(id);
    if (here) set({ human: f.human, voucher: null, step: "done", msg: NUMBER_USED_WORDS, tx: null, id: null, wait: null, noRequest: false });
    sends.resolve(id, "landed", { status: "success", block: f.block });
    if (!here) return;
    sends.shown(id);
    done();
  };

  // a claim the wallet was asked for that this page cannot follow: the voucher's number and the check, every LOST_WATCH_MS, until either
  // shows it landed, a hash comes, it ends, or the panel shows something else
  async function watchLost(id: string) {
    let on = WATCHING.get(store);
    if (!on) WATCHING.set(store, (on = new Set()));
    if (on.has(id)) return;
    on.add(id);
    try {
      for (let i = 0; i < LOST_WATCH_TRIES; i++) {
        await wait(LOST_WATCH_MS);
        const e = entry(id);
        if (!e || e.status !== "pending" || e.hash || !shows(id)) return;
        let f: Awaited<ReturnType<typeof factsOf>>;
        try {
          f = await factsOf(e);
        } catch {
          continue;
        }
        const now = entry(id);
        if (!now || now.status !== "pending" || now.hash || !shows(id)) return;
        if (f.human.value || f.used) return landedBy(id, f);
        set({ human: f.human });
      }
    } finally {
      on.delete(id);
    }
  }

  // the component's effect on a new account: the store starts again; a claim this account holds comes back READ (the check first, then
  // its receipt twice, or for one with no hash the voucher's own number): landed or refused while away, it says so; still not seen, its
  // hash with Check again; still with no hash, what it waits on. Never Verify or a second claim beside it. With none, a claim that ended
  // while no panel showed it is shown; else the check is read; a failed read is said only for this account.
  async function start() {
    sends.fresh();
    const unread = unreadNow();
    const p = pendingNow();
    if (!p) {
      const ends = account ? (sends.list(rec.chainId, account, "claim") as ClaimEntry[]).filter((e) => e.end) : [];
      const last = ends.at(-1);
      if (last?.end) {
        set({ ...PANEL_START, id: last.id, tx: last.hash, voucher: last.voucher, step: "checking" });
        return ended(last.id, last.end);
      }
      set({ ...PANEL_START, ...unread });
      try {
        await readCheck();
      } catch {
        set({ msg: "Could not read the human check. Reload to try again." });
      }
      return;
    }
    if (!p.hash) {
      set({ ...PANEL_START, ...unread });
      showHeld(p);
      try {
        const f = await factsOf(p);
        const now = entry(p.id);
        if (!now || now.status !== "pending" || now.hash || !shows(p.id)) return;
        if (f.human.value || f.used) return landedBy(p.id, f);
        set({ human: f.human });
      } catch {
        // not read: what it waits on is shown, and a claim this page cannot follow is watched
      }
      return;
    }
    set({ ...PANEL_START, ...unread, id: p.id, tx: p.hash, voucher: p.voucher, step: "checking" });
    try {
      const open = await resolve(p.id, p.hash);
      if (open && shows(p.id)) set({ human: open.human, step: "unseen", msg: p.reopened ? REOPENED_WORDS : BACK_WORDS });
    } catch {
      if (shows(p.id)) set({ step: "unseen", msg: `${rec.chainName} could not be read just now, and this wallet's claim is not seen yet: press Check again in a moment.` });
    }
  }

  // the ledger changed (another panel's flow for this account, another tab, or this one's): the claim the panel shows is followed by its
  // own entry; with none shown, a pending claim of this account comes in
  function heldChanged() {
    if (!account || !mine()) return;
    const unread = unreadNow();
    if (store.get().unread !== unread.unread || store.get().unreadText !== unread.unreadText) set(unread);
    const s = store.get();
    if (s.id) {
      const e = entry(s.id);
      if (!e) {
        // gone: a claim whose voucher was read and whose wallet was never asked (its flow stopped), or one another tab showed ended
        const next = pendingNow();
        if (next) return showHeld(next);
        if (s.step === "sending" || s.step === "unseen" || s.step === "checking") set({ id: null, wait: null, noRequest: false, tx: null, step: s.voucher ? "claim" : "idle", msg: null });
        return;
      }
      if (e.status !== "pending") return showEnded(e);
      const other = pendingNow();
      if (other && other.id !== e.id && other.reopened) return showHeld(other);
      if (e.hash && (s.tx !== e.hash || (e.reopened && s.msg !== REOPENED_WORDS))) return showHeld(e);
      // what it waits on changed (the wallet asked; another tab's heartbeat ended), or its unlock may be offered now: derived again
      if (
        !e.hash &&
        s.tx === null &&
        (s.wait !== waitOf(e) ||
          (s.wait === "ready" && !s.cancel && readyPassed(e.id)) ||
          (s.wait !== "wallet" && (s.noRequest !== noRequestOf(e, waitOf(e)) || (!QUIET_WAITS.includes(s.wait!) && s.unlockAt !== sends.unlockAt(e.id)))))
      )
        return showHeld(e);
      return;
    }
    const p = pendingNow();
    if (p) showHeld(p);
  }

  async function begin() {
    if (!account) return connect();
    // storage read again first: another tab's claim whose 'storage' event has not run yet is held too; a record this page cannot read
    // asks nothing
    sends.fresh();
    if (sends.unreadable().length) return set(unreadNow());
    const held = pendingNow();
    if (held) return showHeld(held);
    set({ step: "asking", msg: null, held: null, req: null, open: false });
    try {
      const s = isDrawRecord(rec) ? await startDrawVerify(account, rec, deps.f) : await startPotVerify(account, rec, deps.f);
      if (s.kind === "voucher") return set({ voucher: s.voucher, step: "claim" });
      if (s.kind === "world") return set({ req: s.request, step: "world", open: true });
      set({ step: "idle", msg: s.words });
    } catch {
      set({ step: "idle", msg: "Could not reach the site. Try again in a moment." });
    }
  }

  // World's widget hands over the proof; the site checks it with World. On a refusal the panel holds the site's words BEFORE throwing:
  // World's widget drops the thrown error and shows its own fixed screen.
  async function handleVerify(proof: IDKitResult) {
    // the site has the proof from here on: Verify stays disabled, and a close says the site is checking it
    set({ step: "verifying", msg: null });
    let timer: ReturnType<typeof setTimeout> | undefined;
    try {
      const asked = isDrawRecord(rec) ? drawProofVoucher(account as string, proof, rec, deps.f) : potProofVoucher(account as string, proof, rec, deps.f);
      // the site's answer, or NO_ANSWER_WORDS after PROOF_WAIT_MS (an answer after that is dropped)
      const late = new Promise<never>((_, no) => (timer = setTimeout(() => no(new SiteSaid(NO_ANSWER_WORDS)), deps.proofWaitMs ?? PROOF_WAIT_MS)));
      const v = await Promise.race([asked, late]);
      // World's window still open: onWorldSuccess moves on; closed while the site checked the proof: the voucher goes to Claim now
      set(store.get().open ? { voucher: v } : { voucher: v, step: "claim", msg: null });
    } catch (e) {
      const words = e instanceof SiteSaid ? e.message : "Could not reach the site. Try again in a moment.";
      set({ held: words, msg: words, step: "idle" });
      throw e;
    } finally {
      clearTimeout(timer);
    }
  }

  function onWorldSuccess() {
    set({ step: "claim", msg: null, open: false, req: null });
  }

  // never overwrites words the panel already holds; closes World's widget so the panel's own words are what the person reads
  function onWorldError(code?: string) {
    const s = store.get();
    // the site is checking the proof (handleVerify began, no refusal held): its answer decides, never "nothing was asked"
    if (s.step === "verifying" && !s.held) return set(s.voucher ? { step: "claim", msg: null, open: false, req: null } : { msg: CHECKING_WORDS, open: false, req: null });
    set({ step: "idle", msg: worldErrorWords(code, s.held), open: false, req: null });
  }

  async function claim() {
    const { voucher } = store.get();
    if (!voucher || !account) return;
    sends.fresh();
    if (sends.unreadable().length) return set(unreadNow());
    // a claim of this wallet is held (read, in the wallet, or not seen yet, in this tab or another): it is shown, never a second one
    const held = pendingNow();
    if (held) return showHeld(held);
    // this claim's own entry, from before the reads to its end: a panel mounted again meanwhile, or a second press, sends nothing
    const e = sends.open({ chainId: rec.chainId, account, kind: "claim", voucher, asked: false }) as ClaimEntry;
    const id = e.id;
    // real ETH only over a storage that holds the ledger (eleventh review): open() reads its own entry back, and one that did not hold (or
    // a storage blocked, full or missing) drops the claim with the wallet asked nothing
    if (!durable() || (realEth && sends.unsaved(id))) {
      sends.drop(id);
      sends.shown(id);
      return set({ id: null, wait: null, noRequest: false, step: "claim", msg: notSavedWords(sends.fault?.() ?? null, true) });
    }
    // this page's own claim, not asked yet: "Getting your wallet ready…", Cancel READY_CANCEL_MS later (twelfth review)
    if (may(id)) showHeld(e);
    const stop = await voucherProblem(voucher, rec, reader, account);
    // the wallet changed (or the panel went) while the voucher was read: nothing is sent for the old account
    if (!mine()) return void sends.drop(id);
    if (stop) {
      // said only while the panel still shows THIS claim (thirteenth review: a claim cancelled meanwhile never writes over a newer one)
      if (shows(id)) {
        if (stop.human?.value) counted(stop.human, stop.words);
        else set({ id: null, wait: null, voucher: stop.drop ? null : voucher, step: stop.drop ? "idle" : "claim", msg: stop.words });
      }
      return void sends.drop(id);
    }
    let asked: ClaimEntry | undefined;
    let hash: Hex;
    // a stop of the account pin or the last gate, said here: the gate's own re-read may already have moved the panel off this claim (its
    // drop told the panel)
    const stopped = (err: unknown) => {
      if (!(mine() && (store.get().id === id || store.get().id === null))) return;
      // a record this page cannot read: said with its Forget (thirteenth review), not a second time as an error
      const words = problemOf(err);
      set({ id: null, wait: null, noRequest: false, tx: null, step: "claim", msg: words === UNREAD_WORDS ? null : words, ...unreadNow() });
      const other = pendingNow();
      if (other) showHeld(other);
    };
    // whether the wallet was ever asked to send: an error before it sent nothing
    let w: ReturnType<typeof tracked<Eip1193>> | null = null;
    // while the wallet is asked to SWITCH to Ethereum, no send is asked: said so, with Cancel, never an unlock (eleventh review). Right
    // before eth_sendTransaction (after the switch): this claim's own entry must still be pending by its own facts (an unlock or a Cancel
    // meanwhile sends nothing, said by what happened: an unlock fact, or a read pruned after a day); only then is the wallet's ask recorded,
    // so its askedAt and its unlock's minute start at the real ask.
    const hooks = {
      onSwitch: () => {
        // a claim cancelled, unlocked or pruned meanwhile never asks the wallet even to switch: the last gate stops it, with its words
        if (!sends.sendable(id)) passLastGate(sends, id, { durable: realEth, claim: true, button: "Claim my badge" });
        sends.switching(id, true);
        const now = entry(id);
        if (now && may(id)) showHeld(now);
      },
      // THE ACCOUNT PIN (fourteenth review): the wallet's account read again, and anything but this claim's account sends nothing; then
      // the chain is read again (wallet.ts pinnedSend); then, SYNCHRONOUSLY with no await before eth_sendTransaction (sixteenth review),
      // THE LAST GATE (twelfth review): every key read again, this claim still sendable, no other claim of this wallet pending, its ask
      // written and, on Ethereum, read back from storage; else nothing is sent and the claim is dropped
      prepare: async () => {
        try {
          await pinAccount(w!.provider, account, sends, id, "Claim my badge");
          // twenty-fourth review: the send lock, right before the gate (another tab sending a claim of this wallet: nothing is sent)
          await takeSendLock(sends, id);
        } catch (err) {
          stopped(err);
          throw err;
        }
      },
      gate: () => {
        try {
          passLastGate(sends, id, { durable: realEth, claim: true, button: "Claim my badge" });
        } catch (err) {
          stopped(err);
          throw err;
        }
        asked = entry(id);
        if (asked && may(id)) showHeld(asked);
      },
    };
    try {
      w = tracked(wallet());
      hash = isDrawRecord(rec) ? await sendDrawClaim(w.provider, rec, account as Address, voucher.step, hooks) : await sendClaim(w.provider, rec, account as Address, voucher.step, hooks);
      // an answer that is not a transaction hash is never stored as one (seventeenth review): an error after the wallet was asked, its words
      // quoted
      if (!isTxHash(hash)) throw notAHash(hash);
    } catch (err) {
      sends.switching(id, false);
      // a wallet asked to send that gave an error other than the person's refusal: whether it sent cannot be told, so the claim stays held,
      // said with ERRED_WORDS and the wallet's own words, never problemOf's "nothing was sent" (tenth review of G-D4)
      if (w?.asked() && !isRefusal(err)) {
        keepSaid(id, walletSaid(err));
        sends.errored(id, badAnswerOf(err));
        const held = entry(id);
        if (held && shows(id)) showHeld(held);
        return;
      }
      sends.answered(id);
      // this claim's own entry only, and its words only where the panel shows this claim
      const here = shows(id);
      if (here) set({ id: null, wait: null, noRequest: false, step: "claim", msg: problemOf(err) });
      sends.resolve(id, "refused");
      if (here) sends.shown(id);
      return;
    }
    sends.answered(id);
    // the hash the moment the wallet returns it, shown with its step and voucher (a store reset by a switch meanwhile shows the claim, never
    // Verify), and kept by this claim's id: held again, and said so, if the person unlocked it meanwhile
    const before = entry(id);
    const reopening = !before || before.status === "unlocked";
    if (may(id)) store.set({ id, tx: hash, step: "sending", voucher, wait: null, noRequest: false, open: false, req: null, msg: reopening ? REOPENED_WORDS : null });
    sends.hashed(before ?? asked ?? e, hash);
    // this claim's receipt is watched (fourteenth review: its unsaved line says keep this tab open only while a watch runs)
    watchingSend(id, true);
    try {
      for (let i = 0; i < 60; i++) {
        await wait(2000);
        if (!mine()) return;
        const now = entry(id);
        if (now && now.status !== "pending") return;
        let got: Awaited<ReturnType<typeof receiptOf>> = null;
        try {
          got = await receiptOf(hash, reader);
        } catch {
          continue;
        }
        if (got) return settle(id, got);
      }
    } finally {
      watchingSend(id, false);
    }
    // not seen: the hash is kept (written with the step, so 'unseen' never stands without it) and the same claim is not offered while it
    // may still land
    if (may(id)) store.set({ id, step: "unseen", msg: entry(id)?.reopened ? REOPENED_WORDS : UNSEEN_WORDS, tx: hash, voucher });
  }

  // the claim's state: the check first (a claim that landed, or a wallet's sped-up claim under a new hash, counts the wallet), then the
  // claim's own receipt, read twice; null when one of them resolved it, else the reading and the block. Nothing else ends a claim.
  async function resolve(id: string | null, hash: Hex): Promise<{ human: Reading<boolean>; block: bigint } | null> {
    const h = (await head(reader)).value.number;
    const human = await checkHumanOf(check, account as Address, h, reader);
    if (human.value) {
      counted(human, null, id);
      return null;
    }
    const got = await receiptTwice(hash);
    if (got) {
      await settle(id, got);
      return null;
    }
    return { human, block: h };
  }

  async function checkAgain() {
    const { tx: hash, id } = store.get();
    if (!hash || !account) return;
    set({ step: "checking", msg: null });
    try {
      const open = await resolve(id, hash);
      if (open && shows(id)) set({ human: open.human, step: "unseen", msg: `Still not seen at block ${open.block.toString()}, and the check does not count this wallet yet. Press Check again in a while.` });
    } catch {
      if (shows(id)) set({ step: "unseen", msg: `${rec.chainName} could not be read just now. Press Check again in a moment.` });
    }
  }

  // "Unlock: I checked my wallet": the check and the receipt are read first (a claim that landed is said as it landed, and the reading
  // shown); only when neither resolves it, or the read fails, does Claim come back on the person's word, in words that claim neither done
  // nor failed. It unlocks THIS claim only.
  async function unlock() {
    const { tx: hash, voucher, id } = store.get();
    if (!account) return;
    if (!hash) return unlockAsked(id, voucher);
    set({ step: "checking", msg: null });
    try {
      const open = await resolve(id, hash);
      if (open === null) return;
      set({ human: open.human });
    } catch {
      // not read: the person's word still unlocks
    }
    if (!shows(id)) return;
    // the unlock of the hash the panel showed, settled (twenty-third review): said unlocked only as the ledger answers it
    if (id) {
      const { entry: after, why } = await settled(id, hash);
      if (!shows(id)) return;
      if (after && after.kind === "claim" && why !== "unlocked") {
        if (after.end) return ended(id, after.end);
        set({ step: "unseen" });
        return showHeld(after);
      }
    }
    set({ id: null, wait: null, noRequest: false, step: store.get().voucher ? "claim" : "idle", tx: null, msg: UNLOCKED_WORDS });
    sends.shown(id);
  }
  /** the person's unlock press, settled (twenty-third review): "Checking…" meanwhile, and why when it did not unlock */
  async function settled(id: string, saw: Hex | null): Promise<UnlockAnswer> {
    store.set({ unlocking: true, unlockSaid: null });
    try {
      const a = await sends.unlockSettled(id, saw);
      store.set({ unlockSaid: a.why === "held" || a.why === "changed" ? unlockRefusedWords(a.why, a.entry?.status) : null });
      return a;
    } finally {
      store.set({ unlocking: false });
    }
  }

  // "Unlock: my wallet shows no request" (a claim the wallet was asked for, with no hash): the check and the voucher's number are read
  // first, as Claim reads them, and the truth shown (counted, a used or dead voucher); only with neither, or a failed read, does Claim come
  // back on the person's word. A hash that arrives meanwhile, or an end, is kept and shown, never unlocked.
  async function unlockAsked(id: string | null, voucher: Voucher | null) {
    if (!account) return;
    set({ step: "sending", msg: null });
    let stop: Stop | null = null;
    try {
      const h = (await head(reader)).value.number;
      const human = await checkHumanOf(check, account as Address, h, reader);
      set({ human });
      if (human.value) return counted(human, null, id);
      if (voucher) stop = await voucherProblem(voucher, rec, reader, account);
    } catch {
      // not read: the person's word still unlocks
    }
    if (!shows(id)) return;
    if (stop?.human?.value) return counted(stop.human, stop.words, id);
    // the unlock of a claim the panel showed with no hash: its entry is read from storage at the press, and a hash or an end there by now
    // (another tab's, though this panel never heard of it) is kept and shown, never unlocked
    if (store.get().unlocking) return;
    const { entry: after, why }: UnlockAnswer = id ? await settled(id, null) : { entry: undefined, why: "refused" };
    if (!shows(id)) return;
    if (after && after.kind === "claim" && (why !== "unlocked" || after.status !== "unlocked")) return after.end ? ended(id, after.end) : showHeld(after);
    if (stop?.drop) set({ id: null, wait: null, noRequest: false, voucher: null, step: "idle", tx: null, msg: stop.words });
    else set({ id: null, wait: null, noRequest: false, step: voucher ? "claim" : "idle", tx: null, msg: stop ? stop.words : UNLOCKED_WORDS });
    sends.shown(id);
  }

  // "Unlock: forget that record": storage read first (another tab's write whose event has not run), then that key removed only while it
  // still holds the text the panel showed (eleventh review)
  function forgetUnread() {
    const { unread, unreadText } = store.get();
    sends.fresh();
    if (unread && unreadText !== null) sends.forget(unread, unreadText);
    set(unreadNow());
  }

  // "Cancel" while the wallet is asked to SWITCH to Ethereum: no send was asked, so the claim is dropped; a switch that completes later
  // sends nothing (its re-check right before the send finds it ended)
  function cancelSwitch() {
    const s = store.get();
    const { id } = s;
    const e = entry(id);
    if (!id || !e || !sends.isLive(id) || e.askedAt !== null || e.hash) return;
    // while the wallet is asked to switch, at once; while it is got ready, READY_CANCEL_MS after it began (twelfth review)
    if (!sends.isSwitching(id) && !(s.wait === "ready" && (s.cancel || readyPassed(id)))) return;
    set({ id: null, wait: null, noRequest: false, tx: null, step: store.get().voucher ? "claim" : "idle", msg: null });
    sends.drop(id);
    sends.switching(id, false);
    sends.shown(id);
  }

  // World's window closed by hand (X, backdrop, Escape: IDKit calls only onOpenChange(false)) while its step is open: back to Verify, or
  // to Claim when the site's voucher already came back; any other open change is only that
  const setOpen = (open: boolean) => {
    const s = store.get();
    if (open || (s.step !== "world" && s.step !== "verifying")) return set({ open });
    if (s.voucher) return set({ open: false, req: null, step: "claim", msg: null });
    // the site has the proof: its answer goes on into Claim or its own words
    if (s.step === "verifying") return set({ open: false, req: null, msg: CHECKING_WORDS });
    set({ open: false, req: null, step: "idle", msg: worldErrorWords("cancelled", s.held) });
  };

  /** on Ethereum, this claim's last write did not reach the storage: its hash lives in this page's memory only */
  const notSaved = (id: string | null) => realEth && !!id && sends.unsaved(id);
  /** on Ethereum, every pending send this page holds whose facts could not be saved, of any wallet (thirteenth review: page-wide) */
  const notSavedAll = () => (realEth ? sends.unsavedSends(rec.chainId) : []);
  /** a send is pending anywhere in the ledger (twenty-fourth review: every wallet, kind and network, saved or not): no "free site data" */
  // TWENTY-SIXTH REVIEW: the hold is Ethereum's (real ETH): a valueless claim on the test network never holds the storage remedy back
  const anyPending = () => typeof sends.anyPending === "function" && sends.anyPending(DRAW_NETWORK.chainId);
  /** "Check again" of one unsaved send by its id (fourteenth review), any wallet connected: its receipt read twice, a few seconds apart */
  async function checkSaved(id: string) {
    const none = new Set(store.get().unsavedNone ?? []);
    const failed = new Set(store.get().unsavedFailed ?? []);
    store.set({ unsavedChecking: id });
    none.delete(id);
    failed.delete(id);
    try {
      if (!(await recheckById(sends, id, reader, wait))) none.add(id);
    } catch {
      // the receipt could not be read: said so, never "not seen" (fifteenth review)
      failed.add(id);
    } finally {
      store.set({ unsavedChecking: null, unsavedNone: [...none], unsavedFailed: [...failed] });
    }
  }
  /** the unlock of one unsaved send by its id, where the line offers it (sixteenth review): its hash, or none, as the line showed it; the
   *  ledger reads its key again at the press */
  async function unlockSaved(id: string, hash: Hex | null) {
    // a send with a hash: its receipt read at the press, twice, 3 s apart, as SentLine's release (seventeenth review): one found ends it as
    // it landed (or was refused), never unlocked; a failed read leaves the person's word
    if (hash !== null) {
      if (store.get().unsavedChecking) return;
      store.set({ unsavedChecking: id });
      let done = false;
      try {
        done = await recheckById(sends, id, reader, wait);
      } catch {
        done = false;
      } finally {
        store.set({ unsavedChecking: null });
      }
      if (done) return heldChanged();
    }
    if (store.get().unlocking) return;
    const { entry: after } = await settled(id, hash);
    if (after?.status === "unlocked") sends.shown(id);
    heldChanged();
  }
  /** the Forget of an ended kept copy's record (twenty-fourth review): removed only while its key still holds the text the line showed */
  function forgetSaved(id: string, shown: string) {
    sends.forget(`${SENDS_PREFIX}${id}`, shown);
    heldChanged();
  }
  /** "Repair that record" of a kept copy (sixteenth review): removed only while its key still holds the text the line showed */
  function repairSaved(id: string, shown: string) {
    const done = sends.repair(id, shown);
    heldChanged();
    // drawn again whatever it did (seventeenth review): a write that failed is said beside the button, a stale text is read again; one
    // that wrote it back says so (eighteenth review)
    store.set({ repaired: done === "repaired" ? id : null });
  }
  // the person's next action clears "That record is repaired." (nineteenth review)
  const acting =
    <A extends unknown[], R>(f: (...a: A) => R) =>
    (...a: A): R => {
      if (store.get().repaired) store.set({ repaired: null });
      if (store.get().unlockSaid) store.set({ unlockSaid: null });
      return f(...a);
    };
  return {
    start,
    heldChanged,
    readCheck,
    begin: acting(begin),
    handleVerify,
    onWorldSuccess,
    onWorldError,
    claim: acting(claim),
    checkAgain: acting(checkAgain),
    unlock: acting(unlock),
    setOpen,
    forgetUnread: acting(forgetUnread),
    cancelSwitch: acting(cancelSwitch),
    durable,
    notSaved,
    notSavedAll,
    anyPending,
    checkSaved: acting(checkSaved),
    unlockSaved: acting(unlockSaved),
    repairSaved: acting(repairSaved),
    forgetSaved: acting(forgetSaved),
    ledger: sends,
    now: clock,
  };
}

/** The panel as drawn from its state. */
export function PanelView({ rec, account, s, act, inPage = false, heldByPage = false }: { rec: MandateRecord | DrawRecord; account: string | null; s: PanelState; act: ReturnType<typeof panelActions>; inPage?: boolean; heldByPage?: boolean }) {
  const onDraw = isDrawRecord(rec);
  const explorer = onDraw ? DRAW_NETWORK.explorer : (networkOfChain(rec.chainId) ?? NETWORK).explorer;
  const explorerName = onDraw ? "Etherscan" : "the explorer";
  const counted = s.human?.value === true;
  const watching = s.step === "unseen" || s.step === "checking";
  // the wallet was asked for this claim (or may have been) and has given no hash: the person may say it shows no request (ASK_UNLOCK_MS
  // after its own; for any other, when the ledger allows it, never at once)
  const asked = s.step === "sending" && s.tx === null && (s.wait === "wallet" || s.wait === "lost" || s.wait === "orphan" || s.wait === "erred");
  // a kept copy of this claim whose key is spoiled (sixteenth review): never an unlock here, its record is repaired first
  const keptHere = !!s.id && typeof act?.ledger?.kept === "function" && act.ledger.kept(s.id);
  // the words of a lost, orphaned or erred claim end with when its unlock appears, counted down, or "you can unlock it" once it is drawn
  const now = typeof act?.now === "function" ? act.now() : Date.now();
  const tail = keptHere ? ` ${REPAIR_FIRST_WORDS}` : ` ${unlockWords(s.noRequest, s.unlockAt === null ? null : s.unlockAt - now)}`;
  // a record this page cannot read: nothing is offered but its own unlock
  const unread = s.unread !== null;
  // on Ethereum, a storage that cannot hold the ledger: said, and no claim offered (eleventh review)
  const unsaved = !!account && typeof act?.durable === "function" && !act.durable();
  // every send this page holds whose facts could not be saved, of any wallet (thirteenth review: page-wide), never "reload"; inside the
  // draw page the page says them, once
  const afterAll = !inPage && typeof act?.notSavedAll === "function" ? act.notSavedAll() : [];
  // inside the draw page, the page says NOT_SAVED once for the whole page (twelfth review): the panel does not say it again; never while ANY
  // send this page holds could not be saved, with a hash or none yet (fifteenth review): a reload would lose this page's hold on it
  // twentieth review: a claim refused because its own record did not read back, while the probe holds (a write the storage does not keep), is
  // said too, by that cause, measured now
  // TWENTY-FIRST REVIEW: A REFUSED PRESS IS NEVER SILENT: a claim refused because its own record did not save is said beside the button
  // whatever the cause (full, blocked, not held) and whatever other sends are unsaved (then never "reload"); the cause is the one
  // measured now, else the one the refusal named
  const refused = isNotSavedWords(s.msg, true);
  const notSavedHere = ((unsaved && afterAll.length === 0) || refused) && !inPage;
  // inside the draw page: whether the page holds a send it could not save (the page says those sends; the claim's refusal then never says
  // "reload", "free" or "clear")
  const holdInPage = inPage && refused && typeof act?.notSavedAll === "function" && act.notSavedAll().length > 0;
  const notSavedCauseNow = (typeof act?.ledger?.fault === "function" ? act.ledger.fault() : null) ?? notSavedCause(s.msg);
  // TWENTY-FOURTH REVIEW: held means every pending send (any wallet, kind and network, saved or not): no line says to free site data then
  const pendingAny = typeof act?.anyPending === "function" && act.anyPending();
  // TWENTY-FIFTH REVIEW: the sends the hold words are about, one line each; inside the draw page its page is in the export, on its own
  // page only while the draw can run
  // TWENTY-SIXTH REVIEW: drawn once: inside the draw page, not while the page itself lists them under its own refusal (`heldByPage`);
  // only the sends of Ethereum, where the hold is (`heldSends(DRAW_NETWORK.chainId)`); "on this page" for the page it is drawn on
  const heldHere = pendingAny && !heldByPage && typeof act?.ledger?.heldSends === "function" && (
    <HeldSends
      sends={act.ledger.heldSends(DRAW_NETWORK.chainId)}
      live={(id) => typeof act.ledger?.isLive === "function" && act.ledger.isLive(id)}
      drawPage={inPage || drawCanRun(drawOfRecord)}
      here={inPage ? "draw" : "human"}
      unread={typeof act.ledger.unreadable === "function" ? act.ledger.unreadable().length : 0}
    />
  );
  // THE REPAIR BUTTON IS DRAWN WHEREVER ITS WORDS ARE (seventeenth review): the panel draws "Repair that record" for its own kept claim
  // when the page-wide lines do not (off Ethereum they list nothing: /human and /hook/human on Unichain Sepolia); inside the draw page the
  // page's own lines draw it
  const repairHere =
    keptHere && !inPage && !afterAll.some((e) => e.id === s.id) && typeof act?.repairSaved === "function" && typeof act?.ledger?.unreadText === "function"
      ? (act.ledger.unreadText(`${SENDS_PREFIX}${s.id}`) ?? null)
      : null;
  if (!verifyOpen(rec)) return <p data-world-verify="true">Verification does not run on {rec.chainName}: its record names no badges and no human check.</p>;
  return (
    <div className="stack" data-world-verify="true">
      <p>
        One check, once: World ID shows that you are a real person. Your name, face and documents never reach this site; World answers yes or no,
        and the badge goes to your wallet. Your wallet sends the claim and pays its network fee.
      </p>
      <p>{walletWordsFor(rec.chainId)}</p>
      {s.human && (
        <>
          <dl className="facts">
            <dt>Verified human, by the check</dt>
            <dd>{counted ? "yes: this wallet counts as a verified human" : "no"}</dd>
          </dl>
          <Source r={s.human} />
        </>
      )}
      {/* inside the draw page the page says the record once, with its Forget (fourteenth review) */}
      {unread && !inPage && (
        <>
          <p role="status">{UNREAD_WORDS}</p>
          <button type="button" onClick={act.forgetUnread}>
            {FORGET_UNLOCK}
          </button>
        </>
      )}
      {inPage && !unread && !counted && !s.voucher && !watching && s.step !== "sending" && unsaved && <p className="hint">{VERIFY_HELD_WORDS}</p>}
      {!unread && !counted && !s.voucher && !watching && s.step !== "sending" && !unsaved && (
        <button type="button" data-primary="true" onClick={act.begin} disabled={s.step === "asking" || s.step === "world" || s.step === "verifying"}>
          {!account ? "Connect your wallet to verify" : s.step === "asking" ? "Asking the site…" : s.step === "verifying" ? "The site is checking your proof…" : "Verify with World ID"}
        </button>
      )}
      {!unread && !counted && s.voucher && !watching && (
        <button type="button" data-primary="true" onClick={act.claim} disabled={s.step === "sending" || s.step === "done" || unsaved}>
          {s.step === "sending"
            ? s.tx === null && (s.wait === "ready" || s.wait === "switch")
              ? READY_WORDS
              : s.tx === null && (s.wait === "reading" || s.wait === "switching")
                ? "Waiting for the other tab…"
                : "Waiting for your wallet and the network…"
            : "Claim my badge"}
        </button>
      )}
      {!counted && watching && (
        <>
          <button type="button" data-primary="true" onClick={act.checkAgain} disabled={s.step === "checking"}>
            {s.step === "checking" ? "Checking…" : "Check again"}
          </button>
          {keptHere ? (
            <p className="hint">{REPAIR_FIRST_WORDS}</p>
          ) : (
            <>
              <button type="button" onClick={act.unlock} disabled={s.step === "checking"}>
                Unlock: I checked my wallet
              </button>
              <p className="hint">{UNLOCK_WORDS}</p>
            </>
          )}
        </>
      )}
      {!counted && s.step === "sending" && s.tx === null && s.wait && (
        <p role="status" className="hint">
          {s.wait === "erred" && isBadAnswer(s.msg) && !keptHere
            ? badAnswerWords(s.msg, s.noRequest, s.unlockAt === null ? null : s.unlockAt - now)
            : s.wait === "reading"
            ? READING_WORDS
            : s.wait === "ready"
              ? READY_WORDS
              : s.wait === "switch"
                ? SWITCH_WORDS
                : s.wait === "switching"
                  ? SWITCH_THERE_WORDS
                  : s.wait === "wallet"
                ? IN_WALLET_WORDS
                : s.wait === "elsewhere"
                  ? OTHER_TAB_WORDS
                  : `${s.wait === "orphan" ? ORPHAN_WORDS : s.wait === "erred" ? ERRED_WORDS : LOST_WORDS}${tail}`}
        </p>
      )}
      {!counted && repairHere !== null && s.id && (
        <RepairLine
          repair={() => act.repairSaved(s.id!, repairHere)}
          busy={s.step === "checking"}
          failed={act.ledger?.repairFailed?.(s.id) ?? null}
          locks={keptLocksWords({ kind: "claim", account: (account ?? "").toLowerCase() })}
        />
      )}
      {!counted && s.step === "sending" && s.tx === null && (s.wait === "switch" || (s.wait === "ready" && s.cancel)) && (
        <button type="button" onClick={act.cancelSwitch}>
          {CANCEL_SWITCH}
        </button>
      )}
      <UnsavedLines
        sends={afterAll}
        connected={account}
        checkAgain={(id) => void act.checkSaved(id)}
        checking={s.unsavedChecking ?? null}
        none={new Set(s.unsavedNone ?? [])}
        failed={new Set(s.unsavedFailed ?? [])}
        ownCheck={(id) => s.id === id && watching}
        ledger={act?.ledger}
        unlock={typeof act?.unlockSaved === "function" ? act.unlockSaved : undefined}
        ownUnlock={(id) => s.id === id}
        repair={typeof act?.repairSaved === "function" ? act.repairSaved : undefined}
        forget={typeof act?.forgetSaved === "function" ? act.forgetSaved : undefined}
        now={typeof act?.now === "function" ? act.now : Date.now}
      />
      {/* said by what failed NOW (eighteenth review): a claim refused earlier for another cause is said as the storage stands */}
      {notSavedHere && (
        <p role="alert" className="hint" data-kind="error">
          {notSavedWords(notSavedCauseNow, true, afterAll.length > 0, pendingAny)}
        </p>
      )}
      {notSavedHere && notSavedWords(notSavedCauseNow, true, afterAll.length > 0, pendingAny).includes(PENDING_HOLD_WORDS) && heldHere}
      {!!s.repaired && repairHere === null && act?.ledger?.get?.(s.repaired)?.status === "pending" && (
        <p role="status" className="hint">
          {REPAIRED_WORDS}
        </p>
      )}
      {s.unlocking && (
        <p role="status" className="hint">
          {UNLOCK_CHECKING_WORDS}
        </p>
      )}
      {s.unlockSaid && !s.unlocking && (
        <p role="alert" className="hint" data-kind="error">
          {s.unlockSaid}
        </p>
      )}
      {!counted && asked && s.noRequest && !keptHere && (
        <>
          <button type="button" onClick={act.unlock} disabled={!!s.unlocking}>
            {s.wait === "erred" && isBadAnswer(s.msg) ? BAD_ANSWER_UNLOCK : NO_REQUEST_UNLOCK}
          </button>
          <p className="hint">{UNLOCK_WORDS}</p>
        </>
      )}
      {s.voucher?.again && !counted && (
        // by what the site answered for THIS network (eighteenth review): a wallet counted before, on any network, gets this network's badge
        // with no new check; never "the same badge" for a first badge here
        <p className="hint">{`World counted this wallet before: this is its badge for ${rec.chainName}, with no new check.`}</p>
      )}
      {s.tx && (
        <p role="status">
          Claim <code>{s.tx}</code>{" "}
          <a href={`${explorer}/tx/${s.tx}`} target="_blank" rel="noreferrer">
            Open it on {explorerName}
          </a>
          .
        </p>
      )}
      {/* inside the draw page a claim refused for storage is said in claim words, never the page's "real ETH" (thirteenth review), by its
          cause and remedy like every other refusal (twenty-second review), in the present while the storage fails a fresh probe or the page
          holds a send it could not save, else in the past */}
      {inPage && refused && (
        <p role="alert" className="hint" data-kind="error">
          {refusedWords(notSavedCauseNow, true, unsaved, holdInPage, causeGone(act?.ledger), pendingAny)}
        </p>
      )}
      {inPage && refused && refusedWords(notSavedCauseNow, true, unsaved, holdInPage, causeGone(act?.ledger), pendingAny).includes(PENDING_HOLD_WORDS) && heldHere}
      {s.msg &&
        // the storage's words are drawn by what holds NOW (eighteenth review): the page-wide line above, never a claim's refusal kept from before
        !isNotSavedWords(s.msg, true) &&
        !(s.wait === "erred" && isBadAnswer(s.msg) && !keptHere) &&
        (isGood(s.msg) ? (
          <p role="status" className="hint">
            {s.msg}
          </p>
        ) : (
          <p role="alert" className="hint" data-kind="error">
            {s.msg}
          </p>
        ))}
      {s.req && (
        <IDKitRequestWidget
          open={s.open}
          onOpenChange={act.setOpen}
          app_id={s.req.app_id}
          action={s.req.action}
          rp_context={s.req.rp_context}
          allow_legacy_proofs={false}
          preset={proofOfHuman({ signal: s.req.signal })}
          environment="production"
          handleVerify={act.handleVerify}
          onSuccess={act.onWorldSuccess}
          onError={act.onWorldError}
        />
      )}
    </div>
  );
}

/** `inPage`: drawn inside the draw page, which says NOT_SAVED once for the whole page. */
export function WorldVerify({ rec, account, connect, onDone, inPage = false, heldByPage = false }: { rec: MandateRecord | DrawRecord; account: string | null; connect: () => void; onDone?: () => void; inPage?: boolean; heldByPage?: boolean }) {
  // each network's own reads: Ethereum's for the draw, Unichain Sepolia's for the pot
  const onDraw = isDrawRecord(rec);
  const reader = onDraw ? drawClient() : lensClient();
  // the store: a ref the async flows read at once, and a render each time it changes
  const ref = useRef<PanelState>(PANEL_START);
  // the panel's account now, for a flow started for another one (it writes nothing then)
  const now = useRef(account);
  now.current = account;
  // unmounted (the draw page drops the panel for no wallet, or for a wallet the jar counts): every flow it started is no one's now, so an
  // orphaned claim sends nothing and writes nothing on any panel and calls no onDone; it still writes its OWN ledger entry (its hash, its
  // end), which is right from anywhere (sixth and seventh reviews of G-D4, 2026-11-24)
  useEffect(() => {
    now.current = account;
    return () => {
      now.current = null;
    };
  }, [account]);
  const [, bump] = useState(0);
  const store = useMemo<PanelStore>(
    () => ({
      get: () => ref.current,
      set: (patch) => {
        ref.current = { ...ref.current, ...patch };
        bump((n) => n + 1);
      },
    }),
    [],
  );
  // each account's claims live in SENDS, outside this component: a panel mounted again for that wallet (or in another tab) sees them
  const act = panelActions(store, { rec, account, current: () => now.current, reader, connect, onDone, claims: SENDS });

  // A wallet the check already counts sees that, not a Verify button; every write of it goes through the actions' guard.
  useEffect(() => {
    void act.start();
    // only a new wallet starts a new read
  }, [account]);
  // a claim of this wallet that another flow (a panel that unmounted, another tab) changed shows here too
  useEffect(() => SENDS.subscribe(() => act.heldChanged()), [account]);
  // an unlock counted down in words: drawn again each second until it is offered
  const s = store.get();
  const counting = s.step === "sending" && s.tx === null && !s.noRequest && s.unlockAt !== null && (s.wait === "lost" || s.wait === "orphan" || s.wait === "erred");
  useEffect(() => {
    if (!counting) return;
    const t = setTimeout(() => bump((n) => n + 1), 1000);
    return () => clearTimeout(t);
  });

  return <PanelView rec={rec} account={account} s={store.get()} act={act} inPage={inPage} heldByPage={heldByPage} />;
}
