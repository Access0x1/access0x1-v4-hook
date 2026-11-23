import type { Metadata } from "next";
import { Canonical, pageMetadata } from "../../components/page-meta";
import { PrivatePage } from "../../screens/private";

export const metadata: Metadata = pageMetadata("private");

export default function Page() {
  return (
    <>
      <Canonical slug="private" />
      <PrivatePage />
    </>
  );
}
