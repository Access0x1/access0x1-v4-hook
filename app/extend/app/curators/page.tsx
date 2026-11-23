import type { Metadata } from "next";
import { Canonical, pageMetadata } from "../../components/page-meta";
import { CuratorsPage } from "../../screens/curators";

export const metadata: Metadata = pageMetadata("curators");

export default function Page() {
  return (
    <>
      <Canonical slug="curators" />
      <CuratorsPage />
    </>
  );
}
