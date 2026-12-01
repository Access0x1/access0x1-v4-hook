"use client";

// THE FOOTER'S FIRST SENTENCE, DRAWN IN THE BROWSER: footerWords (site.ts) says which money the buttons move, and that depends on this
// load's network (deployment.ts NET, from ?net= or what this browser remembered). The pages are built once, as the test network, so the
// layout (a server part) cannot know it: drawn here, a page opened with ?net=base says Base and real money, and the default says test coins.

import { draw, mandate, stocks } from "../deployment";
import { footerWords } from "./site";

export function FooterWords() {
  return <>{footerWords(mandate, draw, stocks)}</>;
}
