// THE MENU STAYS ONE ROW (owner, 2026-12-05): the bar holds the pool's own pages and the exit; every other page is behind More, and every
// page is still in the menu.

import { describe, expect, it } from "vitest";
import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { SiteMenu, inBar } from "../components/site-menu";
import { NAV_BY_NET, at } from "../components/site";

const EXIT = { href: at("/exit/"), label: "Withdraw my money", exit: true };

describe("the menu", () => {
  it("keeps the pool, money in, curators and the exit in the bar, and nothing else", () => {
    for (const [net, links] of Object.entries(NAV_BY_NET)) {
      expect([...links, EXIT].filter(inBar).map((l) => l.label), net).toEqual(["The pool", "Put money in", "Lend and bring (testnets)", "Withdraw my money"]);
    }
  });
  it("draws every page, the rest behind one More button, the exit last", () => {
    const links = [...NAV_BY_NET.ethereum, EXIT];
    const html = renderToStaticMarkup(createElement(SiteMenu, { links }));
    expect([...html.matchAll(/<a [^>]*href=/g)].length).toBe(links.length);
    const from = html.indexOf('id="site-nav-more"');
    const behind = html.slice(from, html.indexOf("</div>", from));
    expect([...behind.matchAll(/<a [^>]*href=/g)].length).toBe(links.filter((l) => !inBar(l)).length);
    expect(html).toMatch(/aria-expanded="false" aria-controls="site-nav-more"/);
  });
});
