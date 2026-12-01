"use client";

// THE NETWORK SWITCH, in the top of every page that follows it: "Test coins" (Unichain Sepolia, the default) or "Real money" on Base,
// Unichain or Ethereum. Plain links: one click loads the same page on the other network, with the rest of its query and its #part (net.ts
// hrefFor). Which one is marked is decided only once the page runs in the browser (net-link.tsx useLoadNet): the HTML is built as the test
// network and serves every pick, so before that nothing is marked, never a wrong one. The wallet is asked to switch to (or add) that network
// when it connects (extend/wallet.ts connectTo, with deployment.ts NETWORK).

import { useSyncExternalStore } from "react";
import { MAIN_NETS, NET_LABEL, hrefFor, type NetKey } from "../net";
import { useLoadNet } from "./net-link";

type Loc = { pathname: string; search: string; hash?: string };

/** The switch as drawn for a pick (`net`, null before the page runs: nothing marked) and the page's address (`loc`, null while built). */
export function NetSwitchView({ net, loc }: { net: NetKey | null; loc: Loc | null }) {
  const link = (k: NetKey) => (
    <a href={loc ? hrefFor(k, loc) : `?net=${k}`} data-net={k} aria-current={k === net ? "true" : undefined} className={k === net ? "chip" : undefined}>
      {NET_LABEL[k]}
    </a>
  );
  return (
    <nav className="net-switch" aria-label="Network">
      {link("test")} <span className="muted">·</span> <span className="muted">Real money:</span>{" "}
      {MAIN_NETS.map((k, i) => (
        <span key={k}>
          {i > 0 && <span className="muted"> · </span>}
          {link(k)}
        </span>
      ))}
    </nav>
  );
}

const noChange = () => () => {};

export function NetSwitch() {
  const net = useLoadNet();
  const loc = useSyncExternalStore(noChange, () => window.location as Loc, () => null);
  return <NetSwitchView net={net} loc={loc} />;
}
