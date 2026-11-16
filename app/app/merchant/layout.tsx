import type { ReactNode } from "react";
import { DashboardShell } from "../../components/kit/dashboard/shell";

// EVERY MERCHANT PAGE sits in the dashboard shell: the sidebar of sections down the left and the page to its right. It is a layout, so the
// sidebar stays put (and keeps its place) while the page beside it changes.
export default function MerchantLayout({ children }: { children: ReactNode }) {
  return <DashboardShell areaId="merchant">{children}</DashboardShell>;
}
