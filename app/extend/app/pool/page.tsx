import type { Metadata } from "next";
import { Canonical, pageMetadata } from "../../components/page-meta";
import { PoolPage } from "../../screens/pool";

export const metadata: Metadata = pageMetadata("pool");

export default function Page() {
  return (
    <>
      <Canonical slug="pool" />
      <PoolPage />
    </>
  );
}
