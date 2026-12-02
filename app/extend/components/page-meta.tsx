// What each page tells a search engine: its own description and its one address (canonical). Until 2026-11-23 every page carried the
// layout's one description and no canonical, so a search engine saw ten pages saying the same thing. Each description is the page's
// own opening line (screens/*.tsx), cut to 70-170 characters; the address is the live copy (PUBLIC_URL, no trailing slash: access0x1.com
// sends /hook/money/ to /hook/money), so a page built anywhere else still names the real one.

import type { Metadata } from "next";
import { PUBLIC_URL } from "./site";

export const PAGE_META = {
  "": {
    description:
      "A Uniswap v4 hook priced by Chainlink: put two coins in one pool, hold shares, earn your part of every swap's fee, and withdraw at any time.",
  },
  pool: {
    title: "Pool",
    description:
      "Where the range of the hook's pool sits against Chainlink's price, what a swap pays and why, and how old the price is, read from the chain.",
  },
  money: {
    title: "Put money in",
    description:
      "Put money into a pool of the hook on Uniswap v4 by typing one amount and see your shares. Withdrawing is one click away and needs no price.",
  },
  borrow: {
    title: "Borrow against your stock",
    description:
      "Keep your Stock Token and borrow dollars against it on Morpho, on Robinhood Chain: the most you can borrow, the rate and the price that ends the loan.",
  },
  lend: {
    title: "Lend and bring",
    description:
      "On Sepolia and Robinhood Chain testnet: lend USDG or any listed coin to StockLend's pot, or bring a token to its pool on the hook and borrow against it.",
  },
  curators: {
    title: "Curators",
    description:
      "Who curates each pool of the hook, what they agreed to when it opened, and how its range moves: by the rule, or by a range the curator signed.",
  },
  sign: {
    title: "Sign",
    description: "Curator tools: sign a range for a pool of the hook and see exactly what is signed before the wallet asks. Signing sends nothing.",
  },
  human: {
    title: "Verified humans",
    description:
      "A verified human who swaps through the pot gets part of the pool's fee back in the coin they spent, paid only from the owner's share of fees.",
  },
  private: {
    title: "Pay privately",
    description:
      "Pay privately on the Access0x1 Hook: for verified people only, the coins, the amount and who is paid stay hidden until the payment goes through.",
  },
  draw: {
    title: "Daily draw",
    description:
      "A verified human enters once a day for free, tips make the prize, and Chainlink VRF picks one entrant, who takes the prize to their own wallet.",
  },
  share: {
    title: "Send the hook",
    description: "Send the hook to someone: a link, a QR code to print or a picture to post, opening the page you pick. Nothing here sends money.",
  },
  exit: {
    title: "Withdraw my money",
    description:
      "Withdraw from a pool of the hook with your own wallet: hand back your shares and get both coins. No exit fee, no waiting, no one's permission.",
  },
} as const satisfies Record<string, { title?: string; description: string }>;

export type PageSlug = keyof typeof PAGE_META;

/** The page's one address on the live site: https://access0x1.com/hook for the front page, https://access0x1.com/hook/<page> for the rest. */
export const canonicalOf = (slug: PageSlug): string => `${PUBLIC_URL.replace(/\/+$/, "")}${slug === "" ? "" : `/${slug}`}`;

/**
 * The metadata a page exports: its title (the layout adds " · Mandate") and its own description. NOT the canonical or og:url: with
 * trailingSlash (next.config.ts) Next writes those as /hook/money/, an address access0x1.com answers with a redirect (the build check
 * in script/build-site.sh caught it, 2026-11-23). The page renders them itself with <Canonical>.
 */
export function pageMetadata(slug: PageSlug): Metadata {
  const page: { title?: string; description: string } = PAGE_META[slug];
  return {
    ...(page.title ? { title: page.title } : {}),
    description: page.description,
    openGraph: { siteName: "Access0x1 Hook", description: page.description, title: page.title ? `${page.title} · Access0x1 Hook` : "Access0x1 Hook" },
  };
}

/** The page's canonical address and og:url, exactly as canonicalOf gives them. React 19 places a <link> or <meta> in the head wherever it is rendered. */
export function Canonical({ slug }: { slug: PageSlug }) {
  const url = canonicalOf(slug);
  return (
    <>
      <link rel="canonical" href={url} />
      <meta property="og:url" content={url} />
    </>
  );
}
