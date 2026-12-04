// THE NETWORK SWITCH: which network the Mandate pages use. "test" (Unichain Sepolia, free test coins) is the default; "base", "unichain" and
// "ethereum" are the same hook with real money. THE ADDRESS IS THE ONLY SOURCE (second review of the switch, 2026-12-01): ?net= names the
// network, and an address with no ?net= (a typed one, a canonical, an old printed card) is the test network for every page that follows
// the switch; nothing is remembered between loads, so no link opens such a page on a network it did not name. Any other value of net= is "test" too. Every link the pages build names
// its network (withNet: ?net=test too, never a bare link), so the menu, the step cards and the in-page links carry this load's pick.
// WHAT THE SWITCH DOES NOT COVER (fix round, 2026-12-01): the daily draw (Ethereum), Borrow against a stock and Join with a Stock Token
// (Robinhood Chain) run on their own network with real money whatever ?net= says, an address with no ?net= among them; each says so in its
// first screen and the menu marks it (components/site.ts ownMoneyWords). The lend page runs on its test networks whatever ?net= says.

export const NETS = ["test", "ethereum", "unichain", "base", "ink"] as const;
export type NetKey = (typeof NETS)[number];
export const MAIN_NETS = ["ethereum", "unichain", "base", "ink"] as const;
export type MainNetKey = (typeof MAIN_NETS)[number];

export const NET_LABEL: Record<NetKey, string> = { test: "Test coins", base: "Base", unichain: "Unichain", ethereum: "Ethereum", ink: "Ink" };

const known = (v: string | null | undefined): NetKey | null => (v && (NETS as readonly string[]).includes(v) ? (v as NetKey) : null);

/** The pick from a URL query string: the network its first net= names (any case), else "test" (no net=, an empty one, an unknown one). */
export function pickNet(search: string | null | undefined): NetKey {
  const q = new URLSearchParams(search ?? "").get("net");
  return q === null ? "test" : (known(q.toLowerCase()) ?? "test");
}

/** The network of this page load, from its address alone. While the pages are built (no window) it is always "test". */
export function currentNet(): NetKey {
  if (typeof window === "undefined") return "test";
  return pickNet(window.location.search);
}

/** BEFORE THE PAGE'S SCRIPT HAS RUN (second review of the switch): whether this address names a main network, so the HTML (built once, as
 *  the test network) must show nothing yet. The head script runs exactly this function's text (NET_WAIT_SCRIPT), so it is written to
 *  stand alone: no name from outside it but the browser's own URLSearchParams, no syntax a build would rewrite with a helper. It agrees
 *  with pickNet: true exactly when pickNet would not say "test" (extend/tests/net-switch.test.ts holds the two together). */
export function netWaits(search: string): boolean {
  var q = new URLSearchParams(search || "").get("net");
  var k = q === null ? "" : q.toLowerCase();
  return k === "base" || k === "unichain" || k === "ethereum" || k === "ink";
}

/** The attribute the head script sets on <html> while a main network's page has not drawn yet; extend/look.css hides the page under it,
 *  and net-link.tsx NetReady takes it away once the page has drawn with this load's network. */
export const NET_WAIT_ATTR = "data-net-wait";
/** The one line shown when a main network's page has waited 6 s to draw (app/layout.tsx, extend/look.css .net-wait-note): plain words,
 *  nothing to press. */
export const NET_WAIT_WORDS = "Loading this network is taking long. Reload the page.";
/** The inline script in the document's head (app/layout.tsx; the content policy allows inline scripts, components/site.ts). */
export const NET_WAIT_SCRIPT = `if((${netWaits.toString()})(location.search))document.documentElement.setAttribute("${NET_WAIT_ATTR}","")`;

/** AFTER </main>, BEFORE THE PAGE'S OWN SCRIPT RUNS (2026-12-01; found by the live pages check on Base, where six pages reported React's
 *  hydration error 418 on an address naming a main network: the HTML's <main> holds the page as built, the test network, and the
 *  browser's first draw held this load's network, so the two differed and React threw the built page away with an error). While the head
 *  script's wait is set, this script takes the built page out of <main>; the browser's first draw then leaves <main> empty as well
 *  (components/net-link.tsx NetMain), so the two agree, and the draw after it puts this load's page in. A test load is left as it is.
 *  It names nothing from outside it but the document. */
export const NET_MAIN_ID = "main";
export const NET_MAIN_SCRIPT = `if(document.documentElement.hasAttribute("${NET_WAIT_ATTR}")){var m=document.getElementById("${NET_MAIN_ID}");if(m)m.textContent=""}`;

/** A link that names a network: ?net= written for every pick, "test" too (a link names its network, never leaves it to anything else),
 *  replacing any net already in it; the rest of the query is kept as written and the #part whole. It is split at the
 *  FIRST "#" and the FIRST "?", so a second "#" or "?" stays in its part. A link that is only a #part stays on this page, as it is. */
export function withNet(link: string, net: NetKey): string {
  if (link.startsWith("#")) return link;
  const h = link.indexOf("#");
  const path = h < 0 ? link : link.slice(0, h);
  const hash = h < 0 ? "" : link.slice(h);
  const q = path.indexOf("?");
  const base = q < 0 ? path : path.slice(0, q);
  const kept = (q < 0 ? "" : path.slice(q + 1)).split("&").filter((p) => p !== "" && p.split("=")[0] !== "net");
  return `${base}?${[...kept, `net=${net}`].join("&")}${hash}`;
}

/** The address of this page on another network: the same path, ?net= set, the rest of the query and the #part kept. */
export function hrefFor(net: NetKey, loc: { pathname: string; search: string; hash?: string }): string {
  return withNet(`${loc.pathname}${loc.search}${loc.hash ?? ""}`, net);
}

/** REAL MONEY IS THE DEFAULT (owner, 2026-12-02): an address with no ?net= is sent to the same page on Ethereum before it
 *  draws; pickNet is unchanged, so test coins are reached by ?net=test (the menu's "Test coins"), and every link still names its network.
 *  On a test load, and on the lend page (test networks whatever ?net= says), <html> gets data-net-test: look.css shows the shimmering
 *  "Test network" badge. */
export const DEFAULT_NET: MainNetKey = "ethereum";
export const NET_DEFAULT_SCRIPT = `(function(){var q=new URLSearchParams(location.search),n=q.get("net"),h=document.documentElement;if(n===null){q.set("net","${DEFAULT_NET}");h.setAttribute("${NET_WAIT_ATTR}","");location.replace(location.pathname+"?"+q+location.hash);return}if(["${MAIN_NETS.join('","')}"].indexOf(n.toLowerCase())<0||/\\/lend\\/?$/.test(location.pathname))h.setAttribute("data-net-test","")})()`;
