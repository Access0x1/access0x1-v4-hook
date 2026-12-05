// The content policy and the page list of our static pages (app/layout.tsx uses both; a layout file may only export what Next.js allows).

import { DRAW_NETWORK, NETWORKS, STOCK_NETWORK, borrow, draw, isTestChain, lend, mandate, recordFor, stocksReadable, type BorrowRecord, type DrawRecord, type LendRecord, type MandateRecord, type StockRecord } from "../deployment";
import { NETS, withNet, type NetKey } from "../net";
import { BOOTSTRAP_RPC, TOR_BUNDLE_ORIGIN } from "../anon";
import { drawCanRun as drawRuns } from "../draw-runs.mjs";
import { LIVE_ON } from "../proof";

// A static host cannot send headers, so the content policy is a meta tag. The page may talk to itself, to the network's RPC (and to a local
// fork when MANDATE_RPC_URL names one), to what private reads need (anon.ts) and to World's bridge for the Verify panel, nothing else. Inline script is allowed because a static Next.js export inlines its own boot data.
const origin = (url: string): string | null => {
  try {
    return new URL(url).origin;
  } catch {
    return null;
  }
};
// Every network address the reads may use (lens.ts tries them in turn): a policy that allowed only the first would block the second.
// Every network the switch can pick (extend/net.ts), not only this load's NETWORK: the policy is written once, while the pages are built
// as "test", and the same HTML then serves ?net=base, ?net=unichain and ?net=ethereum, whose reads must not be refused.
// Robinhood Chain's address too: the money page's Join with a Stock Token reads there (and a fork's, when MANDATE_STOCKS_RPC_URL names one).
// And Ethereum's two public reads: the daily draw and its human step read there (and a fork's, when MANDATE_DRAW_RPC_URL names one).
const rpcOrigins = [
  ...Object.values(NETWORKS).flatMap((n) => n.rpcUrls.map(origin)),
  origin(process.env.MANDATE_RPC_URL ?? ""),
  ...STOCK_NETWORK.rpcUrls.map(origin),
  // the lend page's own test networks (deployment.json `lend`): a direct read there is the page's own request, so the policy must name it
  ...lend.flatMap((r) => r.rpcUrls.map(origin)),
  origin(process.env.MANDATE_STOCKS_RPC_URL ?? ""),
  ...DRAW_NETWORK.rpcUrls.map(origin),
  origin(process.env.MANDATE_DRAW_RPC_URL ?? ""),
  // Private reads (anon.ts): the one plain read of the specifier contract, and the Tor client's bundle (checked by its hash before it runs).
  origin(BOOTSTRAP_RPC),
  TOR_BUNDLE_ORIGIN,
].filter((o, i, all): o is string => o !== null && all.indexOf(o) === i);
/** World's bridge: the World ID widget on the Verify panel asks it for the proof the person's World App sends (IDKit 4.6.0). */
export const WORLD_BRIDGE = "https://bridge.worldcoin.org";
/**
 * The policy for one build. React's development build (next dev) uses eval() for its call stacks and Fast Refresh, so only there script-src
 * adds 'unsafe-eval'; next build runs with NODE_ENV=production and its pages never allow eval. Any other value gets the strict policy.
 */
export function contentPolicy(env: string | undefined): string {
  return [
    "default-src 'self'",
    env === "development" ? "script-src 'self' 'unsafe-inline' 'unsafe-eval'" : "script-src 'self' 'unsafe-inline'",
    "style-src 'self' 'unsafe-inline'",
    "img-src 'self' data:",
    "font-src 'self'",
    `connect-src 'self' ${rpcOrigins.join(" ")} ${WORLD_BRIDGE}`,
    "base-uri 'none'",
    "form-action 'none'",
  ].join("; ");
}
export const CONTENT_POLICY = contentPolicy(process.env.NODE_ENV);

/** The folder these pages are served from on another site ("" at the root, "/hook" on access0x1.com): read at build time (next.config.ts BASE_PATH). */
export const BASE = process.env.BASE_PATH ?? "";
/** A path of these pages, with the folder in front of it. */
export const at = (path: string): string => `${BASE}${path}`;
/** Where a shared link points: the live copy (next.config.ts PUBLIC_URL), so a link shared from a saved copy still reaches the real site. */
export const PUBLIC_URL = process.env.PUBLIC_URL ?? "https://access0x1.com/hook/";

/** Whether a network's record has the private page: only while it names a privateSwap (owner, 2026-11-25: "a part that does not run is not
 *  on the page"). The page is in the export while ANY network the switch offers names one (next.config.ts lists "open.tsx" among the page
 *  extensions only then: `privateNets`), and the menu of a load draws it only on a network whose record names one (`NAV_BY_NET`); whether
 *  it is OPEN is still the desk check's answer (screens/private.tsx `deskCheck`). */
export const privateOpen = (rec: MandateRecord): boolean => rec.privateSwap !== null;

/** Whether a network's record has the Verified humans page: only while it names a pot. The page is in the export while ANY network the
 *  switch offers names one (app/human/page.pot.tsx, next.config.ts: `humanNets`), and the menu draws it only on such a network. */
export const humanOpen = (rec: MandateRecord): boolean => rec.pot !== null;

/** The networks the switch offers whose record has the part, in the switch's order (test, Base, Unichain, Ethereum). */
export const netsWhere = (open: (rec: MandateRecord) => boolean, records: (net: NetKey) => MandateRecord = recordFor): NetKey[] => NETS.filter((k) => open(records(k)));
/** The networks with Verified humans (a pot named): Base, Unichain and Ethereum in main-networks.json. */
export const humanNets = (records: (net: NetKey) => MandateRecord = recordFor): NetKey[] => netsWhere(humanOpen, records);
/** The networks with Pay privately (a privateSwap named): Ethereum in main-networks.json. */
export const privateNets = (records: (net: NetKey) => MandateRecord = recordFor): NetKey[] => netsWhere(privateOpen, records);

/** The menu for a record: every page, Verified humans only while humanOpen, the private one only while privateOpen, the daily draw only while its record can run (twenty-fourth
 *  review: `drawCanRun`; until then its page is not in the export either). */
/** Whether the Borrow page exists: only while the borrow record lists a Morpho market with dollars to lend (script/borrow.py). */
export const borrowOpen = (rec: BorrowRecord): boolean => rec.morpho !== null && rec.markets.length > 0;

/** THE PAGES AND PARTS THAT ARE REAL MONEY BY THEMSELVES (fix round of the switch, 2026-12-01): the daily draw (Ethereum), Borrow against
 *  a stock (Robinhood Chain) and Join with a Stock Token (Robinhood Chain) do not follow ?net=. An address with no ?net= still opens them on
 *  their own network, with real money: the switch covers the pool pages only. So each says it in its first screen with this one fixed line,
 *  and the menu marks the page links with the same network and "real money" (`realMoney` on a menu link, components/site-menu.tsx). */
export const ownMoneyWords = (chainName: string, what: "page" | "part" = "page"): string =>
  `This ${what} always runs on ${chainName} with real money. The network switch does not change it.`;
/** The menu's mark beside such a page's link: its network and real money. */
export const ownMoneyMark = (chainName: string): string => `${chainName}, real money`;

export type NavLink = { href: string; label: string; realMoney?: string };
export function navOf(rec: MandateRecord, drawRec: DrawRecord = draw, borrowRec: BorrowRecord = borrow): NavLink[] {
  return [
    { href: at("/pool/"), label: "The pool" },
    { href: at("/money/"), label: "Put money in" },
    ...(borrowOpen(borrowRec) ? [{ href: at("/borrow/"), label: "Borrow against a stock", realMoney: ownMoneyMark(STOCK_NETWORK.chainName) }] : []),
    ...(lend.length > 0 ? [{ href: at("/lend/"), label: "Lend and bring" }] : []),
    { href: at("/curators/"), label: "Curators" },
    { href: at("/sign/"), label: "Curator tools" },
    ...(humanOpen(rec) ? [{ href: at("/human/"), label: "Verified humans" }] : []),
    ...(privateOpen(rec) ? [{ href: at("/private/"), label: "Pay privately" }] : []),
    ...(drawCanRun(drawRec) ? [{ href: at("/draw/"), label: "Daily draw", realMoney: ownMoneyMark(drawRec.chainName) }] : []),
    { href: at("/share/"), label: "Send it" },
  ];
}
export const NAV = navOf(mandate, draw, borrow);
/** THE MENU OF EACH NETWORK (second review of the switch): NAV is worked out once, while the pages are built as the test network, so the
 *  layout hands the menu every network's list and the menu draws the one of this load's network once the page runs (site-menu.tsx), the
 *  way the links follow it: Verified humans on Base, Unichain and Ethereum, Pay privately on Ethereum, neither on the test network. */
export const NAV_BY_NET: Record<NetKey, NavLink[]> = Object.fromEntries(NETS.map((k) => [k, navOf(recordFor(k), draw, borrow)])) as Record<NetKey, NavLink[]>;

/** The three links a person can send: each opens one page, so a shop can print "put money in" and "take it out" apart. Each names the
 *  network it was made on (net.ts withNet, ?net=test too): sent from Base, it opens on Base; sent from the test network, on test coins,
 *  whatever the receiver's tab remembers. */
export const shareLinks = (net: NetKey) =>
  [
    { key: "money", label: "Put money in", link: withNet(`${PUBLIC_URL}money/`, net), words: "Put two coins into one Uniswap pool and take them out whenever you like." },
    { key: "exit", label: "Withdraw my money", link: withNet(`${PUBLIC_URL}exit/`, net), words: "Your money out of the hook's pool, with your own wallet, any time." },
    { key: "home", label: "What the hook is", link: withNet(PUBLIC_URL, net), words: `Access0x1 Hook: a Uniswap v4 hook whose pools follow Chainlink's price, and you can take your money out any time.${LIVE_ON ? ` ${LIVE_ON}.` : ""}` },
  ] as const;
export type ShareLink = ReturnType<typeof shareLinks>[number];


/** Whether the draw record says the daily draw can run (twenty-fourth review: THE ONE RULE, extend/draw-runs.mjs, read here, by the human
 *  panel's words, by next.config.ts and by extend/export-check.mjs): its jar named and deployed with the draw (tipJar.draw), its badges and
 *  its human check both named (the record read back after G-D5's live sends). Only then is the draw page in the export, the menu's "Daily
 *  draw" drawn, and the footer's draw sentence said. The page itself still reads the jar's human() and subId() from the chain before it
 *  opens anything (record.ts `ready`): this rule only decides whether the page and every word about it exist. */
export function drawCanRun(d: DrawRecord): boolean {
  return drawRuns(d);
}

/** The footer's words (twenty-second review: the footer says what is true): "or marked Sample" only for a record with nothing deployed (a
 *  deployed record never shows the sample), and which network each part runs on, never "testnet only" for the whole site: the daily draw
 *  on Ethereum with real ETH only while the draw record says it can run (twenty-third review: `drawCanRun`), Join with a Stock Token on
 *  Robinhood Chain with real Stock Tokens while its block can be read, every other part on the record's test network. */
const numbersWords = (rec: MandateRecord): string =>
  rec.deployed ? "Every number is read from the chain or worked out from what was read." : "Every number is read from the chain, worked out from what was read, or marked Sample.";
export function footerWords(rec: MandateRecord, drawRec: DrawRecord, stockRec: StockRecord, borrowRec: BorrowRecord = borrow): string {
  const numbers = numbersWords(rec);
  const parts = [
    ...(drawCanRun(drawRec) ? [`the daily draw runs on ${drawRec.chainName} and sends real ETH`] : []),
    ...(stocksReadable(stockRec) ? [`Join with a Stock Token runs on ${stockRec.chainName} with real Stock Tokens`] : []),
    ...(borrowOpen(borrowRec) ? [`Borrow against a stock runs on ${STOCK_NETWORK.chainName}, where Morpho lends real USDG against real Stock Tokens`] : []),
  ];
  // The record's own network says which money its buttons move: a test pool on the test network, real money on Base, Unichain or Ethereum.
  const pool = isTestChain(rec.chainId) ? `a test pool on ${rec.chainName}` : `the hook's pool on ${rec.chainName}, with real money`;
  const where = parts.length
    ? `${parts.join("; ").replace(/^./, (c) => c.toUpperCase())}; every other button uses ${pool}.`
    : `The buttons on these pages use ${pool}.`;
  return `${where} ${numbers}`;
}

/** The pages that do not follow the network switch, by their path (with or without the folder in front and the slash at the end): the lend
 *  page runs on the test networks, the borrow page on Robinhood Chain, the daily draw on Ethereum, whatever the switch picked. */
export type OwnNetPage = "lend" | "borrow" | "draw";
export const ownNetPage = (path: string | null | undefined): OwnNetPage | null =>
  ((path ?? "").replace(/\/+$/, "").match(/\/(lend|borrow|draw)$/)?.[1] as OwnNetPage | undefined) ?? null;

/** The footer's first sentence for the page at `path`: on a page with its own network, that network and its money (never the switch's
 *  pick: no "real money on Base" on the lend page, no "test pool" on the daily draw); on every other page, footerWords for `rec`, the
 *  record of the network the switch picked. */
export function pageFooterWords(
  path: string | null | undefined,
  rec: MandateRecord,
  drawRec: DrawRecord,
  stockRec: StockRecord,
  borrowRec: BorrowRecord = borrow,
  lendRecs: readonly LendRecord[] = lend,
): string {
  const numbers = numbersWords(rec);
  switch (ownNetPage(path)) {
    case "lend": {
      const real = lendRecs.filter((r) => !isTestChain(r.chainId)).map((r) => r.chainName);
      const test = lendRecs.filter((r) => isTestChain(r.chainId)).map((r) => r.chainName);
      const parts = [
        ...(real.length ? [`${real.join(" and ")}, with real money`] : []),
        ...(test.length ? [`the test networks ${test.join(" and ")}, with test coins of no value`] : []),
      ];
      return `The buttons on this page use ${parts.length ? parts.join("; or ") : "test networks"}. ${numbers}`;
    }
    case "borrow":
      return `The buttons on this page use ${STOCK_NETWORK.chainName}, where Morpho lends real USDG against real Stock Tokens. ${numbers}`;
    case "draw":
      return `The buttons on this page use ${drawRec.chainName} and send real ETH. ${numbers}`;
    default:
      return footerWords(rec, drawRec, stockRec, borrowRec);
  }
}
