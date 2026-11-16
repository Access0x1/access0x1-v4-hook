"use client";

// THE MERCHANT PAGE'S TOOLS (the code and wallet doors): register, read what the router holds for a merchant and what it owes, and claim it.
// Every transaction is built by the calls table and shown in full before the wallet is asked.
//
// How the page is arranged is the design rules at work (lib/design.ts, app/globals.css):
//   frequency of use  the tools are in the order they are used: a new merchant sees Register; a merchant sees Read and Claim, and Register last, closed
//   Hick              three tools, one primary action at a time, and the other two quiet; the rarely used one is closed
//   staging           while one tool works, the others step back
//   Postel            the payout address and the merchant id are taken the way people paste and type them; the exact, checksummed value is shown
//                     back before anything is sent
//   pose to pose      every action is idle, busy, done or error, and says so in words as well as colour

import { Fragment, useState, type ReactNode } from "react";
import { createPublicClient, formatUnits, http, type Address } from "viem";
import { buildClaim, buildRegisterMerchant, castLine, describe } from "../lib/calls";
import { chain, record, rpcUrl } from "../lib/chain";
import { orderTools, stagger, type IconName, type ToolId } from "../lib/design";
import { parseAddress, parseMerchantId } from "../lib/input";
import { merchantIdFromLogs, owed, readMerchant } from "../lib/kit/code";
import { sendListed } from "../lib/kit/wallet";
import type { ReadClient } from "../lib/record";
import { ActionButton } from "./action-button";
import { Addr } from "./addr";
import { Icon } from "./icons";
import { useAction } from "./use-action";
import { useWallet } from "./wallet-context";

const reader = () => createPublicClient({ chain, transport: http(rpcUrl) });
const units = (n: bigint) => `${formatUnits(n, record.usdc.decimals)} USDC`;
const css = (style: object) => style as React.CSSProperties;

type Facts = { merchant: bigint; payout: Address; owner: Address; feeRecipient: Address; feeBps: number; active: boolean; owed: bigint };
type Stage = "wallet" | "mining";

const TITLES: Record<ToolId, string> = { register: "Register", read: "Read", claim: "Claim" };
const ICONS: Record<ToolId, IconName> = { register: "plus", read: "eye", claim: "download" };

export function MerchantTools({ configuredMerchant }: { configuredMerchant: string }) {
  const wallet = useWallet();
  const [payoutText, setPayoutText] = useState("");
  const [payoutTouched, setPayoutTouched] = useState(false);
  const [merchantText, setMerchantText] = useState(configuredMerchant);
  const [merchantTouched, setMerchantTouched] = useState(false);
  const [facts, setFacts] = useState<Facts | null>(null);
  const [stage, setStage] = useState<Stage>("wallet");
  const register = useAction();
  const read = useAction();
  const claim = useAction();

  // Postel: what is typed is parsed liberally; what is sent and shown back is exact. An empty payout box means the connected wallet.
  const typedPayout = payoutText.trim() ? parseAddress(payoutText) : null;
  const payoutAddress: Address | null = typedPayout ? (typedPayout.ok ? typedPayout.value : null) : wallet.account;
  const registerCall = payoutAddress ? buildRegisterMerchant(record, { payout: payoutAddress }) : null;
  const claimCall = buildClaim(record);
  const typedMerchant = merchantText.trim() ? parseMerchantId(merchantText) : null;

  // The order is decided by what the page was loaded with, never by what happens on it: a result is never moved from under the reader's eyes.
  const tools = orderTools({ configured: configuredMerchant !== "", owed: facts ? facts.owed : null });
  const busyLabel = stage === "mining" ? "Waiting for the network…" : "Check your wallet…";

  const doRegister = () =>
    void register.run(async () => {
      if (!wallet.account) {
        await wallet.connect();
        return "Wallet connected. Check the call above, then press again.";
      }
      if (!registerCall) throw new Error("Enter a valid payout address first.");
      setStage("wallet");
      const hash = await sendListed(wallet.provider(), record, wallet.account, registerCall);
      setStage("mining");
      const receipt = await reader().waitForTransactionReceipt({ hash });
      if (receipt.status !== "success") throw new Error(`The registration did not go through: ${hash}`);
      const id = merchantIdFromLogs(record, receipt.logs);
      setMerchantText(id.toString());
      return `Registered. Your merchant id is ${id}. Put it in NEXT_PUBLIC_ACCESS0X1_MERCHANT (or merchantId in deployment.json).`;
    });

  const doRead = () =>
    void read.run(async () => {
      if (!typedMerchant) throw new Error("Type the merchant id.");
      if (!typedMerchant.ok) throw new Error(typedMerchant.hint);
      const r = reader() as unknown as ReadClient;
      const m = await readMerchant(r, record, typedMerchant.value);
      const lane = await owed(r, record, m.payout);
      setFacts({ merchant: typedMerchant.value, payout: m.payout, owner: m.owner, feeRecipient: m.feeRecipient, feeBps: Number(m.feeBps), active: m.active, owed: lane });
      return lane > BigInt(0) ? `${units(lane)} is owed to the payout address.` : "Nothing is owed to the payout address right now.";
    });

  const doClaim = () =>
    void claim.run(async () => {
      if (!wallet.account) {
        await wallet.connect();
        return "Wallet connected. Check the call above, then press again.";
      }
      setStage("wallet");
      const hash = await sendListed(wallet.provider(), record, wallet.account, claimCall);
      setStage("mining");
      const receipt = await reader().waitForTransactionReceipt({ hash });
      if (receipt.status !== "success") throw new Error(`The claim did not go through: ${hash}`);
      return `Claimed. Transaction ${hash}.`;
    });

  const payoutHint: ReactNode = !typedPayout ? "" : typedPayout.ok ? <>Payout: <code>{typedPayout.value}</code></> : payoutTouched ? typedPayout.hint : "";
  const payoutKind = !typedPayout ? undefined : typedPayout.ok ? "ok" : payoutTouched ? "error" : undefined;
  const merchantHint: ReactNode = !typedMerchant ? "" : typedMerchant.ok ? `Merchant ${typedMerchant.value}` : merchantTouched ? typedMerchant.hint : "";
  const merchantKind = !typedMerchant ? undefined : typedMerchant.ok ? "ok" : merchantTouched ? "error" : undefined;

  const wrongWallet = Boolean(facts && wallet.account && facts.payout.toLowerCase() !== wallet.account.toLowerCase());

  const rows: [string, ReactNode][] = facts
    ? [
        ["Merchant id", <span className="num">{facts.merchant.toString()}</span>],
        ["Payout address", <Addr value={facts.payout} />],
        ["Owner", <Addr value={facts.owner} />],
        ["Fee recipient", <Addr value={facts.feeRecipient} />],
        ["Fee", <span className="num">{facts.feeBps} basis points</span>],
        ["Active", facts.active ? "yes" : "no"],
        ["Owed to the payout address", <strong className="num">{units(facts.owed)}</strong>],
      ]
    : [];

  const body: Record<ToolId, (primary: boolean) => ReactNode> = {
    register: (primary) => (
      <>
        <p>Anyone can become a merchant with one transaction. Money from payments goes to the payout address.</p>
        <div className="field">
          <label htmlFor="payout">
            Payout address <span className="muted">(empty: the connected wallet)</span>
          </label>
          <input
            id="payout"
            value={payoutText}
            onChange={(e) => {
              setPayoutText(e.target.value);
              setPayoutTouched(false);
            }}
            onBlur={() => setPayoutTouched(true)}
            autoComplete="off"
            autoCapitalize="off"
            spellCheck={false}
            placeholder="0x…"
            aria-invalid={payoutTouched && typedPayout !== null && !typedPayout.ok}
            aria-describedby="payout-hint"
          />
          <p id="payout-hint" className="hint" data-kind={payoutKind} role="status">
            {payoutHint}
          </p>
        </div>
        {registerCall ? (
          <>
            <p>The exact call, before your wallet is asked:</p>
            <pre>{describe(record, registerCall)}</pre>
            <details>
              <summary>The same call as a Foundry command</summary>
              <pre>{castLine(record, registerCall)}</pre>
            </details>
          </>
        ) : (
          <p className="muted">Connect a wallet or enter a payout address to see the exact call.</p>
        )}
        <ActionButton
          primary={primary}
          state={register.state}
          idle={wallet.account ? "Register from my wallet" : "Connect wallet to register"}
          busy={busyLabel}
          done="Registered"
          error="Try again"
          disabled={Boolean(wallet.account) && !registerCall}
          onClick={doRegister}
        />
        <p className="hint" data-kind={register.failed ? "error" : "ok"} role="status">
          {register.message}
        </p>
      </>
    ),
    read: (primary) => (
      <>
        <p>What the router holds for a merchant, and what it owes. Reading changes nothing and costs nothing.</p>
        <div className="field">
          <label htmlFor="merchant">Merchant id</label>
          <input
            id="merchant"
            value={merchantText}
            onChange={(e) => {
              setMerchantText(e.target.value);
              setMerchantTouched(false);
            }}
            onBlur={() => setMerchantTouched(true)}
            inputMode="numeric"
            autoComplete="off"
            spellCheck={false}
            aria-invalid={merchantTouched && typedMerchant !== null && !typedMerchant.ok}
            aria-describedby="merchant-hint"
          />
          <p id="merchant-hint" className="hint" data-kind={merchantKind} role="status">
            {merchantHint}
          </p>
        </div>
        <ActionButton
          primary={primary}
          state={read.state}
          idle="Read from the chain"
          busy="Reading the chain…"
          done="Read"
          error="Try again"
          disabled={!typedMerchant?.ok}
          onClick={doRead}
        />
        <p className="hint" data-kind={read.failed ? "error" : "ok"} role="status">
          {read.message}
        </p>
        {facts && (
          <dl className="facts stagger">
            {rows.map(([label, value], i) => (
              <Fragment key={label}>
                <dt style={css(stagger(i))}>{label}</dt>
                <dd style={css(stagger(i))}>{value}</dd>
              </Fragment>
            ))}
          </dl>
        )}
      </>
    ),
    claim: (primary) => (
      <>
        <p>The merchant takes what it is owed, from the wallet that is its payout address. The exact call:</p>
        <pre>{describe(record, claimCall)}</pre>
        <details>
          <summary>The same call as a Foundry command</summary>
          <pre>{castLine(record, claimCall)}</pre>
        </details>
        <p>
          This is also the <a href="/claim">static claim page</a>, which needs no server.
        </p>
        {wrongWallet && <p className="warn">The connected wallet is not this merchant&apos;s payout address. A claim only pays out from the payout address, so claim from that wallet.</p>}
        <ActionButton
          primary={primary}
          state={claim.state}
          idle={wallet.account ? "Claim from my wallet" : "Connect wallet to claim"}
          busy={busyLabel}
          done="Claimed"
          error="Try again"
          onClick={doClaim}
        />
        <p className="hint" data-kind={claim.failed ? "error" : "ok"} role="status">
          {claim.message}
        </p>
      </>
    ),
  };

  return (
    <div className="stage" data-recede>
      {tools.map((tool) => (
        <details key={tool.id} className="panel" open={tool.open} data-focus={tool.primary ? "true" : undefined}>
          <summary>
            <span className="tile">
              <Icon name={ICONS[tool.id]} size={20} />
            </span>
            <h2>{TITLES[tool.id]}</h2>
          </summary>
          {body[tool.id](tool.primary)}
        </details>
      ))}
    </div>
  );
}
