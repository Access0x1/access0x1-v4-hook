// THE NETWORK SWITCH, in the top of every page: "Test coins" (Unichain Sepolia, the default) or "Real money" on Base, Unichain or Ethereum.
// Plain links (?net=...), no hooks: one click loads the same page on the other network, which extend/net.ts remembers for the next page.
// The wallet is asked to switch to (or add) that network when it connects (extend/wallet.ts connectTo, with deployment.ts NETWORK).

import { MAIN_NETS, NET_LABEL, type NetKey } from "../net";
import { NET } from "../deployment";

export function NetSwitch({ net = NET }: { net?: NetKey }) {
  const link = (k: NetKey) => (
    <a href={`?net=${k}`} data-net={k} aria-current={k === net ? "true" : undefined} className={k === net ? "chip" : undefined}>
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
