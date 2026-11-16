import type { Metadata } from "next";
import { ExitPage } from "../../pages/exit";

export const metadata: Metadata = { title: "Withdraw my money" };

export default function Page() {
  return <ExitPage />;
}
