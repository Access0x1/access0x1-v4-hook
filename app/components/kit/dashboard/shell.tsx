// THE SHELL OF THE DASHBOARD: the sidebar down the left and the page to its right. It is the frame of every Merchant page (app/merchant/layout.tsx),
// so the sidebar does not reload between pages and the page you are on is the only thing that changes. The page itself brings its own head
// (components/kit/page-head.tsx) and, where it has one, its side panels (components/kit/side-panel.tsx).

import type { ReactNode } from "react";
import { AREAS } from "../../../lib/areas";
import { Sidebar } from "./sidebar";

export function DashboardShell({ areaId, children }: { areaId: "merchant"; children: ReactNode }) {
  const area = AREAS.find((a) => a.id === areaId);
  if (!area) throw new Error(`no area named ${areaId}`);
  return (
    <div className="dash">
      <Sidebar area={area} />
      <div className="dash-main">{children}</div>
    </div>
  );
}
