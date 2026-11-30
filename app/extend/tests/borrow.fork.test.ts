// BORROW AGAINST A STOCK ON A FORK OF ROBINHOOD CHAIN: the page's own reads, steps and sending (extend/lens.ts, extend/borrow.ts,
// extend/wallet.ts) against the live Morpho Blue and the record's NVDA market, from a stand-in holder. The holder's NVDA comes from Morpho
// itself (it holds every market's collateral; anvil impersonates it), so no balance slot is guessed. Nothing here signs: anvil impersonates
// the holder (extend/tests/fork-wallet.js). Each test starts from the same fork state (evm_snapshot / evm_revert).
//
//   anvil --fork-url https://rpc.mainnet.chain.robinhood.com --auto-impersonate --port 8547
//   MANDATE_STOCKS_RPC_URL=http://127.0.0.1:8547 BORROW_FORK=1 npx vitest run extend/tests/borrow.fork.test.ts

import { getAddress, keccak256, parseAbi, toBytes, type Address } from "viem";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { borrowSteps, debtOf, maxBorrowOf, repaySteps, sendSteps, suggestedOf, type BorrowDeps } from "../borrow";
import { borrow } from "../deployment";
import { borrowReadOf, rehearseBorrow, stockClient, stockHead, stockReceiptOf } from "../lens";
import { makeForkWallet } from "./fork-wallet.js";

vi.setConfig({ testTimeout: 300_000 });

const RPC = process.env.MANDATE_STOCKS_RPC_URL;
const ON = Boolean(RPC && process.env.BORROW_FORK === "1");
const HOLDER = getAddress(`0x${keccak256(toBytes("mandate.borrower")).slice(26)}`);
const ERC20 = parseAbi(["function balanceOf(address) view returns (uint256)", "function transfer(address,uint256) returns (bool)"]);

const rpc = async (method: string, params: unknown[] = []) => {
  const r = await fetch(RPC!, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }) });
  const j = (await r.json()) as { result?: unknown; error?: { message: string } };
  if (j.error) throw new Error(`${method}: ${j.error.message}`);
  return j.result;
};

describe.skipIf(!ON)("Borrow against a stock on a fork of Robinhood Chain", () => {
  const m = borrow.markets.find((x) => x.symbol === "NVDA") ?? borrow.markets[0]!;
  const ONE = 10n ** BigInt(m.tokenDecimals);
  let snap: unknown;
  beforeEach(async () => {
    snap = await rpc("evm_snapshot");
    await rpc("anvil_setBalance", [HOLDER, "0xde0b6b3a7640000"]); // 1 ETH for gas
    await rpc("anvil_setBalance", [borrow.morpho!, "0xde0b6b3a7640000"]);
    // two shares of the stock, from Morpho's own holding of the collateral
    const { encodeFunctionData } = await import("viem");
    const data = encodeFunctionData({ abi: ERC20, functionName: "transfer", args: [HOLDER, 2n * ONE] });
    const h = await rpc("eth_sendTransaction", [{ from: borrow.morpho, to: m.collateralToken, data }]);
    expect(h).toBeTruthy();
  });
  afterEach(async () => {
    await rpc("evm_revert", [snap]);
  });

  const deps = (batch: boolean): BorrowDeps => ({
    provider: makeForkWallet({ rpc: RPC, from: HOLDER, batch }) as never,
    rec: borrow,
    account: HOLDER,
    canBatch: batch,
    rehearse: (from, calls) => rehearseBorrow(from, calls),
    receipt: (hash) => stockReceiptOf(hash),
    pause: async () => undefined,
  });

  async function readNow() {
    // the client keeps the latest block for a few seconds (viem's cacheTime): wait it out so the read is of the block just mined
    await new Promise((r) => setTimeout(r, 4_500));
    const h = await stockHead();
    return (await borrowReadOf(borrow, m, HOLDER, h.value.number)).value;
  }

  it.each([false, true])("puts the stock up and borrows half the most (batch %s), then pays it all back and takes the stock back", async (batch) => {
    const before = await readNow();
    expect(before.mine!.stock).toBe(2n * ONE);
    const want = suggestedOf(maxBorrowOf(2n * ONE, before.price, m.lltv));
    expect(want).toBeGreaterThan(0n);
    const steps = borrowSteps(borrow, m, HOLDER, { collateral: 2n * ONE, borrow: want, allowance: before.mine!.stockAllowance }, null);
    expect(steps.map((s) => s.call.name)).toEqual(["approve", "supplyCollateral", "borrowUsdg"]);
    const sent = await sendSteps(deps(batch), steps);
    expect(sent.hashes.length).toBe(batch ? 1 : 3);

    const after = await readNow();
    expect(after.mine!.collateral).toBe(2n * ONE);
    expect(after.mine!.stock).toBe(0n);
    expect(after.mine!.dollars - before.mine!.dollars).toBe(want);
    const owed = debtOf(after.mine!.borrowShares, after.totalBorrowAssets, after.totalBorrowShares);
    expect(owed).toBeGreaterThanOrEqual(want);
    expect(owed - want).toBeLessThanOrEqual(1n); // the loan's shares owe what was borrowed, rounded up

    // paying all back needs the interest of the blocks since: give the holder a little more USDG from Morpho (it holds the loan coin)
    const { encodeFunctionData } = await import("viem");
    await rpc("eth_sendTransaction", [{ from: borrow.morpho, to: m.loanToken, data: encodeFunctionData({ abi: ERC20, functionName: "transfer", args: [HOLDER, 1_000_000n] }) }]);
    const now = await readNow();
    const all = debtOf(now.mine!.borrowShares, now.totalBorrowAssets, now.totalBorrowShares);
    const back = repaySteps(borrow, m, HOLDER, { repay: all - 1n, withdraw: ONE, allowance: now.mine!.dollarAllowance }, null);
    expect(back.map((s) => s.call.name)).toEqual(["approve", "repay", "withdrawCollateral"]);
    await sendSteps(deps(batch), back);
    const end = await readNow();
    expect(end.mine!.collateral).toBe(ONE);
    expect(end.mine!.stock).toBe(ONE);
    // left owing: only the interest of the seconds between the read and the send (a repay names dollars, read a block earlier): under a thousandth of a dollar
    expect(debtOf(end.mine!.borrowShares, end.totalBorrowAssets, end.totalBorrowShares)).toBeLessThan(1_000n);
  });

  it("refuses a loan above the most before the wallet is asked: the rehearsal says Morpho would refuse", async () => {
    const r = await readNow();
    const max = maxBorrowOf(ONE, r.price, m.lltv);
    const steps = borrowSteps(borrow, m, HOLDER, { collateral: ONE, borrow: max + 1_000_000n, allowance: 0n }, null);
    const d = deps(false);
    await expect(sendSteps(d, steps)).rejects.toThrow(/more than this market lends|refuse/);
    expect((d.provider as unknown as { prompts: unknown[] }).prompts.length).toBe(0);
    expect(await stockClient().readContract({ address: m.collateralToken, abi: ERC20, functionName: "balanceOf", args: [HOLDER] })).toBe(2n * ONE);
  });
});
