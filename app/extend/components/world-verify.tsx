"use client";

// THE VERIFY PANEL (WORLD-PLAN G-J3): a person proves with World ID that they are a human, once, and their own wallet claims the badge the
// pot's human check counts. Four steps, each one the person sees happen:
//  1. this page asks the host site (access0x1.com/api/hook/human/request) for the request World's widget needs, made FOR this wallet: the
//     wallet is the request's signal, so the proof can only ever be used for it;
//  2. World's widget shows a code; the person's World App answers it with a Proof of Human (production World only, no legacy proofs);
//  3. the site asks World whether the proof is real, spends World's one-per-person number for this wallet, and signs a badge voucher;
//  4. the claim call it answers with is checked here (extend/calls.ts assertClaimCall) and the person's wallet sends it, paying the gas.
// Then the check itself is read at the claim's block. Shown only where the record names real badges and the check (extend/calls.ts verifyOpen).

import { useEffect, useState } from "react";
import { IDKitRequestWidget, proofOfHuman, type IDKitResult, type RpContext } from "@worldcoin/idkit";
import { type Address, type Hex } from "viem";
import { NETWORK, type MandateRecord } from "../deployment";
import { checkHumanOf, head, humanRequest, humanVoucher, receiptOf, type Reading } from "../lens";
import { sendClaim, walletOrError } from "../wallet";
import { Source } from "./frame";

type Request = { ok: true; app_id: `app_${string}`; action: string; signal: string; rp_context: RpContext; chainId: number };
type Voucher = { ok: true; again: boolean; step: { to: Address; data: Hex }; chainId: number };

/** What each refusal from the site means to the person; anything else gets the plain fallback. */
export const VERIFY_WORDS: Record<string, string> = {
  off: "Verification is not open on this site yet.",
  "bad-wallet": "Connect your wallet first.",
  "signing-not-set": "Verification is not open on this site yet.",
  taken: "This World ID already has a badge for another wallet. One person, one badge.",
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
};
export const VERIFY_FALLBACK = "That did not work. Try again in a moment.";

/** The site's answer as the person reads it: the reason's words, or the fallback (a 404 from a copy served elsewhere is "not open"). */
export function verifyProblem(status: number, body: unknown): string {
  const reason = body && typeof body === "object" ? (body as { reason?: unknown }).reason : undefined;
  if (typeof reason === "string" && Object.hasOwn(VERIFY_WORDS, reason)) return VERIFY_WORDS[reason]!; // own keys only: "toString" is no reason
  return status === 404 ? VERIFY_WORDS.off : VERIFY_FALLBACK;
}

type Step = "idle" | "asking" | "world" | "claim" | "sending" | "done";

export function WorldVerify({ rec, account, connect }: { rec: MandateRecord; account: string | null; connect: () => void }) {
  const check = rec.humanCheck as Address;
  const [human, setHuman] = useState<Reading<boolean> | null>(null);
  const [req, setReq] = useState<Request | null>(null);
  const [open, setOpen] = useState(false);
  const [voucher, setVoucher] = useState<Voucher | null>(null);
  const [step, setStep] = useState<Step>("idle");
  const [msg, setMsg] = useState<string | null>(null);
  const [tx, setTx] = useState<Hex | null>(null);

  const readCheck = async (atLeast = 0n) => {
    if (!account) return;
    const h = (await head()).value.number;
    setHuman(await checkHumanOf(check, account as Address, h > atLeast ? h : atLeast));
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
      const hash = await sendClaim(walletOrError(), rec, account as Address, voucher.step);
      setTx(hash);
      for (let i = 0; i < 60; i++) {
        await new Promise((r) => setTimeout(r, 2000));
        const got = await receiptOf(hash);
        if (!got) continue;
        if (got.status !== "success") {
          setStep("claim");
          return setMsg(`The chain refused the claim in block ${got.block.toString()}: nothing moved except the network fee.`);
        }
        await readCheck(got.block);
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
  return (
    <div className="stack" data-world-verify="true">
      <p>
        One check, once: World ID shows that you are a real person. Your name, face and documents never reach this site; World answers yes or no,
        and the badge goes to your wallet. Your wallet sends the claim and pays its network fee.
      </p>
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
      {voucher?.again && !counted && <p className="hint">World knows this wallet already: this is the same badge, signed again.</p>}
      {tx && (
        <p role="status">
          Claim <code>{tx}</code>{" "}
          <a href={`${NETWORK.explorer}/tx/${tx}`} target="_blank" rel="noreferrer">
            Open it on the explorer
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
