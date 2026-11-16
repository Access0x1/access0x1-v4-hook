// THE CALLS TABLE: the only transactions this template's pages can build.
//
// Every button, script and helper that wants to send a transaction builds it here, and every transaction is checked
// against this table once more at the last step (`assertListed`) before it reaches a wallet:
//   - the call must be one of the four below (registerMerchant, approve, payToken, claim), by its function selector;
//   - it must go to the contract this table names for it, taken from kit.record.json (never from the caller);
//   - it never carries native value;
//   - the data must be exactly what the call encodes to (no extra bytes, no odd encoding);
//   - an approval goes to the router and is for EXACTLY the amount the page showed (or, only when the person picked a
//     "standing allowance" under a visible warning, any amount). There is no approval for all tokens, and no
//     transfer, permit or other call anywhere in the table.
// A test reads the source and fails the build if any other file can send a transaction (tests/gate.test.ts).
// An app built on the template may ADD calls in extend/; it can never remove or loosen these.

import { decodeFunctionData, encodeFunctionData, formatUnits, getAddress, keccak256, parseAbi, toBytes, toFunctionSelector, zeroAddress, zeroHash, type Address, type Hex } from "viem";
import type { ChainRecord } from "./record";

/** A dollar price as the router takes it: 8 decimals. The same rounding the pay button uses. */
export const usdToAmount8 = (usd: number): bigint => BigInt(Math.round(usd * 1e8));
/** A human order reference as 32 bytes: zero when there is none, else its keccak256. The same rule the pay button uses. */
export const orderIdHex = (orderId?: string): Hex => (orderId == null || orderId.length === 0 ? zeroHash : keccak256(toBytes(orderId)));

type Target = "router" | "lanes" | "usdc";

export const CALL_TABLE = {
  registerMerchant: {
    target: "router",
    signature: "function registerMerchant(address payout, address feeRecipient, uint16 feeBps, bytes32 nameHash) returns (uint256)",
    what: "Become a merchant: one transaction from any wallet",
  },
  approve: {
    target: "usdc",
    signature: "function approve(address spender, uint256 amount) returns (bool)",
    what: "Let the router take exactly the price, in USDC",
  },
  payToken: {
    target: "router",
    signature: "function payToken(uint256 merchantId, address token, uint256 usdAmount8, bytes32 orderId)",
    what: "Pay a merchant a price in dollars, in USDC",
  },
  claim: {
    target: "lanes",
    signature: "function claim(address asset)",
    what: "The merchant takes what it is owed",
  },
} as const satisfies Record<string, { target: Target; signature: string; what: string }>;

export type CallId = keyof typeof CALL_TABLE;
export const CALL_IDS = Object.keys(CALL_TABLE) as CallId[];

const ABIS = {
  registerMerchant: parseAbi([CALL_TABLE.registerMerchant.signature]),
  approve: parseAbi([CALL_TABLE.approve.signature]),
  payToken: parseAbi([CALL_TABLE.payToken.signature]),
  claim: parseAbi([CALL_TABLE.claim.signature]),
} as const;

/** The function selector of each listed call. */
export const SELECTORS = Object.fromEntries(CALL_IDS.map((id) => [id, toFunctionSelector(CALL_TABLE[id].signature)])) as Record<CallId, Hex>;

/** The reads the pages make. A read changes nothing, so the table does not restrict it. */
export const READ_ABI = parseAbi([
  "function quote(uint256 merchantId, address token, uint256 usdAmount8) view returns (uint256)",
  "function merchants(uint256 id) view returns (address payout, address owner, address feeRecipient, uint16 feeBps, bool active, bytes32 nameHash)",
  "function allowance(address owner, address spender) view returns (uint256)",
  "function laneId(uint256 chainId, address asset, address recipient) pure returns (uint256)",
  "function balanceOf(address owner, uint256 id) view returns (uint256)",
  "function platformFeeBps() view returns (uint16)",
]);

export class NotListed extends Error {
  constructor(message: string) {
    super(message);
    this.name = "NotListed";
  }
}

/** What a caller may add to the check. Both are decided by what the person was shown, never by the page's own code. */
export type Context = {
  /** The approval amount the page showed. An approval of any other amount is refused. */
  exactApproval?: bigint;
  /** The person chose a standing allowance under a visible warning: any approval amount to the router is allowed. */
  standingAllowance?: boolean;
};
export type Decoded = { id: CallId; args: readonly unknown[]; to: Address };
export type Built = { id: CallId; to: Address; data: Hex; value: 0n; signature: string; args: readonly unknown[] };

const same = (a: string, b: string) => a.toLowerCase() === b.toLowerCase();
const targetOf = (rec: ChainRecord, id: CallId): Address => {
  const t = CALL_TABLE[id].target;
  return t === "router" ? rec.router.address : t === "lanes" ? rec.lanes.address : rec.usdc.address;
};

const encode = (id: CallId, args: readonly unknown[]): Hex => encodeFunctionData({ abi: ABIS[id], functionName: id, args } as never);

/**
 * Refuses anything that is not a listed call, aimed at the right contract, with the right rules for its arguments.
 * Returns what the call decodes to. Throws NotListed otherwise.
 */
export function assertListed(rec: ChainRecord, tx: { to: string; data: string; value?: bigint }, ctx: Context = {}): Decoded {
  if ((tx.value ?? 0n) !== 0n) throw new NotListed("No listed call sends native value.");
  if (!/^0x([0-9a-fA-F]{2})*$/.test(tx.data) || tx.data.length < 10) throw new NotListed("That call has no function selector.");
  const selector = tx.data.slice(0, 10).toLowerCase();
  const id = CALL_IDS.find((k) => SELECTORS[k].toLowerCase() === selector);
  if (!id) throw new NotListed(`Not in the calls table: selector ${selector}.`);
  const want = targetOf(rec, id);
  if (!same(tx.to, want)) throw new NotListed(`${id} must go to ${want}, not ${tx.to}.`);

  let args: readonly unknown[];
  try {
    args = decodeFunctionData({ abi: ABIS[id], data: tx.data as Hex }).args as readonly unknown[];
  } catch {
    throw new NotListed(`The data of ${id} does not decode.`);
  }
  if (encode(id, args).toLowerCase() !== tx.data.toLowerCase()) throw new NotListed(`The data of ${id} has extra or non-standard bytes.`);

  if (id === "approve") {
    const [spender, amount] = args as [Address, bigint];
    if (!same(spender, rec.router.address)) throw new NotListed("An approval may only go to the router.");
    if (amount <= 0n) throw new NotListed("An approval must be for more than zero.");
    if (!ctx.standingAllowance && amount !== ctx.exactApproval) {
      throw new NotListed(ctx.exactApproval === undefined ? "An approval needs the exact amount the page showed." : `The approval (${amount}) is not the amount shown (${ctx.exactApproval}).`);
    }
  } else if (id === "payToken") {
    const [merchantId, token, usdAmount8] = args as [bigint, Address, bigint, Hex];
    if (!same(token, rec.usdc.address)) throw new NotListed("This template pays in USDC only.");
    if (merchantId <= 0n || usdAmount8 <= 0n) throw new NotListed("A payment needs a merchant and a price above zero.");
  } else if (id === "registerMerchant") {
    const [payout, , feeBps] = args as [Address, Address, number, Hex];
    if (same(payout, zeroAddress)) throw new NotListed("A merchant needs a payout address.");
    if (feeBps > 10_000) throw new NotListed("A fee cannot be above 10,000 basis points.");
  } else if (id === "claim") {
    const [asset] = args as [Address];
    if (!same(asset, rec.usdc.address)) throw new NotListed("This template claims USDC only.");
  }
  return { id, args, to: getAddress(tx.to) };
}

function build(rec: ChainRecord, id: CallId, args: readonly unknown[], ctx: Context = {}): Built {
  const built: Built = { id, to: targetOf(rec, id), data: encode(id, args), value: 0n, signature: CALL_TABLE[id].signature, args };
  assertListed(rec, built, ctx);
  return built;
}

export const buildRegisterMerchant = (rec: ChainRecord, p: { payout: Address; feeRecipient?: Address; feeBps?: number; nameHash?: Hex }) =>
  build(rec, "registerMerchant", [p.payout, p.feeRecipient ?? zeroAddress, p.feeBps ?? 0, p.nameHash ?? zeroHash]);

/** An approval to the router for exactly `amount` (the quote the page showed). */
export const buildApprove = (rec: ChainRecord, amount: bigint) => build(rec, "approve", [rec.router.address, amount], { exactApproval: amount });

export const buildPayToken = (rec: ChainRecord, p: { merchantId: bigint; usdAmount8: bigint; orderId: Hex }) =>
  build(rec, "payToken", [p.merchantId, rec.usdc.address, p.usdAmount8, p.orderId]);

export const buildClaim = (rec: ChainRecord) => build(rec, "claim", [rec.usdc.address]);

/** The call in plain words, with the exact values: what a person is shown before anything is signed. */
export function describe(rec: ChainRecord, call: { id: CallId; args: readonly unknown[]; to: Address }): string {
  const a = call.args;
  const at = `${call.to} on ${rec.name} (chain ${rec.chainId})`;
  switch (call.id) {
    case "registerMerchant":
      return `registerMerchant(payout ${a[0]}, feeRecipient ${a[1]}, feeBps ${a[2]}, nameHash ${a[3]}) on the router ${at}`;
    case "approve":
      return `approve(spender ${a[0]} [the router], amount ${a[1]} [${formatUnits(a[1] as bigint, rec.usdc.decimals)} USDC]) on USDC ${at}`;
    case "payToken":
      return `payToken(merchantId ${a[0]}, token ${a[1]} [USDC], usdAmount8 ${a[2]} [$${formatUnits(a[2] as bigint, 8)}], orderId ${a[3]}) on the router ${at}`;
    case "claim":
      return `claim(asset ${a[0]} [USDC]) on the lanes contract ${at}`;
  }
}

/** The same call as a Foundry command, for a person who prefers to send it from their own terminal. */
export function castLine(rec: ChainRecord, call: { signature: string; to: Address; args: readonly unknown[] }): string {
  const m = /^function (\w+)\(([^)]*)\)/.exec(call.signature);
  if (!m) throw new Error("unreadable call signature");
  const types = (m[2] ?? "")
    .split(",")
    .map((p) => p.trim().split(" ")[0])
    .filter(Boolean)
    .join(",");
  return `cast send ${call.to} "${m[1]}(${types})" ${call.args.map(String).join(" ")} --rpc-url ${rec.rpc} --account <your keystore name>`;
}
