// THE ONLY PLACE OUR PAGES BUILD A TRANSACTION, and the check every transaction passes before it reaches a wallet (extend/wallet.ts calls
// assertOurCall again at the last step). It enforces extend/calls.json: the function is listed, the target is the fixed one, no native
// value except a JOIN into a pool whose first coin is the network's own (ETH), which carries exactly its ETH maximum, and a price-restoring
// swap that puts ETH in, which carries exactly its most; an approval is for the exact amount shown with the hook (or, for the coin a restoring
// swap puts in, the record's swap router) as the spender and never for ETH; a swap is only the one extend/restore.ts planned, in this pool,
// exact input, its price limit Chainlink's price; and nothing follows the arguments except an ERC-8021 builder-code suffix
// (sdk/attribution.ts, the repository's own encoder, used as it is).

import { decodeFunctionData, encodeFunctionData, getAddress, parseAbi, type Abi, type Address, type Hex } from "viem";
import { appendSuffix, decodeSuffix } from "../../sdk/attribution";
import abiJson from "./mandate.abi.json";
import partrJson from "./partr.abi.json";
import table from "./calls.json";
import type { MandateRecord, PoolKey } from "./deployment";

export const MANDATE_ABI = abiJson as Abi;
/** Part R's contracts (file 08), each one's ABI from forge's build through script/agent-file.py, its selectors checked there. */
export const PARTR_ABI = partrJson as unknown as Record<"HumanCheck" | "HumanRebate" | "TipJar" | "FloorToDollars", Abi>;
export const ERC20_ABI = parseAbi([
  "function approve(address spender, uint256 amount) returns (bool)",
  "function allowance(address owner, address spender) view returns (uint256)",
  "function balanceOf(address owner) view returns (uint256)",
  "function decimals() view returns (uint8)",
  "function symbol() view returns (string)",
]);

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

export type CallName = "exit" | "join" | "steer" | "approve" | "swap";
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

export function buildSteer(rec: MandateRecord, key: PoolKey, a: { lower: number; upper: number; sender: Address; deadline: bigint; signature: Hex }, code = builderCode()): Built {
  const data = encodeFunctionData({ abi: MANDATE_ABI, functionName: "steer", args: [keyTuple(key), a.lower, a.upper, a.sender, a.deadline, a.signature] });
  return { name: "steer", to: hookOf(rec), value: 0n, ...withSuffix(data, code), words: entry("steer").words };
}

/** An approval of exactly `amount` of one token, to the hook (for a JOIN) or to the record's swap router (for a restoring swap). */
export function buildApprove(rec: MandateRecord, token: Address, amount: bigint, code = builderCode(), spender: "hook" | "router" = "hook"): Built {
  if (getAddress(token) === ZERO) throw new NotOurCall("The network's own coin needs no approval: it is sent with the call.");
  const to = spender === "router" ? routerOf(rec) : hookOf(rec);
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

/** What a call is checked against: the pool, the exact approval and who it names, and for a swap the plan it must equal. */
export type Context = { key?: PoolKey; exactApproval?: bigint; spender?: "hook" | "router"; restore?: RestoreCall };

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
  const abi = (name === "approve" ? ERC20_ABI : name === "swap" ? SWAP_ROUTER_ABI : MANDATE_ABI) as Abi;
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
    const key = ctx.key;
    if (!key) throw new NotOurCall("An approval needs the pool it is for.");
    if (to === ZERO) throw new NotOurCall("The network's own coin needs no approval.");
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
  if (to !== hook) throw new NotOurCall(`${name} goes to the hook in the record, nothing else.`);
  const key = args[0] as PoolKey;
  if (getAddress(key.hooks) !== hook) throw new NotOurCall("The pool key must name the hook in the record.");
  if (name === "join" && paysInEth(key)) {
    if (value !== (args[2] as bigint)) throw new NotOurCall("A JOIN paid in ETH carries exactly its ETH maximum, never more and never less.");
  } else if (value !== 0n) throw new NotOurCall("Our calls carry no native value, except a JOIN paid in ETH.");
  return { name, args };
}
