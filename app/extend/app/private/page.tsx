import type { Metadata } from "next";
import { PrivatePage } from "../../screens/private";

export const metadata: Metadata = { title: "Pay privately" };

export default function Page() {
  return <PrivatePage />;
}
