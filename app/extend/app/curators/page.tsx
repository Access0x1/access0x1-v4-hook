import type { Metadata } from "next";
import { CuratorsPage } from "../../pages/curators";

export const metadata: Metadata = { title: "Curators" };

export default function Page() {
  return <CuratorsPage />;
}
