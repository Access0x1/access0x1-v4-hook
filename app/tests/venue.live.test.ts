// A VENUE, READ FROM THE REAL SEPOLIA: the same reader, the real record (kit.record.json: the code hash of Uniswap's hook and factory), and a real permissioned pool that was created there.
// Skipped unless KIT_UNISWAP_RPC is set to a Sepolia read address (the same setting the pages use); `npm run prove` runs it when that is set and says it was skipped when it is not.
// It reads and sends nothing. It asserts the structure of what the chain says, not a price or who is approved today: those are other people's to change.

import { createPublicClient, http, type Address } from "viem";
import { sepolia } from "viem/chains";
import { describe, expect, it, vi } from "vitest";

import { kit } from "../lib/chain";
import { uniswapRecord } from "../lib/record";
import { disclosures, poolPrice, readVenue, venueStatus, type VenueConfig, type VenueReader } from "../lib/venue";

vi.setConfig({ testTimeout: 60_000 });

const RPC = process.env.KIT_UNISWAP_RPC;
// A dollar issuer's test token against USDC on Sepolia, found by its Initialize event on 2026-11-15 (pool id 0x4ad1a14c…3f1cd).
const POOL: VenueConfig = {
  chainId: 11155111,
  currency0: "0x0A374b6c2E9748bfEB17837E273e6325d16450DD",
  currency1: "0x1c7D4B196Cb0C7B01d743Fbc6116a902379C7238",
  fee: 3000,
  tickSpacing: 60,
  hooks: "0x51247E2291d290d17C08813A175AC86465EdE8c0",
};
const DEAD = "0x000000000000000000000000000000000000dEaD" as Address;

describe.skipIf(!RPC)("a permissioned pool on the real Sepolia, through the recorded contracts", () => {
  const rec = uniswapRecord(kit, 11155111);
  const reader = createPublicClient({ chain: sepolia, transport: http(RPC as string, { timeout: 15_000 }) }) as unknown as VenueReader;

  it("has a record to read against", () => {
    expect(rec?.permissionedHooks?.address).toBe(POOL.hooks);
  });

  it("is a permissioned pool whose hook and factory are the recorded code, read whole", async () => {
    const result = await readVenue(reader, rec as NonNullable<typeof rec>, POOL);
    if (!result.ok) throw new Error(result.reason);
    const { view } = result;
    expect(view.network).toBe("Sepolia");
    expect(view.hook.flags).toEqual(["beforeInitialize", "beforeAddLiquidity", "beforeSwap", "afterSwap"]);
    expect(view.pool.state.initialized).toBe(true);
    expect(view.pool.state.lpFee).toBe(POOL.fee);
    expect(view.assets).toHaveLength(1);
    expect(view.assets[0]?.adapterSymbol).toBe(`v4${view.assets[0]?.symbol}`);
    expect(view.assets[0]?.adapterName).toBe(`Uniswap v4 ${view.assets[0]?.name}`);
    expect(view.assets[0]?.routers.map((r) => r.id)).toEqual(["router", "quoter", "positions"]);
    expect(view.paired?.symbol).toBe("USDC");
    expect(poolPrice(view)).toMatch(/^\d+\.\d{6}$/);
    expect(disclosures(view)).toHaveLength(4);
  });

  it("answers for a wallet that is on no list: it is not approved to swap, and not to provide liquidity", async () => {
    const result = await readVenue(reader, rec as NonNullable<typeof rec>, POOL, DEAD);
    if (!result.ok) throw new Error(result.reason);
    expect(result.view.assets[0]?.wallet).toEqual({ address: DEAD, canSwap: false, canProvide: false });
    const status = venueStatus(result.view);
    expect(["not-approved", "halted"]).toContain(status.status); // halted only if the issuer has switched swapping off
  });

  it("refuses a pool that is not behind the recorded hook, naming the hook it does understand", async () => {
    const result = await readVenue(reader, rec as NonNullable<typeof rec>, { ...POOL, hooks: "0x0000000000000000000000000000000000001240" });
    expect(result).toMatchObject({ ok: false });
    expect(result.ok === false && result.reason).toContain("not Uniswap's PermissionedHooks");
  });

  it("refuses a pool whose currencies are not a permissioned token (USDC and the network's coin)", async () => {
    const result = await readVenue(reader, rec as NonNullable<typeof rec>, { ...POOL, currency0: "0x0000000000000000000000000000000000000000" });
    expect(result.ok === false && result.reason).toContain("not a permissioned pool");
  });
});
