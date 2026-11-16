// UNISWAP, READ WITH NO KEY AND NO SDK: what paying in another token would cost, from the pools of Uniswap v4 on the recorded network, and whether the router
// could take that payment at all. Everything here is a READ: the recorded V4Quoter is called (an eth_call that changes nothing and sends nothing), and the
// pools' own storage is read through the PoolManager. No transaction is built anywhere in this file.
//
// A PRICE, NEVER A PAYMENT. Two facts keep these words honest, and both were read from the chain on 2026-11-15:
//   1. The recorded test router has no swap venue: `swapExecutor()` reverts on it, so it cannot swap-and-pay. This kit's calls table therefore has no such call.
//   2. A pool on a test network is whatever someone left there. At the block the tests use, the pools' prices were 5.8% and 7.5% away from Chainlink's for one dollar,
//      and the pool that looked cheapest said ETH was worth $3,555. So a pool is used only when it agrees with Chainlink, and a price that cannot be checked against a
//      second source is shown but never trusted.
//
// The depth of a pool matters as much as its price: at that block $1 cost 0.00052 ETH in the 0.05% pool and $10 cost 0.045 ETH (about eight times the oracle's price),
// because the pool held almost nothing. The check always asks for the amount that is being paid.

import { BaseError, ContractFunctionRevertedError, ContractFunctionZeroDataError, encodeAbiParameters, keccak256, parseAbi, type Address, type Hex } from "viem";
import { ageWords, judge, readFeed, type Feed, type FeedReader } from "./feeds";
import { formatUnits, formatUsd } from "./money";
import type { UniswapChainRecord } from "./record";

/** The read a check needs. A viem public client satisfies this (cast at the call site). */
export type UniReader = { readContract(args: { address: Address; abi: readonly unknown[]; functionName: string; args?: readonly unknown[] }): Promise<unknown> };

/** v4 names the network's own coin by the zero address. */
export const NATIVE: Address = "0x0000000000000000000000000000000000000000";

export type PoolKey = { currency0: Address; currency1: Address; fee: number; tickSpacing: number; hooks: Address };
export type Shape = { fee: number; tickSpacing: number };

/** The four pool shapes Uniswap's own interface creates (fee in hundredths of a basis point, and the tick spacing that goes with it). A pool of another shape is not looked for. */
export const STANDARD_SHAPES: readonly Shape[] = [
  { fee: 100, tickSpacing: 1 },
  { fee: 500, tickSpacing: 10 },
  { fee: 3000, tickSpacing: 60 },
  { fee: 10000, tickSpacing: 200 },
];

/** A pool's identity: the hash of its key (v4-core `PoolIdLibrary.toId`: keccak256 of the five fields, each padded to a word). */
export const poolId = (key: PoolKey): Hex =>
  keccak256(encodeAbiParameters([{ type: "address" }, { type: "address" }, { type: "uint24" }, { type: "int24" }, { type: "address" }], [key.currency0, key.currency1, key.fee, key.tickSpacing, key.hooks]));

/** v4 sorts a pair by address, the lower one first. */
export const sortedPair = (a: Address, b: Address): readonly [Address, Address] => (BigInt(a) < BigInt(b) ? [a, b] : [b, a]);

// ---- a pool's state, read from the PoolManager's storage (v4-core `StateLibrary`: the pools mapping is at slot 6; a pool's liquidity is three words after its start)

const POOLS_SLOT = 6n;
const LIQUIDITY_OFFSET = 3n;
const EXTSLOAD_ABI = parseAbi(["function extsload(bytes32 slot) view returns (bytes32)"]);

const word = (n: bigint): Hex => `0x${n.toString(16).padStart(64, "0")}`;
/** The first storage word of a pool: where its price and fees are packed. */
export const stateSlot = (id: Hex): Hex => keccak256(encodeAbiParameters([{ type: "bytes32" }, { type: "uint256" }], [id, POOLS_SLOT]));
export const liquiditySlot = (id: Hex): Hex => word(BigInt(stateSlot(id)) + LIQUIDITY_OFFSET);

export type Slot0 = { sqrtPriceX96: bigint; tick: number; protocolFee: number; lpFee: number };
/** The packed first word of a pool: price (160 bits), tick (24, signed), protocol fee (24) and the pool's own fee (24), from the bottom up. */
export function decodeSlot0(value: Hex): Slot0 {
  const n = BigInt(value);
  let tick = Number((n >> 160n) & 0xffffffn);
  if (tick >= 0x800000) tick -= 0x1000000;
  return { sqrtPriceX96: n & ((1n << 160n) - 1n), tick, protocolFee: Number((n >> 184n) & 0xffffffn), lpFee: Number((n >> 208n) & 0xffffffn) };
}

export type PoolState = Slot0 & { initialized: boolean; liquidity: bigint };
export async function readPoolState(reader: UniReader, poolManager: Address, id: Hex): Promise<PoolState> {
  const [first, depth] = await Promise.all([
    reader.readContract({ address: poolManager, abi: EXTSLOAD_ABI, functionName: "extsload", args: [stateSlot(id)] }),
    reader.readContract({ address: poolManager, abi: EXTSLOAD_ABI, functionName: "extsload", args: [liquiditySlot(id)] }),
  ]);
  const slot0 = decodeSlot0(first as Hex);
  return { ...slot0, initialized: slot0.sqrtPriceX96 !== 0n, liquidity: BigInt(depth as Hex) & ((1n << 128n) - 1n) };
}

// ---- the quote

/**
 * The quoter's function is not marked `view` in Solidity (it runs the swap and reverts with the answer), so it is declared `view` here only so a client will
 * `eth_call` it. It is called, never sent: nothing it does is kept.
 */
const QUOTER_ABI = parseAbi([
  "struct PoolKey { address currency0; address currency1; uint24 fee; int24 tickSpacing; address hooks; }",
  "struct QuoteExactSingleParams { PoolKey poolKey; bool zeroForOne; uint128 exactAmount; bytes hookData; }",
  "function quoteExactOutputSingle(QuoteExactSingleParams params) view returns (uint256 amountIn, uint256 gasEstimate)",
]);

/** A read that was refused by the contract (a revert), as opposed to one that never got an answer (a network failure). */
export function isRevert(error: unknown): boolean {
  if (error instanceof BaseError && error.walk((e) => e instanceof ContractFunctionRevertedError || e instanceof ContractFunctionZeroDataError) !== null) return true;
  const text = error instanceof Error ? `${error.name} ${error.message}` : String(error);
  return /revert|returned no data/i.test(text);
}
const firstLine = (error: unknown, fallback: string): string => (error instanceof Error ? (error.message.split("\n")[0] ?? fallback) : fallback);

export type Quoted = { status: "quoted"; shape: Shape; id: Hex; liquidity: bigint; amountIn: bigint; gas: bigint; /** From the oracle's fair input, in basis points, fee left out: negative is cheaper than the oracle. Null when there is no oracle. */ deviationBps: number | null };
export type PoolQuote =
  | Quoted
  | { status: "no-pool"; shape: Shape; id: Hex }
  | { status: "no-liquidity"; shape: Shape; id: Hex }
  | { status: "too-thin"; shape: Shape; id: Hex; liquidity: bigint }
  | { status: "unread"; shape: Shape; id: Hex; reason: string };

// ---- the second opinion

export type OracleReading = { answer: bigint; decimals: number; ageS: number };
export type OracleResult = { ok: true; reading: OracleReading } | { ok: false; reason: string };

/** A fresh Chainlink answer, or the reason there is none. A late or unusable price is not a second opinion. */
export async function readOracle(reader: FeedReader, feed: Feed, nowS: number): Promise<OracleResult> {
  try {
    const reading = await readFeed(reader, feed.address);
    const verdict = judge(feed, reading, nowS);
    if (verdict.state !== "fresh") return { ok: false, reason: `${feed.pair} is ${verdict.state === "stale" ? "late" : "unusable"}: ${verdict.reason ?? "no reason given"}` };
    return { ok: true, reading: { answer: reading.answer, decimals: reading.decimals, ageS: verdict.ageS } };
  } catch (error) {
    return { ok: false, reason: `${feed.pair} could not be read: ${firstLine(error, "the read failed")}` };
  }
}

/** How far a pool's price may be from the oracle's before it is not used: the oracle moves only when its price moves half a percent, and a pool's fee is separate, so two percent. */
export const MAX_DEVIATION_BPS = 200;
/** One dollar of USDC (6 decimals): the amount the dashboard's check asks about. */
export const REFERENCE_USD = 1_000_000n;

/** What `usdOut` of USDC (with `usdDecimals`) is worth in the input token, at the oracle's price: `usdOut * 10^(inputDecimals + oracleDecimals - usdDecimals) / answer`. */
export function fairInput(usdOut: bigint, usdDecimals: number, oracle: OracleReading, inputDecimals = 18): bigint {
  return (usdOut * 10n ** BigInt(inputDecimals + oracle.decimals - usdDecimals)) / oracle.answer;
}

/** How far the input a pool asked for is from the fair input, in basis points, once the pool's own fee is taken out (an exact-output quote includes it). Negative is cheaper. */
export function deviationBps(amountIn: bigint, fairIn: bigint, fee: number): number {
  const ratio = (amountIn * 10_000n * 1_000_000n) / (fairIn * (1_000_000n + BigInt(fee)));
  return Number(ratio) - 10_000;
}

export type Verdict = "agrees" | "disagrees" | "no-pool" | "no-oracle" | "unread";
export type PriceCheck = { usdOut: bigint; pools: PoolQuote[]; fairIn: bigint | null; oracle: OracleResult; best: Quoted | null; verdict: Verdict };

/**
 * What it costs, in the network's own coin, to have exactly `usdOut` of USDC delivered, asked of each standard pool in turn. A pool that does not exist, holds
 * nothing, cannot give that much, or could not be read says which, and is never skipped quietly. The cheapest pool that agrees with the oracle is `best`; when none
 * agrees there is no best, and when there is no oracle nothing is trusted.
 */
export async function priceCheck(args: { reader: UniReader; record: Pick<UniswapChainRecord, "poolManager" | "v4Quoter">; usdc: Address; usdDecimals: number; usdOut: bigint; oracle: OracleResult; shapes?: readonly Shape[] }): Promise<PriceCheck> {
  const { reader, record, usdc, usdDecimals, usdOut, oracle } = args;
  const quoter = record.v4Quoter;
  const [currency0, currency1] = sortedPair(NATIVE, usdc);
  const zeroForOne = currency0 === NATIVE; // paying the coin, receiving USDC

  const one = async (shape: Shape): Promise<PoolQuote> => {
    const key: PoolKey = { currency0, currency1, fee: shape.fee, tickSpacing: shape.tickSpacing, hooks: NATIVE };
    const id = poolId(key);
    let state: PoolState;
    try {
      state = await readPoolState(reader, record.poolManager.address, id);
    } catch (error) {
      return { status: "unread", shape, id, reason: firstLine(error, "the pool could not be read") };
    }
    if (!state.initialized) return { status: "no-pool", shape, id };
    if (state.liquidity === 0n) return { status: "no-liquidity", shape, id };
    if (!quoter) return { status: "unread", shape, id, reason: "No quoter is recorded for this network." };
    try {
      const answer = (await reader.readContract({ address: quoter.address, abi: QUOTER_ABI, functionName: "quoteExactOutputSingle", args: [{ poolKey: key, zeroForOne, exactAmount: usdOut, hookData: "0x" }] })) as readonly [bigint, bigint];
      const [amountIn, gas] = answer;
      return { status: "quoted", shape, id, liquidity: state.liquidity, amountIn, gas, deviationBps: null };
    } catch (error) {
      return isRevert(error) ? { status: "too-thin", shape, id, liquidity: state.liquidity } : { status: "unread", shape, id, reason: firstLine(error, "the quote could not be read") };
    }
  };

  const pools = await Promise.all((args.shapes ?? STANDARD_SHAPES).map(one));
  return assemble({ usdOut, usdDecimals, oracle, pools });
}

/**
 * What each pool said, judged against the oracle: every quoted pool gets its distance from the fair price, and the whole gets its verdict. This is the one rule, used by the check that
 * reads the chain and by anything that builds an example of one, so an example can never show a verdict the rule would not give.
 */
export function assemble(args: { usdOut: bigint; usdDecimals: number; oracle: OracleResult; pools: readonly PoolQuote[] }): PriceCheck {
  const { usdOut, usdDecimals, oracle } = args;
  const fairIn = oracle.ok ? fairInput(usdOut, usdDecimals, oracle.reading) : null;
  const pools = args.pools.map((p): PoolQuote => (p.status === "quoted" ? { ...p, deviationBps: fairIn === null || fairIn === 0n ? null : deviationBps(p.amountIn, fairIn, p.shape.fee) } : p));
  const quoted = pools.filter((p): p is Quoted => p.status === "quoted");
  // Nothing could be read at all: that is not "there is no pool", and a page must not say it is.
  if (pools.length > 0 && pools.every((p) => p.status === "unread")) return { usdOut, pools, fairIn, oracle, best: null, verdict: "unread" };
  if (quoted.length === 0) return { usdOut, pools, fairIn, oracle, best: null, verdict: "no-pool" };
  if (!oracle.ok) return { usdOut, pools, fairIn, oracle, best: null, verdict: "no-oracle" };
  const agreeing = quoted.filter((p) => p.deviationBps !== null && Math.abs(p.deviationBps) <= MAX_DEVIATION_BPS);
  if (agreeing.length === 0) return { usdOut, pools, fairIn, oracle, best: null, verdict: "disagrees" };
  const best = agreeing.reduce((a, b) => (b.amountIn < a.amountIn ? b : a));
  return { usdOut, pools, fairIn, oracle, best, verdict: "agrees" };
}

// ---- could the router take the payment?

const VENUE_ABI = parseAbi(["function swapExecutor() view returns (address)"]);
export type SwapVenue = { status: "available"; executor: Address } | { status: "none" } | { status: "unknown"; reason: string };

/** Does the router have a swap venue (an executor it swaps through)? A router without the function, or with it set to nothing, cannot swap-and-pay; a read that got no answer says so and is not "none". */
export async function readSwapVenue(reader: UniReader, router: Address): Promise<SwapVenue> {
  try {
    const executor = (await reader.readContract({ address: router, abi: VENUE_ABI, functionName: "swapExecutor" })) as Address;
    return BigInt(executor) === 0n ? { status: "none" } : { status: "available", executor };
  } catch (error) {
    return isRevert(error) ? { status: "none" } : { status: "unknown", reason: firstLine(error, "the router could not be read") };
  }
}

// ---- the words

/** A fee in hundredths of a basis point as a person reads it: 500 is "0.05%", 3000 is "0.3%", 10000 is "1%". */
export const feeText = (fee: number): string => `${fee / 10_000}%`;
/** An amount of the network's coin with enough digits to read: eight places under a thousandth, six above. */
export const coinText = (wei: bigint, symbol = "ETH"): string => `${formatUnits(wei, 18, wei < 10n ** 15n ? 8 : 6)} ${symbol}`;
const percentText = (bps: number): string => `${(Math.abs(bps) / 100).toFixed(1)}%`;
/** "5.8% less than" / "7.5% more than" (what the pool asks, set against what Chainlink's price implies); under five basis points is "about the same as", not "0.0% more than". */
export const deviationWords = (bps: number): string => (Math.abs(bps) < 5 ? "about the same as" : `${percentText(bps)} ${bps < 0 ? "less" : "more"} than`);

/** One pool's line, with a short tag a page can print as a chip (a word as well as a tone, never colour alone). */
export type Row = { fee: number; tag: "Used" | "Agrees" | "Apart" | "Unchecked" | "No pool" | "Empty" | "Too thin" | "Not read"; tone: "ok" | "unknown" | "muted"; text: string };
export type Described = { headline: string; lines: string[]; rows: Row[] };

/** A sentence ends in one full stop: a reason read from somewhere may already end in one. */
const stop = (text: string): string => (text.endsWith(".") ? text : `${text}.`);

/** The check as sentences a page can print. Every pool that was asked about has a line; none is left out. */
export function describePriceCheck(check: PriceCheck, symbol = "ETH"): Described {
  const usd = formatUsd(check.usdOut, 6);
  const tolerance = `${MAX_DEVIATION_BPS / 100}%`;
  const rows = check.pools.map((pool): Row => {
    const name = `${feeText(pool.shape.fee)} pool`;
    const fee = pool.shape.fee;
    switch (pool.status) {
      case "quoted": {
        const cost = `${usd} costs ${coinText(pool.amountIn, symbol)}`;
        if (pool.deviationBps === null) return { fee, tag: "Unchecked", tone: "unknown", text: `${name}: ${cost}. There is no second price to check it against.` };
        const apart = `${cost}, ${deviationWords(pool.deviationBps)} Chainlink's price implies.`;
        if (Math.abs(pool.deviationBps) > MAX_DEVIATION_BPS) return { fee, tag: "Apart", tone: "unknown", text: `${name}: ${apart} Not used: more than ${tolerance} apart.` };
        return { fee, tag: check.best === pool ? "Used" : "Agrees", tone: "ok", text: `${name}: ${apart}` };
      }
      case "no-pool":
        return { fee, tag: "No pool", tone: "muted", text: `${name}: there is no pool of this shape.` };
      case "no-liquidity":
        return { fee, tag: "Empty", tone: "muted", text: `${name}: it exists and holds no liquidity.` };
      case "too-thin":
        return { fee, tag: "Too thin", tone: "muted", text: `${name}: it cannot give ${usd}; it holds too little.` };
      case "unread":
        return { fee, tag: "Not read", tone: "unknown", text: `${name}: not read (${pool.reason.replace(/\.$/, "")}).` };
    }
  });
  let headline: string;
  switch (check.verdict) {
    case "agrees":
      headline = `Uniswap and Chainlink agree within ${tolerance}: ${usd} costs ${coinText((check.best as Quoted).amountIn, symbol)} in the ${feeText((check.best as Quoted).shape.fee)} pool.`;
      break;
    case "disagrees":
      headline = `Uniswap's pools and Chainlink are more than ${tolerance} apart, so no pool is used to price ${usd}.`;
      break;
    case "no-oracle":
      headline = stop(`Uniswap's prices are shown but not trusted${check.oracle.ok ? "" : `: ${check.oracle.reason}`}`);
      break;
    case "no-pool":
      headline = `No Uniswap pool can give ${usd} right now.`;
      break;
    case "unread":
      headline = stop(`Uniswap could not be read: ${(check.pools.find((p) => p.status === "unread") as Extract<PoolQuote, { status: "unread" }> | undefined)?.reason ?? "no answer"}`);
      break;
  }
  return { headline, lines: rows.map((r) => r.text), rows };
}

export const venueWords = (venue: SwapVenue): string =>
  venue.status === "available"
    ? "The router has a swap venue, so paying with another token is possible on this network."
    : venue.status === "none"
      ? "Paying with this price would need a router with a swap venue, and the recorded router has none (swapExecutor() is not there), so a price is all this kit can show."
      : `Whether the router has a swap venue could not be read (${venue.reason}).`;

/** How old the oracle's answer was, for the line that says what the price was checked against. */
export const oracleWords = (oracle: OracleResult): string => (oracle.ok ? `Chainlink ETH / USD, updated ${ageWords(oracle.reading.ageS)}` : oracle.reason);
