// THE RECEIPT: a payment is read from the chain, and every way the read can end has its own words. The reader is tested with a stand-in client
// that returns a real encoded PaymentReceived log (the same bytes the router writes), so the decoding is checked against the real event, not
// against itself.

import { encodeAbiParameters, encodeEventTopics, type Hex } from "viem";
import { describe, expect, it } from "vitest";

import { LOOKUP_WORDS, PAYMENT_EVENT, amountText, parseTx, readReceipt, receiptFileName, receiptJson, receiptText, shortAddress, whenText, type ReceiptView } from "../lib/receipt";

const ROUTER = "0xe92244e3368561faf21648146511DeDE3a475EB5";
const USDC = "0x036CbD53842c5426634e7929541eC2318f3dCF7e";
const BUYER = "0x70997970C51812dc3A010C7d01b50e0d17dc79C8";
const TX = `0x${"ab".repeat(32)}` as Hex;
const REC = { name: "Base Sepolia", explorer: "https://sepolia.basescan.org", router: { address: ROUTER as `0x${string}` }, usdc: { address: USDC as `0x${string}` } };

/** The log the router writes for a $1.00 payment that cost 1.000301 USDC, 1% of it kept as the fee. */
function paymentLog(overrides: { address?: string; token?: string } = {}) {
  const topics = encodeEventTopics({ abi: PAYMENT_EVENT, eventName: "PaymentReceived", args: { merchantId: 5n, buyer: BUYER, token: (overrides.token ?? USDC) as `0x${string}` } });
  const data = encodeAbiParameters(
    [{ type: "uint256" }, { type: "uint256" }, { type: "uint256" }, { type: "uint256" }, { type: "bytes32" }, { type: "uint64" }],
    [1_000_301n, 10_003n, 990_298n, 100_000_000n, `0x${"00".repeat(32)}`, 0n],
  );
  return { address: overrides.address ?? ROUTER, data, topics: topics as readonly Hex[] };
}

const reader = (over: Partial<{ status: string; logs: ReturnType<typeof paymentLog>[]; throws: Error; blockThrows: boolean }> = {}) => ({
  getTransactionReceipt: async () => {
    if (over.throws) throw over.throws;
    return { status: over.status ?? "success", blockNumber: 59_158_102n, logs: over.logs ?? [paymentLog()] };
  },
  getBlock: async () => {
    if (over.blockThrows) throw new Error("block unavailable");
    return { timestamp: 1_781_000_000n };
  },
});

describe("what a person pastes", () => {
  it("finds the hash in a bare hash, in an explorer link, and in text around it; and nothing in what is not one", () => {
    expect(parseTx(TX)).toBe(TX);
    expect(parseTx(`  ${TX}  `)).toBe(TX);
    expect(parseTx(`https://sepolia.basescan.org/tx/${TX}?foo=1`)).toBe(TX);
    expect(parseTx(`my payment was ${TX.toUpperCase().replace("0X", "0x")} yesterday`)).toBe(TX);
    expect(parseTx("0x1234")).toBeNull();
    expect(parseTx("")).toBeNull();
    expect(parseTx(`0x${"g".repeat(64)}`)).toBeNull();
  });
});

describe("amounts are written the way a person reads them", () => {
  it("keeps every digit that matters and at least the cents", () => {
    expect(amountText(1_000_301n, 6)).toBe("1.000301");
    expect(amountText(1_000_000n, 6)).toBe("1.00");
    expect(amountText(990_298n, 6)).toBe("0.990298");
    expect(amountText(10_003n, 6)).toBe("0.010003");
    expect(amountText(0n, 6)).toBe("0.00");
    expect(amountText(1_500_000n, 6)).toBe("1.50");
    expect(amountText(12_000_000_000n, 6)).toBe("12000.00");
  });
});

describe("reading a payment from the chain", () => {
  it("decodes the router's PaymentReceived log into a receipt, with the fee and what the merchant got", async () => {
    const result = await readReceipt(reader(), REC, TX);
    expect(result.kind).toBe("paid");
    if (result.kind !== "paid") return;
    expect(result.receipt).toMatchObject({
      status: "paid",
      merchantId: "5",
      asset: "USDC",
      gross: "1.000301",
      fee: "0.010003",
      net: "0.990298",
      block: "59158102",
      network: "Base Sepolia",
      tx: TX,
      fromChain: true,
    });
    expect(result.receipt.payer.toLowerCase()).toBe(BUYER.toLowerCase());
    expect(result.receipt.when).toBe(new Date(1_781_000_000 * 1000).toISOString());
    // the fee and the net add up to the gross: a receipt that does not add up is wrong
    expect(Number(result.receipt.fee) + Number(result.receipt.net)).toBeCloseTo(Number(result.receipt.gross), 6);
  });

  it("names a token that is not the recorded USDC by its address, never as USDC", async () => {
    const other = "0x1111111111111111111111111111111111111111";
    const result = await readReceipt(reader({ logs: [paymentLog({ token: other })] }), REC, TX);
    expect(result.kind === "paid" && result.receipt.asset.toLowerCase()).toBe(other);
  });

  it("a failed transaction is not a payment", async () => {
    expect((await readReceipt(reader({ status: "reverted" }), REC, TX)).kind).toBe("failed");
  });

  it("a successful transaction with no payment from this router is not a payment (a look-alike contract does not count)", async () => {
    expect((await readReceipt(reader({ logs: [] }), REC, TX)).kind).toBe("not-a-payment");
    expect((await readReceipt(reader({ logs: [paymentLog({ address: "0x2222222222222222222222222222222222222222" })] }), REC, TX)).kind).toBe("not-a-payment");
  });

  it("a transaction that does not exist is 'not found'; a chain that does not answer is 'unreadable', never 'paid'", async () => {
    expect((await readReceipt(reader({ throws: Object.assign(new Error('Transaction receipt with hash "0x" could not be found.'), { name: "TransactionReceiptNotFoundError" }) }), REC, TX)).kind).toBe("not-found");
    const down = await readReceipt(reader({ throws: new Error("fetch failed") }), REC, TX);
    expect(down.kind).toBe("unreadable");
    const noBlock = await readReceipt(reader({ blockThrows: true }), REC, TX);
    expect(noBlock.kind).toBe("unreadable");
  });

  it("every way a lookup can end has words, and none of them says the payment is paid", () => {
    for (const [kind, words] of Object.entries(LOOKUP_WORDS)) {
      expect(words.title.length, kind).toBeGreaterThan(0);
      expect(words.detail.length, kind).toBeGreaterThan(0);
      expect(`${words.title} ${words.detail}`, kind).not.toMatch(/\bpaid\b/i);
    }
  });
});

describe("the receipt as text and as a file", () => {
  const view: ReceiptView = { status: "paid", merchantId: "5", payer: BUYER, asset: "USDC", gross: "1.000301", fee: "0.010003", net: "0.990298", when: "2026-06-09T14:20:11.000Z", block: "59158102", network: "Base Sepolia", tx: TX, explorer: "https://sepolia.basescan.org", fromChain: true };

  it("says the same facts as the page, including the fee and what was checked", () => {
    const text = receiptText(view);
    expect(text).toContain("Paid 1.000301 USDC to merchant 5 on Base Sepolia");
    expect(text).toContain("The router's fee: 0.010003 USDC. The merchant receives 0.990298 USDC.");
    expect(text).toContain("When: 2026-06-09 14:20 UTC");
    expect(text).toContain(`Link: https://sepolia.basescan.org/tx/${TX}`);
    expect(text).toContain("read from the chain at block 59158102");
  });

  it("a sample says it is a sample and claims no check", () => {
    const text = receiptText({ ...view, fromChain: false });
    expect(text).toContain("Sample: this receipt was not read from any chain.");
    expect(text).not.toContain("Checked");
  });

  it("the file is named by the transaction, not by the payer, and the data file parses back", () => {
    expect(receiptFileName(view, "txt")).toBe("receipt-abababab.txt");
    expect(receiptFileName(view, "json")).toBe("receipt-abababab.json");
    expect(JSON.parse(receiptJson(view))).toEqual(view);
    expect(receiptFileName(view, "txt")).not.toContain(BUYER.slice(2, 10).toLowerCase());
  });

  it("writes a time with no zone left to guess, and an address short", () => {
    expect(whenText("2026-06-09T14:20:11.000Z")).toBe("2026-06-09 14:20 UTC");
    expect(shortAddress(BUYER)).toBe("0x7099…79C8");
    expect(shortAddress("0x1234")).toBe("0x1234");
  });
});
