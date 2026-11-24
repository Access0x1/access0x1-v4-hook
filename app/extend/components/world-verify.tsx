"use client";

// THE VERIFY PANEL (WORLD-PLAN G-J3): a person proves with World ID that they are a human, once, and their own wallet claims the badge the
// pot's human check counts. Four steps, each one the person sees happen:
//  1. this page asks the host site (access0x1.com/api/hook/human/request) for the request World's widget needs, made FOR this wallet: the
//     wallet is the request's signal, so the proof can only ever be used for it;
//  2. World's widget shows a code; the person's World App answers it with a Proof of Human (production World only, no legacy proofs);
//  3. the site asks World whether the proof is real, spends World's one-per-person number for this wallet, and signs a badge voucher;
//  4. the claim call it answers with is checked here (extend/calls.ts assertClaimCall) and the person's wallet sends it, paying the gas.
// Then the check itself is read at the claim's block. Shown only where the record names real badges and the check (extend/calls.ts verifyOpen).
//
// THE SAME PANEL FOR THE DAILY DRAW ON ETHEREUM (plan 08 R4, gate G-D4), given the draw record: both routes carry chainId 1, every read
// and the claim are on Ethereum, and the voucher is asked FIRST with no proof. World counts a person once per action and refuses a second
// proof, so a wallet the site already counted (verified on Unichain Sepolia, say) gets Ethereum's voucher at once and goes straight to its
// claim, with no World widget; only the site's "bad-proof" (not counted yet) opens World. Every answer must name chain 1 AND the draw
// record's badges, or nothing is claimed. The pot's path on Unichain Sepolia (a Mandate record) is the one above, unchanged.
//
// A VOUCHER IS SENT ONLY WHILE IT CAN STILL BE CLAIMED (review of G-D4, 2026-11-24): before the wallet is asked, the voucher's own deadline
// (decoded from the claim) must be more than VOUCHER_MARGIN_SECONDS after the chain's time, and on Ethereum the badges must say its number
// was never used (CredentialSbt.isNonceUsed). A claim the chain refused drops its voucher and goes back to Verify: the same voucher, which
// can only be refused again, is never offered again.

import { useEffect, useState } from "react";
import { IDKitRequestWidget, proofOfHuman, type IDKitResult, type RpContext } from "@worldcoin/idkit";
import { getAddress, isAddress, type Address, type Hex } from "viem";
import { decodeFunctionData } from "viem";
import { CREDENTIAL_ABI, verifyOpen } from "../calls";
import { DRAW_NETWORK, NETWORK, type DrawRecord, type MandateRecord } from "../deployment";
import { checkHumanOf, drawClient, head, humanRequest, humanVoucher, lensClient, nonceUsedOf, receiptOf, type Fetcher, type Reader, type Reading } from "../lens";
import { sendClaim, sendDrawClaim, walletOrError } from "../wallet";
import { Source } from "./frame";

type Request = { ok: true; app_id: `app_${string}`; action: string; signal: string; rp_context: RpContext; chainId: number };
type Voucher = { ok: true; again: boolean; step: { to: Address; data: Hex }; chainId: number; badges?: string };

/** One World ID, one wallet: said beside the draw's Verify. */
export const ONE_WALLET_WORDS =
  "One World ID counts for one wallet. If you verified before, here or on the test network, use that same wallet here: another wallet cannot be verified with the same World ID.";
/** The same rule, said on the test network's panel: the site keeps one ledger of people for every network, so the wallet verified there is
 *  the only one that World ID can ever verify for the draw on Ethereum. Words only: nothing the panel sends changes. */
export const TEST_WALLET_WORDS =
  "The wallet you verify here is the one wallet this World ID can use for the daily draw on Ethereum, which uses real ETH: verify with the wallet you mean to keep.";
/** Added on the draw path to World's "rejected": World refuses a second proof for the same person, which is how a second wallet ends. */
export const ONE_WALLET_REJECTED = "If this World ID already verified another wallet, only that wallet can enter.";

const isDrawRecord = (rec: MandateRecord | DrawRecord): rec is DrawRecord => !("deployed" in rec);

/** A voucher answer this record may use: ok, for the record's network, and naming exactly the record's badges. */
export function voucherFits(body: unknown, rec: { chainId: number; badges: Address | null }): body is Voucher {
  const b = body as { ok?: unknown; chainId?: unknown; badges?: unknown; step?: unknown } | null;
  if (!b || b.ok !== true || b.chainId !== rec.chainId || rec.badges === null) return false;
  if (typeof b.badges !== "string" || !isAddress(b.badges, { strict: false }) || getAddress(b.badges) !== getAddress(rec.badges)) return false;
  return typeof b.step === "object" && b.step !== null;
}
const wrongAnswer = (rec: DrawRecord) => `The site answered for another network or other badges than ${rec.chainName}'s record: nothing is claimed.`;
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

/** World's proof, sent with chain 1; the voucher it answers with is held to chain 1 and the record's badges. */
export async function drawProofVoucher(account: string, proof: unknown, rec: DrawRecord, f?: Fetcher): Promise<Voucher> {
  const r = await humanVoucher(account, proof, f, rec.chainId);
  if (r.status !== 200 || !answered(r.body)) throw new Error(drawProblem(r.status, r.body));
  if (!voucherFits(r.body, rec)) throw new Error(wrongAnswer(rec));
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

/** Why this voucher must not be sent, in words; null when it may. Read at the head of the record's own chain: the deadline against the
 *  chain's time plus VOUCHER_MARGIN_SECONDS; on Ethereum also the badges' isNonceUsed (a voucher number claimed once can only be refused).
 *  A failed read there sends nothing. */
export async function voucherProblem(voucher: Voucher, rec: MandateRecord | DrawRecord, c: Reader): Promise<string | null> {
  const t = voucherTerms(voucher.step);
  const h = (await head(c)).value;
  if (t.deadline <= h.timestamp + VOUCHER_MARGIN_SECONDS) {
    return "This voucher runs out in under two minutes, or already has: it is not sent. Press Verify with World ID to ask for a new one.";
  }
  if (!isDrawRecord(rec)) return null;
  let used: boolean;
  try {
    used = (await nonceUsedOf(rec.badges as Address, t.issuer, t.nonce, h.number, c)).value;
  } catch {
    return `Whether this voucher was already used could not be read on ${rec.chainName}: nothing was sent. Try again in a moment.`;
  }
  return used
    ? `This person's badge voucher was already used on ${rec.chainName}: a claim with it can only be refused, so nothing was sent. A badge that ran out after 365 days cannot be renewed here yet.`
    : null;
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
  taken: "This World ID is already counted for another wallet. One person, one badge.",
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

type Step = "idle" | "asking" | "world" | "claim" | "sending" | "done";

export function WorldVerify({ rec, account, connect, onDone }: { rec: MandateRecord | DrawRecord; account: string | null; connect: () => void; onDone?: () => void }) {
  const onDraw = isDrawRecord(rec);
  const open_ = verifyOpen(rec);
  const check = rec.humanCheck as Address;
  // each network's own reads and links: Ethereum's for the draw, Unichain Sepolia's for the pot
  const reader = onDraw ? drawClient() : lensClient();
  const explorer = onDraw ? DRAW_NETWORK.explorer : NETWORK.explorer;
  const explorerName = onDraw ? "Etherscan" : "the explorer";
  const [human, setHuman] = useState<Reading<boolean> | null>(null);
  const [req, setReq] = useState<Request | null>(null);
  const [open, setOpen] = useState(false);
  const [voucher, setVoucher] = useState<Voucher | null>(null);
  const [step, setStep] = useState<Step>("idle");
  const [msg, setMsg] = useState<string | null>(null);
  const [tx, setTx] = useState<Hex | null>(null);

  const readCheck = async (atLeast = 0n) => {
    if (!account || !open_) return;
    const h = (await head(reader)).value.number;
    setHuman(await checkHumanOf(check, account as Address, h > atLeast ? h : atLeast, reader));
  };

  // A wallet the check already counts sees that, not a Verify button.
  useEffect(() => {
    setHuman(null);
    setReq(null);
    setVoucher(null);
    setTx(null);
    setStep("idle");
    setMsg(null);
    readCheck().catch(() => setMsg("Could not read the human check. Reload to try again."));
    // only a new wallet starts a new read
  }, [account]);

  async function begin() {
    if (!account) return connect();
    setStep("asking");
    setMsg(null);
    if (onDraw) {
      try {
        const s = await startDrawVerify(account, rec);
        if (s.kind === "voucher") {
          setVoucher(s.voucher);
          return setStep("claim");
        }
        if (s.kind === "world") {
          setReq(s.request);
          setStep("world");
          return setOpen(true);
        }
        setStep("idle");
        return setMsg(s.words);
      } catch {
        setStep("idle");
        return setMsg("Could not reach the site. Try again in a moment.");
      }
    }
    try {
      const r = await humanRequest(account);
      const body = r.body as Request | null;
      if (r.status !== 200 || !body?.ok) {
        setStep("idle");
        return setMsg(verifyProblem(r.status, r.body));
      }
      if (body.chainId !== rec.chainId) {
        setStep("idle");
        return setMsg(`The site verifies for chain ${body.chainId}, this page is on ${rec.chainName}: nothing was asked.`);
      }
      setReq(body);
      setStep("world");
      setOpen(true);
    } catch {
      setStep("idle");
      setMsg("Could not reach the site. Try again in a moment.");
    }
  }

  // World's widget hands over the proof; the site checks it with World. Throwing here shows World's own error screen with these words.
  async function handleVerify(proof: IDKitResult) {
    if (onDraw) return void setVoucher(await drawProofVoucher(account as string, proof, rec));
    const r = await humanVoucher(account as string, proof);
    const body = r.body as Voucher | null;
    if (r.status !== 200 || !body?.ok) throw new Error(verifyProblem(r.status, r.body));
    setVoucher(body);
  }

  async function claim() {
    if (!voucher || !account) return;
    setStep("sending");
    setMsg(null);
    try {
      const stop = await voucherProblem(voucher, rec, reader);
      if (stop) {
        setVoucher(null);
        setStep("idle");
        return setMsg(stop);
      }
      const hash = onDraw ? await sendDrawClaim(walletOrError(), rec, account as Address, voucher.step) : await sendClaim(walletOrError(), rec, account as Address, voucher.step);
      setTx(hash);
      for (let i = 0; i < 60; i++) {
        await new Promise((r) => setTimeout(r, 2000));
        const got = await receiptOf(hash, reader);
        if (!got) continue;
        const end = claimEnd(got);
        if (end.clearVoucher) setVoucher(null);
        if (end.step !== "done") {
          setStep(end.step);
          return setMsg(end.msg);
        }
        await readCheck(got.block);
        onDone?.();
        return setStep("done");
      }
      setStep("claim");
      setMsg("Not seen yet after two minutes: check it in your wallet before sending again.");
    } catch (e) {
      setStep("claim");
      setMsg(e instanceof Error ? e.message : "The wallet did not complete the request.");
    }
  }

  const counted = human?.value === true;
  if (!open_) return <p data-world-verify="true">Verification is not open on {rec.chainName} yet: its record names no badges and human check.</p>;
  return (
    <div className="stack" data-world-verify="true">
      <p>
        One check, once: World ID shows that you are a real person. Your name, face and documents never reach this site; World answers yes or no,
        and the badge goes to your wallet. Your wallet sends the claim and pays its network fee.
      </p>
      <p>{onDraw ? ONE_WALLET_WORDS : TEST_WALLET_WORDS}</p>
      {human && (
        <>
          <dl className="facts">
            <dt>Verified human, by the check</dt>
            <dd>{counted ? "yes: this wallet counts as a verified human" : "not yet"}</dd>
          </dl>
          <Source r={human} />
        </>
      )}
      {!counted && !voucher && (
        <button type="button" data-primary="true" onClick={begin} disabled={step === "asking" || step === "world"}>
          {!account ? "Connect your wallet to verify" : step === "asking" ? "Asking the site…" : "Verify with World ID"}
        </button>
      )}
      {!counted && voucher && (
        <button type="button" data-primary="true" onClick={claim} disabled={step === "sending" || step === "done"}>
          {step === "sending" ? "Waiting for your wallet and the network…" : "Claim my badge"}
        </button>
      )}
      {voucher?.again && !counted && (
        <p className="hint">{onDraw ? `World counted this wallet before: this is its badge for ${rec.chainName}, with no new check.` : "World knows this wallet already: this is the same badge, signed again."}</p>
      )}
      {tx && (
        <p role="status">
          Claim <code>{tx}</code>{" "}
          <a href={`${explorer}/tx/${tx}`} target="_blank" rel="noreferrer">
            Open it on {explorerName}
          </a>
          .
        </p>
      )}
      {msg && (
        <p role="alert" className="hint" data-kind="error">
          {msg}
        </p>
      )}
      {req && (
        <IDKitRequestWidget
          open={open}
          onOpenChange={setOpen}
          app_id={req.app_id}
          action={req.action}
          rp_context={req.rp_context}
          allow_legacy_proofs={false}
          preset={proofOfHuman({ signal: req.signal })}
          environment="production"
          handleVerify={handleVerify}
          onSuccess={() => {
            setStep("claim");
            setMsg(null);
          }}
          onError={() => {
            setStep("idle");
            setMsg("The check did not finish. You can try again.");
          }}
        />
      )}
    </div>
  );
}
