"use client";

// THE SIDEBAR OF THE DASHBOARD: where you can go, and who you are. At the top the business (its name and the network it is on); then the
// hubs in groups of at most five (Run, Earn, Set up: what a business does, not what the program has; a hub opens on its first tab and holds the rest as tabs), the one you are
// on marked three ways (a filled row, heavier type, a bar at its start) and by aria-current; at the bottom the account that is connected, or
// the way to connect one. It is one landmark with its own name ("Merchant sections"), so a screen reader hears it apart from the header's.
// On a phone it becomes one row of pills that slides sideways, under the header (app/globals.css), so it never covers the page.

import Link from "next/link";
import { usePathname } from "next/navigation";
import { areaOf, opensAt, pageOf, type Area } from "../../../lib/areas";
import { record } from "../../../lib/chain";
import { BRAND } from "../../../lib/brand";
import { Icon } from "../../icons";
import { useWallet } from "../../wallet-context";
import { Identity } from "../identity";

export function Sidebar({ area }: { area: Area }) {
  const path = usePathname() ?? "/";
  const here = areaOf(path) === area.id ? pageOf(path) : null;
  const wallet = useWallet();
  return (
    <aside className="dash-side" aria-label={`${area.label} menu`}>
      <div className="dash-biz">
        <span className="tile" aria-hidden="true">
          <Icon name="store" size={20} />
        </span>
        <span className="dash-biz-text">
          <strong>{BRAND.name}</strong>
          <span className="muted">{record.name}</span>
        </span>
      </div>
      <nav aria-label={`${area.label} sections`}>
        {area.groups.map((group, i) => (
          <div className="dash-group" key={group.title ?? `group-${i}`}>
            {group.title && <p className="dash-group-title">{group.title}</p>}
            <ul>
              {group.pages.map((page) => (
                <li key={page.href}>
                  <Link className="dash-link" href={opensAt(page)} aria-current={here?.href === page.href ? "page" : undefined}>
                    {page.icon && <Icon name={page.icon} size={18} />}
                    <span>{page.label}</span>
                  </Link>
                </li>
              ))}
            </ul>
          </div>
        ))}
      </nav>
      <div className="dash-foot">
        {wallet.account ? (
          <Identity address={wallet.account} note={wallet.wrongNetwork ? "On another network" : "Connected"} size="sm" />
        ) : (
          <p className="muted">No wallet is connected. Connect one at the top right to see what you are owed.</p>
        )}
      </div>
    </aside>
  );
}
