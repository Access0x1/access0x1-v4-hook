"use client";

// THIS LOAD'S NETWORK, READ ONLY ONCE THE PAGE RUNS: the pages are built once, as the test network, and the same HTML serves every pick
// (extend/net.ts). React does not promise to fix an attribute (a link's href, a mark) that differs between that HTML and the browser's first
// draw, so the browser's first draw uses what the HTML used (null: nothing known yet) and draws again at once with the pick (React's
// useSyncExternalStore: the server snapshot while hydrating, then the client's). Every link drawn through useNetHref or NetA names a network:
// "test" until then, this load's pick after.

import { useSyncExternalStore, type AnchorHTMLAttributes } from "react";
import { NET } from "../deployment";
import { withNet, type NetKey } from "../net";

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
