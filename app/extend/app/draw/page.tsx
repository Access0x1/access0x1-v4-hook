import type { Metadata } from "next";
import { Canonical, pageMetadata } from "../../components/page-meta";
import { DrawPage } from "../../screens/draw";

export const metadata: Metadata = pageMetadata("draw");

export default function Page() {
  return (
    <>
      <Canonical slug="draw" />
      <DrawPage />
    </>
  );
}
