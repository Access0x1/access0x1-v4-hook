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
// OUTSIDE THE PANEL (fifth review of G-D4, 2026-11-24): HELD_CLAIMS, one store for the page's life (and the tab's, through sessionStorage
// when it works), keyed by chain and account. It holds the claim from the moment the wallet is asked (no hash yet) to its final receipt or
// the person's unlock, so a panel that unmounts (a disconnect, a switch to a wallet the jar counts) and mounts again for that wallet shows
// that claim, read first, never Verify or a second claim. No claim is called replaced: nothing is inferred from the wallet's nonce; only a
// receipt for the claim's own hash (read twice, a few seconds apart, before "not seen"), the check counting the wallet, or the person's
// unlock ends it. The proof's POST waits PROOF_WAIT_MS at most. CLOSING WORLD'S WINDOW (its X, the backdrop, Escape): IDKit 4.6.0 calls only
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
import { DRAW_NETWORK, NETWORK, type DrawRecord, type MandateRecord } from "../deployment";
import { checkHumanOf, drawClient, head, humanRequest, humanVoucher, lensClient, nonceUsedOf, receiptOf, type Fetcher, type Reader, type Reading } from "../lens";
import { problemOf } from "../use-account";
import { sendClaim, sendDrawClaim, walletOrError, type Eip1193 } from "../wallet";
import { Source } from "./frame";

type Request = { ok: true; app_id: `app_${string}`; action: string; signal: string; rp_context: RpContext; chainId: number };
type Voucher = { ok: true; again: boolean; step: { to: Address; data: Hex }; chainId?: number; badges?: string };

/** One World ID, one wallet: said beside the draw's Verify. */
export const ONE_WALLET_WORDS =
  "One World ID counts for one wallet. If you verified before, here or on the test network, use that same wallet here: another wallet cannot be verified with the same World ID.";
/** The same rule, said on the test network's panel: the site keeps one ledger of people for every network, so the wallet verified there is
 *  the only one that World ID can ever verify for the draw on Ethereum. Words only: nothing the panel sends changes. */
export const TEST_WALLET_WORDS =
  "The wallet you verify here is the one wallet this World ID can use for the daily draw on Ethereum, which uses real ETH: verify with the wallet you mean to keep.";
/** Added on the draw path to World's "rejected": World refuses a second proof for the same person, which is how a second wallet ends. */
export const ONE_WALLET_REJECTED = "If this World ID already verified another wallet, only that wallet can enter: trying again with this wallet will not work, so connect that wallet.";

const isDrawRecord = (rec: MandateRecord | DrawRecord): rec is DrawRecord => !("deployed" in rec);

/** The site's own words for a refusal: the panel shows them as they are (anything else thrown is said as "could not reach the site"). */
class SiteSaid extends Error {}

/** A voucher answer this record may use: ok, for the record's network, and naming exactly the record's badges. */
export function voucherFits(body: unknown, rec: { chainId: number; badges: Address | null }): body is Voucher {
  const b = body as { ok?: unknown; chainId?: unknown; badges?: unknown; step?: unknown } | null;
  if (!b || b.ok !== true || b.chainId !== rec.chainId || rec.badges === null) return false;
  if (typeof b.badges !== "string" || !isAddress(b.badges, { strict: false }) || getAddress(b.badges) !== getAddress(rec.badges)) return false;
  return typeof b.step === "object" && b.step !== null;
}
/** The test network's voucher answer: ok with a claim, and no other network named (its claim is held to the record's badges when sent). */
const potFits = (body: unknown, rec: MandateRecord): body is Voucher => {
  const b = body as { ok?: unknown; chainId?: unknown; step?: unknown } | null;
  return !!b && b.ok === true && (b.chainId === undefined || b.chainId === rec.chainId) && typeof b.step === "object" && b.step !== null;
};
const wrongAnswer = (rec: { chainName: string }) => `The site answered for another network or other badges than ${rec.chainName}'s record: nothing is claimed.`;
/** The site's refusal on the draw path: its words, and for World's "rejected" the one-wallet rule too. */
function drawProblem(status: number, body: unknown): string {
  const words = verifyProblem(status, body);
  return (body as { reason?: unknown } | null)?.reason === "rejected" ? `${words} ${ONE_WALLET_REJECTED}` : words;
}
const answered = (body: unknown): boolean => (body as { ok?: unknown } | null)?.ok === true;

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
  if (body.chainId !== rec.chainId) return { kind: "problem", words: `The site verifies for chain ${body.chainId}, this step is on ${rec.chainName}: nothing was asked.` };
  return { kind: "world", request: body };
}

/** The test network's first step, the same order with the same bodies as before (no chainId): the voucher with no proof, and on
 *  "bad-proof" only, the request World's widget needs. */
export async function startPotVerify(account: string, rec: MandateRecord, f?: Fetcher): Promise<DrawStart> {
  const first = await humanVoucher(account, undefined, f);
  if (first.status === 200 && answered(first.body)) return potFits(first.body, rec) ? { kind: "voucher", voucher: first.body } : { kind: "problem", words: wrongAnswer(rec) };
  const reason = (first.body as { reason?: unknown } | null)?.reason;
  if (first.status !== 400 || reason !== "bad-proof") return { kind: "problem", words: verifyProblem(first.status, first.body) };
  const r = await humanRequest(account, f);
  const body = r.body as Request | null;
  if (r.status !== 200 || !body?.ok) return { kind: "problem", words: verifyProblem(r.status, r.body) };
  if (body.chainId !== rec.chainId) return { kind: "problem", words: `The site verifies for chain ${body.chainId}, this page is on ${rec.chainName}: nothing was asked.` };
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
  const r = await humanVoucher(account, proof, f);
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
  off: "Verification is not open on this site yet.",
  "bad-wallet": "Connect your wallet first.",
  "signing-not-set": "Verification is not open on this site yet.",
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
const BACK_WORDS = "This wallet's claim was sent before and is not seen yet: press Check again. No second claim is sent while it may still land.";
/** A claim the wallet was asked to confirm and has given no hash for yet (sixth review of G-D4, 2026-11-24: said only once the wallet was
 *  asked, never while the voucher is read before it), beside "Unlock: my wallet shows no request". */
export const IN_WALLET_WORDS =
  "Your wallet was asked to confirm this wallet's claim and may still be showing the request: confirm or reject it there. No second claim is sent meanwhile. If your wallet shows no request, press Unlock: my wallet shows no request.";
/** A claim whose voucher is being read on the chain, before the wallet is asked, seen by a panel that mounted again meanwhile. */
const READING_WORDS = "This wallet's claim is being read on the chain before your wallet is asked: no second claim is sent meanwhile.";
/** The unlock of a claim the wallet was asked for and gave no hash for. */
export const NO_REQUEST_UNLOCK = "Unlock: my wallet shows no request";
/** How long the panel waits for the site's answer to World's proof. */
export const PROOF_WAIT_MS = 30_000;
export const NO_ANSWER_WORDS =
  "The site did not answer within 30 seconds. Press Verify with World ID to try again: the site is asked first whether it already counts this wallet.";
/** World's window closed after the site got the proof (handleVerify began): no more than the time limit is promised. */
export const CHECKING_WORDS = "World's window is closed and the site is checking your proof. If it has not answered within 30 seconds, this panel says so and you can try again.";
const UNLOCKED_WORDS = "Unlocked on your word that you checked your wallet. Claim reads the voucher on the chain again before anything is sent.";
/** Said beside every "Unlock: I checked my wallet", the badge panel's and the draw page's. */
export const UNLOCK_WORDS = "If your wallet sped up or cancelled this send, check its activity first: unlocking lets you send again.";
/** How long Check again waits between its two receipt reads (a load-balanced node can answer from a backend a block behind). */
export const RECEIPT_AGAIN_MS = 3000;

type Step = "idle" | "asking" | "world" | "verifying" | "claim" | "sending" | "unseen" | "checking" | "done";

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
};
export const PANEL_START: PanelState = { human: null, req: null, open: false, voucher: null, step: "idle", msg: null, tx: null, held: null };
/** A claim one account started and has not seen resolved: tx null while its voucher is read, `asked` once the wallet is asked, then its
 *  hash; `end`, the final receipt a panel that unmounted read, for the panel that shows this claim now. */
export type HeldClaim = { tx: Hex | null; voucher: Voucher | null; asked?: true; end?: { status: "success" | "reverted"; block: bigint } };
/** Held claims by claimKey; a Map will do in a test. `subscribe` tells each panel when one changes. */
export type ClaimStore = { get(key: string): HeldClaim | undefined; set(key: string, c: HeldClaim): void; delete(key: string): unknown; subscribe?(fn: (key: string) => void): () => void };
/** The key of one wallet's claim on one network. */
export const claimKey = (chainId: number, account: string): string => `${chainId}:${account.toLowerCase()}`;

type KeyValue = { getItem(key: string): string | null; setItem(key: string, value: string): void };
const STORAGE_KEY = "mandate.heldClaims";

/** A store of held claims, in memory, mirrored into `storage` (sessionStorage in the page) as a convenience: a storage that is missing,
 *  blocked or broken changes nothing but that. A claim the wallet was asked for is mirrored with no hash too (sixth review of G-D4,
 *  2026-11-24: some wallets keep their confirm open across a reload), so a reload shows it with its unlock; a claim whose voucher is still
 *  being read is not (the reads die with the page), nor a claim that ended. */
export function claimStore(storage: () => KeyValue | null | undefined = () => null): Required<ClaimStore> {
  const mem = new Map<string, HeldClaim>();
  const fns = new Set<(key: string) => void>();
  let loaded = false;
  const box = (): KeyValue | null => {
    try {
      return storage() ?? null;
    } catch {
      return null;
    }
  };
  const load = () => {
    if (loaded) return;
    loaded = true;
    try {
      const raw = box()?.getItem(STORAGE_KEY);
      const all = raw ? (JSON.parse(raw) as Record<string, { tx?: unknown; voucher?: unknown; asked?: unknown }>) : {};
      for (const [k, c] of Object.entries(all ?? {})) {
        if (!c || mem.has(k)) continue;
        const voucher = (c.voucher as Voucher | null) ?? null;
        if (typeof c.tx === "string" && /^0x[0-9a-fA-F]{64}$/.test(c.tx)) mem.set(k, { tx: c.tx as Hex, voucher });
        else if (c.tx === null && c.asked === true && voucher) mem.set(k, { tx: null, voucher, asked: true });
      }
    } catch {
      // a convenience only
    }
  };
  const save = () => {
    try {
      const kept = [...mem].filter(([, c]) => !c.end && (c.tx !== null || c.asked)).map(([k, c]) => [k, c.tx ? { tx: c.tx, voucher: c.voucher } : { tx: null, voucher: c.voucher, asked: true }]);
      box()?.setItem(STORAGE_KEY, JSON.stringify(Object.fromEntries(kept)));
    } catch {
      // a convenience only
    }
  };
  const tell = (key: string) => {
    for (const f of [...fns]) f(key);
  };
  return {
    get(key) {
      load();
      return mem.get(key);
    },
    set(key, c) {
      load();
      mem.set(key, c);
      save();
      tell(key);
    },
    delete(key) {
      load();
      const had = mem.delete(key);
      save();
      tell(key);
      return had;
    },
    subscribe(fn) {
      fns.add(fn);
      return () => void fns.delete(fn);
    },
  };
}

/** The page's one store of held claims: it outlives every panel (a disconnect or a counted wallet unmounts the draw page's panel). */
export const HELD_CLAIMS = claimStore(() => (typeof sessionStorage === "undefined" ? null : sessionStorage));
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
  /** each account's claim not yet resolved, by claimKey (the component's is HELD_CLAIMS, which outlives the panel) */
  claims?: ClaimStore;
  /** how long the site's answer to World's proof is waited for (PROOF_WAIT_MS) */
  proofWaitMs?: number;
};

/** Everything the panel does, on its store. */
export function panelActions(store: PanelStore, deps: PanelDeps) {
  const { rec, account, reader, connect, onDone } = deps;
  const check = rec.humanCheck as Address;
  const wallet = deps.wallet ?? walletOrError;
  const wait = deps.wait ?? ((ms: number) => new Promise<void>((r) => setTimeout(r, ms)));
  // the account this flow started for is still the panel's: else every write is dropped (a switch mid-flow never mixes two wallets)
  const mine = () => !deps.current || (deps.current() ?? "").toLowerCase() === (account ?? "").toLowerCase();
  const set = (patch: Partial<PanelState>) => {
    if (mine()) store.set(patch);
  };
  const done = () => {
    if (mine()) onDone?.();
  };
  const key = claimKey(rec.chainId, account ?? "");
  const heldNow = () => (account ? deps.claims?.get(key) : undefined);
  const forget = () => void deps.claims?.delete(key);

  // the receipt of this claim's own hash, read once more RECEIPT_AGAIN_MS later before it is said as not seen
  const receiptTwice = async (hash: Hex) => {
    const r = await receiptOf(hash, reader);
    if (r) return r;
    await wait(RECEIPT_AGAIN_MS);
    return receiptOf(hash, reader);
  };

  // a claim this account holds, shown as it is (never Verify or Claim beside it): its hash with Check again, or the wallet still asking
  const showHeld = (held: HeldClaim) => {
    if (held.end) return void ended(held.end);
    if (held.tx) {
      if (store.get().tx === held.tx) return;
      return set({ tx: held.tx, voucher: held.voucher, step: "unseen", msg: BACK_WORDS, open: false, req: null });
    }
    set({ tx: null, voucher: held.voucher, step: "sending", msg: held.asked ? IN_WALLET_WORDS : READING_WORDS, open: false, req: null });
  };

  const readCheck = async (atLeast = 0n) => {
    if (!account || !verifyOpen(rec)) return;
    const h = (await head(reader)).value.number;
    set({ human: await checkHumanOf(check, account as Address, h > atLeast ? h : atLeast, reader) });
  };

  const counted = (human: Reading<boolean>, msg: string | null) => {
    forget();
    set({ human, voucher: null, step: "done", msg, tx: null });
    done();
  };

  // a claim the chain answered: done (the check read at its block), or refused (its voucher dropped). Read by a panel that unmounted (or
  // whose account changed) meanwhile: the answer goes into the held store, for the panel that shows this claim now (or the next one)
  const settle = async (got: { status: "success" | "reverted"; block: bigint }) => {
    if (!mine()) {
      const held = heldNow();
      if (held) deps.claims?.set(key, { ...held, end: got });
      return;
    }
    return ended(got);
  };
  // a final receipt this panel shows: the held claim ends here
  async function ended(got: { status: "success" | "reverted"; block: bigint }) {
    const end = claimEnd(got);
    forget();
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

  // the component's effect on a new account: the store starts again; a claim this account holds comes back READ (the check, then its
  // receipt twice): landed or refused while away, it says so; still not seen, its hash with Check again; still in the wallet, it waits
  // there. Never Verify or a second claim beside it. With none, the check is read; a failed read is said only for this account.
  async function start() {
    const held = heldNow();
    if (held?.end) {
      set({ ...PANEL_START, tx: held.tx, voucher: held.voucher, step: "checking" });
      return ended(held.end);
    }
    if (held && !held.tx) return set({ ...PANEL_START, voucher: held.voucher, step: "sending", msg: held.asked ? IN_WALLET_WORDS : READING_WORDS });
    if (held?.tx) {
      set({ ...PANEL_START, tx: held.tx, voucher: held.voucher, step: "checking" });
      try {
        const open = await resolve(held.tx);
        if (open) set({ human: open.human, step: "unseen", msg: BACK_WORDS });
      } catch {
        set({ step: "unseen", msg: `${rec.chainName} could not be read just now, and this wallet's claim is not seen yet: press Check again in a moment.` });
      }
      return;
    }
    set({ ...PANEL_START });
    try {
      await readCheck();
    } catch {
      set({ msg: "Could not read the human check. Reload to try again." });
    }
  }

  // HELD_CLAIMS changed (another panel's flow for this account, or this one's): a hash this panel does not show yet comes in with Check
  // again; a claim the wallet refused while this panel waited on it brings Claim back
  function heldChanged() {
    const held = heldNow();
    const s = store.get();
    if (held?.end) return showHeld(held);
    if (held?.tx && s.tx !== held.tx) return showHeld(held);
    // the voucher was read and the wallet is asked now: said so, with the unlock
    if (held && !held.tx && held.asked && s.step === "sending" && s.tx === null && s.msg === READING_WORDS) return set({ msg: IN_WALLET_WORDS });
    if (!held && s.step === "sending" && s.tx === null && (s.msg === IN_WALLET_WORDS || s.msg === READING_WORDS)) set({ step: s.voucher ? "claim" : "idle", msg: null });
  }

  async function begin() {
    if (!account) return connect();
    const held = heldNow();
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
    // a claim of this wallet is in the wallet or not seen yet: it is shown, never a second one
    const held = heldNow();
    if (held) return showHeld(held);
    // held from before the reads to the end: a panel mounted again meanwhile, or a second press, sends nothing
    deps.claims?.set(key, { tx: null, voucher });
    set({ step: "sending", msg: null });
    const stop = await voucherProblem(voucher, rec, reader, account);
    // the wallet changed while the voucher was read: nothing is sent for the old account
    if (!mine()) return void forget();
    if (stop) {
      forget();
      if (stop.human?.value) return counted(stop.human, stop.words);
      return set({ voucher: stop.drop ? null : voucher, step: stop.drop ? "idle" : "claim", msg: stop.words });
    }
    // the wallet is asked now: held as asked (kept across a reload: a wallet may keep its confirm open), and said so, with the unlock
    deps.claims?.set(key, { tx: null, voucher, asked: true });
    set({ msg: IN_WALLET_WORDS });
    let hash: Hex;
    try {
      hash = isDrawRecord(rec) ? await sendDrawClaim(wallet(), rec, account as Address, voucher.step) : await sendClaim(wallet(), rec, account as Address, voucher.step);
    } catch (e) {
      forget();
      return set({ step: "claim", msg: problemOf(e) });
    }
    // the hash the moment the wallet returns it, with the step and the voucher (a store reset by a switch meanwhile shows the claim, never
    // Verify); then held for this account whatever happens next, so this wallet coming back sees this claim, never a second one
    set({ tx: hash, step: "sending", voucher, msg: null, open: false, req: null });
    deps.claims?.set(key, { tx: hash, voucher });
    for (let i = 0; i < 60; i++) {
      await wait(2000);
      if (!mine()) return;
      let got: Awaited<ReturnType<typeof receiptOf>> = null;
      try {
        got = await receiptOf(hash, reader);
      } catch {
        continue;
      }
      if (got) return settle(got);
    }
    // not seen: the hash is kept (written with the step, so 'unseen' never stands without it) and the same claim is not offered while it
    // may still land
    set({ step: "unseen", msg: UNSEEN_WORDS, tx: hash, voucher });
  }

  // the claim's state: the check first (a claim that landed, or a wallet's sped-up claim under a new hash, counts the wallet), then the
  // claim's own receipt, read twice; null when none of them resolved it, with the reading and the block. Nothing else ends a claim.
  async function resolve(hash: Hex): Promise<{ human: Reading<boolean>; block: bigint } | null> {
    const h = (await head(reader)).value.number;
    const human = await checkHumanOf(check, account as Address, h, reader);
    if (human.value) {
      counted(human, null);
      return null;
    }
    const got = await receiptTwice(hash);
    if (got) {
      await settle(got);
      return null;
    }
    return { human, block: h };
  }

  async function checkAgain() {
    const { tx: hash } = store.get();
    if (!hash || !account) return;
    set({ step: "checking", msg: null });
    try {
      const open = await resolve(hash);
      if (open) set({ human: open.human, step: "unseen", msg: `Still not seen at block ${open.block.toString()}, and the check does not count this wallet yet. Press Check again in a while.` });
    } catch {
      set({ step: "unseen", msg: `${rec.chainName} could not be read just now. Press Check again in a moment.` });
    }
  }

  // "Unlock: I checked my wallet": the check and the receipt are read first (a claim that landed is said as it landed, and the reading
  // shown); only when neither resolves it, or the read fails, does Claim come back on the person's word, in words that claim neither done
  // nor failed
  async function unlock() {
    const { tx: hash, voucher } = store.get();
    if (!account) return;
    if (!hash) return unlockAsked(voucher);
    set({ step: "checking", msg: null });
    try {
      const open = await resolve(hash);
      if (open === null) return;
      set({ human: open.human });
    } catch {
      // not read: the person's word still unlocks
    }
    forget();
    set({ step: store.get().voucher ? "claim" : "idle", tx: null, msg: UNLOCKED_WORDS });
  }

  // "Unlock: my wallet shows no request" (a claim the wallet was asked for, with no hash): the check and the voucher's number are read
  // first, as Claim reads them, and the truth shown (counted, a used or dead voucher); only with neither, or a failed read, does Claim come
  // back on the person's word. A hash that arrives meanwhile is kept and shown, never unlocked.
  async function unlockAsked(voucher: Voucher | null) {
    if (!account) return;
    set({ step: "sending", msg: null });
    let stop: Stop | null = null;
    try {
      const h = (await head(reader)).value.number;
      const human = await checkHumanOf(check, account as Address, h, reader);
      set({ human });
      if (heldNow()?.tx) return showHeld(heldNow()!);
      if (human.value) return counted(human, null);
      if (voucher) stop = await voucherProblem(voucher, rec, reader, account);
    } catch {
      // not read: the person's word still unlocks
    }
    const held = heldNow();
    if (held?.tx || held?.end) return showHeld(held);
    forget();
    if (stop?.human?.value) return counted(stop.human, stop.words);
    if (stop?.drop) return set({ voucher: null, step: "idle", tx: null, msg: stop.words });
    set({ step: voucher ? "claim" : "idle", tx: null, msg: stop ? stop.words : UNLOCKED_WORDS });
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

  return { start, heldChanged, readCheck, begin, handleVerify, onWorldSuccess, onWorldError, claim, checkAgain, unlock, setOpen };
}

/** The panel as drawn from its state. */
export function PanelView({ rec, account, s, act }: { rec: MandateRecord | DrawRecord; account: string | null; s: PanelState; act: ReturnType<typeof panelActions> }) {
  const onDraw = isDrawRecord(rec);
  const explorer = onDraw ? DRAW_NETWORK.explorer : NETWORK.explorer;
  const explorerName = onDraw ? "Etherscan" : "the explorer";
  const counted = s.human?.value === true;
  const watching = s.step === "unseen" || s.step === "checking";
  // the wallet was asked for this claim and has given no hash: the person may say it shows no request
  const asked = s.step === "sending" && s.tx === null && s.msg === IN_WALLET_WORDS;
  if (!verifyOpen(rec)) return <p data-world-verify="true">Verification is not open on {rec.chainName} yet: its record names no badges and human check.</p>;
  return (
    <div className="stack" data-world-verify="true">
      <p>
        One check, once: World ID shows that you are a real person. Your name, face and documents never reach this site; World answers yes or no,
        and the badge goes to your wallet. Your wallet sends the claim and pays its network fee.
      </p>
      <p>{onDraw ? ONE_WALLET_WORDS : TEST_WALLET_WORDS}</p>
      {s.human && (
        <>
          <dl className="facts">
            <dt>Verified human, by the check</dt>
            <dd>{counted ? "yes: this wallet counts as a verified human" : "not yet"}</dd>
          </dl>
          <Source r={s.human} />
        </>
      )}
      {!counted && !s.voucher && !watching && s.step !== "sending" && (
        <button type="button" data-primary="true" onClick={act.begin} disabled={s.step === "asking" || s.step === "world" || s.step === "verifying"}>
          {!account ? "Connect your wallet to verify" : s.step === "asking" ? "Asking the site…" : s.step === "verifying" ? "The site is checking your proof…" : "Verify with World ID"}
        </button>
      )}
      {!counted && s.voucher && !watching && (
        <button type="button" data-primary="true" onClick={act.claim} disabled={s.step === "sending" || s.step === "done"}>
          {s.step === "sending" ? "Waiting for your wallet and the network…" : "Claim my badge"}
        </button>
      )}
      {!counted && watching && (
        <>
          <button type="button" data-primary="true" onClick={act.checkAgain} disabled={s.step === "checking"}>
            {s.step === "checking" ? "Checking…" : "Check again"}
          </button>
          <button type="button" onClick={act.unlock} disabled={s.step === "checking"}>
            Unlock: I checked my wallet
          </button>
          <p className="hint">{UNLOCK_WORDS}</p>
        </>
      )}
      {!counted && asked && (
        <button type="button" onClick={act.unlock}>
          {NO_REQUEST_UNLOCK}
        </button>
      )}
      {s.voucher?.again && !counted && (
        <p className="hint">{onDraw ? `World counted this wallet before: this is its badge for ${rec.chainName}, with no new check.` : "World knows this wallet already: this is the same badge, signed again."}</p>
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
      {s.msg && (
        <p role="alert" className="hint" data-kind="error">
          {s.msg}
        </p>
      )}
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

export function WorldVerify({ rec, account, connect, onDone }: { rec: MandateRecord | DrawRecord; account: string | null; connect: () => void; onDone?: () => void }) {
  // each network's own reads: Ethereum's for the draw, Unichain Sepolia's for the pot
  const onDraw = isDrawRecord(rec);
  const reader = onDraw ? drawClient() : lensClient();
  // the store: a ref the async flows read at once, and a render each time it changes
  const ref = useRef<PanelState>(PANEL_START);
  // the panel's account now, for a flow started for another one (it writes nothing then)
  const now = useRef(account);
  now.current = account;
  // unmounted (the draw page drops the panel for no wallet, or for a wallet the jar counts): every flow it started is no one's now, so an
  // orphaned claim sends nothing and an orphaned watch writes nothing and calls no onDone (sixth review of G-D4, 2026-11-24)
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
  // each account's claim lives in HELD_CLAIMS, outside this component: a panel mounted again for that wallet sees it, never a second one
  const act = panelActions(store, { rec, account, current: () => now.current, reader, connect, onDone, claims: HELD_CLAIMS });

  // A wallet the check already counts sees that, not a Verify button; every write of it goes through the actions' guard.
  useEffect(() => {
    void act.start();
    // only a new wallet starts a new read
  }, [account]);
  // a claim of this wallet that another panel's flow (one that unmounted) got a hash for, or that its wallet refused, shows here too
  useEffect(() => HELD_CLAIMS.subscribe(() => act.heldChanged()), [account]);

  return <PanelView rec={rec} account={account} s={store.get()} act={act} />;
}
