import type { Metadata } from "next";
import { Canonical, pageMetadata } from "../../components/page-meta";
import { SignPage } from "../../screens/sign";

export const metadata: Metadata = pageMetadata("sign");

export default function Page() {
  return (
    <>
      <Canonical slug="sign" />
      <SignPage />
    </>
  );
}
