// JOIN WITH A STOCK TOKEN ON A FORK OF ROBINHOOD CHAIN: the page's own reads, plan and sending (extend/lens.ts, extend/stocks.ts,
// extend/wallet.ts) against the whole kit deployed by `bash script/robinhood.sh serve` (stage 1, a day, stage 2 opened empty, a stand-in
// provider's join, a swap each way), with a stand-in Tesla holder. Each test starts from the same fork state (evm_snapshot / evm_revert).
//
// Skipped unless MANDATE_STOCKS_RPC_URL (the fork) and MANDATE_STOCKS_FILE (.forge/stocks.fork.json) are both set. Nothing here signs:
// anvil impersonates the holder (extend/tests/fork-wallet.js).

import { readFileSync } from "node:fs";
import { getAddress, keccak256, parseAbi, toBytes, type Address, type Hex } from "viem";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { parseStocks, stockKey, type StockRecord } from "../deployment";
import { permitDomainOf, rehearseStockJoin, stockClient, stockGasOf, stockHead, stockOfferOf, stockReceiptOf, stockSharesOf } from "../lens";
import { joinWithStock, minSharesOf, stockItems, STOCK_DEADLINE_SECONDS, type StockDeps } from "../stocks";
import { makeForkWallet } from "./fork-wallet.js";

vi.setConfig({ testTimeout: 300_000 });

const RPC = process.env.MANDATE_STOCKS_RPC_URL;
const FILE = process.env.MANDATE_STOCKS_FILE;
const ON = Boolean(RPC && FILE);
const IMPERSONATED = getAddress(`0x${keccak256(toBytes("mandate.stock-joiner")).slice(26)}`);
/** anvil's dev account 1: anvil signs for it, so it can sign a permit (script/robinhood.sh serve gives it 0.05 TSLA). */
const SIGNER = getAddress("0x70997970C51812dc3A010C7d01b50e0d17dc79C8");
let HOLDER = IMPERSONATED;
const AMOUNT = 10_000_000_000_000_000n; // 0.01 TSLA
const ERC20 = parseAbi(["function balanceOf(address) view returns (uint256)", "function allowance(address,address) view returns (uint256)"]);

const rpc = async (method: string, params: unknown[] = []) => {
  const r = await fetch(RPC!, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }) });
  const j = (await r.json()) as { result?: unknown; error?: { message: string } };
  if (j.error) throw new Error(`${method}: ${j.error.message}`);
  return j.result;
};

describe.skipIf(!ON)("Join with a Stock Token on a fork of Robinhood Chain", () => {
  const rec: StockRecord = ON ? parseStocks(JSON.parse(readFileSync(FILE!, "utf8"))) : (null as never);
  const TSLA = ON ? rec.coins[0]! : ("0x" as Address);
  let snap: unknown;
  beforeEach(async () => {
    snap = await rpc("evm_snapshot");
  });
  afterEach(async () => {
    await rpc("evm_revert", [snap]);
  });

  const bal = async (token: Address, who: Address) => (await stockClient().readContract({ address: token, abi: ERC20, functionName: "balanceOf", args: [who] })) as bigint;
  const allowance = async () => (await stockClient().readContract({ address: TSLA, abi: ERC20, functionName: "allowance", args: [HOLDER, rec.gate!] })) as bigint;

  /** Everything the page does from the moment the amount is typed: the reading, the rehearsed shares, the minimum, then the one press. */
  async function joinOnce(poolIndex: number, batch: boolean, holder: Address = IMPERSONATED) {
    HOLDER = holder;
    const entry = rec.pools[poolIndex]!;
    const key = stockKey(rec, entry.key);
    const h = await stockHead();
    const offer = (await stockOfferOf(rec, key, entry.id, TSLA, HOLDER, h.value.number, h.value.timestamp)).value;
    expect(offer.blocked).toBeNull();
    const approve = (offer.allowance ?? 0n) < AMOUNT;
    const preview = await rehearseStockJoin(
      HOLDER,
      stockItems(rec, { key, payIn0: offer.payIn0, tokenIn: TSLA, amountIn: AMOUNT, minShares: 1n, deadline: h.value.timestamp + STOCK_DEADLINE_SECONDS }, approve).map((i) => i.call),
    );
    if (!preview.ok) throw new Error(`the rehearsal refused: ${preview.message} ${preview.revert}`);
    const minShares = minSharesOf(preview.shares);
    const wallet = makeForkWallet({ rpc: RPC!, from: HOLDER, batch });
    const before = { shares: (await stockSharesOf(rec, HOLDER, entry.id, h.value.number)).shares.value, tsla: await bal(TSLA, HOLDER) };
    const deps: StockDeps = {
      provider: wallet as never,
      rec,
      account: HOLDER,
      canBatch: batch,
      pause: (ms) => new Promise((r) => setTimeout(r, Math.min(ms, 200))),
      fresh: async () => {
        const g = await stockHead();
        const o = (await stockOfferOf(rec, key, entry.id, TSLA, HOLDER, g.value.number, g.value.timestamp)).value;
        const permit = holder === SIGNER ? (await permitDomainOf(TSLA, HOLDER, rec.chainId, g.value.number)).value : null;
        return { allowance: o.allowance ?? 0n, balance: o.balance ?? 0n, now: g.value.timestamp, permit };
      },
      rehearse: (from, calls) => rehearseStockJoin(from, calls),
      receipt: (hash) => stockReceiptOf(hash),
      estimate: (from, call) => stockGasOf(from, call),
    };
    const done = await joinWithStock(deps, { key, payIn0: offer.payIn0, tokenIn: TSLA, amountIn: AMOUNT, minShares, coinName: "Tesla" });
    const after = { shares: (await stockSharesOf(rec, HOLDER, entry.id, done.block)).shares.value, tsla: await bal(TSLA, HOLDER) };
    return { done, wallet, offer, preview: preview.shares, minShares, gained: after.shares - before.shares, spent: before.tsla - after.tsla, key };
  }

  /** StockGate keeps nothing after a call, and the approval was spent to the last unit. */
  async function nothingLeft(key: { currency0: Address; currency1: Address }) {
    for (const t of new Set([TSLA, key.currency0, key.currency1])) expect(await bal(t, rec.gate!), `gate holds ${t}`).toBe(0n);
    expect(await allowance()).toBe(0n);
  }

  it("a wallet that sends calls together: Tesla into the USDG / NVIDIA pool (routed to USDG, then joined) in ONE confirmation", async () => {
    const r = await joinOnce(0, true);
    expect(r.offer.route.length).toBe(1); // TSLA to USDG through the pinned hookless pool
    expect(r.done.way).toBe("together");
    expect(r.wallet.prompts.length).toBe(1);
    expect(r.wallet.prompts[0]!.method).toBe("wallet_sendCalls");
    expect(r.spent).toBe(AMOUNT);
    expect(r.gained).toBeGreaterThanOrEqual(r.minShares);
    expect(r.gained).toBeLessThanOrEqual(r.preview);
    await nothingLeft(r.key);
    console.log(`TOGETHER: 1 confirmation, tx ${r.done.hashes[0]} block ${r.done.block}, shares ${r.gained} (preview ${r.preview}, min ${r.minShares})`);
  });

  it("any other wallet: the same join in TWO confirmations, approval then join, one press", async () => {
    const r = await joinOnce(0, false);
    expect(r.done.way).toBe("two");
    expect(r.wallet.prompts.map((p) => p.method)).toEqual(["eth_sendTransaction", "eth_sendTransaction"]);
    expect(r.spent).toBe(AMOUNT);
    expect(r.gained).toBeGreaterThanOrEqual(r.minShares);
    await nothingLeft(r.key);
    console.log(`TWO STEPS: approve ${r.done.hashes[0]}, join ${r.done.hashes[1]} block ${r.done.block}, shares ${r.gained} (min ${r.minShares})`);
  });

  it("Tesla into the Tesla / USDG pool: no route, StockDoor swaps only the part the mix needs, ONE confirmation together", async () => {
    const r = await joinOnce(1, true);
    expect(r.offer.route).toEqual([]);
    expect(r.wallet.prompts.length).toBe(1);
    // StockDoor hands back what the pool's mix did not need, in Tesla: never more than the amount leaves the wallet, and something does
    expect(r.spent).toBeLessThanOrEqual(AMOUNT);
    expect(r.spent).toBeGreaterThan(0n);
    expect(r.gained).toBeGreaterThanOrEqual(r.minShares);
    await nothingLeft(r.key);
  });

  it("the Tesla Stock Token's own permit, in a wallet that cannot batch: one free signature and ONE transaction, no approval transaction", async () => {
    const r = await joinOnce(0, false, SIGNER);
    expect(r.done.way).toBe("permit");
    expect(r.wallet.prompts.map((p) => p.method)).toEqual(["eth_signTypedData_v4", "eth_sendTransaction"]);
    expect(r.spent).toBe(AMOUNT);
    expect(r.gained).toBeGreaterThanOrEqual(r.minShares);
    await nothingLeft(r.key);
    console.log(`PERMIT: signature + 1 transaction ${r.done.hashes[0]} block ${r.done.block}, shares ${r.gained} (min ${r.minShares})`);
  });

  it("native ETH on Robinhood Chain into the USDG / NVIDIA pool: routed to USDG through the pinned ETH/USDG pool, ONE confirmation, no approval", async () => {
    const ETH = "0x0000000000000000000000000000000000000000" as Address;
    const entry = rec.pools[0]!;
    const key = stockKey(rec, entry.key);
    // 0.002 ETH (about $3.40), the size of the Tesla tests' 0.01 TSLA: the stand-in pool on the fork is thin, and 0.01 ETH (about $17)
    // moves its price past the hook's limit, so the hook refuses (PoolPriceOff) and the page's rehearsal stops it before any prompt
    const amount = 2_000_000_000_000_000n;
    const h = await stockHead();
    const offer = (await stockOfferOf(rec, key, entry.id, ETH, IMPERSONATED, h.value.number, h.value.timestamp)).value;
    expect(offer.blocked).toBeNull();
    expect(offer.route.length).toBe(1);
    const preview = await rehearseStockJoin(
      IMPERSONATED,
      stockItems(rec, { key, payIn0: offer.payIn0, tokenIn: ETH, amountIn: amount, minShares: 1n, deadline: h.value.timestamp + STOCK_DEADLINE_SECONDS }, false).map((i) => i.call),
    );
    if (!preview.ok) throw new Error(`the rehearsal refused: ${preview.message} ${preview.revert}`);
    const wallet = makeForkWallet({ rpc: RPC!, from: IMPERSONATED, batch: true });
    const before = (await stockSharesOf(rec, IMPERSONATED, entry.id, h.value.number)).shares.value;
    const done = await joinWithStock(
      {
        provider: wallet as never,
        rec,
        account: IMPERSONATED,
        canBatch: true,
        pause: (ms) => new Promise((r) => setTimeout(r, Math.min(ms, 200))),
        fresh: async () => {
          const g = await stockHead();
          const o = (await stockOfferOf(rec, key, entry.id, ETH, IMPERSONATED, g.value.number, g.value.timestamp)).value;
          return { allowance: 0n, balance: o.balance ?? 0n, now: g.value.timestamp, permit: null };
        },
        rehearse: (from, calls) => rehearseStockJoin(from, calls),
        receipt: (hash) => stockReceiptOf(hash),
        estimate: (from, call) => stockGasOf(from, call),
      },
      { key, payIn0: offer.payIn0, tokenIn: ETH, amountIn: amount, minShares: minSharesOf(preview.shares), coinName: "ETH" },
    );
    expect(done.way).toBe("join");
    expect(wallet.prompts.map((p) => p.method)).toEqual(["eth_sendTransaction"]);
    const gained = (await stockSharesOf(rec, IMPERSONATED, entry.id, done.block)).shares.value - before;
    expect(gained).toBeGreaterThanOrEqual(minSharesOf(preview.shares));
    expect(await stockClient().getBalance({ address: rec.gate! })).toBe(0n);
    for (const t of [key.currency0, key.currency1]) expect(await bal(t, rec.gate!)).toBe(0n);
    console.log(`ETH: 1 confirmation, tx ${done.hashes[0]} block ${done.block}, shares ${gained}`);
  });

  it("an approval already on the chain: the join alone, one eth_sendTransaction, even in a wallet that batches", async () => {
    HOLDER = IMPERSONATED; // an earlier test may have left the permit signer here
    const approved = (await rpc("eth_sendTransaction", [{ from: HOLDER, to: TSLA, data: `0x095ea7b3${rec.gate!.slice(2).toLowerCase().padStart(64, "0")}${AMOUNT.toString(16).padStart(64, "0")}` as Hex }])) as Hex;
    // anvil answers eth_sendTransaction with the hash before the block is mined: wait for the receipt, as a wallet does
    let receipt: { status: string } | null = null;
    for (let i = 0; i < 50 && !receipt; i++) {
      receipt = (await rpc("eth_getTransactionReceipt", [approved])) as { status: string } | null;
      if (!receipt) await new Promise((r) => setTimeout(r, 200));
    }
    expect(receipt?.status, "the approval itself was mined and succeeded").toBe("0x1");
    expect(await allowance()).toBe(AMOUNT);
    const r = await joinOnce(0, true);
    expect(r.done.way).toBe("join");
    expect(r.wallet.prompts.map((p) => p.method)).toEqual(["eth_sendTransaction"]);
    expect(r.spent).toBe(AMOUNT);
    await nothingLeft(r.key);
  });
});
