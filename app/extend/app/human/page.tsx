import type { Metadata } from "next";
import { Canonical, pageMetadata } from "../../components/page-meta";
import { HumanPage } from "../../screens/human";

export const metadata: Metadata = pageMetadata("human");

export default function Page() {
  return (
    <>
      <Canonical slug="human" />
      <HumanPage />
    </>
  );
}
