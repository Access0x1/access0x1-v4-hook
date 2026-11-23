import type { Metadata } from "next";
import { Canonical, pageMetadata } from "../../components/page-meta";
import { ExitPage } from "../../screens/exit";

export const metadata: Metadata = pageMetadata("exit");

export default function Page() {
  return (
    <>
      <Canonical slug="exit" />
      <ExitPage />
    </>
  );
}
