import { afterEach, describe, expect, it, vi } from "vitest";
import type { Address } from "viem";
import lensAbiJson from "../abi/Access0x1V4Lens.json";
import { newCache, readEarnings } from "./earnings-read";
import { BLOCK, fakeClient, R1, R2, SPLIT } from "./earnings-fake-client";
import { deployBlock, kit, liveId } from "./kit";

// The Earnings screen's reads, run against a stand-in client that serves the live pool's values at block 67,391,224 (cast call, 2026-11-09).
// What this holds: every read goes through the ONE client the caller passes (the page passes chain.ts's Anon-RPC client), nothing else
// does any I/O, nothing writes, every contract read is pinned to the snapshot's block, only lens functions the deployed lens has are called,
// and the logs are read incrementally.

afterEach(() => vi.unstubAllGlobals());

describe("readEarnings reads through the one client it is given", () => {
  it("serves the live pool: ratio and value agree with the lens at the same block, and nothing but the passed client is touched", async () => {
    const net = vi.fn(() => {
      throw new Error("a direct network request was made");
    });
    vi.stubGlobal("fetch", net);
    vi.stubGlobal("XMLHttpRequest", net);
    vi.stubGlobal("WebSocket", net);
    const { client, calls } = fakeClient();
    const s = await readEarnings(client, kit.hook, liveId, newCache(), { at: BLOCK });
    expect(net).not.toHaveBeenCalled();
    expect(s.open).toBe(true);
    expect(s.earnings?.ratioNow).toBe(987838738713108909n); // lens.ratio, to the unit
    expect(s.earnings?.holdings?.valueIn1).toBe(3368132n); // lens.valueAndCap, to the unit
    expect(s.earnings?.status).toBe("belowMark");
    expect(s.earnings?.curatorVested.shares).toBe(1240804121922n);
    expect(s.curatorIsContract).toBe(false);
    expect(s.split).toBeNull();
    expect(calls.some((c) => c.kind === "readContract")).toBe(true);
  });

  it("pins every contract read to the snapshot's block, and reads no log past it", async () => {
    const { client, calls } = fakeClient();
    await readEarnings(client, kit.hook, liveId, newCache(), { at: BLOCK });
    for (const c of calls.filter((x) => x.kind === "readContract" || x.kind === "getCode" || x.kind === "getBlock")) expect(c.block).toBe(BLOCK);
    for (const c of calls.filter((x) => x.kind === "getLogs")) expect(c.block).toBeLessThanOrEqual(BLOCK);
  });

  it("calls only lens functions the deployed lens has (never record, cost or sharesFor, which it lacks)", async () => {
    const { client, calls } = fakeClient();
    await readEarnings(client, kit.hook, liveId, newCache(), { at: BLOCK });
    const lens = new Set((lensAbiJson as { type: string; name: string }[]).filter((x) => x.type === "function").map((x) => x.name));
    const used = calls.filter((c) => c.kind === "readContract" && c.address === kit.lens).map((c) => c.name as string);
    expect(used.length).toBeGreaterThan(5);
    for (const n of used) expect(lens.has(n)).toBe(true);
    for (const n of ["record", "cost", "sharesFor"]) expect(used).not.toContain(n);
  });

  it("uses no write method: the stand-in has none, and the module never asks for one", async () => {
    const { client } = fakeClient();
    expect((client as unknown as Record<string, unknown>).writeContract).toBeUndefined();
    expect((client as unknown as Record<string, unknown>).sendTransaction).toBeUndefined();
    await expect(readEarnings(client, kit.hook, liveId, newCache(), { at: BLOCK })).resolves.toBeTruthy();
  });

  it("reads the logs incrementally: a second snapshot three blocks later reads only the three new blocks", async () => {
    const { client, windows } = fakeClient();
    const cache = newCache();
    await readEarnings(client, kit.hook, liveId, cache, { at: BLOCK });
    const first = windows.length;
    expect(cache.to).toBe(BLOCK);
    expect(cache.from).toBe(BLOCK - 20_000n);
    await readEarnings(client, kit.hook, liveId, cache, { at: BLOCK + 3n });
    const fresh = windows.slice(first);
    expect(fresh.length).toBeGreaterThan(0);
    for (const [from, to] of fresh) {
      expect(from).toBe(BLOCK + 1n);
      expect(to).toBe(BLOCK + 3n);
    }
    expect(cache.to).toBe(BLOCK + 3n);
  });

  it("never reads logs older than the hook's deploy block", async () => {
    const { client, windows } = fakeClient();
    await readEarnings(client, kit.hook, liveId, newCache(), { at: deployBlock.hook + 5n });
    expect(windows.every(([from]) => from >= deployBlock.hook)).toBe(true);
  });

  it("a pool nobody opened is said to be unopened and reads no events", async () => {
    const { client } = fakeClient();
    const real = client.readContract.bind(client);
    (client as unknown as { readContract: unknown }).readContract = async (a: { address: Address; functionName: string }) => {
      if (a.address === kit.lens && a.functionName === "rules") return { curator: "0x0000000000000000000000000000000000000000", credential: "0x0000000000000000000000000000000000000000", credentialId: "0x", minMove: 0, feeBps: 0, vestPeriod: 0, capStart: 0n, capMax: 0n, plugin: "0x0000000000000000000000000000000000000000" };
      return (real as (x: unknown) => Promise<unknown>)(a);
    };
    const s = await readEarnings(client, kit.hook, liveId, newCache(), { at: BLOCK });
    expect(s.open).toBe(false);
    expect(s.earnings).toBeNull();
  });
});

describe("with a curator split", () => {
  it("finds the split, reads its recipients and balance, and starts the payout logs at the pool's opening", async () => {
    const { client, windows } = fakeClient({ split: true });
    const cache = newCache();
    const s = await readEarnings(client, kit.hook, liveId, cache, { at: BLOCK });
    expect(s.curatorIsContract).toBe(true);
    expect(s.split?.recipients).toEqual([R1, R2]);
    expect(s.split?.bps).toEqual([6000, 4000]);
    expect(s.split?.version).toBe(2n);
    expect(s.split?.balance).toBe(700n);
    expect(cache.opened).toBe(BLOCK - 3000n);
    expect(cache.from).toBe(BLOCK - 3000n);
    expect(windows.some(([, , a]) => a === SPLIT)).toBe(true);
    expect(s.releases.length).toBeGreaterThan(0);
    expect(s.releases[0].amounts).toEqual([60n, 40n]);
  });

  it("a contract curator that is not a split is a contract, not a split", async () => {
    const { client } = fakeClient({ split: true });
    const real = client.readContract.bind(client);
    (client as unknown as { readContract: unknown }).readContract = async (a: { address: Address; functionName: string }) => {
      if (a.address === SPLIT) throw new Error("execution reverted");
      return (real as (x: unknown) => Promise<unknown>)(a);
    };
    const s = await readEarnings(client, kit.hook, liveId, newCache(), { at: BLOCK });
    expect(s.curatorIsContract).toBe(true);
    expect(s.split).toBeNull();
  });
});
