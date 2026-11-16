// THE CODE DOOR: your own server or script code calls the Access0x1 contracts directly.
//
// Typed helpers over viem. Every write is built by lib/calls.ts (so it is a listed call, to the recorded contract) and
// sent by whatever `sender` you give: a script with a key you control, or a server wallet. Reads change nothing.
// The router, lanes and USDC addresses are the ones in kit.record.json.

import type { Address, Hex } from "viem";
import { READ_ABI, buildApprove, buildClaim, buildPayToken, buildRegisterMerchant } from "../calls";
import type { ChainRecord, ReadClient } from "../record";

/** `MerchantRegistered(uint256 indexed id, ...)`: its first topic. The merchant id is the second topic. */
export const MERCHANT_REGISTERED_TOPIC = "0xb2f2bd3ca7855d65dec4248643b722cee4f4bb412df450060f8b1d0504ce9ddf";

export type Reader = ReadClient & {
  waitForTransactionReceipt(args: { hash: Hex }): Promise<{ status: string; logs: readonly { address: string; topics: readonly string[] }[] }>;
};
/** What can send a transaction: a viem wallet client with an account fits (`account` is its address). */
export type Sender = { account: Address; sendTransaction(args: { to: Address; data: Hex; value: bigint }): Promise<Hex> };

const read = (reader: ReadClient, address: Address, functionName: string, args: readonly unknown[]) => reader.readContract({ address, abi: READ_ABI, functionName, args });

async function mined(reader: Reader, hash: Hex, what: string) {
  const receipt = await reader.waitForTransactionReceipt({ hash });
  if (receipt.status !== "success") throw new Error(`${what} reverted: ${hash}`);
  return receipt;
}

/** The price of `usdAmount8` (a dollar amount with 8 decimals) in USDC units, as the router quotes it right now. */
export async function quote(reader: ReadClient, rec: ChainRecord, merchantId: bigint, usdAmount8: bigint): Promise<bigint> {
  return (await read(reader, rec.router.address, "quote", [merchantId, rec.usdc.address, usdAmount8])) as bigint;
}

/** The router's platform fee in basis points as it reads now (a merchant or an app can have a rule of its own on top of this default). */
export async function platformFeeBps(reader: ReadClient, rec: ChainRecord): Promise<number> {
  return Number(await read(reader, rec.router.address, "platformFeeBps", []));
}

/** A merchant's config as the router holds it. */
export async function readMerchant(reader: ReadClient, rec: ChainRecord, id: bigint) {
  const [payout, owner, feeRecipient, feeBps, active, nameHash] = (await read(reader, rec.router.address, "merchants", [id])) as readonly [Address, Address, Address, number, boolean, Hex];
  return { id, payout, owner, feeRecipient, feeBps, active, nameHash };
}

/** What the merchant is owed in USDC (its lane at the lanes contract), in USDC units. */
export async function owed(reader: ReadClient, rec: ChainRecord, payout: Address): Promise<bigint> {
  const lane = (await read(reader, rec.lanes.address, "laneId", [BigInt(rec.chainId), rec.usdc.address, payout])) as bigint;
  return (await read(reader, rec.lanes.address, "balanceOf", [payout, lane])) as bigint;
}

/** The merchant id a registerMerchant receipt carries: the second topic of the router's MerchantRegistered log. */
export function merchantIdFromLogs(rec: ChainRecord, logs: readonly { address: string; topics: readonly string[] }[]): bigint {
  const log = logs.find((l) => l.address.toLowerCase() === rec.router.address.toLowerCase() && l.topics[0] === MERCHANT_REGISTERED_TOPIC);
  if (!log?.topics[1]) throw new Error("The transaction was mined, but no MerchantRegistered log from the router was found.");
  return BigInt(log.topics[1]);
}

/** REGISTER: one transaction from any wallet. Returns the transaction and the new merchant id. */
export async function registerMerchant(io: { sender: Sender; reader: Reader }, rec: ChainRecord, p: { payout: Address; feeRecipient?: Address; feeBps?: number; nameHash?: Hex }) {
  const call = buildRegisterMerchant(rec, p);
  const hash = await io.sender.sendTransaction({ to: call.to, data: call.data, value: 0n });
  const receipt = await mined(io.reader, hash, "registerMerchant");
  return { hash, merchantId: merchantIdFromLogs(rec, receipt.logs) };
}

/** PAY: approve exactly the quoted amount if the allowance is short, then pay the price. Returns what it sent. */
export async function pay(io: { sender: Sender; reader: Reader }, rec: ChainRecord, p: { merchantId: bigint; usdAmount8: bigint; orderId: Hex }) {
  const gross = await quote(io.reader, rec, p.merchantId, p.usdAmount8);
  const allowance = (await read(io.reader, rec.usdc.address, "allowance", [io.sender.account, rec.router.address])) as bigint;
  let approveHash: Hex | undefined;
  if (allowance < gross) {
    const approval = buildApprove(rec, gross);
    approveHash = await io.sender.sendTransaction({ to: approval.to, data: approval.data, value: 0n });
    await mined(io.reader, approveHash, "approve");
  }
  const payment = buildPayToken(rec, p);
  const payHash = await io.sender.sendTransaction({ to: payment.to, data: payment.data, value: 0n });
  await mined(io.reader, payHash, "payToken");
  return { approveHash, payHash, gross };
}

/** CLAIM: the merchant (the sender) takes what it is owed in USDC from its lane. */
export async function claim(io: { sender: Sender; reader: Reader }, rec: ChainRecord): Promise<Hex> {
  const call = buildClaim(rec);
  const hash = await io.sender.sendTransaction({ to: call.to, data: call.data, value: 0n });
  await mined(io.reader, hash, "claim");
  return hash;
}
