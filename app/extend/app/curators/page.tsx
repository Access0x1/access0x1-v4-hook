import type { Metadata } from "next";
import { CuratorsPage } from "../../screens/curators";

export const metadata: Metadata = { title: "Curators" };

export default function Page() {
  return <CuratorsPage />;
}
