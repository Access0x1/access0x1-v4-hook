import type { Metadata } from "next";
import { MoneyPage } from "../../pages/money";

export const metadata: Metadata = { title: "Money" };

export default function Page() {
  return <MoneyPage />;
}
