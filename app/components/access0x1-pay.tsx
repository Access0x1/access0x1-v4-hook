"use client";

// THE WALLET DOOR for a payment: Access0x1's own pay button (@access0x1/react) with the person's own wallet behind it.
// Every write the button makes goes through the calls table first (lib/kit/wallet.ts): an approval is only for the exact
// amount the router quotes right now, and nothing but approve and payToken can reach the wallet. The exact calls are
// shown above the button (components/pay-quote.tsx) before anything is signed.
//
// ONE primary action on the page, and it is always the next thing to do: connect (when no wallet is connected yet), then pay, then
// the receipt. The wallet is the one connection of the header (components/wallet-context.tsx), so this page never asks for a second one.
// It renders INTO the checkout card (app/page.tsx): the bottom of the card is the button, and when the payment lands it is the coin.

import { PayButton, clientFromViem, type Access0x1Client, type PaymentReceipt } from "@access0x1/react";
import Link from "next/link";
import { useMemo, useState } from "react";
import { createPublicClient, createWalletClient, custom, http } from "viem";
import { READ_ABI, usdToAmount8 } from "../lib/calls";
import { ROUTER, USDC, chain, merchantId, record, rpcUrl } from "../lib/chain";
import { stagger } from "../lib/design";
import { guardedWallet } from "../lib/kit/wallet";
import { ActionButton } from "./action-button";
import { Addr } from "./addr";
import { Coin } from "./coin";
import { useAction } from "./use-action";
import { useWallet } from "./wallet-context";

export function Access0x1Pay(props: { usd: number; label: string; orderId?: string; note: string }) {
  const id = merchantId();
  const wallet = useWallet();
  const connecting = useAction();
  const [paid, setPaid] = useState<PaymentReceipt>();

  // The pay client exists as soon as a wallet is connected: a reader, and the person's wallet behind the calls table.
  const client = useMemo<Access0x1Client | undefined>(() => {
    if (!id || !wallet.account) return undefined;
    const ethereum = wallet.provider();
    const reader = createPublicClient({ chain, transport: http(rpcUrl) });
    const signer = createWalletClient({ account: wallet.account, chain, transport: custom(ethereum as never) });
    const usdAmount8 = usdToAmount8(props.usd);
    const guarded = guardedWallet(signer, record, async () => ({
      // An approval must be exactly what the router quotes for this price, read at the moment the wallet is asked.
      exactApproval: (await reader.readContract({ address: ROUTER, abi: READ_ABI, functionName: "quote", args: [id, USDC, usdAmount8] })) as bigint,
    }));
    return clientFromViem(reader as never, guarded as never);
  }, [id, wallet, props.usd]);

  if (!id) {
    return (
      <div className="pay-zone">
        <p className="warn">Wallet payments are not set up yet: register a merchant on the Merchant page, then set NEXT_PUBLIC_ACCESS0X1_MERCHANT.</p>
      </div>
    );
  }

  // The coin arrives, then the words one beat behind it (overlapping action): each child of the receipt is staggered.
  if (paid) {
    return (
      <div className="pay-zone receipt stagger" aria-live="polite">
        <Coin />
        <h2 style={stagger(1) as React.CSSProperties}>Paid ${props.usd.toFixed(2)}</h2>
        <p style={stagger(2) as React.CSSProperties}>
          Transaction <Addr value={paid.txHash} />
        </p>
        <p style={stagger(3) as React.CSSProperties}>
          <Link href={`/receipt?tx=${paid.txHash}`}>Open the receipt</Link>
        </p>
        <p style={stagger(4) as React.CSSProperties}>
          <a href={`${record.explorer}/tx/${paid.txHash}`} rel="noopener noreferrer" target="_blank">
            View it on the explorer
          </a>
        </p>
      </div>
    );
  }

  return (
    <div className="pay-zone">
      {client ? (
        <div className="pay" data-primary="true">
          <PayButton
            merchantId={id}
            usdAmount={props.usd}
            token={USDC}
            routerAddress={ROUTER}
            client={client}
            label={props.label}
            orderId={props.orderId}
            explorerBaseUrl={record.explorer}
            onSuccess={setPaid}
          />
        </div>
      ) : (
        <div className="pay">
          <ActionButton
            primary
            state={connecting.state}
            idle={`Connect a wallet to pay $${props.usd.toFixed(2)}`}
            busy="Check your wallet…"
            done="Connected"
            error="Try again"
            onClick={() =>
              void connecting.run(async () => {
                await wallet.connect();
              })
            }
          />
        </div>
      )}
      {/* The pay button says why a payment failed itself (its own alert); this line is for a wallet that would not connect. */}
      <p className="hint" data-kind="error" role="alert">
        {connecting.failed ? connecting.message : ""}
      </p>
      <p className="pay-note">{props.note}</p>
    </div>
  );
}
