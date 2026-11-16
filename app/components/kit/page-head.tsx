// THE HEAD OF A DASHBOARD PAGE: the one h1, a sentence about the page, and, to the right, the few things a person does here (at most one primary). Under them, where the page
// is one of a hub's, the hub's tabs (components/kit/hub-tabs.tsx). The words under the title say what the page is for in the person's terms, not the program's.
// It has no hooks of its own, so it renders on the server; the tabs are the one client part inside it.

import type { ReactNode } from "react";
import { HubTabs } from "./hub-tabs";

export function PageHead({ title, lead, actions }: { title: string; lead: ReactNode; actions?: ReactNode }) {
  return (
    <header className="page-head">
      <div>
        <h1>{title}</h1>
        <p className="lead">{lead}</p>
      </div>
      {actions && <div className="page-actions">{actions}</div>}
      <HubTabs />
    </header>
  );
}
