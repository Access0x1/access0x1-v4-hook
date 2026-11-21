import type { Metadata } from "next";
import { MoneyPage } from "../../screens/money";

export const metadata: Metadata = { title: "Put money in" };

export default function Page() {
  return <MoneyPage />;
}
