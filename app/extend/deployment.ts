// THE MANDATE RECORD these pages read: deployment.json, key "mandate": the hook, its price source and its pools on Unichain Sepolia, each
// address read back from the chain before it was written there. A copy whose record says deployed false shows the not-deployed state and
// sample numbers marked Sample. A page claims a live number only after a read of the chain ran (extend/lens.ts), never because the record says deployed.

import { getAddress, isAddress, type Address, type Hex } from "viem";
import raw from "../deployment.json";

import mains from "./main-networks.json";
import { currentNet, type NetKey } from "./net";

export type Network = { chainId: number; chainName: string; rpcUrls: readonly string[]; explorer: string; nativeCurrency: { name: string; symbol: string; decimals: number } };

/** Each network these pages can use, written once: the wallet is asked to add it if it does not know it (never Ethereum), and the reads use
 *  the addresses in turn. Unichain Sepolia's two were checked to answer eth_chainId 0x515 on 2026-11-20. Public values, no key. */
export const NETWORKS: Record<NetKey, Network> = {
  test: {
    chainId: 1301,
    chainName: "Unichain Sepolia",
    rpcUrls: ["https://sepolia.unichain.org", "https://unichain-sepolia-rpc.publicnode.com"],
    explorer: "https://sepolia.uniscan.xyz",
    nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
  },
  base: {
    chainId: 8453,
    chainName: "Base",
    rpcUrls: ["https://mainnet.base.org", "https://base-rpc.publicnode.com"],
    explorer: "https://basescan.org",
    nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
  },
  unichain: {
    chainId: 130,
    chainName: "Unichain",
    rpcUrls: ["https://mainnet.unichain.org", "https://unichain-rpc.publicnode.com"],
    explorer: "https://uniscan.xyz",
    nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
  },
  ethereum: {
    chainId: 1,
    chainName: "Ethereum",
    rpcUrls: ["https://ethereum-rpc.publicnode.com", "https://eth.drpc.org"],
    explorer: "https://etherscan.io",
    nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
  },
  ink: {
    chainId: 57073,
    chainName: "Ink",
    rpcUrls: ["https://rpc-gel.inkonchain.com", "https://rpc-qnd.inkonchain.com"],
    explorer: "https://explorer.inkonchain.com",
    nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
  },
};
/** The network switch's pick for this page load (extend/net.ts): "test" unless this load's address names a main network (?net=). */
export const NET: NetKey = currentNet();
/** The network these pages use on this load. */
export const NETWORK: Network = NETWORKS[NET];
/** The test networks, each named: Unichain Sepolia 1301 (the switch's "test"), Sepolia 11155111 and Robinhood Chain testnet 46630 (the lend
 *  page), Base Sepolia 84532. */
export const TEST_CHAINS: readonly number[] = [1301, 11155111, 46630, 84532];
/** True only for a named test network: only there do the pages say "test coins", "of no value" or link to a faucet. Any other chain,
 *  known or not, is real money (the safe side: a needless warning, never real money called a test coin). */
export const isTestChain = (chainId: number): boolean => TEST_CHAINS.includes(chainId);

export type PoolKey = { currency0: Address; currency1: Address; fee: number; tickSpacing: number; hooks: Address };
/** One pool of the record. `note` is shown with it wherever it can be picked (for a pool of demo coins, who holds them). */
export type PoolEntry = { id: Hex; label: string; note: string | null; key: Omit<PoolKey, "hooks"> };
/** One collection floor pool the floor sale may sell from: NFTX's own v4 pool (its hook, not ours), the floor token against flETH. */
export type FloorPool = { label: string; key: PoolKey };
export type MandateRecord = {
  chainId: number;
  chainName: string;
  deployed: boolean;
  poolManager: Address | null;
  hook: Address | null;
  lens: Address | null;
  priceSource: Address | null;
  /** v4-core's PoolSwapTest router (not ours): the one swap the money page may send, to put the pool's price back at Chainlink's before a
   *  join (extend/restore.ts). Null: the page never swaps, and a pool too far from Chainlink's price waits for it. */
  swapRouter: Address | null;
  mask: string;
  pools: PoolEntry[];
  /** Part R (file 08), each its own contract beside the hook, null where this network has none yet. A page shows a part only when its
   *  contract is named here AND the record checks of extend/record.ts passed on a read of the chain. */
  humanCheck: Address | null;
  badges: Address | null;
  /** True where the badges are a TEST list kept by hand (script/utils/TestBadges.sol), not World ID: the pages say so beside Verify. */
  badgesTest: boolean;
  pot: Address | null;
  /** `draw` is true only where the jar was deployed with a VRF coordinator (the daily draw); false: tips and donations only. */
  tipJar: { address: Address; draw: boolean } | null;
  floorToDollars: Address | null;
  /** The floor pools the floor sale offers, read from NFTX's hook at stage 2; none before. Named only beside floorToDollars. */
  floorPools: FloorPool[];
  /** PrivateSwap (file 08 part S), beside the hook: sealed swaps for World-verified people. Null until a deploy is read back on chain. THE flag the
   *  pages and the access0x1.com animations read: private swaps are open only when this is not null AND the contract's hook() reads back as `hook`
   *  (extend/screens/private.tsx, `deskCheck`). */
  privateSwap: Address | null;
};

/** The record's part R names, in the order the record checks read them. */
export const PART_R = ["humanCheck", "badges", "pot", "tipJar", "floorToDollars"] as const;
export type PartRName = (typeof PART_R)[number];

const jarOrNull = (value: unknown): { address: Address; draw: boolean } | null => {
  if (value === null || value === undefined) return null;
  const j = value as { address?: unknown; draw?: unknown };
  if (typeof j !== "object" || typeof j.draw !== "boolean") throw new Error("deployment.json mandate.tipJar needs an address and draw true or false");
  const address = addressOrNull(j.address, "tipJar.address");
  if (!address) throw new Error("deployment.json mandate.tipJar needs an address and draw true or false");
  return { address, draw: j.draw };
};

const addressOrNull = (value: unknown, name: string, record = "mandate"): Address | null => {
  if (value === null || value === undefined) return null;
  if (typeof value !== "string" || !isAddress(value)) throw new Error(`deployment.json ${record}.${name} is not an address`);
  return getAddress(value);
};

/** A floor pool: a label and the full v4 key, every field present and whole. */
const floorPoolOf = (value: unknown, i: number): FloorPool => {
  const e = value as { label?: unknown; key?: Record<string, unknown> };
  const k = e?.key;
  const at = `floorPools[${i}]`;
  if (typeof e?.label !== "string" || !e.label.trim() || !k) throw new Error(`deployment.json mandate.${at} needs a label and a key`);
  const whole = (v: unknown, name: string): number => {
    if (typeof v !== "number" || !Number.isInteger(v)) throw new Error(`deployment.json mandate.${at}.key.${name} is not a whole number`);
    return v;
  };
  const named = (v: unknown, name: string): Address => {
    const a = addressOrNull(v, `${at}.key.${name}`);
    if (!a) throw new Error(`deployment.json mandate.${at}.key.${name} is missing`);
    return a;
  };
  return {
    label: e.label.trim(),
    key: {
      currency0: named(k.currency0, "currency0"),
      currency1: named(k.currency1, "currency1"),
      fee: whole(k.fee, "fee"),
      tickSpacing: whole(k.tickSpacing, "tickSpacing"),
      hooks: named(k.hooks, "hooks"),
    },
  };
};

/** Reads and checks the record. A wrong shape is an error, never a guess. */
export function parseRecord(value: unknown): MandateRecord {
  const m = (value as { mandate?: Record<string, unknown> })?.mandate;
  if (!m) throw new Error("deployment.json has no mandate record");
  const net = Object.values(NETWORKS).find((n) => n.chainId === m.chainId);
  if (!net) throw new Error("these pages are built for Unichain Sepolia (1301), Base (8453), Unichain (130), Ethereum (1) and Ink (57073) only");
  const pools = Array.isArray(m.pools) ? m.pools : [];
  const rec: MandateRecord = {
    chainId: net.chainId,
    chainName: String(m.chainName ?? net.chainName),
    deployed: m.deployed === true,
    poolManager: addressOrNull(m.poolManager, "poolManager"),
    hook: addressOrNull(m.hook, "hook"),
    lens: addressOrNull(m.lens, "lens"),
    priceSource: addressOrNull(m.priceSource, "priceSource"),
    swapRouter: addressOrNull(m.swapRouter, "swapRouter"),
    mask: String(m.mask ?? "0x28C8"),
    pools: pools.map((p, i) => {
      const e = p as { id?: unknown; label?: unknown; note?: unknown; key?: Record<string, unknown> };
      if (typeof e.id !== "string" || !/^0x[0-9a-fA-F]{64}$/.test(e.id) || !e.key) throw new Error(`deployment.json mandate.pools[${i}] needs an id and a key`);
      return {
        id: e.id as Hex,
        label: String(e.label ?? `Pool ${i + 1}`),
        note: typeof e.note === "string" && e.note.trim() ? e.note.trim() : null,
        key: {
          currency0: addressOrNull(e.key.currency0, `pools[${i}].key.currency0`) as Address,
          currency1: addressOrNull(e.key.currency1, `pools[${i}].key.currency1`) as Address,
          fee: Number(e.key.fee),
          tickSpacing: Number(e.key.tickSpacing),
        },
      };
    }),
    humanCheck: addressOrNull(m.humanCheck, "humanCheck"),
    badges: addressOrNull(m.badges, "badges"),
    badgesTest: m.badgesTest === true,
    pot: addressOrNull(m.pot, "pot"),
    tipJar: jarOrNull(m.tipJar),
    floorToDollars: addressOrNull(m.floorToDollars, "floorToDollars"),
    floorPools: (Array.isArray(m.floorPools) ? m.floorPools : []).map(floorPoolOf),
    privateSwap: addressOrNull(m.privateSwap, "privateSwap"),
  };
  if (rec.privateSwap && !rec.hook) throw new Error("deployment.json names a privateSwap but no hook");
  // A part R contract only means something beside a hook: a record naming one without a hook is a wrong shape, not a page to draw.
  if (!rec.hook && PART_R.some((n) => rec[n] !== null)) throw new Error("deployment.json names a part R contract but no hook");
  // Floor pools are what the floor sale sells from: listed without the floor sale, they mean nothing.
  if (rec.floorPools.length > 0 && !rec.floorToDollars) throw new Error("deployment.json lists floor pools but no floorToDollars");
  return rec;
}

/** The record of one network: the test kit from deployment.json, a main network's from main-networks.json (extend/scripts/build-networks.mjs). */
/** The network of a chain id among the four the switch offers, or null. */
export const networkOfChain = (chainId: number): Network | null => Object.values(NETWORKS).find((n) => n.chainId === chainId) ?? null;
export const recordFor = (net: NetKey): MandateRecord => (net === "test" ? parseRecord(raw) : parseRecord({ mandate: (mains as Record<string, unknown>)[net] }));

export const mandate = recordFor(NET);

/** True only when the record names everything a read needs. Even then a page says "live" only after its read returned. */
export const readable = (rec: MandateRecord): boolean => rec.deployed && rec.hook !== null && rec.poolManager !== null;

export const fullKey = (rec: MandateRecord, key: Omit<PoolKey, "hooks">): PoolKey => {
  if (!rec.hook) throw new Error("The hook is not deployed yet: there is no pool key to use.");
  return { ...key, hooks: rec.hook };
};

// ---- Robinhood Chain: Join with a Stock Token ----
// The money page's Stock Token step runs on its own network, Robinhood Chain (4663), against the record's `stocks` block: Mandate's hook
// there, its StockGate (the door that routes a Stock Token to the coin a pool needs and joins), the pools and the coins the gate lists.
// It never mixes with the Unichain Sepolia record above: its reads use their own client (lens.ts stockClient) and its calls their own
// check (calls.ts assertStockCall). A fork build replaces the block with MANDATE_STOCKS (next.config.ts reads MANDATE_STOCKS_FILE).

/** Robinhood Chain's public values (eth_chainId 0x1237 and eth_simulateV1 answered on the RPC, 2026-11-22). Public values, no key. */
export const STOCK_NETWORK = {
  chainId: 4663,
  chainName: "Robinhood Chain",
  rpcUrls: ["https://rpc.mainnet.chain.robinhood.com"],
  explorer: "https://robinhoodchain.blockscout.com",
  nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
} as const;

/** Robinhood's page on who may hold Stock Tokens. Until the page has an eligibility check, it says so beside the step. */
export const STOCK_ELIGIBILITY = "https://docs.robinhood.com/rhj";

export type StockRecord = {
  chainId: 4663;
  chainName: string;
  deployed: boolean;
  hook: Address | null;
  /** StockGate: the hook's price source on Robinhood Chain and the door ENTER goes through. */
  gate: Address | null;
  pools: PoolEntry[];
  /** The coins the step offers, as candidates: a coin counts only when the gate's own table answers for it (lens.ts stockOfferOf). The
   *  zero address is native ETH. */
  coins: Address[];
};

const poolsOf = (list: unknown, at: string): PoolEntry[] =>
  (Array.isArray(list) ? list : []).map((p, i) => {
    const e = p as { id?: unknown; label?: unknown; note?: unknown; key?: Record<string, unknown> };
    if (typeof e.id !== "string" || !/^0x[0-9a-fA-F]{64}$/.test(e.id) || !e.key) throw new Error(`deployment.json ${at}[${i}] needs an id and a key`);
    const named = (v: unknown, n: string): Address => {
      const a = addressOrNull(v, `${at}[${i}].key.${n}`);
      if (!a) throw new Error(`deployment.json ${at}[${i}].key.${n} is missing`);
      return a;
    };
    const whole = (v: unknown, n: string): number => {
      if (typeof v !== "number" || !Number.isInteger(v)) throw new Error(`deployment.json ${at}[${i}].key.${n} is not a whole number`);
      return v;
    };
    return {
      id: e.id as Hex,
      label: String(e.label ?? `Pool ${i + 1}`),
      note: typeof e.note === "string" && e.note.trim() ? e.note.trim() : null,
      key: { currency0: named(e.key.currency0, "currency0"), currency1: named(e.key.currency1, "currency1"), fee: whole(e.key.fee, "fee"), tickSpacing: whole(e.key.tickSpacing, "tickSpacing") },
    };
  });

/** Reads and checks the stocks block. A wrong shape is an error; a missing block is "not deployed". Deployed needs a hook, a gate and a pool. */
export function parseStocks(value: unknown): StockRecord {
  const s = value as Record<string, unknown> | null | undefined;
  if (!s) return { chainId: 4663, chainName: STOCK_NETWORK.chainName, deployed: false, hook: null, gate: null, pools: [], coins: [] };
  if (s.chainId !== 4663) throw new Error("the stocks block is for Robinhood Chain (chain 4663) only");
  const rec: StockRecord = {
    chainId: 4663,
    chainName: String(s.chainName ?? STOCK_NETWORK.chainName),
    deployed: s.deployed === true,
    hook: addressOrNull(s.hook, "stocks.hook"),
    gate: addressOrNull(s.gate, "stocks.gate"),
    pools: poolsOf(s.pools, "mandate.stocks.pools"),
    coins: (Array.isArray(s.coins) ? s.coins : []).map((c, i) => {
      const a = addressOrNull(c, `stocks.coins[${i}]`);
      // the zero address is the chain's own ETH (v4's native currency): it is paid in as the call's value, never approved
      if (!a) throw new Error(`deployment.json mandate.stocks.coins[${i}] is not an address`);
      return a;
    }),
  };
  if (rec.deployed && (!rec.hook || !rec.gate || rec.pools.length === 0)) throw new Error("deployment.json says the stocks block is deployed but names no hook, gate or pool");
  for (const p of rec.pools) {
    if (p.key.currency0 === "0x0000000000000000000000000000000000000000") throw new Error("a Stock Token pool is two tokens: StockGate refuses a pool of native ETH");
  }
  return rec;
}

/** The fork build's block (MANDATE_STOCKS, a JSON string written at build time), else the one in deployment.json. */
const stocksSource = (): unknown => {
  const fork = process.env.MANDATE_STOCKS;
  if (fork && fork.trim()) return JSON.parse(fork);
  return (raw as { mandate?: { stocks?: unknown } }).mandate?.stocks;
};
export const stocks = parseStocks(stocksSource());
export const stocksReadable = (rec: StockRecord): boolean => rec.deployed && rec.hook !== null && rec.gate !== null;
export const stockKey = (rec: StockRecord, key: Omit<PoolKey, "hooks">): PoolKey => {
  if (!rec.hook) throw new Error("The hook is not on Robinhood Chain yet: there is no pool key to use.");
  return { ...key, hooks: rec.hook };
};

// ---- Robinhood Chain: borrow dollars against a stock (Morpho Blue) ----
// The Borrow page lends nothing of ours: it is a door to Morpho Blue's own markets on chain 4663, the ones that lend USDG against a Stock
// Token Mandate lists. script/borrow.py reads them from Morpho's CreateMarket events and market() at one block and writes the block
// mandate.stocks.borrow, only the markets with at least `minOffer` USDG left to borrow. Every call the page builds goes to `morpho` and names
// one of these markets exactly (calls.ts assertBorrowCall); the numbers shown are read again from the chain when the page opens (lens.ts).

export type BorrowMarket = {
  id: Hex;
  loanToken: Address;
  collateralToken: Address;
  oracle: Address;
  irm: Address;
  /** Morpho's liquidation loan-to-value, scaled by 1e18: a loan above this share of what the stock is worth can be liquidated. */
  lltv: bigint;
  symbol: string;
  tokenDecimals: number;
};
export type BorrowRecord = { chainId: 4663; block: bigint; morpho: Address | null; loanToken: Address | null; minOffer: bigint; markets: BorrowMarket[] };

/** Reads and checks the borrow block. A wrong shape is an error; a missing block is no market. */
export function parseBorrow(value: unknown): BorrowRecord {
  const b = value as Record<string, unknown> | null | undefined;
  if (!b) return { chainId: 4663, block: 0n, morpho: null, loanToken: null, minOffer: 0n, markets: [] };
  if (b.chainId !== 4663) throw new Error("the borrow block is for Robinhood Chain (chain 4663) only");
  const morpho = addressOrNull(b.morpho, "stocks.borrow.morpho");
  const loanToken = addressOrNull(b.loanToken, "stocks.borrow.loanToken");
  const markets = (Array.isArray(b.markets) ? b.markets : []).map((m, i): BorrowMarket => {
    const e = m as Record<string, unknown>;
    const at = `mandate.stocks.borrow.markets[${i}]`;
    const named = (v: unknown, n: string): Address => {
      const a = addressOrNull(v, `${at}.${n}`);
      if (!a) throw new Error(`deployment.json ${at}.${n} is missing`);
      return a;
    };
    if (typeof e.id !== "string" || !/^0x[0-9a-fA-F]{64}$/.test(e.id)) throw new Error(`deployment.json ${at}.id is not a market id`);
    const lltv = BigInt(String(e.lltv));
    if (lltv <= 0n || lltv >= 10n ** 18n) throw new Error(`deployment.json ${at}.lltv is not between 0 and 1e18`);
    if (typeof e.tokenDecimals !== "number" || !Number.isInteger(e.tokenDecimals)) throw new Error(`deployment.json ${at}.tokenDecimals is not a whole number`);
    const market: BorrowMarket = {
      id: e.id as Hex,
      loanToken: named(e.loanToken, "loanToken"),
      collateralToken: named(e.collateralToken, "collateralToken"),
      oracle: named(e.oracle, "oracle"),
      irm: named(e.irm, "irm"),
      lltv,
      symbol: String(e.symbol ?? ""),
      tokenDecimals: e.tokenDecimals,
    };
    if (loanToken && market.loanToken !== loanToken) throw new Error(`deployment.json ${at} lends a coin other than the block's loanToken`);
    return market;
  });
  if (markets.length && (!morpho || !loanToken)) throw new Error("deployment.json names borrow markets but no Morpho or loan coin");
  return { chainId: 4663, block: BigInt(String(b.block ?? 0)), morpho, loanToken, minOffer: BigInt(String(b.minOffer ?? 0)), markets };
}
export const borrow = parseBorrow((stocksSource() as { borrow?: unknown } | undefined)?.borrow);

// ---- Ethereum: the daily draw (plan 08 R4, gate G-D4) ----
// Chainlink VRF v2.5 has no Unichain network, so the jar with the daily draw lives on Ethereum (chain 1), and the draw page and its human
// step run there, against deployment.json's own "draw" record (beside "mandate", never inside it): the jar, and once G-D5's sends are read
// back the badges and the human check. It never mixes with the Unichain Sepolia record: its reads use their own client (lens.ts drawClient),
// its calls their own check (calls.ts assertDrawCall), and every send asks the wallet for Ethereum first. A fork build replaces the record
// with MANDATE_DRAW (next.config.ts reads MANDATE_DRAW_FILE).

/** Ethereum's public values: two public reads, no key; the wallet already knows Ethereum, so it is only ever asked to switch to it. */
export const DRAW_NETWORK = {
  chainId: 1,
  chainName: "Ethereum",
  rpcUrls: ["https://ethereum-rpc.publicnode.com", "https://eth.drpc.org"],
  explorer: "https://etherscan.io",
  nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
} as const;

export type DrawRecord = {
  chainId: 1;
  chainName: string;
  /** `draw` is true only where the jar was deployed with a VRF coordinator. Null: no jar on Ethereum in this copy's record. */
  tipJar: { address: Address; draw: boolean } | null;
  /** CredentialSbt and HumanCheck on Ethereum, both or neither: null until the live sends of G-D5 are read back from the chain. */
  badges: Address | null;
  humanCheck: Address | null;
  /** TWENTY-FIFTH REVIEW: the block at which the lead read the owner's Safe batch back from the chain (the jar's human() equal to humanCheck,
   *  its subId() non-zero), written by G-D5; carried exactly as written, so draw-runs.mjs decides on the same value next.config.ts reads
   *  raw (only a positive integer counts as set). Absent today. */
  jarSetAt?: unknown;
};

/** The two addresses the Safe's draw batch names that the draw record does not hold (plan 08 G-D1): the pot on Ethereum (the chain's
 *  record, deployments/1.mandate.json "pot") and the voucher issuer access0x1.com signs with (the same KMS key on every network; named in
 *  docs/ON-CHAIN.md, from the earlier test deployment's record, whose badges the Safe granted it). extend/tests/draw.test.ts holds both to those files. */
export const DRAW_KIT = {
  pot: getAddress("0xaB93895aa49C50977aAe7fddB2780fD74D62F2a9"),
  issuer: getAddress("0x39a5774e0d3f4c9c0b941bb0c1bdb0e11adafd4a"),
} as const;

/** Reads and checks the draw record with the main record's own address rules. A wrong shape is an error; a missing record is "no jar". */
export function parseDraw(value: unknown): DrawRecord {
  const d = value as Record<string, unknown> | null | undefined;
  if (!d) return { chainId: 1, chainName: DRAW_NETWORK.chainName, tipJar: null, badges: null, humanCheck: null };
  if (d.chainId !== 1) throw new Error("the draw record is for Ethereum (chain 1) only");
  const named = (v: unknown, name: string) => addressOrNull(v, name, "draw");
  let tipJar: DrawRecord["tipJar"] = null;
  if (d.tipJar !== null && d.tipJar !== undefined) {
    const j = d.tipJar as { address?: unknown; draw?: unknown };
    if (typeof j !== "object" || typeof j.draw !== "boolean") throw new Error("deployment.json draw.tipJar needs an address and draw true or false");
    const address = named(j.address, "tipJar.address");
    if (!address) throw new Error("deployment.json draw.tipJar needs an address and draw true or false");
    tipJar = { address, draw: j.draw };
  }
  const rec: DrawRecord = {
    chainId: 1,
    chainName: String(d.chainName ?? DRAW_NETWORK.chainName),
    tipJar,
    badges: named(d.badges, "badges"),
    humanCheck: named(d.humanCheck, "humanCheck"),
    ...(d.jarSetAt === undefined ? {} : { jarSetAt: d.jarSetAt }),
  };
  // the check counts the badges: one without the other is half a deploy, not a record to draw from
  if ((rec.badges === null) !== (rec.humanCheck === null)) throw new Error("deployment.json draw names badges and humanCheck together, or neither");
  if (!rec.tipJar && rec.badges) throw new Error("deployment.json draw names a human check but no tip jar");
  return rec;
}

/** The fork build's record (MANDATE_DRAW, a JSON string written at build time), else deployment.json's "draw". */
const drawSource = (): unknown => {
  const fork = process.env.MANDATE_DRAW;
  if (fork && fork.trim()) return JSON.parse(fork);
  return (raw as { draw?: unknown }).draw;
};
export const draw = parseDraw(drawSource());

// ---- The testnets: lend dollars to StockLend, or bring a coin and borrow against it (owner 11-30: "on eth sepolia and Robinhood sepolia we
// should run it e2e on chrome... then if it works e2e then we deploy"). deployment.json "lend" is written by script/lend-record.py from the
// kit's own record and the chain (StockLend's usdg/gate/hook/feeTo read back, each route read from the gate at one block); nothing here is
// typed by hand. Two networks, each its own record: a call checked for one is never sent on the other (calls.ts assertLendCall), and every
// send asks the wallet for that network first (wallet.ts sendLend). A testnet coin has no value; the page says so.

export type LendCoin = { address: Address; symbol: string; decimals: number };
/** A USDG pool of Mandate a person may BRING a token to: the token's side and the pool's key (its hook is the record's hook). */
export type LendPool = { id: Hex; stock: LendCoin; key: Omit<PoolKey, "hooks"> };
export type LendRecord = Network & {
  block: bigint;
  stockLend: Address;
  /** StockStarter, which opens a stock's USDG pool on the hook with its first deposit (Robinhood Chain); null where none is deployed. */
  starter: Address | null;
  lenderPot: Address;
  gate: Address;
  hook: Address;
  /** The most a new position may borrow, in basis points of its value at Chainlink's price (StockLend.openBps). */
  openBps: number;
  /** The oldest a Chainlink price may be, in seconds, to open a position (StockLend.maxAge). */
  maxAge: number;
  usdg: LendCoin;
  /** The coins the gate routes to USDG, the network's own ETH (the zero address) among them: LEND WITH takes any of these. */
  coins: LendCoin[];
  pools: LendPool[];
};

/** Sepolia and Robinhood Chain testnet (test coins), and Robinhood Chain 4663: real money (owner 2026-12-05: "add mainnet to the lend page"). */
const LEND_CHAINS = [11155111, 46630, 4663] as const;
/** The lend networks whose coins are real money. */
export const LEND_REAL: readonly number[] = [4663];

const coinOf = (v: unknown, at: string): LendCoin => {
  const c = v as { address?: unknown; symbol?: unknown; decimals?: unknown } | null;
  if (!c || typeof c !== "object") throw new Error(`deployment.json ${at} is not a coin`);
  const address = addressOrNull(c.address, at, "lend");
  if (!address) throw new Error(`deployment.json ${at} has no address`);
  if (typeof c.symbol !== "string" || !c.symbol.trim()) throw new Error(`deployment.json ${at} has no symbol`);
  if (typeof c.decimals !== "number" || !Number.isInteger(c.decimals) || c.decimals < 0 || c.decimals > 36) throw new Error(`deployment.json ${at} has no decimals`);
  return { address, symbol: c.symbol.trim(), decimals: c.decimals };
};

/** Reads and checks the lend records. A wrong shape is an error; a missing block is no testnet. */
export function parseLend(value: unknown): LendRecord[] {
  if (value === null || value === undefined) return [];
  if (!Array.isArray(value)) throw new Error("deployment.json lend is a list of networks");
  const seen = new Set<number>();
  return value.map((v, i): LendRecord => {
    const n = v as Record<string, unknown>;
    const at = `lend[${i}]`;
    const chainId = n.chainId as number;
    if (!(LEND_CHAINS as readonly number[]).includes(chainId)) throw new Error(`deployment.json ${at} is for chain ${String(n.chainId)}: the Lend page runs on Sepolia (11155111), Robinhood Chain testnet (46630) and Robinhood Chain (4663) only`);
    if (seen.has(chainId)) throw new Error(`deployment.json lend names chain ${chainId} twice`);
    seen.add(chainId);
    const need = (name: string) => {
      const a = addressOrNull(n[name], `${at}.${name}`, "lend");
      if (!a) throw new Error(`deployment.json ${at}.${name} is missing`);
      return a;
    };
    const rpcUrls = Array.isArray(n.rpcUrls) ? n.rpcUrls.filter((u): u is string => typeof u === "string" && u.startsWith("https://")) : [];
    if (!rpcUrls.length) throw new Error(`deployment.json ${at}.rpcUrls needs a public https address`);
    if (typeof n.explorer !== "string" || !n.explorer.startsWith("https://")) throw new Error(`deployment.json ${at}.explorer is not an https address`);
    const usdg = coinOf(n.usdg, `${at}.usdg`);
    const coins = (Array.isArray(n.coins) ? n.coins : []).map((c, j) => coinOf(c, `${at}.coins[${j}]`));
    if (coins.some((c) => c.address === usdg.address)) throw new Error(`deployment.json ${at}.coins lists USDG itself: LEND takes USDG directly`);
    const hook = need("hook");
    const pools = (Array.isArray(n.pools) ? n.pools : []).map((p, j): LendPool => {
      const e = p as { id?: unknown; stock?: unknown; key?: Record<string, unknown> };
      const where = `${at}.pools[${j}]`;
      if (typeof e.id !== "string" || !/^0x[0-9a-f]{64}$/i.test(e.id) || !e.key) throw new Error(`deployment.json ${where} needs an id and a key`);
      const stock = coinOf(e.stock, `${where}.stock`);
      if (stock.address === "0x0000000000000000000000000000000000000000") throw new Error(`deployment.json ${where}: BRING takes a token, never the network's own ETH`);
      const c0 = addressOrNull(e.key.currency0, `${where}.key.currency0`, "lend");
      const c1 = addressOrNull(e.key.currency1, `${where}.key.currency1`, "lend");
      if (!c0 || !c1) throw new Error(`deployment.json ${where}.key needs both currencies`);
      const sides = [c0, c1];
      if (!sides.includes(usdg.address) || !sides.includes(stock.address)) throw new Error(`deployment.json ${where} is not a pool of ${stock.symbol} and USDG`);
      const whole = (x: unknown, k: string) => {
        if (typeof x !== "number" || !Number.isInteger(x)) throw new Error(`deployment.json ${where}.key.${k} is not a whole number`);
        return x;
      };
      return { id: e.id as Hex, stock, key: { currency0: c0, currency1: c1, fee: whole(e.key.fee, "fee"), tickSpacing: whole(e.key.tickSpacing, "tickSpacing") } };
    });
    const bps = n.openBps;
    if (typeof bps !== "number" || !Number.isInteger(bps) || bps <= 0 || bps >= 10_000) throw new Error(`deployment.json ${at}.openBps is not a share in basis points`);
    if (typeof n.maxAge !== "number" || !Number.isInteger(n.maxAge) || n.maxAge <= 0) throw new Error(`deployment.json ${at}.maxAge is not a number of seconds`);
    return {
      chainId,
      chainName: String(n.chainName ?? chainId),
      rpcUrls,
      explorer: n.explorer,
      nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
      block: BigInt(String(n.block ?? 0)),
      stockLend: need("stockLend"),
      starter: n.starter ? addressOrNull(n.starter, `${at}.starter`, "lend") : null,
      lenderPot: need("lenderPot"),
      gate: need("gate"),
      hook,
      openBps: bps,
      maxAge: n.maxAge,
      usdg,
      coins,
      pools,
    };
  });
}

export const lend = parseLend((raw as { lend?: unknown }).lend);
export const lendOn = (chainId: number): LendRecord | null => lend.find((r) => r.chainId === chainId) ?? null;
export const lendKey = (rec: LendRecord, pool: LendPool): PoolKey => ({ ...pool.key, hooks: rec.hook });
