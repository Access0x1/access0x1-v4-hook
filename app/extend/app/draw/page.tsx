import type { Metadata } from "next";
import { DrawPage } from "../../screens/draw";

export const metadata: Metadata = { title: "Daily draw" };

export default function Page() {
  return <DrawPage />;
}
