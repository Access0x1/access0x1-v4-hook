import type { Metadata } from "next";
import { Canonical, pageMetadata } from "../../components/page-meta";
import { MoneyPage } from "../../screens/money";

export const metadata: Metadata = pageMetadata("money");

export default function Page() {
  return (
    <>
      <Canonical slug="money" />
      <MoneyPage />
    </>
  );
}
