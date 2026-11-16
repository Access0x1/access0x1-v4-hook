import { PageHead } from "../../../../components/kit/page-head";
import { Icon } from "../../../../components/icons";
import { ensReader } from "../../../../lib/ens";
import { graphMeta, type GraphFetch } from "../../../../lib/graph";
import { readUniswap, readVenuesCheck } from "../../../../lib/market-data";
import { readPrices } from "../../../../lib/sales-data";
import { GROUPS, STATE_WORDS, inGroup, services, tally, type EnsCheck, type GraphCheck, type ServiceState } from "../../../../lib/services";

export const metadata = { title: "Services" };
export const dynamic = "force-dynamic";

const CHIP: Record<ServiceState, "ok" | "unknown" | "neutral" | "muted"> = { live: "ok", late: "unknown", ready: "neutral", app: "muted" };
const MARK: Record<ServiceState, "check" | "alert" | "plug" | "code"> = { live: "check", late: "alert", ready: "plug", app: "code" };

// SERVICES: everything this dashboard connects to, and the truth about each (lib/services.ts). A service says Live only when something was read from it a
// moment ago, Late when what it answered is late, unreadable or not to be trusted, Ready when it is built and waiting for its address or key, and In your app when it
// is not in this kit by design, with what it would need written beside it. The checks run when the page is made (Uniswap's are kept for 30 seconds), so the states are as of now.
export default async function Services() {
  const graphUrl = process.env.KIT_GRAPH_URL;
  const ensRpc = process.env.KIT_ENS_RPC;
  const [prices, graph, ens, uniswap, venues] = await Promise.all([
    readPrices(),
    graphUrl ? graphMeta(fetch as unknown as GraphFetch, graphUrl).then((m): GraphCheck => (m.ok ? { configured: true, ok: true, block: m.block, errors: m.errors } : { configured: true, ok: false, reason: m.reason })) : Promise.resolve<GraphCheck>({ configured: false }),
    ensRpc ? ensReader(ensRpc).then((s): EnsCheck => (s.ok ? { configured: true, ok: true, chainId: s.chainId } : { configured: true, ok: false, reason: s.reason })) : Promise.resolve<EnsCheck>({ configured: false }),
    readUniswap(),
    readVenuesCheck(),
  ]);
  const list = services({ prices, graph, ens, uniswap, venues });
  return (
    <>
      <PageHead title="Services" lead={`What this dashboard connects to, and what is true of each right now: ${tally(list)}.`} />
      <p className="muted">
        A name on this page is a claim, so each service says one of four things: live, late, ready or in your app. A service that needs someone else&apos;s code, servers or key is
        not made to look connected, and none is called planned: a thing nobody has promised is not planned.
      </p>
      {GROUPS.map((group) => {
        const rows = inGroup(list, group);
        if (rows.length === 0) return null;
        return (
          <section key={group} aria-labelledby={`group-${group}`}>
            <h2 id={`group-${group}`}>{group}</h2>
            <ul className="services">
              {rows.map((service) => (
                <li key={service.id} className="panel service" data-state={service.state}>
                  <header>
                    <strong>{service.name}</strong>
                    <span className="chip" data-state={CHIP[service.state]} title={STATE_WORDS[service.state].about}>
                      <Icon name={MARK[service.state]} size={14} />
                      {STATE_WORDS[service.state].label}
                    </span>
                  </header>
                  <p>{service.does}</p>
                  <p className="muted">{service.how}</p>
                  {service.detail && <p className="hint">{service.detail}</p>}
                  {service.lines && service.lines.length > 0 && (
                    <ul className="service-lines">
                      {service.lines.map((line) => (
                        <li key={line}>{line}</li>
                      ))}
                    </ul>
                  )}
                  {service.needs && (
                    <p className="hint" data-kind="warn">
                      Needs: {service.needs}
                    </p>
                  )}
                  {service.see && (
                    <p>
                      <a className="btn ghost" href={service.see.href}>
                        {service.see.label}
                      </a>
                    </p>
                  )}
                </li>
              ))}
            </ul>
          </section>
        );
      })}
    </>
  );
}
