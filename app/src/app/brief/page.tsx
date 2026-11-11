import type { Metadata } from "next";
import { BriefScreen } from "@/components/screens/BriefScreen";

export const metadata: Metadata = { title: "The brief" };

export default function Page() {
  return <BriefScreen />;
}
