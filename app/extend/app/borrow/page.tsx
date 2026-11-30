import type { Metadata } from "next";
import { Canonical, pageMetadata } from "../../components/page-meta";
import { BorrowPage } from "../../screens/borrow";

export const metadata: Metadata = pageMetadata("borrow");

export default function Page() {
  return (
    <>
      <Canonical slug="borrow" />
      <BorrowPage />
    </>
  );
}
