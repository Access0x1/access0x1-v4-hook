import type { Metadata } from "next";
import { CuratorsScreen } from "@/components/screens/CuratorsScreen";

export const metadata: Metadata = { title: "Curators" };

export default function Page() {
  return <CuratorsScreen />;
}
