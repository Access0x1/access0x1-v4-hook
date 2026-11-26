import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { Canonical, pageMetadata } from "../../components/page-meta";
import { privateOpen } from "../../components/site";
import { mandate } from "../../deployment";
import { PrivatePage } from "../../screens/private";

export const metadata: Metadata = pageMetadata("private");

// THIS FILE IS A PAGE ONLY WHILE THE RECORD NAMES A privateSwap (twenty-second review): its name ends in "open.tsx", which next.config.ts lists
// among the page extensions only then, so without one `next build extend` builds no /private/ at all (notFound() alone still wrote
// out/private/index.html, a page served 200; extend/export-check.mjs checks the real export). notFound() stays as a second fence. With a
// privateSwap, the page as before; the desk check says open.
export default function Page() {
  if (!privateOpen(mandate)) notFound();
  return (
    <>
      <Canonical slug="private" />
      <PrivatePage />
    </>
  );
}
