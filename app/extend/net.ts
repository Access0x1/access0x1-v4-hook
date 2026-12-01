// THE NETWORK SWITCH: which network the Mandate pages use. "test" (Unichain Sepolia, free test coins) is the default; "base", "unichain" and
// "ethereum" are the same hook with real money. The pick comes from the URL (?net=...) first, then what this browser remembered, and any
// other value is "test". Remembering is a convenience only: storage that throws or is empty changes nothing but the default.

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
    return window.localStorage.getItem(STORE);
  } catch {
    return null;
  }
}

/** The network of this page load. While the pages are built (no window) it is always "test". */
export function currentNet(): NetKey {
  if (typeof window === "undefined") return "test";
  const net = pickNet(window.location.search, storedNet());
  try {
    window.localStorage.setItem(STORE, net);
  } catch {
    // Remembering is a convenience: the URL still says which network this load uses.
  }
  return net;
}

/** The address of this page on another network: the same path, ?net= set, the rest of the query kept. */
export function hrefFor(net: NetKey, loc: { pathname: string; search: string; hash?: string }): string {
  const q = new URLSearchParams(loc.search);
  q.set("net", net);
  return `${loc.pathname}?${q.toString()}${loc.hash ?? ""}`;
}
