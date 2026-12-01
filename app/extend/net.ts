// THE NETWORK SWITCH: which network the Mandate pages use. "test" (Unichain Sepolia, free test coins) is the default; "base", "unichain" and
// "ethereum" are the same hook with real money. The pick comes from the URL (?net=...) first, then what this TAB remembered, and any
// other value is "test". Every link the pages build names its network (withNet: ?net=test too, never a bare link), so a link opens on the
// network it was made for whatever the tab remembers; the menu, the step cards and the in-page links carry this load's pick from page to
// page. The tab's memory (sessionStorage, this tab's session only) is only the fallback for an address typed or kept without ?net=; a new
// visit with no ?net= and nothing remembered starts on test coins. Storage that throws or is empty changes nothing but the default.

export const NETS = ["test", "base", "unichain", "ethereum"] as const;
export type NetKey = (typeof NETS)[number];
export const MAIN_NETS = ["base", "unichain", "ethereum"] as const;
export type MainNetKey = (typeof MAIN_NETS)[number];

export const NET_LABEL: Record<NetKey, string> = { test: "Test coins", base: "Base", unichain: "Unichain", ethereum: "Ethereum" };
const STORE = "mandate.net";

const known = (v: string | null | undefined): NetKey | null => (v && (NETS as readonly string[]).includes(v) ? (v as NetKey) : null);

/** The pick from a URL query string and a remembered value: the URL wins when it names a network; an unknown value in the URL is "test". */
export function pickNet(search: string | null | undefined, stored: string | null | undefined): NetKey {
  const q = new URLSearchParams(search ?? "").get("net");
  if (q !== null) return known(q.toLowerCase()) ?? "test";
  return known(stored) ?? "test";
}

function storedNet(): string | null {
  try {
    return window.sessionStorage.getItem(STORE);
  } catch {
    return null;
  }
}

/** The network of this page load. While the pages are built (no window) it is always "test". */
export function currentNet(): NetKey {
  if (typeof window === "undefined") return "test";
  const net = pickNet(window.location.search, storedNet());
  try {
    window.sessionStorage.setItem(STORE, net);
  } catch {
    // Remembering is a convenience: the URL still says which network this load uses.
  }
  return net;
}

/** A link that names a network: ?net= written for every pick, "test" too (a link made for the test network must never open on the real
 *  money a tab remembers), replacing any net already in it; the rest of the query is kept as written and the #part whole. It is split at the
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
