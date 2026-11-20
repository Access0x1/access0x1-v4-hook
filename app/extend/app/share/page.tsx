import type { Metadata } from "next";
import { SharePage } from "../../screens/share";

export const metadata: Metadata = { title: "Send Mandate" };

export default function Page() {
  return <SharePage />;
}
