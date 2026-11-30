import type { Metadata } from "next";
import { Canonical, pageMetadata } from "../../components/page-meta";
import { LendPage } from "../../screens/lend";

export const metadata: Metadata = pageMetadata("lend");

export default function Page() {
  return (
    <>
      <Canonical slug="lend" />
      <LendPage />
    </>
  );
}
