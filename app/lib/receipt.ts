// A RECEIPT IS TRUE OR IT SAYS IT IS NOT. This reads one transaction from the recorded network and shows what the chain says about it: who paid,
// whom, how much, what the router kept, what the merchant got, and when. It never says "paid" for something it did not read: a transaction that
// is missing, that failed, or that is not a payment through this router each has its own words. The page that shows it (app/receipt/page.tsx) is
// a server page, so the receipt is the chain's answer, not a story the browser tells.
//
// The pure parts (finding a transaction hash in what a person pasted, the words, the file that is downloaded) are tested without a chain
// (tests/receipt.test.ts); the read is tested with a stand-in client, and run for real against a fork (npm run chain) in this repository's proof.

import { decodeEventLog, formatUnits, parseAbi, type Address, type Hex } from "viem";

/** The router's payment event (Access0x1Router.PaymentReceived): the one fact a receipt is made from. */
export const PAYMENT_EVENT = parseAbi([
  "event PaymentReceived(uint256 indexed merchantId, address indexed buyer, address indexed token, uint256 grossAmount, uint256 feeAmount, uint256 netAmount, uint256 usdAmount8, bytes32 orderId, uint64 srcChainSelector)",
]);

/** A receipt as the page shows it: every amount already in the units a person reads. */
export type ReceiptView = {
  status: "paid";
  merchantId: string;
  payer: string;
  asset: string;
  gross: string;
  fee: string;
  net: string;
  /** ISO 8601, UTC. */
  when: string;
  block: string;
  network: string;
  tx: string;
  explorer: string;
  /** True when this was read from a chain; false for the kit's sample. */
  fromChain: boolean;
};

/** The first transaction hash in what a person pasted: a bare hash, or a whole explorer link. */
export function parseTx(input: string): Hex | null {
  const match = /0x[0-9a-fA-F]{64}/.exec(input);
  return match ? (match[0].toLowerCase() as Hex) : null;
}

/** An amount in a token's smallest unit as the digits a person reads, with trailing zeros past the cents trimmed: 1000301 at 6 decimals is "1.000301", 1000000 is "1.00". */
export function amountText(raw: bigint, decimals: number): string {
  const text = formatUnits(raw, decimals);
  const [whole = "0", fraction = ""] = text.split(".");
  const trimmed = fraction.replace(/0+$/, "");
  return `${whole}.${trimmed.length >= 2 ? trimmed : trimmed.padEnd(2, "0")}`;
}

export type ReceiptLookup =
  | { kind: "paid"; receipt: ReceiptView }
  | { kind: "failed" }
  | { kind: "not-a-payment" }
  | { kind: "not-found" }
  | { kind: "unreadable"; reason: string };

/** The record's facts a receipt needs (a subset of ChainRecord, so a test can pass a small one). */
export type RecordFacts = { name: string; explorer: string; router: { address: Address }; usdc: { address: Address } };

type Reader = {
  getTransactionReceipt(args: { hash: Hex }): Promise<{ status: string; blockNumber: bigint; logs: readonly { address: string; data: Hex; topics: readonly Hex[] }[] }>;
  getBlock(args: { blockNumber: bigint }): Promise<{ timestamp: bigint }>;
};

const same = (a: string, b: string): boolean => a.toLowerCase() === b.toLowerCase();

/** Reads a payment from the chain. Each way it can fail is a different answer, so the page can say which. */
export async function readReceipt(reader: Reader, rec: RecordFacts, hash: Hex): Promise<ReceiptLookup> {
  let receipt: Awaited<ReturnType<Reader["getTransactionReceipt"]>>;
  try {
    receipt = await reader.getTransactionReceipt({ hash });
  } catch (error) {
    const text = error instanceof Error ? `${error.name} ${error.message}` : String(error);
    return /NotFound|could not be found|not found/i.test(text) ? { kind: "not-found" } : { kind: "unreadable", reason: text.split("\n")[0] ?? "the chain did not answer" };
  }
  if (receipt.status !== "success") return { kind: "failed" };
  for (const log of receipt.logs) {
    if (!same(log.address, rec.router.address)) continue;
    let event: ReturnType<typeof decodeEventLog<typeof PAYMENT_EVENT>>;
    try {
      event = decodeEventLog({ abi: PAYMENT_EVENT, data: log.data, topics: log.topics as [Hex, ...Hex[]] });
    } catch {
      continue;
    }
    const args = event.args as { merchantId: bigint; buyer: Address; token: Address; grossAmount: bigint; feeAmount: bigint; netAmount: bigint };
    let timestamp: bigint;
    try {
      timestamp = (await reader.getBlock({ blockNumber: receipt.blockNumber })).timestamp;
    } catch (error) {
      return { kind: "unreadable", reason: error instanceof Error ? (error.message.split("\n")[0] ?? "the block could not be read") : "the block could not be read" };
    }
    const usdc = same(args.token, rec.usdc.address);
    return {
      kind: "paid",
      receipt: {
        status: "paid",
        merchantId: args.merchantId.toString(),
        payer: args.buyer,
        asset: usdc ? "USDC" : args.token,
        gross: amountText(args.grossAmount, 6),
        fee: amountText(args.feeAmount, 6),
        net: amountText(args.netAmount, 6),
        when: new Date(Number(timestamp) * 1000).toISOString(),
        block: receipt.blockNumber.toString(),
        network: rec.name,
        tx: hash,
        explorer: rec.explorer,
        fromChain: true,
      },
    };
  }
  return { kind: "not-a-payment" };
}

/** The words for each way a lookup can end (never "paid" for anything but a payment that was read). */
export const LOOKUP_WORDS: Record<Exclude<ReceiptLookup["kind"], "paid">, { title: string; detail: string }> = {
  failed: { title: "That transaction did not go through", detail: "It was recorded as failed, so no money moved." },
  "not-a-payment": { title: "That is not a payment through this router", detail: "The transaction exists, but it has no payment from the router this copy checks." },
  "not-found": { title: "No such transaction on this network", detail: "Check the hash, and that it is on the network this copy reads." },
  unreadable: { title: "The network did not answer", detail: "Nothing was read, so nothing is said. Try again in a moment." },
};

/** "2026-06-09 14:20 UTC": a time with no zone left to guess. */
export const whenText = (iso: string): string => `${iso.slice(0, 10)} ${iso.slice(11, 16)} UTC`;

/** 0x7099…79C8 */
export { shortAddress } from "./identity";

/** The plain-text receipt that is downloaded: the same facts as the page, in the same words. */
export function receiptText(r: ReceiptView): string {
  return [
    "Receipt",
    `Paid ${r.gross} ${r.asset} to merchant ${r.merchantId} on ${r.network}`,
    `The router's fee: ${r.fee} ${r.asset}. The merchant receives ${r.net} ${r.asset}.`,
    `From: ${r.payer}`,
    `When: ${whenText(r.when)}`,
    `Transaction: ${r.tx}`,
    `Link: ${r.explorer}/tx/${r.tx}`,
    r.fromChain ? `Checked: read from the chain at block ${r.block}.` : "Sample: this receipt was not read from any chain.",
    "",
  ].join("\n");
}

/** The same receipt as data. */
export const receiptJson = (r: ReceiptView): string => `${JSON.stringify(r, null, 2)}\n`;

/** The file name a download gets: a receipt is named by what it is, never by who paid. */
export const receiptFileName = (r: ReceiptView, extension: "txt" | "json"): string => `receipt-${r.tx.slice(2, 10)}.${extension}`;
