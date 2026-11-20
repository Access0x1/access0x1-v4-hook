// The content policy and the page list of our static pages (app/layout.tsx uses both; a layout file may only export what Next.js allows).

import { unichainSepolia } from "viem/chains";

// A static host cannot send headers, so the content policy is a meta tag. The page may talk to itself and to the network's RPC (and to a local
// fork when MANDATE_RPC_URL names one), nothing else. Inline script is allowed because a static Next.js export inlines its own boot data.
const origin = (url: string): string | null => {
  try {
    return new URL(url).origin;
  } catch {
    return null;
  }
};
const rpcOrigins = [origin(unichainSepolia.rpcUrls.default.http[0]), origin(process.env.MANDATE_RPC_URL ?? "")].filter((o): o is string => o !== null);
export const CONTENT_POLICY = [
  "default-src 'self'",
  "script-src 'self' 'unsafe-inline'",
  "style-src 'self' 'unsafe-inline'",
  "img-src 'self' data:",
  "font-src 'self'",
  `connect-src 'self' ${rpcOrigins.join(" ")}`,
  "base-uri 'none'",
  "form-action 'none'",
].join("; ");

/** The folder these pages are served from on another site ("" at the root, "/hook" on access0x1.com): read at build time (next.config.ts BASE_PATH). */
export const BASE = process.env.BASE_PATH ?? "";
/** A path of these pages, with the folder in front of it. */
export const at = (path: string): string => `${BASE}${path}`;
/** Where a shared link points: the live copy (next.config.ts PUBLIC_URL), so a link shared from a saved copy still reaches the real site. */
export const PUBLIC_URL = process.env.PUBLIC_URL ?? "https://access0x1.com/hook/";

export const NAV = [
  { href: at("/pool/"), label: "The pool" },
  { href: at("/money/"), label: "Put money in" },
  { href: at("/curators/"), label: "Curators" },
  { href: at("/sign/"), label: "Curator tools" },
] as const;

