"use client";

// THE FOOTER'S FIRST SENTENCE, DRAWN IN THE BROWSER: which money the buttons move (site.ts pageFooterWords). On the lend, borrow and draw
// pages that is the page's own network, whatever was picked; on every other page it is the network this load picked (?net= or this tab's
// memory, net-link.tsx useLoadNet). The pages are built once, as the test network, so the layout (a server part) cannot know either: the
// path comes from Next.js (usePathname), the pick once the page runs.

import { usePathname } from "next/navigation";
import { draw, recordFor, stocks } from "../deployment";
import { useLoadNet } from "./net-link";
import { pageFooterWords } from "./site";

export function FooterWords() {
  const path = usePathname();
  const net = useLoadNet() ?? "test";
  return <>{pageFooterWords(path, recordFor(net), draw, stocks)}</>;
}
