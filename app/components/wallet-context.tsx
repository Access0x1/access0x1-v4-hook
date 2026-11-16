"use client";

// ONE WALLET FOR THE WHOLE APP. The person connects once, in the header (Jakob: that is where every site keeps it), and every page
// uses the same connection; no page asks again (Hick: one less choice per page). The connection is the account and the provider the
// wallet gave. A person who connected this site before sees it connected at once, with no popup: eth_accounts answers only what the
// wallet already allows (Found in Chrome with MetaMask: after approving, a reload still said "Connect wallet"). Pressing Disconnect
// keeps the page out for this tab. The only thing kept is that one flag, in this tab's own session storage; the wallet itself still
// decides what may be sent (lib/kit/wallet.ts), and the network is checked again at the moment of sending.

import { createContext, useCallback, useContext, useEffect, useMemo, useState, type ReactNode } from "react";
import { getAddress, type Address } from "viem";
import { record } from "../lib/chain";
import { chainOf, connect, ensureChain, injected, restoreAccount, type Eip1193 } from "../lib/kit/wallet";

export type Wallet = {
  account: Address | null;
  /** The network the wallet is on now (null until known, or when not connected). */
  chainId: number | null;
  /** Connected, but not on the recorded network: the header says so and offers the switch. */
  wrongNetwork: boolean;
  /** Asks the wallet for an account and puts it on the recorded network. */
  connect(): Promise<Address>;
  /** Asks the wallet to move to the recorded network, and checks that it did. */
  switchNetwork(): Promise<void>;
  /** Forgets the account in this page (for this tab). The wallet keeps its own permission; this only stops the page using it. */
  disconnect(): void;
  /** The wallet's provider, or an error that says there is none. */
  provider(): Eip1193;
};

type Events = { on?: (event: string, listener: (value: unknown) => void) => void; removeListener?: (event: string, listener: (value: unknown) => void) => void };

const Context = createContext<Wallet | null>(null);

const DISCONNECTED = "kit-disconnected";
const stayedOut = (): boolean => {
  try {
    return window.sessionStorage.getItem(DISCONNECTED) === "1";
  } catch {
    return false;
  }
};
const keepOut = (on: boolean) => {
  try {
    if (on) window.sessionStorage.setItem(DISCONNECTED, "1");
    else window.sessionStorage.removeItem(DISCONNECTED);
  } catch {
    // A private window: the page works the same, it only forgets sooner.
  }
};

export function WalletProvider({ children }: { children: ReactNode }) {
  const [account, setAccount] = useState<Address | null>(null);
  const [chainId, setChainId] = useState<number | null>(null);

  const provider = useCallback((): Eip1193 => {
    const found = injected();
    if (!found) throw new Error("No wallet in this browser. Add one (MetaMask, Coinbase Wallet, Rabby) and try again.");
    return found;
  }, []);

  const connectWallet = useCallback(async () => {
    const connected = await connect(provider(), record);
    keepOut(false);
    setChainId(record.chainId);
    setAccount(connected);
    return connected;
  }, [provider]);

  const switchNetwork = useCallback(async () => {
    await ensureChain(provider(), record);
    setChainId(record.chainId);
  }, [provider]);

  const disconnect = useCallback(() => {
    keepOut(true);
    setAccount(null);
  }, []);

  // A returning visitor: connected at once if the wallet already allows this site, unless they pressed Disconnect in this tab.
  useEffect(() => {
    const found = injected();
    if (!found || stayedOut()) return;
    let current = true;
    void restoreAccount(found).then((restored) => {
      if (current && restored) setAccount((now) => now ?? restored);
    });
    return () => {
      current = false;
    };
  }, []);

  // While connected the page follows the wallet: another account or another network shows at once, so it never says one thing and sends another.
  const connected = account !== null;
  useEffect(() => {
    if (!connected) return;
    const found = injected() as (Eip1193 & Events) | undefined;
    if (!found) return;
    let current = true;
    chainOf(found).then(
      (id) => {
        if (current) setChainId(id);
      },
      () => {
        if (current) setChainId(null);
      },
    );
    const onAccounts = (value: unknown) => {
      const first = Array.isArray(value) ? (value[0] as string | undefined) : undefined;
      setAccount(first ? getAddress(first) : null);
    };
    const onChain = (value: unknown) => setChainId(typeof value === "string" ? Number(value) : null);
    found.on?.("accountsChanged", onAccounts);
    found.on?.("chainChanged", onChain);
    return () => {
      current = false;
      found.removeListener?.("accountsChanged", onAccounts);
      found.removeListener?.("chainChanged", onChain);
    };
  }, [connected]);

  const value = useMemo<Wallet>(
    () => ({
      account,
      chainId: account ? chainId : null,
      wrongNetwork: account !== null && chainId !== null && chainId !== record.chainId,
      connect: connectWallet,
      switchNetwork,
      disconnect,
      provider,
    }),
    [account, chainId, connectWallet, switchNetwork, disconnect, provider],
  );
  return <Context.Provider value={value}>{children}</Context.Provider>;
}

export function useWallet(): Wallet {
  const wallet = useContext(Context);
  if (!wallet) throw new Error("useWallet needs a <WalletProvider> around it (app/layout.tsx has one).");
  return wallet;
}
