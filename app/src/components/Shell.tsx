"use client";

import Link from "next/link";
import { usePathname } from "next/navigation";
import { createContext, useCallback, useContext, useEffect, useState, type ReactNode } from "react";
import type { Address } from "viem";
import { connectWallet, injected, readKitFacts, shortError, type KitFacts } from "@/lib/chain";
import { blockNo, short } from "@/lib/format";
import { addressUrl, blockUrl, kit } from "@/lib/kit";
import { ReadsBadge } from "@/components/ReadsBadge";

type Ctx = {
  account: Address | null;
  connect: () => Promise<void>;
  connectError: string | null;
  facts: KitFacts | null;
  factsError: string | null;
  refresh: () => void;
};

const ShellContext = createContext<Ctx | null>(null);

export function useShell(): Ctx {
  const c = useContext(ShellContext);
  if (!c) throw new Error("useShell outside <Shell>");
  return c;
}

const links = [
  { href: "/", label: "Pool" },
  { href: "/curators", label: "Curators" },
  { href: "/earnings", label: "Earnings" },
  { href: "/money", label: "Deposit" },
  { href: "/sign", label: "Sign a range" },
  { href: "/brief", label: "The brief" },
] as const;

export function Shell({ children }: { children: ReactNode }) {
  const path = usePathname();
  const [account, setAccount] = useState<Address | null>(null);
  const [connectError, setConnectError] = useState<string | null>(null);
  const [facts, setFacts] = useState<KitFacts | null>(null);
  const [factsError, setFactsError] = useState<string | null>(null);
  const [tick, setTick] = useState(0);

  const refresh = useCallback(() => setTick((t) => t + 1), []);

  useEffect(() => {
    let live = true;
    readKitFacts()
      .then((f) => {
        if (!live) return;
        setFacts(f);
        setFactsError(null);
      })
      .catch((e) => live && setFactsError(shortError(e)));
    return () => {
      live = false;
    };
  }, [tick]);

  // A wallet that already shared an account with this page is shown without a new prompt.
  useEffect(() => {
    const p = injected();
    if (!p) return;
    p.request({ method: "eth_accounts" })
      .then((a) => {
        const list = a as Address[];
        if (list[0]) setAccount(list[0]);
      })
      .catch(() => {});
    const onChange = (a: unknown) => setAccount(((a as Address[])[0] ?? null) as Address | null);
    p.on?.("accountsChanged", onChange as never);
    return () => p.removeListener?.("accountsChanged", onChange as never);
  }, []);

  const connect = useCallback(async () => {
    setConnectError(null);
    try {
      setAccount(await connectWallet());
    } catch (e) {
      setConnectError(shortError(e));
    }
  }, []);

  return (
    <ShellContext.Provider value={{ account, connect, connectError, facts, factsError, refresh }}>
      <header className="top">
        <div className="wrap top-row">
          <div>
            <Link href="/" className="name">
              Access0x1 Curated Pools
            </Link>
            <div className="chainline">
              Unichain Sepolia (testnet, chain 1301),{" "}
              {facts ? (
                <>
                  read at block <a href={blockUrl(facts.block)}>{blockNo(facts.block)}</a>
                </>
              ) : factsError ? (
                <span className="bad">the network did not answer: {factsError}</span>
              ) : (
                "reading the chain"
              )}
            </div>
          </div>
          <div className="row" style={{ margin: 0 }}>
            {account ? (
              <span className="small">
                Wallet <a href={addressUrl(account)}>{short(account)}</a>
              </span>
            ) : (
              <button type="button" className="btn quiet" onClick={connect}>
                Connect browser wallet
              </button>
            )}
            <button type="button" className="btn quiet" onClick={refresh}>
              Read the chain again
            </button>
          </div>
        </div>
        <div className="wrap">
          <ReadsBadge />
        </div>
        {connectError ? (
          <p className="wrap bad" role="alert">
            {connectError}
          </p>
        ) : null}
        <nav className="wrap nav" aria-label="Screens">
          {links.map((l) => (
            <Link key={l.href} href={l.href} aria-current={path === l.href ? "page" : undefined}>
              {l.label}
            </Link>
          ))}
          <Link href="/money#withdraw" className="exit-link" aria-current={undefined}>
            Withdraw my money
          </Link>
        </nav>
      </header>
      <main id="main" className="wrap">
        {children}
      </main>
      <footer className="wrap foot">
        <p>
          Testnet only: these tokens have no value. Every number on these screens is read from the chain with the block it
          was read at. The price is Chainlink&apos;s alone, through the price source at{" "}
          <a className="addr" href={addressUrl(kit.price)}>
            {kit.price}
          </a>
          ; the pool&apos;s own price never values, centres or charges anything. Nothing in the kit is upgradeable.
        </p>
        <p>
          Hook <a className="addr" href={addressUrl(kit.hook)}>{kit.hook}</a>, lens{" "}
          <a className="addr" href={addressUrl(kit.lens)}>{kit.lens}</a>.
        </p>
      </footer>
    </ShellContext.Provider>
  );
}
