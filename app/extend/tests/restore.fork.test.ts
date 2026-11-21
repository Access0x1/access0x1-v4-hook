// THE PRICE PUT BACK, ON A COPY OF THE CHAIN (task 328, owner 2026-11-21: "make it so nothing fails"). On an anvil fork of Unichain Sepolia
// the live pool is pushed off Chainlink's price, both ways, as other people's swaps left it on 11-21; then the money page's own code reads
// it (joinBlockerNow), plans the swap (restorePlan), prices the join (planJoin), orders and builds the calls (joinSteps, joinItems), checks
// each one (assertOurCall), tries the list against the chain (rehearseCalls, preflightStop), and the calls are sent together in ONE block,
// as a wallet's batch is. It asserts that every call went through, that the pool is back on Chainlink's price, that the shares are exactly
// the ones quoted and that the router keeps nothing. And the sabotage: the same join without the swap is refused by the pre-flight in the
// hook's words (PoolPriceOff), so it never reaches the wallet.
//
// Skipped unless MANDATE_FORK_RPC points at an anvil fork of 1301 (script/restore-proof.sh starts one and runs this). Nothing here signs:
// the accounts are anvil's impersonated test addresses, funded on the fork only.

import { createPublicClient, createTestClient, createWalletClient, encodeAbiParameters, encodeFunctionData, http, keccak256, maxUint256, type Address, type Hex } from "viem";
import { describe, expect, it, vi } from "vitest";
import { ERC20_ABI, SWAP_ROUTER_ABI, assertOurCall } from "../calls";
import { mandate } from "../deployment";
import { rehearseCalls, sharesOf, type Reader, type Rehearser } from "../lens";
import { sqrtAtTick } from "../math";
import { joinBlockerNow, loadPoolView, type PoolView } from "../pool-view";
import { restoreFrom } from "../restore";
import { joinItems, joinSteps, planJoin, preflightStop } from "../screens/money";

vi.setConfig({ testTimeout: 180_000 }); // the fork reads the network the first time it is asked for a piece of state

const RPC = process.env.MANDATE_FORK_RPC;
const USDC_BALANCES_SLOT = 9n; // Circle's FiatTokenV2_2 balanceAndBlacklistStates, checked against balanceOf(PoolManager) on 1301, 2026-11-21
const PUSHER: Address = "0x00000000000000000000000000000000000b0b01";
const JOINER: Address = "0x00000000000000000000000000000000000b0b02";
const NO_SETTINGS = { takeClaims: false, settleUsingBurn: false } as const;

describe.skipIf(!RPC)("a join puts the price back first, on a fork of Unichain Sepolia", () => {
  // the body is collected even when skipped: the clients need some URL, and none is ever called without a fork
  const transport = http(RPC ?? "http://127.0.0.1:1", { timeout: 60_000 });
  const pub = createPublicClient({ transport });
  const test = createTestClient({ mode: "anvil", transport });
  const wallet = createWalletClient({ transport });
  const reader = pub as unknown as Reader;
  const router = mandate.swapRouter as Address;
  const hook = mandate.hook as Address;

  const load = () => joinBlockerNow(mandate, 0, (rec, i) => loadPoolView(rec, i, reader));
  const usdcOf = (v: PoolView) => v.key.currency1;

  async function giveUsdc(to: Address, amount: bigint, usdc: Address) {
    const slot = keccak256(encodeAbiParameters([{ type: "address" }, { type: "uint256" }], [to, USDC_BALANCES_SLOT]));
    await test.setStorageAt({ address: usdc, index: slot, value: `0x${amount.toString(16).padStart(64, "0")}` as Hex });
    const read = (await pub.readContract({ address: usdc, abi: ERC20_ABI, functionName: "balanceOf", args: [to] })) as bigint;
    expect(read, "the USDC balance slot").toBe(amount);
  }

  async function send(from: Address, to: Address, data: Hex, value = 0n): Promise<Hex> {
    return wallet.sendTransaction({ account: from, chain: null, to, data, value, gas: 3_000_000n });
  }

  /** Someone else's swap leaves the pool `ticks` away from Chainlink's price (positive: ETH dearer in the pool). */
  async function push(ticks: number) {
    const { view } = await load();
    const target = sqrtAtTick((view.refTick as number) + ticks);
    const zeroForOne = target < view.slot0.value.sqrtPriceX96;
    const big = zeroForOne ? 10n ** 18n : 10_000n * 10n ** 6n;
    if (!zeroForOne) {
      await send(PUSHER, usdcOf(view), encodeFunctionData({ abi: ERC20_ABI, functionName: "approve", args: [router, maxUint256] }));
    }
    const data = encodeFunctionData({
      abi: SWAP_ROUTER_ABI,
      functionName: "swap",
      args: [view.key, { zeroForOne, amountSpecified: -big, sqrtPriceLimitX96: target }, NO_SETTINGS, "0x"],
    });
    const hash = await send(PUSHER, router, data, zeroForOne ? big : 0n);
    expect((await pub.waitForTransactionReceipt({ hash })).status, "the push").toBe("success");
  }

  async function prove(ticks: number, side: 0 | 1, amount: string) {
    const snap = await test.snapshot();
    try {
      for (const a of [PUSHER, JOINER]) {
        await test.impersonateAccount({ address: a });
        await test.setBalance({ address: a, value: 100n * 10n ** 18n });
      }
      const before = await load();
      await giveUsdc(PUSHER, 1_000_000n * 10n ** 6n, usdcOf(before.view));
      await giveUsdc(JOINER, 1_000n * 10n ** 6n, usdcOf(before.view));
      await push(ticks);
      await test.mine({ blocks: 1 });

      // the page: read at the head, plan the swap, price the join as the pool will stand after it
      const now = await load();
      const gap = (now.view.slot0.value.tick - (now.view.refTick as number));
      expect(Math.abs(gap), "the pool was pushed past half the limit").toBeGreaterThan(restoreFrom(now.view.settings.value.offsetMax));
      expect(now.blocked, "the page does not call joining paused").toBeNull();
      expect(now.restore.kind, "a swap is planned").toBe("swap");
      if (now.restore.kind !== "swap") return;
      const swap = now.restore.swap;
      expect(swap.zeroForOne, "the swap's direction").toBe(gap > 0);
      expect(swap.limit, "its limit is Chainlink's price").toBe(now.view.ref.value.sqrtPriceX96);
      const p = planJoin(now.view, side, amount, swap);
      expect("problem" in p ? p.problem : null).toBeNull();
      if ("problem" in p) return;

      const bal0 = await pub.getBalance({ address: JOINER });
      const bal1 = (await pub.readContract({ address: usdcOf(now.view), abi: ERC20_ABI, functionName: "balanceOf", args: [JOINER] })) as bigint;
      const steps = joinSteps({ bal0, bal1, allow0: null, allow1: 0n, allowR0: null, allowR1: 0n }, p, swap);
      expect(Array.isArray(steps)).toBe(true);
      if (!Array.isArray(steps)) return;
      expect(steps).toEqual(swap.zeroForOne ? ["restore", "approve1", "join"] : ["approveR", "restore", "approve1", "join"]);
      const block = await pub.getBlock();
      const items = joinItems(mandate, now.view.key, steps, p, swap, JOINER, block.timestamp + 1200n, null);
      for (const i of items) assertOurCall(mandate, i.call, i.ctx);

      // the sabotage: the join alone, priced on the pool as it stands. Past the limit the pre-flight refuses it in the hook's words
      // (PoolPriceOff), so it never reaches the wallet; inside the limit it would go through, and the swap is the margin for a Chainlink
      // update during the confirmation, not a must.
      const alone = planJoin(now.view, side, amount, null);
      expect("problem" in alone ? alone.problem : null).toBeNull();
      if ("problem" in alone) return;
      const aloneSteps = joinSteps({ bal0, bal1, allow0: null, allow1: 0n }, alone, null);
      expect(Array.isArray(aloneSteps)).toBe(true);
      if (!Array.isArray(aloneSteps)) return;
      const aloneItems = joinItems(mandate, now.view.key, aloneSteps, alone, null, JOINER, block.timestamp + 1200n, null);
      const aloneTried = await rehearseCalls(JOINER, aloneItems.map((i) => i.call), pub as unknown as Rehearser);
      if (Math.abs(gap) > now.view.settings.value.offsetMax) {
        expect(aloneTried.ok, "the join without the swap, past the limit").toBe(false);
        expect(preflightStop(aloneTried, aloneSteps)).toContain("too far from Chainlink's");
      } else {
        expect(preflightStop(aloneTried, aloneSteps), "the join without the swap, inside the limit").toBeNull();
      }

      // the pre-flight the page runs, then the calls together in one block, as a wallet's batch is
      const tried = await rehearseCalls(JOINER, items.map((i) => i.call), pub as unknown as Rehearser);
      expect(preflightStop(tried, steps), "the pre-flight").toBeNull();
      const shares0 = (await sharesOf(hook, JOINER, now.view.poolId, await pub.getBlockNumber(), reader)).value;
      const routerEth0 = await pub.getBalance({ address: router });
      const routerUsdc0 = (await pub.readContract({ address: usdcOf(now.view), abi: ERC20_ABI, functionName: "balanceOf", args: [router] })) as bigint;
      await test.setAutomine(false);
      const hashes: Hex[] = [];
      try {
        for (const i of items) hashes.push(await send(JOINER, i.call.to, i.call.data, i.call.value));
        await test.mine({ blocks: 1 });
      } finally {
        await test.setAutomine(true);
      }
      const receipts = await Promise.all(hashes.map((hash) => pub.getTransactionReceipt({ hash })));
      expect(receipts.map((r) => r.status), "every call").toEqual(items.map(() => "success"));
      expect(new Set(receipts.map((r) => r.blockNumber)).size, "one block").toBe(1);

      const after = await load();
      const left = after.view.slot0.value.tick - (after.view.refTick as number);
      expect(Math.abs(left), "the pool is back on Chainlink's price").toBeLessThanOrEqual(1);
      const shares1 = (await sharesOf(hook, JOINER, after.view.poolId, after.view.block, reader)).value;
      expect(shares1 - shares0, "the shares quoted").toBe(p.shares);
      expect(await pub.getBalance({ address: router }), "the router keeps none of the ETH").toBe(routerEth0);
      const routerUsdc1 = (await pub.readContract({ address: usdcOf(after.view), abi: ERC20_ABI, functionName: "balanceOf", args: [router] })) as bigint;
      expect(routerUsdc1, "the router keeps none of the USDC").toBe(routerUsdc0);
      console.log(
        `push ${ticks}: gap ${gap} -> ${left}, swap ${swap.zeroForOne ? "ETH" : "USDC"} in at most ${swap.maxIn}, shares ${p.shares}, block ${receipts[0]!.blockNumber}`,
      );
    } finally {
      await test.revert({ id: snap });
    }
  }

  it("pool pushed above Chainlink's price (ETH dearer, 80 ticks): ETH goes in, then the join, in one block", async () => {
    await prove(80, 0, "0.0005");
  });

  it("pool pushed below Chainlink's price (ETH cheaper, 80 ticks): USDC goes in, then the join, in one block", async () => {
    await prove(-80, 1, "2");
  });

  it("pool pushed near but past half the limit (45 ticks below): the swap still puts it back", async () => {
    await prove(-45, 0, "0.0005");
  });
});
