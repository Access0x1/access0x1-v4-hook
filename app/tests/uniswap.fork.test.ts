// UNISWAP, THE REAL CODE AGAINST THE REAL CHAIN: the library that reads pools and quotes is run on a local fork of the recorded network, where Uniswap's contracts, the pools
// and Chainlink's feed are the real ones. Skipped unless FORK_RPC points at an anvil fork of Base Sepolia (`npm run chain`); `npm run prove` starts one and runs this.
//
// It asserts what must stay true however the testnet's pools are moved by other people: that the recorded contracts are the ones on the chain, that the router has no swap venue,
// and that every number the library gives back is coherent with every other. It does not assert a price: a testnet pool's price is whatever someone left there.

import { createPublicClient, http, type Address } from "viem";
import { describe, expect, it, vi } from "vitest";

import { chain, record as rec, uniswapHere } from "../lib/chain";
import { feedsFor } from "../lib/feeds";
import { checkRecord, type ReadClient } from "../lib/record";
import { REFERENCE_USD, STANDARD_SHAPES, describePriceCheck, poolId, priceCheck, readOracle, readPoolState, readSwapVenue, sortedPair, NATIVE, type UniReader } from "../lib/uniswap";

vi.setConfig({ testTimeout: 60_000 }); // the fork reads the network the first time it is asked for a piece of state

const RPC = process.env.FORK_RPC;

describe.skipIf(!RPC)("Uniswap, read on a local fork of the recorded network", () => {
  const client = createPublicClient({ chain, transport: http(RPC as string) });
  const reader = client as unknown as UniReader;
  const uni = uniswapHere;

  it("has the Uniswap contracts the record names: the code, the owner, and a quoter that asks the recorded PoolManager", async () => {
    expect(uni).not.toBeNull();
    const result = await checkRecord(client as unknown as ReadClient, rec, { uniswap: uni });
    const checks = result.checks.filter((c) => c.id.startsWith("uniswap"));
    expect(checks.map((c) => `${c.id}:${c.state}`)).toEqual(["uniswap-pm-code:ok", "uniswap-pm-owner:ok", "uniswap-quoter-code:ok", "uniswap-quoter-pm:ok"]);
  });

  it("finds that the recorded router has no swap venue: swapExecutor() reverts on it, so a price is all this kit can show", async () => {
    expect(await readSwapVenue(reader, rec.router.address)).toEqual({ status: "none" });
  });

  it("reads every standard pool's state, and the price it holds is coherent with the pool's own fee and its liquidity", async () => {
    const [c0, c1] = sortedPair(NATIVE, rec.usdc.address);
    for (const shape of STANDARD_SHAPES) {
      const id = poolId({ currency0: c0, currency1: c1, fee: shape.fee, tickSpacing: shape.tickSpacing, hooks: NATIVE });
      const state = await readPoolState(reader, uni?.poolManager.address as Address, id);
      if (!state.initialized) {
        expect(state.liquidity, `${shape.fee} never created`).toBe(0n);
        continue;
      }
      expect(state.lpFee, `${shape.fee} fee`).toBe(shape.fee); // an unhooked pool of this shape charges exactly its fee
      expect(state.tick, `${shape.fee} tick`).toBeGreaterThan(-887272);
      expect(state.tick, `${shape.fee} tick`).toBeLessThan(887272);
      expect(state.protocolFee, `${shape.fee} protocol fee`).toBeLessThan(0x1000000);
    }
  });

  it("asks the real quoter and the real feed, and every pool has an answer that fits the rest", async () => {
    const block = await client.getBlock();
    const feed = feedsFor(chain.id).find((f) => f.id === "eth-usd");
    expect(feed).toBeTruthy();
    const oracle = await readOracle(reader as never, feed as NonNullable<typeof feed>, Number(block.timestamp));
    const check = await priceCheck({ reader, record: uni as NonNullable<typeof uni>, usdc: rec.usdc.address, usdDecimals: rec.usdc.decimals, usdOut: REFERENCE_USD, oracle });
    expect(check.pools.map((p) => p.shape.fee)).toEqual(STANDARD_SHAPES.map((s) => s.fee));
    for (const pool of check.pools) {
      expect(pool.status, `${pool.shape.fee}`).not.toBe("unread"); // the fork answers, so nothing may be unread
      if (pool.status === "quoted") {
        expect(pool.amountIn, `${pool.shape.fee}`).toBeGreaterThan(0n);
        expect(pool.gas, `${pool.shape.fee}`).toBeGreaterThan(0n);
        expect(pool.liquidity, `${pool.shape.fee}`).toBeGreaterThan(0n);
      }
    }
    // the verdict follows the pools and the line, whatever the pools say today
    const quoted = check.pools.flatMap((p) => (p.status === "quoted" ? [p] : []));
    if (!oracle.ok) expect(check.verdict).toBe(quoted.length > 0 ? "no-oracle" : "no-pool");
    else if (quoted.length === 0) expect(check.verdict).toBe("no-pool");
    else expect(check.verdict).toBe(check.best ? "agrees" : "disagrees");
    if (check.best) expect(quoted.filter((p) => p.deviationBps !== null && Math.abs(p.deviationBps) <= 200).every((p) => p.amountIn >= (check.best?.amountIn ?? 0n))).toBe(true);
    // and it is all sayable: every pool has a line and the headline is a sentence
    const described = describePriceCheck(check);
    expect(described.lines).toHaveLength(STANDARD_SHAPES.length);
    expect(described.headline).toMatch(/\.$/);
  });
});
