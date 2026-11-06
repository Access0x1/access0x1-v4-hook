import type { Metadata } from "next";
import { MoneyScreen } from "@/components/screens/MoneyScreen";

export const metadata: Metadata = { title: "Deposit and withdraw" };

export default function Page() {
  return <MoneyScreen />;
}
