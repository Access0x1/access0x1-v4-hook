import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { Canonical, pageMetadata } from "../../components/page-meta";
import { privateNets } from "../../components/site";
import { PrivatePage } from "../../screens/private";

export const metadata: Metadata = pageMetadata("private");

// THIS FILE IS A PAGE ONLY WHILE A RECORD NAMES A privateSwap (twenty-second review; since the switch, 2026-12-01, any network's record the
// switch offers: the test record or main-networks.json): its name ends in "open.tsx", which next.config.ts lists among the page extensions
// only then, so without one `next build extend` builds no /private/ at all (notFound() alone still wrote out/private/index.html, a page
// served 200; extend/export-check.mjs checks the real export). notFound() stays as a second fence, on the same rule. A load on a network
// whose record names none says where Pay privately runs (screens/private.tsx).
export default function Page() {
  if (privateNets().length === 0) notFound();
  return (
    <>
      <Canonical slug="private" />
      <PrivatePage />
    </>
  );
}
