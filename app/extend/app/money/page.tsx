import type { Metadata } from "next";
import { MoneyPage } from "../../screens/money";

export const metadata: Metadata = { title: "Money" };

export default function Page() {
  return <MoneyPage />;
}
