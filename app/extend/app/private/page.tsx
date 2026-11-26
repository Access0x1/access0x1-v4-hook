import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { Canonical, pageMetadata } from "../../components/page-meta";
import { privateOpen } from "../../components/site";
import { mandate } from "../../deployment";
import { PrivatePage } from "../../screens/private";

export const metadata: Metadata = pageMetadata("private");

// No privateSwap in the record: no page (the static export writes the 404 here). With one, the page as before; the desk check says open.
export default function Page() {
  if (!privateOpen(mandate)) notFound();
  return (
    <>
      <Canonical slug="private" />
      <PrivatePage />
    </>
  );
}
