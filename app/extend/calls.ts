// THE ONLY PLACE OUR PAGES BUILD A TRANSACTION, and the check every transaction passes before it reaches a wallet (extend/wallet.ts calls
// assertOurCall again at the last step). It enforces extend/calls.json: the function is listed, the target is the fixed one, no native
// value except a JOIN into a pool whose first coin is the network's own (ETH), which carries exactly its ETH maximum, and a price-restoring
// swap that puts ETH in, which carries exactly its most; an approval is for the exact amount shown with the hook (or, for the coin a restoring
// swap puts in, the record's swap router) as the spender and never for ETH; a swap is only the one extend/restore.ts planned, in this pool,
// exact input, its price limit Chainlink's price; and nothing follows the arguments except an ERC-8021 builder-code suffix
// (sdk/attribution.ts, the repository's own encoder, used as it is). Part R's calls (the pot, the tip jar, the floor sale) go only to the
// contract the record names, only once extend/record.ts's check of them passed on a read of the chain, each with exactly the value its
// contract demands; an approval for one names that contract as the spender, for exactly the amount that call takes of that coin.
// A FLOOR BUY (the floor sale's Buy step) is three calls, each only once that check passed: WRAP, deposit(0) to the floor sale's own flEth()
// read in it, carrying exactly the ETH the buy spends; an approval of exactly that flETH to the record's swap router; and the router's swap
// in a floor pool the record lists, flETH in, exact input of exactly that amount, its price limit 1% past the pool's price at the reading
// the buy was planned from (FloorBuy), and nothing else of a swap passes as a floor buy.

import { decodeFunctionData, encodeFunctionData, getAddress, keccak256, parseAbi, toHex, type Abi, type Address, type Hex } from "viem";
import { appendSuffix, decodeSuffix } from "../../sdk/attribution";
import { MAX_SQRT_PRICE, MIN_SQRT_PRICE } from "./math";
import abiJson from "./mandate.abi.json";
import partrJson from "./partr.abi.json";
import stockJson from "./stock.abi.json";
import table from "./calls.json";
import type { BorrowMarket, BorrowRecord, DrawRecord, LendPool, LendRecord, MandateRecord, PoolKey, StockRecord } from "./deployment";
import type { DrawCheck, PartRCheck } from "./record";

export const MANDATE_ABI = abiJson as Abi;
/** Part R's contracts (file 08), each one's ABI from forge's build through script/agent-file.py, its selectors checked there. */
export const PARTR_ABI = partrJson as unknown as Record<"HumanCheck" | "HumanRebate" | "TipJar" | "FloorToDollars", Abi>;
/** Robinhood Chain's StockGate, from forge's build through script/agent-file.py (extend/stock.abi.json). */
export const STOCK_GATE_ABI = (stockJson as unknown as { StockGate: Abi }).StockGate;
export const ERC20_ABI = parseAbi([
  "function approve(address spender, uint256 amount) returns (bool)",
  "function allowance(address owner, address spender) view returns (uint256)",
  "function balanceOf(address owner) view returns (uint256)",
  "function decimals() view returns (uint8)",
  "function symbol() view returns (string)",
]);
/** NFTX's flETH, as the floor buy meets it: deposit(0) with the ETH as the call's value wraps exactly that ETH, one for one. Its selector
 *  0xb6b55f25 is in flETH's code on Ethereum; on a fork at block 26568317 (2026-12-06) deposit(0) with 0.00005 ETH gave exactly 5e13 flETH
 *  and deposit(1) reverted. */
export const FLETH_ABI = parseAbi(["function deposit(uint256) payable"]);

/** v4-core's PoolSwapTest.swap (lib/uniswap-hooks/lib/v4-core/src/test/PoolSwapTest.sol): the router the record names as swapRouter. Its
 *  BalanceDelta return is an int256. extend/tests/calls.test.ts checks this against the source. */
export const SWAP_ROUTER_ABI = [
  {
    type: "function",
    name: "swap",
    stateMutability: "payable",
    inputs: [
      {
        name: "key",
        type: "tuple",
        components: [
          { name: "currency0", type: "address" },
          { name: "currency1", type: "address" },
          { name: "fee", type: "uint24" },
          { name: "tickSpacing", type: "int24" },
          { name: "hooks", type: "address" },
        ],
      },
      {
        name: "params",
        type: "tuple",
        components: [
          { name: "zeroForOne", type: "bool" },
          { name: "amountSpecified", type: "int256" },
          { name: "sqrtPriceLimitX96", type: "uint160" },
        ],
      },
      {
        name: "testSettings",
        type: "tuple",
        components: [
          { name: "takeClaims", type: "bool" },
          { name: "settleUsingBurn", type: "bool" },
        ],
      },
      { name: "hookData", type: "bytes" },
    ],
    outputs: [{ name: "delta", type: "int256" }],
  },
] as const;

export type CallName = "exit" | "join" | "steer" | "approve" | "swap" | "wrapFlEth" | PartRCall | "enterWithStock" | "enterWithPermit" | BorrowCall | LendCall;
/** The Lend page's StockLend calls (Sepolia and Robinhood Chain testnet): each goes to the StockLend its network's record names. */
export type LendCall = "lendUsdg" | "lendWith" | "withdrawLend" | "startPool" | "bring" | "repayLoan" | "exitLoan" | "stakeLend" | "unstakeLend" | "claimStake" | "splitPot";
/** The Borrow page's Morpho Blue calls (Robinhood Chain): each goes to the Morpho the borrow record names, never anywhere else. */
export type BorrowCall = "supplyCollateral" | "borrowUsdg" | "repay" | "withdrawCollateral";
/** Part R's calls (file 08): each goes to the part R contract the record names, never to the hook. */
export type PartRCall = "swapWithRebate" | "collect" | "donate" | "tip" | "enter" | "close" | "expire" | "claimPrize" | "sell";
export const PART_R_CALLS: readonly PartRCall[] = ["swapWithRebate", "collect", "donate", "tip", "enter", "close", "expire", "claimPrize", "sell"];
const isPartRCall = (name: CallName): name is PartRCall => (PART_R_CALLS as readonly string[]).includes(name);
/** Who an approval may name as the spender: the hook, the record's swap router, or the part R contract whose call takes the coin. */
export type Spender = "hook" | "router" | "pot" | "tipJar" | "floorToDollars";
export type Entry = (typeof table.calls)[number];
export const CALLS: readonly Entry[] = table.calls;
export const entry = (name: CallName): Entry => {
  const found = CALLS.find((c) => c.name === name);
  if (!found) throw new Error(`${name} is not in extend/calls.json`);
  return found;
};

export type Built = { name: CallName; to: Address; data: Hex; value: bigint; suffix: string | null; words: string };

const ZERO: Address = "0x0000000000000000000000000000000000000000";
/** v4 names the network's own coin currency address(0). It sorts first, so it can only be a pool's currency0. */
export const paysInEth = (key: PoolKey): boolean => getAddress(key.currency0) === ZERO;
export class NotOurCall extends Error {}

/**
 * The builder code from the environment (BUILDER_CODE, set at build time). Optional: with none, no suffix is added. A code the encoder
 * refuses (a comma, a non-ASCII letter) is refused here too, so a bad code never reaches a transaction.
 */
export function builderCode(value: string | undefined = process.env.BUILDER_CODE): string | null {
  const code = (value ?? "").trim();
  if (!code) return null;
  appendSuffix("0x", [code]); // throws on a code the ERC-8021 layout cannot carry
  return code;
}

const withSuffix = (data: Hex, code: string | null): { data: Hex; suffix: string | null } =>
  code ? { data: appendSuffix(data, [code]) as Hex, suffix: code } : { data, suffix: null };

const keyTuple = (k: PoolKey) => ({ currency0: k.currency0, currency1: k.currency1, fee: k.fee, tickSpacing: k.tickSpacing, hooks: k.hooks });

function hookOf(rec: MandateRecord): Address {
  if (!rec.hook) throw new NotOurCall("The hook is not deployed yet: nothing can be sent.");
  return rec.hook;
}

/** The part R contract a call goes to, from the record; a network whose record does not name it has none. */
function partROf(rec: MandateRecord, which: "pot" | "tipJar" | "floorToDollars"): Address {
  const a = which === "tipJar" ? (rec.tipJar?.address ?? null) : rec[which];
  if (!a) throw new NotOurCall(`Not on this network yet: the record names no ${which}.`);
  return getAddress(a);
}

/** What the jar's calls need of a record: its jar. The Unichain Sepolia record and Ethereum's draw record both carry one. */
type JarRecord = { tipJar: { address: Address; draw: boolean } | null };

/** Tip, enter, close, expire and claim need the daily draw: a jar with no VRF coordinator refuses them all (NoDraw). */
function drawOn(rec: JarRecord): void {
  if (!rec.tipJar?.draw) throw new NotOurCall("The daily draw does not run on this network: the record's jar has no draw.");
}

function routerOf(rec: MandateRecord): Address {
  if (!rec.swapRouter) throw new NotOurCall("The record names no swap router: the page never swaps.");
  return getAddress(rec.swapRouter);
}

const sameKey = (a: PoolKey, b: PoolKey): boolean =>
  getAddress(a.currency0) === getAddress(b.currency0) &&
  getAddress(a.currency1) === getAddress(b.currency1) &&
  Number(a.fee) === Number(b.fee) &&
  Number(a.tickSpacing) === Number(b.tickSpacing) &&
  getAddress(a.hooks) === getAddress(b.hooks);

/** What a price-restoring swap must be, from the plan extend/restore.ts made of a fresh reading. */
export type RestoreCall = { zeroForOne: boolean; maxIn: bigint; limit: bigint };

export function buildExit(rec: MandateRecord, key: PoolKey, a: { shares: bigint; min0: bigint; min1: bigint; to: Address; deadline: bigint }, code = builderCode()): Built {
  const data = encodeFunctionData({ abi: MANDATE_ABI, functionName: "exit", args: [keyTuple(key), a.shares, a.min0, a.min1, a.to, a.deadline] });
  return { name: "exit", to: hookOf(rec), value: 0n, ...withSuffix(data, code), words: entry("exit").words };
}

export function buildJoin(rec: MandateRecord, key: PoolKey, a: { shares: bigint; max0: bigint; max1: bigint; to: Address; deadline: bigint }, code = builderCode()): Built {
  const data = encodeFunctionData({ abi: MANDATE_ABI, functionName: "join", args: [keyTuple(key), a.shares, a.max0, a.max1, a.to, a.deadline] });
  // ETH is paid with the call: the wallet sends the ETH maximum, the hook keeps what the shares cost and sends the rest back (Mandate `refunds`)
  return { name: "join", to: hookOf(rec), value: paysInEth(key) ? a.max0 : 0n, ...withSuffix(data, code), words: entry("join").words };
}

export function buildSteer(rec: MandateRecord, key: PoolKey, a: { width: number; sender: Address; deadline: bigint; signature: Hex }, code = builderCode()): Built {
  const data = encodeFunctionData({ abi: MANDATE_ABI, functionName: "steer", args: [keyTuple(key), a.width, a.sender, a.deadline, a.signature] });
  return { name: "steer", to: hookOf(rec), value: 0n, ...withSuffix(data, code), words: entry("steer").words };
}

/** An approval of exactly `amount` of one token, to the hook (for a JOIN) or to the record's swap router (for a restoring swap). */
export function buildApprove(rec: MandateRecord, token: Address, amount: bigint, code = builderCode(), spender: Spender = "hook"): Built {
  if (getAddress(token) === ZERO) throw new NotOurCall("The network's own coin needs no approval: it is sent with the call.");
  const to = spender === "router" ? routerOf(rec) : spender === "hook" ? hookOf(rec) : partROf(rec, spender);
  const data = encodeFunctionData({ abi: ERC20_ABI, functionName: "approve", args: [to, amount] });
  return { name: "approve", to: getAddress(token), value: 0n, ...withSuffix(data, code), words: entry("approve").words };
}

/** The one swap the page may send: in this pool, exact input of at most maxIn, its price limit Chainlink's price (extend/restore.ts). ETH in
 *  is paid with the call and the router sends back what the swap did not use; a token in needs an approval to the router first. */
export function buildRestore(rec: MandateRecord, key: PoolKey, r: RestoreCall, code = builderCode()): Built {
  const router = routerOf(rec);
  if (getAddress(key.hooks) !== hookOf(rec)) throw new NotOurCall("A swap is in a pool of the hook in the record only.");
  if (r.maxIn <= 0n) throw new NotOurCall("A swap puts in more than nothing.");
  const data = encodeFunctionData({
    abi: SWAP_ROUTER_ABI,
    functionName: "swap",
    args: [keyTuple(key), { zeroForOne: r.zeroForOne, amountSpecified: -r.maxIn, sqrtPriceLimitX96: r.limit }, { takeClaims: false, settleUsingBurn: false }, "0x"],
  });
  return { name: "swap", to: router, value: r.zeroForOne && paysInEth(key) ? r.maxIn : 0n, ...withSuffix(data, code), words: entry("swap").words };
}

// ---- part R (file 08): the pot, the tip jar, the floor-token sale ----

/** The jar a call goes to, from the record; a record that names none has none. */
function jarOf(rec: JarRecord): Address {
  if (!rec.tipJar) throw new NotOurCall("Not on this network yet: the record names no tipJar.");
  return getAddress(rec.tipJar.address);
}

const jarCall = (rec: JarRecord, name: PartRCall, data: Hex, value: bigint, code: string | null): Built => ({ name, to: jarOf(rec), value, ...withSuffix(data, code), words: entry(name).words });

const potCall = (rec: MandateRecord, name: PartRCall, data: Hex, value: bigint, code: string | null, target: "pot" | "tipJar" | "floorToDollars"): Built => ({
  name,
  to: partROf(rec, target),
  value,
  ...withSuffix(data, code),
  words: entry(name).words,
});

/** SWAP through the pot: exactly amountIn in, at least minOut out, then the caller's part of the fee back if a verified human. ETH in is
 *  the call's value, exactly (HumanRebate: BadValue otherwise); a token in is pulled by the pot, so it needs an approval to the pot first. */
export function buildSwapWithRebate(rec: MandateRecord, key: PoolKey, a: { zeroForOne: boolean; amountIn: bigint; minOut: bigint; deadline: bigint }, code = builderCode()): Built {
  if (getAddress(key.hooks) !== hookOf(rec)) throw new NotOurCall("The pot swaps in a pool of the hook in the record only.");
  const data = encodeFunctionData({ abi: PARTR_ABI.HumanRebate, functionName: "swap", args: [keyTuple(key), a.zeroForOne, a.amountIn, a.minOut, a.deadline] });
  return potCall(rec, "swapWithRebate", data, a.zeroForOne && paysInEth(key) ? a.amountIn : 0n, code, "pot");
}

export function buildCollect(rec: MandateRecord, key: PoolKey, code = builderCode()): Built {
  if (getAddress(key.hooks) !== hookOf(rec)) throw new NotOurCall("The pot collects from a pool of the hook in the record only.");
  return potCall(rec, "collect", encodeFunctionData({ abi: PARTR_ABI.HumanRebate, functionName: "collect", args: [keyTuple(key)] }), 0n, code, "pot");
}

/** DONATE to this pool's providers. ETH is currency0 only, and goes as the value, exactly amount0 (TipJar: BadValue otherwise). */
export function buildDonate(rec: MandateRecord, key: PoolKey, a: { amount0: bigint; amount1: bigint }, code = builderCode()): Built {
  if (getAddress(key.hooks) !== hookOf(rec)) throw new NotOurCall("A donation goes to a pool of the hook in the record only.");
  const data = encodeFunctionData({ abi: PARTR_ABI.TipJar, functionName: "donate", args: [keyTuple(key), a.amount0, a.amount1] });
  return potCall(rec, "donate", data, paysInEth(key) ? a.amount0 : 0n, code, "tipJar");
}

export function buildTip(rec: JarRecord, a: { coin: Address; amount: bigint }, code = builderCode()): Built {
  drawOn(rec);
  const data = encodeFunctionData({ abi: PARTR_ABI.TipJar, functionName: "tip", args: [getAddress(a.coin), a.amount] });
  return jarCall(rec, "tip", data, getAddress(a.coin) === ZERO ? a.amount : 0n, code);
}

/** ENTER today's draw: no arguments and no value, ever (TipJar.enter is not payable). There is no value to pass. */
export function buildEnter(rec: JarRecord, code = builderCode()): Built {
  drawOn(rec);
  return jarCall(rec, "enter", encodeFunctionData({ abi: PARTR_ABI.TipJar, functionName: "enter" }), 0n, code);
}

export function buildClose(rec: JarRecord, code = builderCode()): Built {
  drawOn(rec);
  return jarCall(rec, "close", encodeFunctionData({ abi: PARTR_ABI.TipJar, functionName: "close" }), 0n, code);
}

export function buildExpire(rec: JarRecord, day: bigint, code = builderCode()): Built {
  drawOn(rec);
  return jarCall(rec, "expire", encodeFunctionData({ abi: PARTR_ABI.TipJar, functionName: "expire", args: [day] }), 0n, code);
}

export function buildClaimPrize(rec: JarRecord, a: { day: bigint; coin: Address; to: Address }, code = builderCode()): Built {
  drawOn(rec);
  const data = encodeFunctionData({ abi: PARTR_ABI.TipJar, functionName: "claim", args: [a.day, getAddress(a.coin), getAddress(a.to)] });
  return jarCall(rec, "claimPrize", data, 0n, code);
}

/** SELL a floor token for dollars: its flETH pool, then a Mandate ETH pool of the hook in the record. Not payable; the floor token is pulled
 *  by the helper, so it needs an approval to the helper first. */
export function buildSell(rec: MandateRecord, floorPool: PoolKey, dollarPool: PoolKey, a: { amountIn: bigint; minOut: bigint; to: Address; deadline: bigint }, code = builderCode()): Built {
  if (getAddress(dollarPool.hooks) !== hookOf(rec) || !paysInEth(dollarPool)) throw new NotOurCall("The dollars come from an ETH pool of the hook in the record only.");
  const data = encodeFunctionData({ abi: PARTR_ABI.FloorToDollars, functionName: "sell", args: [keyTuple(floorPool), keyTuple(dollarPool), a.amountIn, a.minOut, getAddress(a.to), a.deadline] });
  return potCall(rec, "sell", data, 0n, code, "floorToDollars");
}

// ---- the floor sale's Buy step: wrap ETH into flETH, approve it to the router, buy the floor token in NFTX's pool ----

/** A floor buy as planned from one reading of its floor pool: the pool, exactly the flETH it puts in, and the pool's square-root price at
 *  that reading, from which its price limit follows (floorBuyLimit). */
export type FloorBuy = { key: PoolKey; amountIn: bigint; sqrtPriceX96: bigint };

/** The integer square root, floor: the largest r with r * r <= n. Newton's integer steps from a power of two at or above the root, which fall
 *  to the floor and stop there. (A float's guess is no start: at NFTX's PUNK pool's price, a 188-bit number, Math.sqrt is off by about 5.9e11,
 *  and stepping by one from there hangs.) */
export function isqrt(n: bigint): bigint {
  if (n < 0n) throw new Error("no square root of a negative number");
  if (n < 2n) return n;
  let x = 1n << BigInt(Math.ceil(n.toString(2).length / 2));
  for (;;) {
    const y = (x + n / x) >> 1n;
    if (y >= x) return x;
    x = y;
  }
}

/** The price limit of a floor buy: the pool's price moved 1% the way the buy moves it (flETH in as currency0 lowers it, as currency1 raises
 *  it), as a square-root price, floor. A buy whose price would pass it stops there and takes less. */
export function floorBuyLimit(sqrtPriceX96: bigint, zeroForOne: boolean): bigint {
  const price = sqrtPriceX96 * sqrtPriceX96;
  const limit = isqrt(zeroForOne ? (price * 99n) / 100n : (price * 101n) / 100n);
  if (limit <= MIN_SQRT_PRICE || limit >= MAX_SQRT_PRICE) throw new NotOurCall("The floor pool's price is at the edge of what v4 allows: no buy is sent.");
  return limit;
}

/** The floor pool a buy goes to: one the record lists, exactly (all five fields), with flETH on exactly one side. flETH goes in, so the buy
 *  is zeroForOne exactly when flETH is currency0. */
function floorBuySide(rec: MandateRecord, key: PoolKey, flEth: Address | undefined): { zeroForOne: boolean } {
  if (!flEth) throw new NotOurCall("A floor buy needs flETH's address, read from the floor sale.");
  if (!rec.floorPools.some((p) => sameKey(p.key, key))) throw new NotOurCall("A floor buy is in a floor pool the record lists, nothing else.");
  const fl = getAddress(flEth);
  const at0 = getAddress(key.currency0) === fl;
  if (at0 === (getAddress(key.currency1) === fl)) throw new NotOurCall("A floor pool has flETH on exactly one side.");
  return { zeroForOne: at0 };
}

/** WRAP: exactly `amount` of ETH into flETH, the call's value; deposit's one argument is 0 (flETH reverts on any other). It goes to the floor
 *  sale's own flEth(), read in the record check, and only on a network whose record names the floor sale. */
export function buildWrapFlEth(rec: MandateRecord, flEth: Address, amount: bigint, code = builderCode()): Built {
  partROf(rec, "floorToDollars");
  if (amount <= 0n) throw new NotOurCall("A wrap turns more than nothing into flETH.");
  const data = encodeFunctionData({ abi: FLETH_ABI, functionName: "deposit", args: [0n] });
  return { name: "wrapFlEth", to: getAddress(flEth), value: amount, ...withSuffix(data, code), words: entry("wrapFlEth").words };
}

/** BUY A FLOOR TOKEN: the record's swap router's swap in a listed floor pool, flETH in, exact input of exactly amountIn, its price limit 1%
 *  past the price read. No value: flETH is a token, approved to the router first (buildApprove with spender "router"). */
export function buildFloorBuy(rec: MandateRecord, b: FloorBuy, flEth: Address, code = builderCode()): Built {
  const router = routerOf(rec);
  partROf(rec, "floorToDollars");
  const { zeroForOne } = floorBuySide(rec, b.key, flEth);
  if (b.amountIn <= 0n) throw new NotOurCall("A floor buy puts in more than nothing.");
  const data = encodeFunctionData({
    abi: SWAP_ROUTER_ABI,
    functionName: "swap",
    args: [keyTuple(b.key), { zeroForOne, amountSpecified: -b.amountIn, sqrtPriceLimitX96: floorBuyLimit(b.sqrtPriceX96, zeroForOne) }, { takeClaims: false, settleUsingBurn: false }, "0x"],
  });
  return { name: "swap", to: router, value: 0n, ...withSuffix(data, code), words: (entry("swap") as { floorWords: string }).floorWords };
}

/** A floor buy's own rules, once its bytes decoded exactly: the record check passed, the router in the record, a listed floor pool, flETH in,
 *  exact input of exactly the planned amount, the limit 1% past the planned price, no claims, no hook data, no value. */
function checkFloorBuy(rec: MandateRecord, to: Address, value: bigint, args: readonly unknown[], ctx: Context): void {
  if (ctx.partR?.live !== true) throw new NotOurCall("The floor sale is not checked on this network: no buy is sent until the record check passes.");
  if (to !== routerOf(rec)) throw new NotOurCall("A floor buy goes to the swap router in the record, nothing else.");
  const b = ctx.floorBuy as FloorBuy;
  const [k, p, t, hookData] = args as [PoolKey, { zeroForOne: boolean; amountSpecified: bigint; sqrtPriceLimitX96: bigint }, { takeClaims: boolean; settleUsingBurn: boolean }, Hex];
  if (!sameKey(k, b.key)) throw new NotOurCall("A floor buy is in the pool it was planned for, nothing else.");
  const { zeroForOne } = floorBuySide(rec, k, ctx.flEth);
  if (p.zeroForOne !== zeroForOne) throw new NotOurCall("A floor buy puts flETH in, never the floor token.");
  if (b.amountIn <= 0n || p.amountSpecified !== -b.amountIn) throw new NotOurCall("A floor buy is exact input of exactly the flETH shown.");
  if (p.sqrtPriceLimitX96 !== floorBuyLimit(b.sqrtPriceX96, zeroForOne)) throw new NotOurCall("A floor buy's price limit is 1% past the pool's price at its reading, nothing else.");
  if (t.takeClaims || t.settleUsingBurn) throw new NotOurCall("A swap settles in the coins themselves, never in claims.");
  if (hookData !== "0x") throw new NotOurCall("A swap carries no data for the hook.");
  if (value !== 0n) throw new NotOurCall("A floor buy carries no value: flETH is a token.");
}

/** A wrap's own rules: the record check passed, the floor sale named, the floor sale's own flETH as the target, argument 0, and exactly the
 *  ETH of the floor buy it goes with as its value. */
function checkWrap(rec: MandateRecord, to: Address, value: bigint, args: readonly unknown[], ctx: Context): void {
  if (ctx.partR?.live !== true) throw new NotOurCall("The floor sale is not checked on this network: nothing is wrapped until the record check passes.");
  partROf(rec, "floorToDollars");
  if (rec.floorPools.length === 0) throw new NotOurCall("The record lists no floor pool: there is nothing to buy with flETH.");
  if (!ctx.flEth || to !== getAddress(ctx.flEth)) throw new NotOurCall("A wrap goes to the floor sale's own flETH, nothing else.");
  if ((args[0] as bigint) !== 0n) throw new NotOurCall("flETH's deposit takes 0 as its argument; the ETH is the call's value.");
  if (!ctx.floorBuy) throw new NotOurCall("A wrap goes with the floor buy it pays for.");
  if (value <= 0n || value !== ctx.floorBuy.amountIn) throw new NotOurCall("A wrap carries exactly the ETH the floor buy spends, never more or less.");
}

/** What a part R call takes from the caller with transferFrom: each coin, the exact amount and the contract that takes it. ETH is never in
 *  this list (it is the call's value). `flEth` is the floor sale's own flEth(), read from the chain: the floor token is the pool's other side. */
export function pullsOf(rec: MandateRecord, name: CallName, args: readonly unknown[], flEth?: Address): { spender: Address; token: Address; amount: bigint }[] {
  const token = (t: unknown) => getAddress(t as string);
  if (name === "swapWithRebate") {
    const [k, zeroForOne, amountIn] = args as [PoolKey, boolean, bigint];
    const coin = token(zeroForOne ? k.currency0 : k.currency1);
    return coin === ZERO ? [] : [{ spender: partROf(rec, "pot"), token: coin, amount: amountIn }];
  }
  if (name === "donate") {
    const [k, amount0, amount1] = args as [PoolKey, bigint, bigint];
    const jar = partROf(rec, "tipJar");
    const out: { spender: Address; token: Address; amount: bigint }[] = [];
    if (token(k.currency0) !== ZERO && amount0 > 0n) out.push({ spender: jar, token: token(k.currency0), amount: amount0 });
    if (amount1 > 0n) out.push({ spender: jar, token: token(k.currency1), amount: amount1 });
    return out;
  }
  if (name === "tip") {
    const [coin, amount] = args as [Address, bigint];
    return token(coin) === ZERO ? [] : [{ spender: partROf(rec, "tipJar"), token: token(coin), amount }];
  }
  if (name === "sell") {
    const [floorPool, , amountIn] = args as [PoolKey, PoolKey, bigint];
    if (!flEth) throw new NotOurCall("The floor sale's approval needs flETH's address, read from the helper.");
    const fl = getAddress(flEth);
    const c0 = token(floorPool.currency0);
    const c1 = token(floorPool.currency1);
    if ((c0 === fl) === (c1 === fl)) throw new NotOurCall("A floor pool has flETH on exactly one side.");
    return [{ spender: partROf(rec, "floorToDollars"), token: c0 === fl ? c1 : c0, amount: amountIn }];
  }
  return [];
}

/** The draw's own value rules, the jar's (TipJar.tip: BadValue otherwise; enter, close, expire and claim are not payable), for any record
 *  with a jar: Unichain Sepolia's (checkPartRCall) and Ethereum's draw record (assertDrawCall). */
function drawRules(rec: JarRecord, name: "tip" | "enter" | "close" | "expire" | "claimPrize", value: bigint, args: readonly unknown[]): void {
  drawOn(rec);
  if (name === "tip") {
    const [coin, amount] = args as [Address, bigint];
    if (amount === 0n) throw new NotOurCall("A tip gives more than nothing.");
    if (value !== (getAddress(coin) === ZERO ? amount : 0n)) throw new NotOurCall("A tip in ETH carries exactly its amount; a tip in a token carries none.");
    return;
  }
  if (name === "claimPrize" && getAddress(args[2] as string) === ZERO) throw new NotOurCall("A prize goes to an address, never to nobody.");
  if (value !== 0n) throw new NotOurCall(`${name} carries no value.`);
}

/** A part R call's own rules, after it decoded to exactly its bytes: its target, its value, its pool. Each value rule is the contract's own
 *  check (HumanRebate.swap, TipJar.donate and tip: BadValue otherwise); every other part R call carries none. */
function checkPartRCall(rec: MandateRecord, name: PartRCall, to: Address, value: bigint, args: readonly unknown[], ctx: Context): void {
  if (ctx.partR?.live !== true) throw new NotOurCall("Part R is not checked on this network: nothing of it is sent until the record check passes.");
  const target = (CALLS.find((c) => c.name === name) as { target: "pot" | "tipJar" | "floorToDollars" }).target;
  if (to !== partROf(rec, target)) throw new NotOurCall(`${name} goes to the ${target} in the record, nothing else.`);
  const hook = hookOf(rec);
  const ours = (k: PoolKey, what: string) => {
    if (getAddress(k.hooks) !== hook) throw new NotOurCall(`${what} is in a pool of the hook in the record only.`);
  };
  const none = () => {
    if (value !== 0n) throw new NotOurCall(`${name} carries no value.`);
  };
  switch (name) {
    case "swapWithRebate": {
      const [k, zeroForOne, amountIn] = args as [PoolKey, boolean, bigint];
      ours(k, "The pot's swap");
      if (amountIn === 0n) throw new NotOurCall("A swap puts in more than nothing.");
      const ethIn = getAddress(zeroForOne ? k.currency0 : k.currency1) === ZERO;
      if (value !== (ethIn ? amountIn : 0n)) throw new NotOurCall("The pot's swap carries exactly its amount when ETH goes in; any other swap carries none.");
      return;
    }
    case "collect":
      ours(args[0] as PoolKey, "Collecting");
      return none();
    case "donate": {
      const [k, amount0, amount1] = args as [PoolKey, bigint, bigint];
      ours(k, "A donation");
      if (amount0 === 0n && amount1 === 0n) throw new NotOurCall("A donation gives more than nothing.");
      if (value !== (paysInEth(k) ? amount0 : 0n)) throw new NotOurCall("A donation carries exactly its ETH amount when the pool's first coin is ETH; any other carries none.");
      return;
    }
    case "tip":
    case "enter":
    case "close":
    case "expire":
    case "claimPrize":
      return drawRules(rec, name, value, args);
    case "sell": {
      const [, dollarPool, amountIn, , recipient] = args as [PoolKey, PoolKey, bigint, bigint, Address];
      ours(dollarPool, "The floor sale's dollar side");
      if (!paysInEth(dollarPool)) throw new NotOurCall("The floor sale's dollar side is an ETH pool.");
      if (amountIn === 0n) throw new NotOurCall("A sale puts in more than nothing.");
      if (getAddress(recipient) === ZERO) throw new NotOurCall("The dollars go to an address, never to nobody.");
      return none();
    }
  }
}

/** What a call is checked against: the pool, the exact approval and who it names, for a swap the plan it must equal; for part R the record
 *  check that passed, and for an approval to a part R contract the call it goes with (and flETH's address for a floor sale). */
export type Context = {
  key?: PoolKey;
  exactApproval?: bigint;
  spender?: Spender;
  restore?: RestoreCall;
  partR?: PartRCheck;
  forCall?: { to: string; data: Hex; value?: bigint };
  flEth?: Address;
  /** A floor buy's plan: the swap, its approval (with forCall the swap) and its wrap are each checked against it. */
  floorBuy?: FloorBuy;
};

/** The table, enforced. Returns the decoded call; throws NotOurCall for anything else. */
export function assertOurCall(rec: MandateRecord, call: { to: string; data: Hex; value?: bigint }, ctx: Context = {}): { name: CallName; args: readonly unknown[] } {
  const value = call.value ?? 0n;
  if (value < 0n) throw new NotOurCall("A value is never negative.");
  const hook = hookOf(rec);
  const stripped = decodeSuffix(call.data);
  const data = (stripped ? stripped.txData : call.data) as Hex;
  const selector = data.slice(0, 10).toLowerCase();
  const listed = CALLS.find((c) => c.selector === selector);
  if (!listed) throw new NotOurCall(`Selector ${selector} is not in extend/calls.json.`);
  const name = listed.name as CallName;
  // Robinhood Chain's Stock Token join has its own record and its own check (assertStockCall); it never passes as a call of this network.
  if (name === "enterWithStock" || name === "enterWithPermit") throw new NotOurCall("A join with a Stock Token is checked against the Robinhood Chain record only.");
  const contract = "contract" in listed && name !== "wrapFlEth" ? (listed.contract as keyof typeof PARTR_ABI) : null;
  const abi = (name === "wrapFlEth" ? FLETH_ABI : contract ? PARTR_ABI[contract] : name === "approve" ? ERC20_ABI : name === "swap" ? SWAP_ROUTER_ABI : MANDATE_ABI) as Abi;
  let decoded: { functionName: string; args?: readonly unknown[] };
  try {
    decoded = decodeFunctionData({ abi, data }) as { functionName: string; args?: readonly unknown[] };
  } catch {
    throw new NotOurCall(`The data of ${name} does not decode exactly: extra or missing bytes.`);
  }
  // Re-encoding must give the same bytes: nothing hides after the arguments except the builder-code suffix taken off above.
  const again = encodeFunctionData({ abi, functionName: decoded.functionName, args: decoded.args } as never);
  if (again.toLowerCase() !== data.toLowerCase()) throw new NotOurCall(`The data of ${name} carries bytes the table does not allow.`);
  const args = decoded.args ?? [];
  const to = getAddress(call.to);
  if (name === "approve") {
    if (value !== 0n) throw new NotOurCall("Our calls carry no native value, except a JOIN paid in ETH.");
    if (to === ZERO) throw new NotOurCall("The network's own coin needs no approval.");
    if (ctx.spender === "pot" || ctx.spender === "tipJar" || ctx.spender === "floorToDollars") {
      // an approval for a part R call: checked against that call, which must pass the table itself, for exactly what it takes of this coin
      if (!ctx.forCall) throw new NotOurCall("An approval for a part R call goes with that call.");
      const inner = assertOurCall(rec, ctx.forCall, { partR: ctx.partR, flEth: ctx.flEth });
      const spender = partROf(rec, ctx.spender);
      if (getAddress(args[0] as string) !== spender) throw new NotOurCall(`This approval names the ${ctx.spender} in the record as the spender, nothing else.`);
      const takes = pullsOf(rec, inner.name, inner.args, ctx.flEth).find((x) => x.token === to && x.spender === spender);
      if (!takes) throw new NotOurCall("This approval is for a coin the call it goes with does not take from you.");
      if ((args[1] as bigint) !== takes.amount) throw new NotOurCall("An approval is for the exact amount the call takes, never more.");
      return { name, args };
    }
    if (ctx.spender === "router" && ctx.floorBuy) {
      // an approval for a floor buy: of flETH, to the record's router, for exactly what the buy it goes with puts in; the buy must pass itself
      if (!ctx.forCall) throw new NotOurCall("An approval for a floor buy goes with the buy it is for.");
      const inner = assertOurCall(rec, ctx.forCall, { partR: ctx.partR, flEth: ctx.flEth, floorBuy: ctx.floorBuy });
      if (inner.name !== "swap") throw new NotOurCall("An approval for a floor buy goes with the buy it is for.");
      if (to !== getAddress(ctx.flEth as Address)) throw new NotOurCall("An approval for a floor buy is for flETH, the coin it puts in, nothing else.");
      if (getAddress(args[0] as string) !== routerOf(rec)) throw new NotOurCall("This approval names the swap router in the record as the spender, nothing else.");
      const p = inner.args[1] as { amountSpecified: bigint };
      if ((args[1] as bigint) !== -p.amountSpecified) throw new NotOurCall("An approval is for the exact amount the buy puts in, never more.");
      return { name, args };
    }
    const key = ctx.key;
    if (!key) throw new NotOurCall("An approval needs the pool it is for.");
    if (to !== getAddress(key.currency0) && to !== getAddress(key.currency1)) throw new NotOurCall("An approval goes to one of the pool's two tokens only.");
    if (ctx.spender === "router") {
      // only the coin the planned swap puts in, and only to the router in the record
      const r = ctx.restore;
      if (!r) throw new NotOurCall("An approval to the swap router goes with the swap it is for.");
      if (to !== getAddress(r.zeroForOne ? key.currency0 : key.currency1)) throw new NotOurCall("An approval to the swap router is for the coin the swap puts in only.");
      if (getAddress(args[0] as string) !== routerOf(rec)) throw new NotOurCall("This approval names the swap router in the record as the spender, nothing else.");
    } else if (getAddress(args[0] as string) !== hook) throw new NotOurCall("An approval names the hook as the spender, nothing else.");
    if (ctx.exactApproval === undefined || (args[1] as bigint) !== ctx.exactApproval) throw new NotOurCall("An approval is for the exact amount shown, never more.");
    return { name, args };
  }
  if (name === "swap" && ctx.floorBuy) {
    checkFloorBuy(rec, to, value, args, ctx);
    return { name, args };
  }
  if (name === "wrapFlEth") {
    checkWrap(rec, to, value, args, ctx);
    return { name, args };
  }
  if (name === "swap") {
    if (to !== routerOf(rec)) throw new NotOurCall("A swap goes to the swap router in the record, nothing else.");
    const r = ctx.restore;
    const key = ctx.key;
    if (!r || !key) throw new NotOurCall("A swap is sent only to put the pool's price back, with the plan it was built from.");
    const [k, p, t, hookData] = args as [PoolKey, { zeroForOne: boolean; amountSpecified: bigint; sqrtPriceLimitX96: bigint }, { takeClaims: boolean; settleUsingBurn: boolean }, Hex];
    if (getAddress(key.hooks) !== hook || !sameKey(k, key)) throw new NotOurCall("A swap is in this pool only, the one whose key names the hook in the record.");
    if (p.zeroForOne !== r.zeroForOne || p.amountSpecified !== -r.maxIn || p.sqrtPriceLimitX96 !== r.limit) {
      throw new NotOurCall("A swap is exact input of at most the amount shown, in the planned direction, its price limit Chainlink's price.");
    }
    if (t.takeClaims || t.settleUsingBurn) throw new NotOurCall("A swap settles in the coins themselves, never in claims.");
    if (hookData !== "0x") throw new NotOurCall("A swap carries no data for the hook.");
    if (value !== (r.zeroForOne && paysInEth(key) ? r.maxIn : 0n)) throw new NotOurCall("A swap that puts ETH in carries exactly its most; any other swap carries none.");
    return { name, args };
  }
  if (isPartRCall(name)) {
    checkPartRCall(rec, name, to, value, args, ctx);
    return { name, args };
  }
  if (to !== hook) throw new NotOurCall(`${name} goes to the hook in the record, nothing else.`);
  const key = args[0] as PoolKey;
  if (getAddress(key.hooks) !== hook) throw new NotOurCall("The pool key must name the hook in the record.");
  if (name === "join" && paysInEth(key)) {
    if (value !== (args[2] as bigint)) throw new NotOurCall("A JOIN paid in ETH carries exactly its ETH maximum, never more and never less.");
  } else if (value !== 0n) throw new NotOurCall("Our calls carry no native value, except a JOIN paid in ETH.");
  return { name, args };
}

// ---- Robinhood Chain: Join with a Stock Token (StockGate.enter, and its approval) ----
// Two calls only, against the record's stocks block: an approval of exactly the amount typed, of a coin the record lists, naming the
// record's StockGate as the spender; then StockGate.enter in a pool of that block's hook, no value, a minimum of shares above zero. Nothing
// else of the Unichain Sepolia table passes here, and nothing of this passes there.

export type StockEnter = { key: PoolKey; payIn0: boolean; tokenIn: Address; amountIn: bigint; minShares: bigint; deadline: bigint };
/** The person's EIP-2612 signature, for StockGate.enterWithPermit. */
export type StockPermit = { deadline: bigint; v: number; r: Hex; s: Hex };

function gateOf(rec: StockRecord): Address {
  if (!rec.gate || !rec.hook) throw new NotOurCall("The hook is not on Robinhood Chain yet: nothing can be sent.");
  return getAddress(rec.gate);
}

export function buildStockApprove(rec: StockRecord, token: Address, amount: bigint, code = builderCode()): Built {
  const gate = gateOf(rec);
  if (getAddress(token) === ZERO) throw new NotOurCall("The network's own coin needs no approval.");
  const data = encodeFunctionData({ abi: ERC20_ABI, functionName: "approve", args: [gate, amount] });
  return { name: "approve", to: getAddress(token), value: 0n, ...withSuffix(data, code), words: entry("approve").words };
}

export function buildStockEnter(rec: StockRecord, a: StockEnter, code = builderCode()): Built {
  const gate = gateOf(rec);
  const data = encodeFunctionData({
    abi: STOCK_GATE_ABI,
    functionName: "enter",
    args: [keyTuple(a.key), a.payIn0, getAddress(a.tokenIn), a.amountIn, a.minShares, a.deadline],
  });
  // native ETH (currency address 0) is paid in as the call's value, exactly the amount; a token is pulled, so the call carries none
  const value = getAddress(a.tokenIn) === ZERO ? a.amountIn : 0n;
  return { name: "enterWithStock", to: gate, value, ...withSuffix(data, code), words: entry("enterWithStock").words };
}

/** ENTER with the person's signed permit in place of an approval sent before: one transaction, no approval transaction. */
export function buildStockEnterWithPermit(rec: StockRecord, a: StockEnter, permit: StockPermit, code = builderCode()): Built {
  const gate = gateOf(rec);
  const data = encodeFunctionData({
    abi: STOCK_GATE_ABI,
    functionName: "enterWithPermit",
    args: [keyTuple(a.key), a.payIn0, getAddress(a.tokenIn), a.amountIn, a.minShares, a.deadline, permit],
  });
  return { name: "enterWithPermit", to: gate, value: 0n, ...withSuffix(data, code), words: entry("enterWithPermit").words };
}

/** What a Stock Token call is checked against: for the approval, the enter it goes with. */
export type StockContext = { forEnter?: { to: string; data: Hex; value?: bigint } };

/** The Robinhood Chain table, enforced. Returns the decoded call; throws NotOurCall for anything else. */
export function assertStockCall(rec: StockRecord, call: { to: string; data: Hex; value?: bigint }, ctx: StockContext = {}): { name: "approve" | "enterWithStock" | "enterWithPermit"; args: readonly unknown[] } {
  const gate = gateOf(rec);
  const hook = getAddress(rec.hook as Address);
  const value = call.value ?? 0n;
  const stripped = decodeSuffix(call.data);
  const data = (stripped ? stripped.txData : call.data) as Hex;
  const selector = data.slice(0, 10).toLowerCase();
  const isApprove = selector === entry("approve").selector;
  const isPermit = selector === entry("enterWithPermit").selector;
  const isEnter = isPermit || selector === entry("enterWithStock").selector;
  if (!isApprove && !isEnter) throw new NotOurCall(`Selector ${selector} is not a call of Join with a Stock Token.`);
  const abi = (isApprove ? ERC20_ABI : STOCK_GATE_ABI) as Abi;
  let decoded: { functionName: string; args?: readonly unknown[] };
  try {
    decoded = decodeFunctionData({ abi, data }) as { functionName: string; args?: readonly unknown[] };
  } catch {
    throw new NotOurCall("The call's data does not decode exactly: extra or missing bytes.");
  }
  const again = encodeFunctionData({ abi, functionName: decoded.functionName, args: decoded.args } as never);
  if (again.toLowerCase() !== data.toLowerCase()) throw new NotOurCall("The call carries bytes the table does not allow.");
  const args = decoded.args ?? [];
  const to = getAddress(call.to);
  const listed = new Set(rec.coins.map((c) => getAddress(c)));
  if (isApprove) {
    if (value !== 0n) throw new NotOurCall("An approval carries no value.");
    if (!ctx.forEnter) throw new NotOurCall("An approval to StockGate goes with the join it is for.");
    const inner = assertStockCall(rec, ctx.forEnter);
    if (inner.name !== "enterWithStock") throw new NotOurCall("A join with a signed permit needs no approval sent before it.");
    const [, , tokenIn, amountIn] = inner.args as [PoolKey, boolean, Address, bigint];
    if (to !== getAddress(tokenIn)) throw new NotOurCall("The approval is for the coin the join pays in, nothing else.");
    if (getAddress(args[0] as string) !== gate) throw new NotOurCall("This approval names the record's StockGate as the spender, nothing else.");
    if ((args[1] as bigint) !== amountIn) throw new NotOurCall("An approval is for exactly the amount the join pays in, never more.");
    return { name: "approve", args };
  }
  if (to !== gate) throw new NotOurCall("A join with a Stock Token goes to the record's StockGate, nothing else.");
  const [k, , tokenIn, amountIn, minShares, deadline] = args as [PoolKey, boolean, Address, bigint, bigint, bigint];
  if (getAddress(k.hooks) !== hook) throw new NotOurCall("The pool key must name the hook in the Robinhood Chain record.");
  if (!rec.pools.some((p) => sameKey({ ...p.key, hooks: hook }, k))) throw new NotOurCall("This pool is not in the Robinhood Chain record.");
  if (!listed.has(getAddress(tokenIn))) throw new NotOurCall("The coin paid in is not one the record lists.");
  if (amountIn === 0n) throw new NotOurCall("A join puts in more than nothing.");
  if (minShares === 0n) throw new NotOurCall("A join names a minimum of shares above zero, so a bad price cannot fill it with nothing.");
  if (deadline === 0n) throw new NotOurCall("A join takes a deadline.");
  const ethIn = getAddress(tokenIn) === ZERO;
  if (isPermit && ethIn) throw new NotOurCall("ETH needs no permit: it is sent with the join.");
  if (value !== (ethIn ? amountIn : 0n)) throw new NotOurCall("A join paid in ETH carries exactly its amount; any other join carries no value.");
  if (isPermit) {
    const permit = args[6] as { deadline: bigint; v: number };
    if (permit.deadline === 0n) throw new NotOurCall("A permit takes a deadline.");
    if (permit.v !== 27 && permit.v !== 28) throw new NotOurCall("A permit's signature has v of 27 or 28.");
    return { name: "enterWithPermit", args };
  }
  return { name: "enterWithStock", args };
}

// ---- Robinhood Chain: borrow dollars against a stock (Morpho Blue) ----
// Four Morpho calls and their approvals, against the borrow record only: each goes to the record's Morpho, names one of the record's markets
// exactly (all five of its parameters), carries no value and no callback data, and is for the person's own account: the collateral and the
// loan are theirs (onBehalf) and what comes out goes to them (receiver). An approval names Morpho as the spender for exactly the amount of
// the call it goes with, of the coin that call takes: the stock for PUT YOUR STOCK UP, the loan coin for PAY BACK. Nothing of another
// network's table passes here, and nothing of this passes there.

/** Morpho Blue's four calls, written from its signatures; each selector is in the live contract's code on chain 4663 (PUSH4 in the
 *  dispatcher, read 2026-11-30) and extend/tests/borrow.test.ts checks each against the table. */
export const MORPHO_ABI = parseAbi([
  "struct MarketParams { address loanToken; address collateralToken; address oracle; address irm; uint256 lltv; }",
  "function supplyCollateral(MarketParams marketParams, uint256 assets, address onBehalf, bytes data)",
  "function borrow(MarketParams marketParams, uint256 assets, uint256 shares, address onBehalf, address receiver) returns (uint256, uint256)",
  "function repay(MarketParams marketParams, uint256 assets, uint256 shares, address onBehalf, bytes data) returns (uint256, uint256)",
  "function withdrawCollateral(MarketParams marketParams, uint256 assets, address onBehalf, address receiver)",
]);
const MORPHO_FN: Record<BorrowCall, "supplyCollateral" | "borrow" | "repay" | "withdrawCollateral"> = {
  supplyCollateral: "supplyCollateral",
  borrowUsdg: "borrow",
  repay: "repay",
  withdrawCollateral: "withdrawCollateral",
};
export const BORROW_CALLS = Object.keys(MORPHO_FN) as BorrowCall[];

type MarketTuple = { loanToken: Address; collateralToken: Address; oracle: Address; irm: Address; lltv: bigint };
const paramsOf = (m: BorrowMarket): MarketTuple => ({ loanToken: m.loanToken, collateralToken: m.collateralToken, oracle: m.oracle, irm: m.irm, lltv: m.lltv });
const sameMarket = (a: MarketTuple, m: BorrowMarket): boolean =>
  getAddress(a.loanToken) === m.loanToken &&
  getAddress(a.collateralToken) === m.collateralToken &&
  getAddress(a.oracle) === m.oracle &&
  getAddress(a.irm) === m.irm &&
  BigInt(a.lltv) === m.lltv;

function morphoOf(rec: BorrowRecord): Address {
  if (!rec.morpho) throw new NotOurCall("No Morpho market is listed for Robinhood Chain: nothing can be sent.");
  return getAddress(rec.morpho);
}

/** One Morpho call for `who`, in `market`, of `amount` (the stock for supply and withdraw, the loan coin for borrow and repay). */
export function buildBorrowCall(rec: BorrowRecord, name: BorrowCall, market: BorrowMarket, amount: bigint, who: Address, code = builderCode()): Built {
  const morpho = morphoOf(rec);
  if (!rec.markets.some((m) => m.id === market.id)) throw new NotOurCall("This market is not one the borrow record lists.");
  const p = paramsOf(market);
  const me = getAddress(who);
  const data =
    name === "supplyCollateral"
      ? encodeFunctionData({ abi: MORPHO_ABI, functionName: "supplyCollateral", args: [p, amount, me, "0x"] })
      : name === "borrowUsdg"
        ? encodeFunctionData({ abi: MORPHO_ABI, functionName: "borrow", args: [p, amount, 0n, me, me] })
        : name === "repay"
          ? encodeFunctionData({ abi: MORPHO_ABI, functionName: "repay", args: [p, amount, 0n, me, "0x"] })
          : encodeFunctionData({ abi: MORPHO_ABI, functionName: "withdrawCollateral", args: [p, amount, me, me] });
  return { name, to: morpho, value: 0n, ...withSuffix(data, code), words: entry(name).words };
}

/** The approval a PUT YOUR STOCK UP (the stock) or a PAY BACK (the loan coin) needs: Morpho as the spender, exactly the call's amount. */
export function buildBorrowApprove(rec: BorrowRecord, token: Address, amount: bigint, code = builderCode()): Built {
  const morpho = morphoOf(rec);
  const data = encodeFunctionData({ abi: ERC20_ABI, functionName: "approve", args: [morpho, amount] });
  return { name: "approve", to: getAddress(token), value: 0n, ...withSuffix(data, code), words: entry("approve").words };
}

/** What a borrow call is checked against: whose account it is for, and for an approval, the Morpho call it goes with. */
export type BorrowContext = { from: Address; forCall?: { to: string; data: Hex; value?: bigint } };

/** The Borrow page's table, enforced. Returns the decoded call; throws NotOurCall for anything else. */
export function assertBorrowCall(rec: BorrowRecord, call: { to: string; data: Hex; value?: bigint }, ctx: BorrowContext): { name: BorrowCall | "approve"; args: readonly unknown[]; market: BorrowMarket | null } {
  const morpho = morphoOf(rec);
  const me = getAddress(ctx.from);
  if ((call.value ?? 0n) !== 0n) throw new NotOurCall("A Borrow page call carries no value.");
  const stripped = decodeSuffix(call.data);
  const data = (stripped ? stripped.txData : call.data) as Hex;
  const selector = data.slice(0, 10).toLowerCase();
  const isApprove = selector === entry("approve").selector;
  const name = isApprove ? "approve" : BORROW_CALLS.find((n) => entry(n).selector === selector);
  if (!name) throw new NotOurCall(`Selector ${selector} is not a call of the Borrow page.`);
  const abi = (isApprove ? ERC20_ABI : MORPHO_ABI) as Abi;
  let decoded: { functionName: string; args?: readonly unknown[] };
  try {
    decoded = decodeFunctionData({ abi, data }) as { functionName: string; args?: readonly unknown[] };
  } catch {
    throw new NotOurCall("The call's data does not decode exactly: extra or missing bytes.");
  }
  const again = encodeFunctionData({ abi, functionName: decoded.functionName, args: decoded.args } as never);
  if (again.toLowerCase() !== data.toLowerCase()) throw new NotOurCall("The call carries bytes the table does not allow.");
  const args = decoded.args ?? [];
  const to = getAddress(call.to);
  if (name === "approve") {
    if (!ctx.forCall) throw new NotOurCall("An approval to Morpho goes with the call it is for.");
    const inner = assertBorrowCall(rec, ctx.forCall, { from: me });
    if (inner.name !== "supplyCollateral" && inner.name !== "repay") throw new NotOurCall("Only PUT YOUR STOCK UP and PAY BACK take a coin from you.");
    const m = inner.market as BorrowMarket;
    const coin = inner.name === "supplyCollateral" ? m.collateralToken : m.loanToken;
    if (to !== coin) throw new NotOurCall("The approval is for the coin the call takes, nothing else.");
    if (getAddress(args[0] as string) !== morpho) throw new NotOurCall("This approval names the record's Morpho as the spender, nothing else.");
    if ((args[1] as bigint) !== (inner.args[1] as bigint)) throw new NotOurCall("An approval is for exactly the amount of the call, never more.");
    return { name: "approve", args, market: m };
  }
  if (to !== morpho) throw new NotOurCall("A Borrow page call goes to the record's Morpho, nothing else.");
  const market = rec.markets.find((m) => sameMarket(args[0] as MarketTuple, m));
  if (!market) throw new NotOurCall("This market is not one the borrow record lists.");
  const amount = args[1] as bigint;
  if (amount === 0n) throw new NotOurCall("A Borrow page call moves more than nothing.");
  if (name === "supplyCollateral" || name === "repay") {
    const [, , third, onBehalf, cb] = name === "repay" ? (args as [MarketTuple, bigint, bigint, Address, Hex]) : ([args[0], args[1], 0n, args[2], args[3]] as [MarketTuple, bigint, bigint, Address, Hex]);
    if (third !== 0n) throw new NotOurCall("PAY BACK names an amount of dollars, never shares.");
    if (getAddress(onBehalf) !== me) throw new NotOurCall("The call is for your own account, nobody else's.");
    if (cb !== "0x") throw new NotOurCall("The call carries no callback data.");
  } else if (name === "borrowUsdg") {
    const [, , shares, onBehalf, receiver] = args as [MarketTuple, bigint, bigint, Address, Address];
    if (shares !== 0n) throw new NotOurCall("BORROW names an amount of dollars, never shares.");
    if (getAddress(onBehalf) !== me || getAddress(receiver) !== me) throw new NotOurCall("You borrow on your own account, to your own wallet.");
  } else {
    const [, , onBehalf, receiver] = args as [MarketTuple, bigint, Address, Address];
    if (getAddress(onBehalf) !== me || getAddress(receiver) !== me) throw new NotOurCall("You take back your own stock, to your own wallet.");
  }
  return { name, args, market };
}

// ---- Ethereum: the daily draw (plan 08 R4, gate G-D4) ----
// The jar's own calls only (tip, enter, close, expire, claim, and an approval for a tip in a token), to the jar the draw record names, and
// only once the jar was checked on Ethereum AND its human check and VRF subscription are both set (record.ts checkDraw `ready`). Nothing of
// the Unichain Sepolia table passes here: no hook, no pot, no donation, no swap.

const DRAW_CALLS: readonly PartRCall[] = ["tip", "enter", "close", "expire", "claimPrize"];

/** The first words of the page's not-ready sentence, and of the wallet's refusal when its own network finds the jar not set. */
export const drawNotOpen = (chainName: string): string => `The daily draw on ${chainName} takes no entries at this block.`;

/** An approval of exactly `amount` of one token to the draw record's jar, for a tip. */
export function buildDrawApprove(rec: DrawRecord, token: Address, amount: bigint, code = builderCode()): Built {
  if (getAddress(token) === ZERO) throw new NotOurCall("The network's own coin needs no approval: it is sent with the call.");
  const data = encodeFunctionData({ abi: ERC20_ABI, functionName: "approve", args: [jarOf(rec), amount] });
  return { name: "approve", to: getAddress(token), value: 0n, ...withSuffix(data, code), words: entry("approve").words };
}

/** What a draw call is checked against: the jar's check (ready only), and for an approval the tip it goes with. */
export type DrawContext = { draw?: DrawCheck; forCall?: { to: string; data: Hex; value?: bigint } };

/** The draw's table, enforced. Returns the decoded call; throws NotOurCall for anything else. */
export function assertDrawCall(rec: DrawRecord, call: { to: string; data: Hex; value?: bigint }, ctx: DrawContext = {}): { name: CallName; args: readonly unknown[] } {
  if (ctx.draw?.ready !== true) throw new NotOurCall("The daily draw on Ethereum is not open: nothing of it is sent until the jar was checked on the chain with its human check and its VRF subscription set.");
  const jar = jarOf(rec);
  drawOn(rec);
  const value = call.value ?? 0n;
  if (value < 0n) throw new NotOurCall("A value is never negative.");
  const stripped = decodeSuffix(call.data);
  const data = (stripped ? stripped.txData : call.data) as Hex;
  const selector = data.slice(0, 10).toLowerCase();
  const listed = CALLS.find((c) => c.selector === selector && (c.name === "approve" || ((DRAW_CALLS as readonly string[]).includes(c.name) && "contract" in c && c.contract === "TipJar")));
  if (!listed) throw new NotOurCall(`Selector ${selector} is not a call of the daily draw.`);
  const name = listed.name as CallName;
  const abi = (name === "approve" ? ERC20_ABI : PARTR_ABI.TipJar) as Abi;
  let decoded: { functionName: string; args?: readonly unknown[] };
  try {
    decoded = decodeFunctionData({ abi, data }) as { functionName: string; args?: readonly unknown[] };
  } catch {
    throw new NotOurCall(`The data of ${name} does not decode exactly: extra or missing bytes.`);
  }
  const again = encodeFunctionData({ abi, functionName: decoded.functionName, args: decoded.args } as never);
  if (again.toLowerCase() !== data.toLowerCase()) throw new NotOurCall(`The data of ${name} carries bytes the table does not allow.`);
  const args = decoded.args ?? [];
  const to = getAddress(call.to);
  if (name === "approve") {
    if (value !== 0n) throw new NotOurCall("An approval carries no value.");
    if (to === ZERO) throw new NotOurCall("The network's own coin needs no approval.");
    if (!ctx.forCall) throw new NotOurCall("An approval to the jar goes with the tip it is for.");
    const inner = assertDrawCall(rec, ctx.forCall, { draw: ctx.draw });
    if (inner.name !== "tip") throw new NotOurCall("An approval to the jar goes with the tip it is for.");
    const [coin, amount] = inner.args as [Address, bigint];
    if (getAddress(coin) === ZERO || getAddress(coin) !== to) throw new NotOurCall("This approval is for a coin the tip it goes with does not take from you.");
    if (getAddress(args[0] as string) !== jar) throw new NotOurCall("This approval names the jar in the draw record as the spender, nothing else.");
    if ((args[1] as bigint) !== amount) throw new NotOurCall("An approval is for the exact amount the tip takes, never more.");
    return { name, args };
  }
  if (to !== jar) throw new NotOurCall(`${name} goes to the jar in the draw record, nothing else.`);
  drawRules(rec, name as "tip" | "enter" | "close" | "expire" | "claimPrize", value, args);
  return { name, args };
}

// ---- World ID: the badge claim (WORLD-PLAN G-J3) ----
// access0x1.com/api/hook/human/voucher answers a World proof with a signed voucher and the one call that claims it: CredentialSbt.claim on
// the badges the record names. The server built that call; it is checked HERE before any wallet sees it, so a server that answered with
// anything else (another contract, another wallet, another credential, a value, bytes after the arguments) gets nothing sent. Who signed
// the voucher is the contract's own check: claim reverts unless the issuer it names holds ISSUER_ROLE and signed exactly these fields.

/** CredentialSbt.claim, as the Access0x1 repository's src/CredentialSbt.sol declares it (selector 0x851eb79d, pinned in a test). */
export const CREDENTIAL_ABI = parseAbi([
  "function claim(address issuer, address subject, bytes32 credType, uint8 level, uint64 expiresAt, uint256 nonce, uint256 deadline, bytes signature) returns (uint256 tokenId)",
]);
/** The badge HumanCheck counts: keccak256("access0x1.human"), the type the check was deployed with (script/UnichainSepoliaHuman.s.sol). */
export const HUMAN_CRED_TYPE: Hex = keccak256(toHex("access0x1.human"));

/** World verification is open on a network only where its record names real badges (not the hand-kept TEST list) and the check that reads them. */
/** What a badge claim needs of a record: Unichain Sepolia's, or Ethereum's draw record (which has no hand-kept test list). */
type BadgeRecord = { chainName: string; badges: Address | null; humanCheck: Address | null; badgesTest?: boolean };
export const verifyOpen = (rec: BadgeRecord): boolean => rec.badges !== null && rec.humanCheck !== null && rec.badgesTest !== true;

/** The claim, checked against the record and the wallet that will send it. Returns the issuer and the voucher's nonce; throws NotOurCall otherwise. */
export function assertClaimCall(rec: BadgeRecord, call: { to: string; data: Hex; value?: bigint }, from: Address): { issuer: Address; nonce: bigint } {
  if (!verifyOpen(rec)) throw new NotOurCall(`World verification does not run on ${rec.chainName}: its record names no badges and check, or only a test list.`);
  if ((call.value ?? 0n) !== 0n) throw new NotOurCall("A badge claim carries no value.");
  if (getAddress(call.to) !== getAddress(rec.badges as Address)) throw new NotOurCall("A badge claim goes to the badges in the record, nothing else.");
  let decoded: { functionName: string; args?: readonly unknown[] };
  try {
    decoded = decodeFunctionData({ abi: CREDENTIAL_ABI, data: call.data });
  } catch {
    throw new NotOurCall("That is not a badge claim.");
  }
  const again = encodeFunctionData({ abi: CREDENTIAL_ABI, functionName: "claim", args: decoded.args as never });
  if (again.toLowerCase() !== call.data.toLowerCase()) throw new NotOurCall("The claim carries bytes the call does not allow.");
  const [issuer, subject, credType, , , nonce] = decoded.args as [Address, Address, Hex, number, bigint, bigint, bigint, Hex];
  if (getAddress(subject) !== getAddress(from)) throw new NotOurCall("This badge is for another wallet: only the wallet that asked may claim it.");
  if (credType.toLowerCase() !== HUMAN_CRED_TYPE) throw new NotOurCall("This is not the verified-human badge.");
  if (getAddress(issuer) === ZERO) throw new NotOurCall("A claim names its issuer.");
  return { issuer: getAddress(issuer), nonce };
}

// ---- The testnets: StockLend (the Lend page, Sepolia and Robinhood Chain testnet) ----
// Every call goes to the StockLend the network's record names (deployment.ts lend), for the person's own account: what is lent is lent for
// them, what is withdrawn goes to them, a position is theirs. LEND WITH names a coin the record lists (each one the gate routes to USDG) and a
// minimum of USDG above zero; BRING names a pool of the record exactly, a minimum of shares above zero. An approval names StockLend as the
// spender for exactly the amount of the call it goes with, of the coin that call takes. Only a LEND WITH of the network's own ETH carries a
// value, and exactly its amount. Nothing of this table passes on another page, and nothing of another table passes here.

/** StockLend's calls, views and events, written from src/helpers/StockLend.sol; extend/tests/lend.test.ts checks each selector against the table. */
export const STOCK_LEND_ABI = parseAbi([
  "struct PoolKey { address currency0; address currency1; uint24 fee; int24 tickSpacing; address hooks; }",
  "struct Position { address holder; uint256 shares; uint256 scaledDebt; PoolKey key; }",
  "function lend(uint256 amount, address to) returns (uint256 shares)",
  "function lendWith(address tokenIn, uint256 amountIn, uint256 minUsdg, address to, uint256 deadline) payable returns (uint256 shares)",
  "function withdraw(uint256 shares, address to) returns (uint256 amount)",
  "function bring(PoolKey key, uint256 stockIn, uint256 maxBorrow, uint256 minShares, uint256 deadline) returns (uint256 id)",
  "function repay(uint256 id, uint256 amount) returns (uint256 paid)",
  "function exit(uint256 id, uint256 min0, uint256 min1, uint256 deadline) returns (uint256 stockOut, uint256 usdgOut)",
  "function totalAssets() view returns (uint256)",
  "function totalSupply() view returns (uint256)",
  "function balanceOf(address) view returns (uint256)",
  "function rateBps() view returns (uint256)",
  "function cash() view returns (uint256)",
  "function nextId() view returns (uint256)",
  "function feeBps() view returns (uint256)",
  "function positionOf(uint256 id) view returns (Position)",
  "function debtOf(uint256 id) view returns (uint256)",
  "function valueOf(uint256 id) view returns (uint256)",
  "event LentWith(address indexed lender, address tokenIn, uint256 amountIn, uint256 usdgIn)",
  "event Brought(uint256 indexed id, address indexed holder, bytes32 indexed pool, uint256 stockIn, uint256 borrowed, uint256 shares)",
  "error Busy()",
  "error NothingIn()",
  "error NotHolder()",
  "error NoPosition()",
  "error NotUsdgPool()",
  "error NoPrice()",
  "error TooMuchDebt()",
  "error TooFewShares()",
  "error ShortCash()",
  "error Expired()",
]);
/** StockStarter's call (src/helpers/StockStarter.sol): open a stock's USDG pool on the hook with its first deposit. */
export const STOCK_STARTER_ABI = parseAbi([
  "function start(address stock, address tokenIn, uint256 amountIn, uint256 minShares, address to, uint256 deadline) returns (bytes32 id, uint256 shares)",
  "event Started(bytes32 indexed id, address indexed holder, address stock, address tokenIn, uint256 amountIn, uint256 shares)",
  "function shareBps() view returns (uint16)",
  "function lists() view returns (address[] to, uint16[] bps)",
  "error ShortArrival()",
  "error NoPrice()",
  "error NothingIn()",
  "error SameCoin()",
  "error TooSmall()",
  "error TooFewShares()",
  "error Busy()",
  "error NativeIn()",
  "error Expired()",
]);
/** LenderPot's calls and views (src/helpers/LenderPot.sol): the verified humans' tenth of StockLend's interest fee. */
export const LENDER_POT_ABI = parseAbi([
  "function stake(uint256 amount)",
  "function withdraw(uint256 amount)",
  "function claim() returns (uint256 amount)",
  "function split() returns (uint256 fresh)",
  "function unsplit() view returns (uint256)",
  "function earned(address who) view returns (uint256)",
  "function stakeOf(address) view returns (uint256)",
  "function totalStaked() view returns (uint256)",
  "function potHeld() view returns (uint256)",
  "function streamEnd() view returns (uint256)",
  "function human() view returns (address)",
  "function owners() view returns (address[], uint16[])",
  "error NotHuman()",
  "error NothingIn()",
  "error TooMuch()",
  "error Busy()",
]);
const POT_CALLS: readonly LendCall[] = ["stakeLend", "unstakeLend", "claimStake", "splitPot"];
const LEND_FN: Record<LendCall, "lend" | "lendWith" | "withdraw" | "start" | "bring" | "repay" | "exit" | "stake" | "claim" | "split"> = {
  stakeLend: "stake",
  unstakeLend: "withdraw",
  claimStake: "claim",
  splitPot: "split",
  lendUsdg: "lend",
  lendWith: "lendWith",
  withdrawLend: "withdraw",
  startPool: "start",
  bring: "bring",
  repayLoan: "repay",
  exitLoan: "exit",
};
export const LEND_CALLS = Object.keys(LEND_FN) as LendCall[];

export type LendArgs =
  | { name: "lendUsdg"; amount: bigint }
  | { name: "lendWith"; coin: Address; amount: bigint; minUsdg: bigint; deadline: bigint }
  | { name: "withdrawLend"; shares: bigint }
  | { name: "stakeLend"; shares: bigint }
  | { name: "unstakeLend"; shares: bigint }
  | { name: "claimStake" }
  | { name: "splitPot" }
  | { name: "startPool"; pool: LendPool; tokenIn: Address; amount: bigint; minShares: bigint; deadline: bigint }
  | { name: "bring"; pool: LendPool; stockIn: bigint; maxBorrow: bigint; minShares: bigint; deadline: bigint }
  | { name: "repayLoan"; id: bigint; amount: bigint }
  | { name: "exitLoan"; id: bigint; min0: bigint; min1: bigint; deadline: bigint };

const lendKeyOf = (rec: LendRecord, pool: LendPool): PoolKey => ({ ...pool.key, hooks: rec.hook });

/** One StockLend call for `who`, on the record's network. */
export function buildLendCall(rec: LendRecord, a: LendArgs, who: Address, code = builderCode()): Built {
  const me = getAddress(who);
  let data: Hex;
  let value = 0n;
  switch (a.name) {
    case "lendUsdg":
      data = encodeFunctionData({ abi: STOCK_LEND_ABI, functionName: "lend", args: [a.amount, me] });
      break;
    case "lendWith":
      data = encodeFunctionData({ abi: STOCK_LEND_ABI, functionName: "lendWith", args: [getAddress(a.coin), a.amount, a.minUsdg, me, a.deadline] });
      if (getAddress(a.coin) === ZERO) value = a.amount;
      break;
    case "withdrawLend":
      data = encodeFunctionData({ abi: STOCK_LEND_ABI, functionName: "withdraw", args: [a.shares, me] });
      break;
    case "stakeLend":
    case "unstakeLend":
    case "claimStake":
    case "splitPot": {
      const fn = LEND_FN[a.name] as "stake" | "withdraw" | "claim" | "split";
      data =
        fn === "stake" || fn === "withdraw"
          ? encodeFunctionData({ abi: LENDER_POT_ABI, functionName: fn, args: [(a as { shares: bigint }).shares] })
          : encodeFunctionData({ abi: LENDER_POT_ABI, functionName: fn });
      return { name: a.name, to: rec.lenderPot, value, ...withSuffix(data, code), words: entry(a.name).words };
    }
    case "startPool":
      if (!rec.starter) throw new NotOurCall(`${rec.chainName} has no StockStarter in its record.`);
      data = encodeFunctionData({ abi: STOCK_STARTER_ABI, functionName: "start", args: [a.pool.stock.address, getAddress(a.tokenIn), a.amount, a.minShares, me, a.deadline] });
      return { name: a.name, to: rec.starter, value, ...withSuffix(data, code), words: entry(a.name).words };
    case "bring":
      data = encodeFunctionData({ abi: STOCK_LEND_ABI, functionName: "bring", args: [lendKeyOf(rec, a.pool), a.stockIn, a.maxBorrow, a.minShares, a.deadline] });
      break;
    case "repayLoan":
      data = encodeFunctionData({ abi: STOCK_LEND_ABI, functionName: "repay", args: [a.id, a.amount] });
      break;
    case "exitLoan":
      data = encodeFunctionData({ abi: STOCK_LEND_ABI, functionName: "exit", args: [a.id, a.min0, a.min1, a.deadline] });
      break;
  }
  return { name: a.name, to: rec.stockLend, value, ...withSuffix(data, code), words: entry(a.name).words };
}

/** The approval a LEND, REPAY, LEND WITH (a token) or BRING needs: StockLend as the spender, exactly the call's amount of the coin it takes;
 *  a START's names the record's StockStarter instead. */
export function buildLendApprove(rec: LendRecord, token: Address, amount: bigint, code = builderCode(), spender: Address = rec.stockLend): Built {
  const data = encodeFunctionData({ abi: ERC20_ABI, functionName: "approve", args: [spender, amount] });
  return { name: "approve", to: getAddress(token), value: 0n, ...withSuffix(data, code), words: entry("approve").words };
}

/** What a lend call is checked against: whose account it is for, and for an approval, the StockLend call it goes with. */
export type LendContext = { from: Address; forCall?: { to: string; data: Hex; value?: bigint } };

/** The coin a StockLend call takes from the wallet, and how much: null for a call that takes none (withdraw, exit) or pays in ETH. */
function takesOf(rec: LendRecord, name: LendCall, args: readonly unknown[]): { coin: Address; amount: bigint } | null {
  if (name === "lendUsdg") return { coin: rec.usdg.address, amount: args[0] as bigint };
  if (name === "repayLoan") return { coin: rec.usdg.address, amount: args[1] as bigint };
  if (name === "lendWith") return getAddress(args[0] as string) === ZERO ? null : { coin: getAddress(args[0] as string), amount: args[1] as bigint };
  if (name === "startPool") return { coin: getAddress(args[1] as string), amount: args[2] as bigint };
  if (name === "stakeLend") return { coin: rec.stockLend, amount: args[0] as bigint }; // the lend shares are StockLend's own token
  if (name === "bring") {
    const k = args[0] as PoolKey;
    const usdg = rec.usdg.address;
    return { coin: getAddress(k.currency0) === usdg ? getAddress(k.currency1) : getAddress(k.currency0), amount: args[1] as bigint };
  }
  return null;
}

/** The Lend page's table, enforced. Returns the decoded call; throws NotOurCall for anything else. */
export function assertLendCall(rec: LendRecord, call: { to: string; data: Hex; value?: bigint }, ctx: LendContext): { name: LendCall | "approve"; args: readonly unknown[] } {
  const me = getAddress(ctx.from);
  const value = call.value ?? 0n;
  const stripped = decodeSuffix(call.data);
  const data = (stripped ? stripped.txData : call.data) as Hex;
  const selector = data.slice(0, 10).toLowerCase();
  const isApprove = selector === entry("approve").selector;
  const name = isApprove ? "approve" : LEND_CALLS.find((n) => entry(n).selector === selector);
  if (!name) throw new NotOurCall(`Selector ${selector} is not a call of the Lend page.`);
  const abi = (isApprove ? ERC20_ABI : name === "startPool" ? STOCK_STARTER_ABI : POT_CALLS.includes(name as LendCall) ? LENDER_POT_ABI : STOCK_LEND_ABI) as Abi;
  let decoded: { functionName: string; args?: readonly unknown[] };
  try {
    decoded = decodeFunctionData({ abi, data }) as { functionName: string; args?: readonly unknown[] };
  } catch {
    throw new NotOurCall("The call's data does not decode exactly: extra or missing bytes.");
  }
  if (!isApprove && decoded.functionName !== LEND_FN[name as LendCall]) throw new NotOurCall("The call's function is not the one its selector names.");
  const again = encodeFunctionData({ abi, functionName: decoded.functionName, args: decoded.args } as never);
  if (again.toLowerCase() !== data.toLowerCase()) throw new NotOurCall("The call carries bytes the table does not allow.");
  const args = decoded.args ?? [];
  const to = getAddress(call.to);
  if (name === "approve") {
    if (value !== 0n) throw new NotOurCall("An approval carries no value.");
    if (!ctx.forCall) throw new NotOurCall("An approval to StockLend goes with the call it is for.");
    const inner = assertLendCall(rec, ctx.forCall, { from: me });
    const takes = takesOf(rec, inner.name as LendCall, inner.args);
    if (!takes) throw new NotOurCall("That call takes no token from you: it needs no approval.");
    if (to !== takes.coin) throw new NotOurCall("The approval is for the coin the call takes, nothing else.");
    const spender = inner.name === "startPool" ? rec.starter : inner.name === "stakeLend" ? rec.lenderPot : rec.stockLend;
    if (!spender || getAddress(args[0] as string) !== spender) throw new NotOurCall("This approval names the record's StockLend (or for START its StockStarter) as the spender, nothing else.");
    if ((args[1] as bigint) !== takes.amount) throw new NotOurCall("An approval is for exactly the amount of the call, never more.");
    return { name: "approve", args };
  }
  const n = name as LendCall;
  const where = n === "startPool" ? rec.starter : POT_CALLS.includes(n) ? rec.lenderPot : rec.stockLend;
  if (to !== where) throw new NotOurCall("A Lend page call goes to the record's StockLend (START to its StockStarter), nothing else.");
  const ethIn = n === "lendWith" && getAddress(args[0] as string) === ZERO;
  if (ethIn ? value !== (args[1] as bigint) : value !== 0n) throw new NotOurCall("Only LEND WITH ETH carries a value, and exactly its amount.");
  const positive = (x: unknown, what: string) => {
    if ((x as bigint) <= 0n) throw new NotOurCall(`${what} is more than nothing.`);
  };
  switch (n) {
    case "lendUsdg":
      positive(args[0], "The amount lent");
      if (getAddress(args[1] as string) !== me) throw new NotOurCall("You lend for your own wallet, nobody else's.");
      break;
    case "lendWith": {
      const coin = getAddress(args[0] as string);
      if (!rec.coins.some((c) => c.address === coin)) throw new NotOurCall("LEND WITH takes a coin the record lists, nothing else.");
      positive(args[1], "The amount paid in");
      positive(args[2], "The least USDG accepted");
      if (getAddress(args[3] as string) !== me) throw new NotOurCall("You lend for your own wallet, nobody else's.");
      break;
    }
    case "withdrawLend":
      positive(args[0], "The shares burned");
      if (getAddress(args[1] as string) !== me) throw new NotOurCall("Your USDG goes to your own wallet, nowhere else.");
      break;
    case "stakeLend":
    case "unstakeLend":
      positive(args[0], "The lend shares");
      break;
    case "claimStake":
    case "splitPot":
      break;
    case "startPool": {
      const stock = getAddress(args[0] as string);
      if (!rec.pools.some((p) => p.stock.address === stock)) throw new NotOurCall("START opens the pool of a stock the record lists, nothing else.");
      const tokenIn = getAddress(args[1] as string);
      if (tokenIn !== stock && tokenIn !== rec.usdg.address && !rec.coins.some((c) => c.address === tokenIn && c.address !== ZERO))
        throw new NotOurCall("START is paid in a token the record lists (the stock, USDG or another the gate routes), never ETH or anything else.");
      positive(args[2], "The amount put in");
      positive(args[3], "The least shares accepted");
      if (getAddress(args[4] as string) !== me) throw new NotOurCall("The pool's first shares go to your own wallet, nobody else's.");
      break;
    }
    case "bring": {
      const k = args[0] as PoolKey;
      const pool = rec.pools.find((p) => sameKey(k, lendKeyOf(rec, p)));
      if (!pool) throw new NotOurCall("BRING goes to a pool the record lists, nothing else.");
      positive(args[1], "The token brought");
      positive(args[3], "The least shares accepted");
      break;
    }
    case "repayLoan":
      positive(args[0], "The position number");
      positive(args[1], "The amount repaid");
      break;
    case "exitLoan":
      positive(args[0], "The position number");
      break;
  }
  return { name: n, args };
}
