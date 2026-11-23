import type { Metadata } from "next";
import { Canonical, pageMetadata } from "../../components/page-meta";
import { SharePage } from "../../screens/share";

export const metadata: Metadata = pageMetadata("share");

export default function Page() {
  return (
    <>
      <Canonical slug="share" />
      <SharePage />
    </>
  );
}
