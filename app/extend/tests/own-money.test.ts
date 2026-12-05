// THE PAGES AND PARTS THAT ARE REAL MONEY BY THEMSELVES (fix round of the network switch, 2026-12-01): the daily draw (Ethereum), Borrow
// against a stock and Join with a Stock Token (Robinhood Chain) do not follow ?net=, so an address with no ?net= opens them with real money.
// Each says so in its first screen with one fixed line (components/site.ts ownMoneyWords), above the lead and before anything to press, and
// the menu marks their links with the same network and "real money". Black-box: the drawn HTML, as a visitor gets it.

import { describe, expect, it } from "vitest";
import { DRAW_NETWORK, STOCK_NETWORK, borrow, draw as drawRec, parseBorrow, stocks } from "../deployment";
import { DrawPage } from "../screens/draw";
import { BorrowPage } from "../screens/borrow";
import { StockJoinPanel } from "../components/stock-join-panel";
import { SiteMenu } from "../components/site-menu";
import { navOf, ownMoneyMark, ownMoneyWords } from "../components/site";
import { DEPLOYED, draw } from "./helpers";

const MADE = "0x00000000000000000000000000000000000000b1" as `0x${string}`;
/** A draw record that can run (draw-runs.mjs): the jar deployed with the draw, badges and human check named, read back at a block. */
const runs = { ...drawRec, tipJar: { address: drawRec.tipJar!.address, draw: true }, badges: MADE, humanCheck: MADE, jarSetAt: 26_487_200 };

/** The fixed line comes before the lead and before the first button or field: it is in the first screen. */
function firstScreen(html: string, line: string) {
  const at = html.indexOf(line);
  expect(at, `"${line}" is drawn`).toBeGreaterThan(-1);
  for (const later of ['class="lead"', "<button", "<input", "<select"]) {
    const i = html.indexOf(later);
    if (i > -1) expect(at, `the line comes before ${later}`).toBeLessThan(i);
  }
}

describe("pages that are real money by themselves say so first, with one fixed line", () => {
  it("the words name the network and real money, and that the switch does not change it", () => {
    expect(ownMoneyWords("Ethereum")).toBe("This page always runs on Ethereum with real money. The network switch does not change it.");
    expect(ownMoneyWords("Robinhood Chain", "part")).toBe("This part always runs on Robinhood Chain with real money. The network switch does not change it.");
  });

  it("the daily draw page: Ethereum, real money, in its first screen (whatever its record says)", () => {
    for (const rec of [drawRec, runs]) {
      const html = draw(DrawPage, { rec });
      firstScreen(html, ownMoneyWords(DRAW_NETWORK.chainName));
      expect(html.match(/data-own-money="true"/g)?.length).toBe(1);
    }
  });

  it("the borrow page: Robinhood Chain, real money, in its first screen, with a market and with none", () => {
    for (const rec of [borrow, parseBorrow(undefined)]) {
      const html = draw(BorrowPage, { rec });
      firstScreen(html, ownMoneyWords(STOCK_NETWORK.chainName));
      expect(html.match(/data-own-money="true"/g)?.length).toBe(1);
    }
  });

  it("the Join with a Stock Token panel: Robinhood Chain, real money, said right under its title, readable or not", () => {
    for (const rec of [stocks, { ...stocks, deployed: false }]) {
      const html = draw(StockJoinPanel, { rec });
      const line = ownMoneyWords(STOCK_NETWORK.chainName, "part");
      firstScreen(html, line);
      expect(html.indexOf("Join with a Stock Token")).toBeLessThan(html.indexOf(line));
    }
  });

  it("the menu marks the draw and Borrow links with their network and real money, and no other link", () => {
    const links = navOf(DEPLOYED, runs, borrow);
    const marked = links.filter((l) => l.realMoney).map((l) => [l.label, l.realMoney]);
    const want: [string, string][] = [["Daily draw", ownMoneyMark(DRAW_NETWORK.chainName)]];
    if (links.some((l) => l.label === "Borrow against a stock")) want.unshift(["Borrow against a stock", ownMoneyMark(STOCK_NETWORK.chainName)]);
    expect(marked).toEqual(want);
    const html = draw(SiteMenu, { links });
    expect(html).toContain(`Daily draw</span><span class="muted" data-real-money="true"> (Ethereum, real money)</span>`);
    if (want.length === 2) expect(html).toContain(`Borrow against a stock</span><span class="muted" data-real-money="true"> (Robinhood Chain, real money)</span>`);
    expect(html.match(/data-real-money="true"/g)?.length).toBe(want.length);
  });
});
