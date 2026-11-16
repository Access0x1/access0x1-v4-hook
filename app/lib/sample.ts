// SAMPLE CONTENT for the kit's demo pages. Not real, and never shown as real: every page that uses it carries the Sample data tag
// (components/kit/sample-tag.tsx; tests/kit-pages.test.ts fails a page that imports this file and does not render the tag). An app that adopts
// a feature passes its own data to the component by props and deletes what it does not use from here.
//
// Pictures are drawn from the theme's own colours (components/kit/sample-art.tsx), so they change with the look and need no file.

import { addDays, weekdayOf, type DayInfo, type Ymd } from "./calendar";
import { record } from "./chain";
import type { Booking } from "./agenda";
import type { Order } from "./delivery";
import type { Plan } from "./flow";
import type { Profile } from "./identity";
import type { ReceiptView } from "./receipt";
import type { Referred } from "./refer";
import type { PostParts } from "./share";
import type { Product } from "./shop";
import { assemble, type OracleResult, type PoolQuote, type PriceCheck } from "./uniswap";
import type { VenueView } from "./venue";

export const SCENES = ["dawn", "stripes", "dots", "waves", "blocks", "rings", "hills", "grid"] as const;
export type Scene = (typeof SCENES)[number];

export const SAMPLE_PICTURES: readonly { id: Scene; alt: string; caption: string }[] = [
  { id: "dawn", alt: "A sun rising behind three hills", caption: "Dawn" },
  { id: "stripes", alt: "Wide diagonal stripes in three colours", caption: "Stripes" },
  { id: "dots", alt: "A grid of round dots in three colours", caption: "Dots" },
  { id: "waves", alt: "Three waves, one above the other", caption: "Waves" },
  { id: "blocks", alt: "Bars of different heights, side by side", caption: "Blocks" },
  { id: "rings", alt: "Rings around one centre", caption: "Rings" },
  { id: "hills", alt: "Two large hills and a small sun", caption: "Hills" },
  { id: "grid", alt: "Nine rounded squares in a grid", caption: "Grid" },
];

/**
 * Availability for a month and a half from `today`, the same for the same day on every machine: closed on Sundays, fully booked on the 3rd, 10th,
 * 17th and 24th, and on the other days a spread of times (Saturdays are mornings only). A day that is not listed is closed.
 */
export function sampleAvailability(today: Ymd): Record<Ymd, DayInfo> {
  const days: Record<Ymd, DayInfo> = {};
  for (let i = 0; i < 45; i++) {
    const day = addDays(today, i);
    const dom = Number(day.slice(8));
    const weekday = weekdayOf(day);
    if (weekday === 0) days[day] = { status: "closed", slots: [] };
    else if (dom % 7 === 3) days[day] = { status: "full", slots: [] };
    else {
      const all = weekday === 6 ? ["09:00", "09:30", "10:00", "10:30", "11:00", "11:30", "12:00"] : ["09:00", "09:30", "10:00", "10:30", "11:00", "11:30", "13:00", "13:30", "14:00", "15:30", "16:00", "17:30", "18:00"];
      days[day] = { status: "open", slots: all.filter((_, k) => (k + dom) % 3 !== 0) };
    }
  }
  return days;
}

const minutesAgo = (now: string, minutes: number): string => new Date(new Date(now).getTime() - minutes * 60000).toISOString();

/** Five orders at every stage, with times counted back from `now` so the words about them ("In about 12 minutes") read sensibly whenever the page is made. */
export function sampleOrders(now: string): Order[] {
  return [
    { id: "A-1042", customer: "Maria R.", items: "Two items", events: [{ step: "placed", at: minutesAgo(now, 3) }] },
    { id: "A-1041", customer: "Samuel O.", items: "One item", events: [{ step: "placed", at: minutesAgo(now, 18) }, { step: "preparing", at: minutesAgo(now, 12) }] },
    {
      id: "A-1040",
      customer: "Ana L.",
      items: "Three items",
      events: [{ step: "placed", at: minutesAgo(now, 40) }, { step: "preparing", at: minutesAgo(now, 33) }, { step: "on-the-way", at: minutesAgo(now, 14) }],
    },
    {
      id: "A-1039",
      customer: "Chen W.",
      items: "Two items",
      events: [{ step: "placed", at: minutesAgo(now, 95) }, { step: "preparing", at: minutesAgo(now, 88) }, { step: "on-the-way", at: minutesAgo(now, 60) }, { step: "delivered", at: minutesAgo(now, 31) }],
    },
    { id: "A-1038", customer: "Priya K.", items: "Gift card", events: [{ step: "placed", at: minutesAgo(now, 150) }], problem: { note: "The address could not be found. The shop has written to the customer." } },
  ];
}

/** Five bookings for today, by time of day: the same on every machine. Fictional first names and one initial. */
export const SAMPLE_BOOKINGS: readonly Booking[] = [
  { id: "B-301", time: "09:00", customer: "Maria R.", service: "Short visit" },
  { id: "B-302", time: "10:30", customer: "Samuel O.", service: "Standard visit" },
  { id: "B-303", time: "12:00", customer: "Ana L.", service: "Long visit" },
  { id: "B-304", time: "14:30", customer: "Chen W.", service: "Standard visit" },
  { id: "B-305", time: "16:00", customer: "Priya K.", service: "Short visit" },
];

/** When the sample order on its way should arrive: twelve minutes from `now`. */
export const sampleEta = (now: string): string => new Date(new Date(now).getTime() + 12 * 60000).toISOString();

export const SAMPLE_ADDRESS = { lines: ["12 Sample Street, Unit 4", "Sampletown 00000"], note: "Leave it at the front door." } as const;
/** A sample courier. The number is in the range reserved for fiction. */
export const SAMPLE_COURIER = { name: "Sam Courier", vehicle: "Bicycle", phone: "+1 555 0100" } as const;

/** A sample receipt, marked as read from no chain. The transaction is made of one repeated byte, so it cannot be mistaken for a real one. */
export const SAMPLE_RECEIPT: ReceiptView = {
  status: "paid",
  merchantId: "5",
  payer: "0x1111111111111111111111111111111111111111",
  asset: "USDC",
  gross: "12.00",
  fee: "0.12",
  net: "11.88",
  when: "2026-06-09T14:20:00.000Z",
  block: "0",
  network: "Base Sepolia",
  tx: `0x${"5a".repeat(32)}`,
  explorer: record.explorer,
  fromChain: false,
};

/** A short clip made for the kit (public/sample/clip.mp4: four seconds of moving colour), with its poster and captions. */
export const SAMPLE_VIDEO = {
  title: "A sample clip: colour moving across the frame",
  src: "/sample/clip.mp4",
  type: "video/mp4",
  poster: "/sample/clip-poster.jpg",
  captions: { src: "/sample/clip.vtt", lang: "en", label: "English" },
} as const;

/** Three services a customer can book: the most a person is asked to choose among at once (Hick). Prices are whole cents. */
export const SAMPLE_SERVICES: readonly { id: string; name: string; minutes: number; cents: number; about: string }[] = [
  { id: "short", name: "Short visit", minutes: 30, cents: 2000, about: "A quick one: in and out." },
  { id: "standard", name: "Standard visit", minutes: 45, cents: 3000, about: "The usual, with time to talk it through." },
  { id: "long", name: "Long visit", minutes: 60, cents: 4000, about: "Everything, unhurried." },
];

/** Five things to buy: a group of at most five (Miller). The pictures are drawn from the look's own colours. */
export const SAMPLE_PRODUCTS: readonly Product[] = [
  { id: "gift", name: "Gift card", about: "Any visit, for someone else.", cents: 2500, scene: "dawn", alt: "A sun rising behind three hills" },
  { id: "oil", name: "Care oil", about: "A small bottle for every day.", cents: 1800, scene: "waves", alt: "Three waves, one above the other" },
  { id: "kit", name: "Home kit", about: "Everything for between visits.", cents: 4200, scene: "blocks", alt: "Bars of different heights, side by side" },
  { id: "tote", name: "Tote bag", about: "Strong, plain, for carrying.", cents: 1500, scene: "stripes", alt: "Wide diagonal stripes in three colours" },
  { id: "pass", name: "Monthly pass", about: "Come as often as you like.", cents: 6000, scene: "rings", alt: "Rings around one centre" },
];

/** A profile for the name-service look: a made-up name and address, a line that says nothing here is real, and records that point nowhere. */
export const SAMPLE_PROFILE: Profile = {
  address: `0x${(0x1001).toString(16).padStart(40, "0")}`,
  name: "yourname.eth",
  about: "A sample profile. The name, the address and the records are made up; a real one shows what its owner chose to publish.",
  records: { website: "example.com", email: "hello@example.com", x: "@sample", github: "sample" },
};

/** Three plans, the middle one recommended: the most a person is asked to choose among at once (Hick). Prices are whole cents a month. */
export const SAMPLE_PLANS: readonly Plan[] = [
  { id: "basic", name: "Basic", monthlyCents: 1200, points: ["One location", "Online booking", "Email receipts"] },
  { id: "standard", name: "Standard", monthlyCents: 2900, recommended: true, points: ["Three locations", "Everything in Basic", "Text reminders", "Sales reports"] },
  { id: "plus", name: "Plus", monthlyCents: 5900, points: ["Unlimited locations", "Everything in Standard", "Priority help"] },
];

// ---- Uniswap: the Other tokens and Venue parts. The pools, prices, addresses and names are made up (the addresses count up from 0x2001); the verdicts are not: every example
// is judged by the same rule the real check uses (`assemble`), so an example can never show a verdict the rule would not give.

const SAMPLE_POOL_ID = `0x${"5a".repeat(32)}` as `0x${string}`;
const poolOf = (fee: number, tickSpacing: number, amountIn: bigint): PoolQuote => ({ status: "quoted", shape: { fee, tickSpacing }, id: SAMPLE_POOL_ID, liquidity: 4_000_000_000_000n, amountIn, gas: 41_800n, deviationBps: null });
const emptyOf = (fee: number, tickSpacing: number, status: "no-pool" | "no-liquidity"): PoolQuote => ({ status, shape: { fee, tickSpacing }, id: SAMPLE_POOL_ID });
/** Chainlink at $1,900.00, eighteen minutes old: at that price one dollar is 0.000526315789473684 of the network's coin. */
const SAMPLE_ORACLE: OracleResult = { ok: true, reading: { answer: 190_000_000_000n, decimals: 8, ageS: 1_080 } };
const ONE_DOLLAR = 1_000_000n;
const check = (oracle: OracleResult, pools: PoolQuote[]): PriceCheck => assemble({ usdOut: ONE_DOLLAR, usdDecimals: 6, oracle, pools });

/** Five price checks, one for each way the answer can come out. */
export const SAMPLE_PRICE_CHECKS = {
  /** Two pools agree with the oracle; the cheaper one is used. */
  agrees: check(SAMPLE_ORACLE, [emptyOf(100, 1, "no-liquidity"), poolOf(500, 10, 526_800_000_000_000n), poolOf(3000, 60, 529_900_000_000_000n), emptyOf(10000, 200, "no-pool")]),
  /** The pools answer and are far from the oracle (a test network's pools look like this): none is used. */
  apart: check(SAMPLE_ORACLE, [emptyOf(100, 1, "no-liquidity"), poolOf(500, 10, 489_000_000_000_000n), { status: "too-thin", shape: { fee: 3000, tickSpacing: 60 }, id: SAMPLE_POOL_ID, liquidity: 18_000_000_000n }, poolOf(10000, 200, 702_000_000_000_000n)]),
  /** No pool of any shape. */
  none: check(SAMPLE_ORACLE, [emptyOf(100, 1, "no-pool"), emptyOf(500, 10, "no-pool"), emptyOf(3000, 60, "no-pool"), emptyOf(10000, 200, "no-pool")]),
  /** The pools answer but Chainlink's price is late, so there is nothing to check them against. */
  noOracle: check({ ok: false, reason: "ETH / USD is late: The answer is older than 3 hours." }, [emptyOf(100, 1, "no-liquidity"), poolOf(500, 10, 526_800_000_000_000n), emptyOf(3000, 60, "no-pool"), emptyOf(10000, 200, "no-pool")]),
  /** The node did not answer. */
  unread: check(SAMPLE_ORACLE, [100, 500, 3000, 10000].map((fee, i): PoolQuote => ({ status: "unread", shape: { fee, tickSpacing: [1, 10, 60, 200][i] as number }, id: SAMPLE_POOL_ID, reason: "The node did not answer in time." }))),
} as const;

const sampleAddr = (n: number): `0x${string}` => `0x${n.toString(16).padStart(40, "0")}`;

/**
 * A permissioned pool as the Venue part draws it: a made-up dollar token that only listed wallets can hold, against a made-up USDC, behind a hook whose address carries the four
 * permission bits of Uniswap's own (0x28C0). `over` makes it halted, not yet created, or asks about a wallet that is, or is not, on the issuer's list.
 */
export function sampleVenue(over: { halted?: boolean; created?: boolean; wallet?: "approved" | "stranger"; quoterRegistered?: boolean } = {}): VenueView {
  const created = over.created ?? true;
  const wallet = over.wallet === undefined ? undefined : { address: sampleAddr(0x3001), canSwap: over.wallet === "approved", canProvide: false };
  const adapter = sampleAddr(0x2001);
  const paired = sampleAddr(0x2006);
  const hook = sampleAddr(0x28c0);
  return {
    network: "Sample network",
    chainId: 0,
    label: "Sample dollar / USDC",
    pool: {
      id: SAMPLE_POOL_ID,
      key: { currency0: adapter, currency1: paired, fee: 3000, tickSpacing: 60, hooks: hook },
      // one whole token (100 units) is 1.00 of the other (1,000,000 units): a raw price of 10,000, so the root is 100
      state: created ? { initialized: true, sqrtPriceX96: 100n * 2n ** 96n, tick: 92_108, protocolFee: 0, lpFee: 3000, liquidity: 5_000_000_000n } : { initialized: false, sqrtPriceX96: 0n, tick: 0, protocolFee: 0, lpFee: 0, liquidity: 0n },
    },
    hook: { address: hook, flags: ["beforeInitialize", "beforeAddLiquidity", "beforeSwap", "afterSwap"] },
    assets: [
      {
        adapter,
        token: sampleAddr(0x2002),
        name: "Sample Dollar",
        symbol: "SDOL",
        decimals: 2,
        adapterName: "Uniswap v4 Sample Dollar",
        adapterSymbol: "v4SDOL",
        swapping: over.halted ? "off" : "on",
        checker: sampleAddr(0x2003),
        owner: sampleAddr(0x2004),
        routers: [
          { id: "router", name: "Uniswap's Universal Router", address: sampleAddr(0x2005), allowed: true },
          { id: "quoter", name: "Uniswap's quoter", address: sampleAddr(0x2007), allowed: over.quoterRegistered ?? true },
          { id: "positions", name: "Uniswap's position manager", address: sampleAddr(0x2008), allowed: true },
        ],
        ...(wallet ? { wallet } : {}),
      },
    ],
    paired: { address: paired, symbol: "USDC", decimals: 6 },
  };
}

// ---- Grow: the Share, Promote and Refer parts. A made-up business whose addresses end in .example, a name that can never be a real one (RFC 2606): nothing sent to one of them goes anywhere.

/** The business the Share and Promote parts show: its page, its words (already in the page's language) and the address its link and its code point to. */
export const SAMPLE_BUSINESS = {
  name: "Sample Barbers",
  /** Its slug: the link to bring another business is made from it. */
  slug: "samplebarbers",
  /** The customer address of the app. */
  origin: "https://samplebarbers.example",
} as const;

/** What its four posts are made from (lib/share.ts postsFor): every one of them present, so the demo shows them all. */
export const SAMPLE_POST_PARTS: PostParts = {
  name: SAMPLE_BUSINESS.name,
  eyebrow: "Book your visit",
  bookNow: "Book now",
  hoursToday: "Open today, 9:00 AM to 7:00 PM",
  story: "Open since 2020",
  giftCards: "Gift cards",
  link: `${SAMPLE_BUSINESS.origin}/book`,
  giftLink: `${SAMPLE_BUSINESS.origin}/book/gift-card`,
};

/** Three businesses that came by the link, one for each place a business can stand: nothing paid yet, one month of two, and counted. */
export const SAMPLE_REFERRED: readonly Referred[] = [
  { name: "Ana's Place", paidMonths: 0 },
  { name: "Bruno's Studio", paidMonths: 1 },
  { name: "Carla's Cuts", paidMonths: 2 },
];
