import type { Metadata } from "next";
import { PoolPage } from "../../pages/pool";

export const metadata: Metadata = { title: "Pool" };

export default function Page() {
  return <PoolPage />;
}
