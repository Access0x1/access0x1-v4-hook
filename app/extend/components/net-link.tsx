"use client";

// THIS LOAD'S NETWORK, READ ONLY ONCE THE PAGE RUNS: the pages are built once, as the test network, and the same HTML serves every pick
// (extend/net.ts). React does not promise to fix an attribute (a link's href, a mark) that differs between that HTML and the browser's first
// draw, so the browser's first draw uses what the HTML used (null: nothing known yet) and draws again at once with the pick (React's
// useSyncExternalStore: the server snapshot while hydrating, then the client's). Every link drawn through useNetHref or NetA names a network:
// "test" until then, this load's pick after.

import { useEffect, useSyncExternalStore, type AnchorHTMLAttributes, type ReactNode } from "react";
import { NET } from "../deployment";
import { NET_MAIN_ID, NET_WAIT_ATTR, withNet, type NetKey } from "../net";

const noChange = () => () => {};

/** This load's network once the page runs in the browser; null while the pages are built and while the page hydrates. */
export function useLoadNet(): NetKey | null {
  return useSyncExternalStore(noChange, () => NET, () => null);
}

/** A link of these pages that names its network: "test" before the page runs (the safe side), this load's pick after. */
export function useNetHref(href: string): string {
  return withNet(href, useLoadNet() ?? "test");
}

/** An <a> to one of these pages, through useNetHref. */
export function NetA({ href, ...rest }: AnchorHTMLAttributes<HTMLAnchorElement> & { href: string }) {
  return <a href={useNetHref(href)} {...rest} />;
}

/** <main> OF EVERY PAGE (2026-12-01). The HTML's <main> holds the page as built, which is the test network. On an address naming a main
 *  network the browser's first draw would hold that network's page instead, and React reports the difference as an error (418) before it
 *  draws again. So on such a load the script after </main> (net.ts NET_MAIN_SCRIPT) has already taken the built page out, and this first
 *  draw leaves <main> empty too: the document and the draw agree. The draw after it, once this load's network is known, puts the page in.
 *  A test load, and the build itself, draw the page at once. */
export function NetMain({ children }: { children: ReactNode }) {
  const net = useLoadNet();
  // NET is this load's pick from the moment the page's script runs; `net` is null only while the pages are built and while a page hydrates
  const builtPageTakenOut = net === null && NET !== "test";
  return (
    <main id={NET_MAIN_ID} tabIndex={-1}>
      {builtPageTakenOut ? null : children}
    </main>
  );
}

/** THE END OF THE WAIT (second review of the switch): on a load whose address names a main network, the head script (net.ts
 *  NET_WAIT_SCRIPT) hid the page, built as the test network, before it was shown. Once the page has drawn with this load's network and
 *  that draw is on the screen (an effect runs only after its draw is committed), the page is shown. On a test load nothing was hidden. */
export function NetReady() {
  const net = useLoadNet();
  useEffect(() => {
    if (net !== null) document.documentElement.removeAttribute(NET_WAIT_ATTR);
  }, [net]);
  return null;
}
