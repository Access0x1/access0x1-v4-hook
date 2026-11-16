import { redirect } from "next/navigation";
import { opensAt, pageOf } from "../../../lib/areas";

// A hub's own address opens its first tab (lib/areas.ts says which): the sidebar links straight to that tab, and this is for anyone who types the hub's address.
export default function Hub() {
  const hub = pageOf("/merchant/settings");
  redirect(hub ? opensAt(hub) : "/merchant");
}
