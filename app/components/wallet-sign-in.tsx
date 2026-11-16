"use client";

// Sign in with Ethereum: the wallet signs a one-time message for this site (lib/siwe.ts checks it on the server).
// Works with any injected wallet (MetaMask, Coinbase Wallet, Rabby, ...); no wallet library needed.

import { createWalletClient, custom, type EIP1193Provider } from "viem";
import { createSiweMessage } from "viem/siwe";
import { chain } from "../lib/chain";
import { ActionButton } from "./action-button";
import { useAction } from "./use-action";

export const injected = () => (globalThis as { ethereum?: EIP1193Provider }).ethereum;

export function WalletSignIn() {
  const action = useAction();

  async function signIn() {
    const ethereum = injected();
    if (!ethereum) throw new Error("No wallet in this browser. Add one (MetaMask, Coinbase Wallet, Rabby) and try again.");
    const wallet = createWalletClient({ chain, transport: custom(ethereum) });
    const [address] = await wallet.requestAddresses();
    const { nonce } = (await (await fetch("/api/auth/nonce", { cache: "no-store" })).json()) as { nonce: string };
    const message = createSiweMessage({
      address,
      chainId: chain.id,
      domain: location.host,
      uri: location.origin,
      nonce,
      version: "1",
      statement: "Sign in to this app. This costs nothing and sends no transaction.",
      expirationTime: new Date(Date.now() + 10 * 60_000),
    });
    const signature = await wallet.signMessage({ account: address, message });
    const res = await fetch("/api/auth/verify", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ message, signature }) });
    if (!res.ok) throw new Error(((await res.json()) as { error?: string }).error ?? "Sign-in failed.");
    location.reload();
  }

  return (
    <>
      <ActionButton state={action.state} idle="Sign in with your wallet" busy="Check your wallet…" done="Signed in" error="Try again" onClick={() => void action.run(signIn)} />
      <p className="hint" data-kind="error" role="alert">
        {action.failed ? action.message : ""}
      </p>
    </>
  );
}
