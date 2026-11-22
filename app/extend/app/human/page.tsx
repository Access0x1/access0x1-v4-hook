import type { Metadata } from "next";
import { HumanPage } from "../../screens/human";

export const metadata: Metadata = { title: "Verified humans" };

export default function Page() {
  return <HumanPage />;
}
