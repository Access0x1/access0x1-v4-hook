// WHERE THE NUMBERS COME FROM, AND SAYING SO. The Overview and Sales pages show payments, and a payment's source is part of what it is: the
// sample (always tagged), the chain itself (the router's own PaymentReceived events), or an index of the chain (The Graph). The page that shows
// them always says which, and when. A chosen source that cannot be read gives no payments and the reason: it never falls back to another source
// in silence, because a sample shown as if it were the chain is exactly the lie a dashboard must not tell.
//
// Why both the chain and an index. The chain answers "this payment, exactly": it is the truth, with nothing in between, and it is how a receipt
// is made. But a public node will only search a short range of blocks at a time, and a two-second chain makes nine thousand blocks about five
// hours. So history over weeks (a chart, totals, a list of everything a payer has paid) is what an index is for; and an index is a derived view
// (it can lag, and it is someone else's service), so each row it gives still opens its receipt, which is read from the chain.
//
//   KIT_SALES_SOURCE  sample (default) | chain | graph     the source the pages use unless the address says ?source=
//   KIT_GRAPH_URL     the subgraph's query address, with its key, server-only (lib/graph.ts)

import type { Address, Hex } from "viem";
import { PAYMENT_EVENT } from "./receipt";
import { sampleSales, type Asset, type Payment, type SalesSource, type Snapshot } from "./sales";

export const SOURCES = ["sample", "chain", "graph"] as const satisfies readonly SalesSource[];
export const isSource = (value: unknown): value is SalesSource => SOURCES.some((s) => s === value);

/** The source to use: the address's ?source=, else the environment's, else the sample. A value that is not a source is ignored. */
export function chooseSource(param: string | string[] | undefined, env: Record<string, string | undefined> = process.env): SalesSource {
  const asked = Array.isArray(param) ? param[0] : param;
  if (isSource(asked)) return asked;
  return isSource(env.KIT_SALES_SOURCE) ? env.KIT_SALES_SOURCE : "sample";
}

export const SOURCE_NAMES: Record<SalesSource, string> = { sample: "Sample", chain: "The chain", graph: "The Graph" };

/** How many blocks a public node can be asked to search at once (most allow ten thousand). */
export const CHAIN_WINDOW_BLOCKS = 9_000n;
/** The most payments and the most distinct blocks one read will take, so a busy merchant cannot make a page slow. */
export const CHAIN_MAX_LOGS = 200;

type RawLog = { args: { buyer: Address; token: Address; grossAmount: bigint; feeAmount: bigint; netAmount: bigint }; transactionHash: Hex; blockNumber: bigint; logIndex: number };
export type LogReader = {
  getBlockNumber(): Promise<bigint>;
  getBlock(args: { blockNumber: bigint }): Promise<{ timestamp: bigint }>;
  getLogs(args: { address: Address; event: unknown; args: { merchantId: bigint }; fromBlock: bigint; toBlock: bigint }): Promise<readonly RawLog[]>;
};
export type SalesRecord = { name: string; router: { address: Address }; usdc: { address: Address; decimals: number } };

const iso = (seconds: bigint): string => new Date(Number(seconds) * 1000).toISOString();

/** The payments to one merchant in the router's last `CHAIN_WINDOW_BLOCKS` blocks, in the recorded USDC, newest first. */
export async function readChainSales(reader: LogReader, rec: SalesRecord, merchantId: bigint | null): Promise<Snapshot> {
  const asset: Asset = { symbol: "USDC", decimals: rec.usdc.decimals };
  const none = (note: string, error?: string): Snapshot => ({ source: "chain", payments: [], asset, note, ...(error ? { error } : {}) });
  if (merchantId === null) return none("No merchant is set, so there is no one to read payments for.", "No merchant id (NEXT_PUBLIC_ACCESS0X1_MERCHANT).");
  try {
    const head = await reader.getBlockNumber();
    const from = head > CHAIN_WINDOW_BLOCKS ? head - CHAIN_WINDOW_BLOCKS : 0n;
    const logs = await reader.getLogs({ address: rec.router.address, event: PAYMENT_EVENT[0], args: { merchantId }, fromBlock: from, toBlock: head });
    const mine = logs.filter((l) => l.args.token.toLowerCase() === rec.usdc.address.toLowerCase());
    const other = logs.length - mine.length;
    const taken = [...mine].sort((a, b) => (a.blockNumber === b.blockNumber ? b.logIndex - a.logIndex : a.blockNumber < b.blockNumber ? 1 : -1)).slice(0, CHAIN_MAX_LOGS);
    const times = new Map<bigint, string>();
    for (const blockNumber of new Set(taken.map((l) => l.blockNumber))) times.set(blockNumber, iso((await reader.getBlock({ blockNumber })).timestamp));
    const [start, end] = await Promise.all([reader.getBlock({ blockNumber: from }), reader.getBlock({ blockNumber: head })]);
    const hours = Math.max(1, Math.round(Number(end.timestamp - start.timestamp) / 3600));
    const payments: Payment[] = taken.map((l) => ({
      id: `${l.transactionHash}:${l.logIndex}`,
      tx: l.transactionHash,
      at: times.get(l.blockNumber) as string,
      payer: l.args.buyer,
      gross: l.args.grossAmount,
      fee: l.args.feeAmount,
      net: l.args.netAmount,
    }));
    const clipped = mine.length > taken.length ? ` Only the newest ${CHAIN_MAX_LOGS} are shown.` : "";
    const elsewhere = other > 0 ? ` ${other} payment${other === 1 ? "" : "s"} in another token ${other === 1 ? "is" : "are"} not counted.` : "";
    return { source: "chain", payments, asset, block: head.toString(), note: `Read from the chain: the last ${CHAIN_WINDOW_BLOCKS.toLocaleString("en-US")} blocks of ${rec.name}, about ${hours} hour${hours === 1 ? "" : "s"}, up to block ${head.toLocaleString("en-US")}.${clipped}${elsewhere}` };
  } catch (error) {
    const reason = error instanceof Error ? (error.message.split("\n")[0] ?? "The read failed.") : "The read failed.";
    return none("The chain could not be read, so no payments are shown.", reason);
  }
}

/** The sample, dated to `now`. */
export function sampleSnapshot(now: string, asset: Asset): Snapshot {
  return { source: "sample", payments: sampleSales(now), asset, note: "Sample data: sixty days of invented payments, so the page can be seen full. Nothing here happened." };
}
