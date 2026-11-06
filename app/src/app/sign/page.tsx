import type { Metadata } from "next";
import { SignScreen } from "@/components/screens/SignScreen";

export const metadata: Metadata = { title: "Sign a range" };

export default function Page() {
  return <SignScreen />;
}
