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

export const NAV = [
  { href: "/pool/", label: "Pool" },
  { href: "/money/", label: "Money" },
  { href: "/curators/", label: "Curators" },
  { href: "/sign/", label: "Sign" },
] as const;

