// A VENUE, DESCRIBED FROM THE CHAIN: a permissioned pool read whole or not at all, with the four disclosures the order asks of a venue answered from what the contracts say. The numbers
// are a real pool on Sepolia (a dollar issuer's test token against USDC) and two of the adapters that wrap such tokens, all read at ONE block (tests/fixtures-venue.ts). The
// addresses are the real ones; the code of the hook and the factory is stood in for (a made-up record whose hashes match made-up code), because the real code is 7 KB and 12 KB and the
// real record is checked against the real chain by tests/venue.live.test.ts.

import { getAddress, keccak256, type Address, type Hex } from "viem";
import { describe, expect, it } from "vitest";

import type { UniswapChainRecord } from "../lib/record";
import { MAX_VENUES, VENUE_NOTICE, disclosures, hookFlags, parseVenues, poolPrice, readVenue, venueStatus, type VenueConfig, type VenueReader, type VenueView } from "../lib/venue";
import { VENUE_SNAPSHOT as S } from "./fixtures-venue";

const PM = "0xE03A1074c86CFeDd5C142C4F04F1a1536e203543" as Address;
const HOOK = S.pool.hooks as Address;
const FACTORY = S.hookFactory as Address;
const UR = "0x5093f1CDED83d99FfEd6602dA6260672ae16787c" as Address;
const QUOTER = "0x68aFa8b853cAa7a2D40B0F6AEE5C4DbC147C8244" as Address;
const PPM = "0x864C37908Aa5e10b100CaCEe1c62E3954d76f5E1" as Address;
const USDC = S.pool.currency1 as Address;
const DEAD = "0x000000000000000000000000000000000000dEaD" as Address;
const ZERO = "0x0000000000000000000000000000000000000000" as Address;

const CODE = { hook: "0x6001" as Hex, factory: "0x6002" as Hex };
const rec: UniswapChainRecord = {
  chainId: 11155111,
  name: "Sepolia",
  testnet: true,
  block: 1,
  poolManager: { address: PM, codeHash: keccak256("0x6000") },
  v4Quoter: { address: QUOTER, codeHash: keccak256("0x6003") },
  universalRouter: { address: UR, codeHash: keccak256("0x6004") },
  permissionsAdapterFactory: { address: FACTORY, codeHash: keccak256(CODE.factory) },
  permissionedHooks: { address: HOOK, codeHash: keccak256(CODE.hook) },
  permissionedPositionManager: { address: PPM, codeHash: keccak256("0x6005") },
};
const config: VenueConfig = { chainId: 11155111, currency0: S.pool.currency0 as Address, currency1: USDC, fee: 3000, tickSpacing: 60, hooks: HOOK };
const lower = (a: string) => a.toLowerCase();

type Adapter = (typeof S.adapters)[keyof typeof S.adapters];
type Over = {
  chainId?: number;
  code?: Record<string, Hex | undefined>;
  slot0?: Hex;
  swappingEnabled?: boolean;
  hookFactory?: Address;
  hookManager?: Address;
  adapterManager?: Address;
  verified?: Address | null;
  paired?: boolean;
  fail?: (address: string, fn: string) => string | null;
  calls?: string[];
};

/** A node that answers the way Sepolia answered at the snapshot's block. `over` changes what it says. */
function world(over: Over = {}): VenueReader {
  const adapters: Adapter[] = [S.adapters.first, S.adapters.second];
  const adapterAt = (address: string) => adapters.find((a) => lower(a.adapter) === lower(address));
  const tokenAt = (address: string) => adapters.find((a) => lower(a.token) === lower(address));
  const code: Record<string, Hex | undefined> = { [lower(HOOK)]: CODE.hook, [lower(FACTORY)]: CODE.factory, ...(over.code ?? {}) };
  return {
    getChainId: async () => over.chainId ?? 11155111,
    getCode: async ({ address }) => code[lower(address)],
    async readContract({ address, functionName, args }) {
      over.calls?.push(`${functionName}`);
      const broken = over.fail?.(address, functionName);
      if (broken) throw new Error(broken);
      const a = lower(address);
      if (a === lower(HOOK)) return functionName === "PERMISSIONS_ADAPTER_FACTORY" ? (over.hookFactory ?? S.hookFactory) : (over.hookManager ?? PM);
      if (a === lower(FACTORY)) {
        if (functionName === "POOL_MANAGER") return PM;
        const asked = lower(args?.[0] as string);
        if (over.verified !== undefined && adapterAt(asked)) return over.verified ?? ZERO;
        return adapterAt(asked)?.token ?? ZERO;
      }
      if (a === lower(PM)) {
        const slot = lower(args?.[0] as string);
        if (slot === lower(S.pool.stateSlot)) return over.slot0 ?? S.pool.slot0;
        if (slot === lower(S.pool.liquiditySlot)) return over.slot0 === `0x${"0".repeat(64)}` ? `0x${"0".repeat(64)}` : S.pool.liquidity;
        return `0x${"0".repeat(64)}`;
      }
      const adapter = adapterAt(address);
      if (adapter) {
        switch (functionName) {
          case "PERMISSIONED_TOKEN": return adapter.token;
          case "POOL_MANAGER": return over.adapterManager ?? PM;
          case "swappingEnabled": return over.swappingEnabled ?? adapter.swappingEnabled;
          case "allowListChecker": return adapter.checker;
          case "owner": return adapter.owner;
          case "name": return adapter.name;
          case "symbol": return adapter.symbol;
          case "decimals": return adapter.decimals;
          case "allowedWrappers": return lower(args?.[0] as string) === lower(UR) ? adapter.wrappers.universalRouter : lower(args?.[0] as string) === lower(QUOTER) ? adapter.wrappers.v4Quoter : adapter.wrappers.positionManager;
          case "isAllowed": {
            const who = lower(args?.[0] as string) === lower(adapter.owner) ? adapter.isAllowed.owner : lower(args?.[0] as string) === lower(DEAD) ? adapter.isAllowed.dead : { swap: false, liquidity: false };
            return args?.[1] === "0x0001" ? who.swap : who.liquidity;
          }
        }
      }
      const token = tokenAt(address);
      if (token) return functionName === "name" ? token.tokenName : functionName === "symbol" ? token.tokenSymbol : token.tokenDecimals;
      if (a === lower(USDC)) return functionName === "symbol" ? "USDC" : 6;
      throw new Error(`unexpected read: ${functionName} on ${address}`);
    },
  };
}

const view = async (over: Over = {}, wallet?: Address, cfg: VenueConfig = config): Promise<VenueView> => {
  const result = await readVenue(world(over), rec, cfg, wallet);
  if (!result.ok) throw new Error(`expected a venue, got: ${result.reason}`);
  return result.view;
};
const refused = async (over: Over = {}, cfg: VenueConfig = config, wallet?: Address): Promise<string> => {
  const result = await readVenue(world(over), rec, cfg, wallet);
  if (result.ok) throw new Error("expected a refusal");
  return result.reason;
};

describe("the pools an app lists", () => {
  const ok = { chainId: 11155111, currency0: S.pool.currency0, currency1: S.pool.currency1, fee: 3000, tickSpacing: 60, hooks: S.pool.hooks };

  it("takes a pool shaped like a pool, with its addresses checksummed, and an optional short label", () => {
    const { venues, problems } = parseVenues([{ ...ok, currency0: lower(ok.currency0), label: "Dollar / USDC" }]);
    expect(problems).toEqual([]);
    expect(venues).toEqual([{ ...ok, currency0: getAddress(ok.currency0), label: "Dollar / USDC" }]);
  });

  it("is empty, not an error, when nothing is listed", () => {
    expect(parseVenues(undefined)).toEqual({ venues: [], problems: [] });
    expect(parseVenues(null)).toEqual({ venues: [], problems: [] });
    expect(parseVenues([])).toEqual({ venues: [], problems: [] });
  });

  it("names each pool that is not shaped like a pool and leaves it out, so a half-understood pool is never described", () => {
    const cases: [unknown, RegExp][] = [
      ["not a list", /not a list/],
      [[null], /Venue 1 is not an object/],
      [[{ ...ok, chainId: 0 }], /chainId must be a whole number above zero/],
      [[{ ...ok, chainId: 1.5 }], /chainId/],
      [[{ ...ok, currency0: "0x123" }], /currency0 must be an address/],
      [[{ ...ok, hooks: 5 }], /hooks must be an address/],
      [[{ ...ok, fee: -1 }], /fee must be a whole number from 0 to 1,000,000/],
      [[{ ...ok, fee: 1_000_001 }], /fee must be/],
      [[{ ...ok, tickSpacing: 0 }], /tickSpacing must be a whole number from 1 to 32,767/],
      [[{ ...ok, label: "x".repeat(41) }], /label must be text of at most 40/],
      [[{ ...ok, currency0: ok.currency1, currency1: ok.currency0 }], /currency0 must be the lower address/],
      [[{ ...ok, currency1: ok.currency0 }], /currency0 must be the lower address/], // the same currency twice
    ];
    for (const [raw, problem] of cases) {
      const parsed = parseVenues(raw);
      expect(parsed.venues, JSON.stringify(raw)).toEqual([]);
      expect(parsed.problems.join(" "), JSON.stringify(raw)).toMatch(problem);
    }
    const mixed = parseVenues([ok, { ...ok, fee: -1 }, ok]);
    expect(mixed.venues).toHaveLength(2);
    expect(mixed.problems).toEqual(["Venue 2: fee must be a whole number from 0 to 1,000,000 (hundredths of a basis point)."]);
  });

  it(`reads at most ${MAX_VENUES}, and says that the rest were not read`, () => {
    const parsed = parseVenues(Array.from({ length: 7 }, () => ok));
    expect(parsed.venues).toHaveLength(MAX_VENUES);
    expect(parsed.problems).toHaveLength(2);
    expect(parsed.problems[0]).toContain(`only the first ${MAX_VENUES} venues are read`);
  });
});

describe("what a hook's address says it does", () => {
  it("names the callbacks set in the low 14 bits: Uniswap's PermissionedHooks, at ...E8c0, is 0x28C0 (before initialize, before add liquidity, before swap, after swap), as its source declares", () => {
    expect(BigInt(HOOK) & 0x3fffn).toBe(0x28c0n);
    expect(hookFlags(HOOK)).toEqual(["beforeInitialize", "beforeAddLiquidity", "beforeSwap", "afterSwap"]);
  });

  it("names none for no hook, and all fourteen when every bit is set", () => {
    expect(hookFlags(ZERO)).toEqual([]);
    expect(hookFlags("0x0000000000000000000000000000000000003FFF")).toHaveLength(14);
    expect(hookFlags("0x0000000000000000000000000000000000002000")).toEqual(["beforeInitialize"]);
    expect(hookFlags("0x0000000000000000000000000000000000000001")).toEqual(["afterRemoveLiquidityReturnsDelta"]);
  });
});

describe("a real permissioned pool, read whole", () => {
  it("says which pool it is, which hook runs it, and what the pool holds", async () => {
    const v = await view();
    expect(v.network).toBe("Sepolia");
    expect(v.pool.id).toBe(S.pool.id);
    expect(v.hook).toEqual({ address: HOOK, flags: ["beforeInitialize", "beforeAddLiquidity", "beforeSwap", "afterSwap"] });
    expect(v.pool.state).toEqual({ initialized: true, sqrtPriceX96: 7925617924819103909902402094940n, tick: 92115, protocolFee: 0, lpFee: 3000, liquidity: 3674150000n });
    expect(v.paired).toEqual({ address: USDC, symbol: "USDC", decimals: 6 });
  });

  it("names the token by what a person knows it by, and the wrapper by what the pool calls it", async () => {
    const [asset] = (await view()).assets;
    expect(asset).toMatchObject({ adapter: S.adapters.first.adapter, token: S.adapters.first.token, name: "N3XT Digital Dollar", symbol: "NDD", decimals: 2, adapterName: "Uniswap v4 N3XT Digital Dollar", adapterSymbol: "v4NDD", swapping: "on", checker: S.adapters.first.checker, owner: S.adapters.first.owner });
  });

  it("says which of Uniswap's contracts the adapter has registered: here the router and the position manager, and NOT the quoter, so a price from the quoter fails on this pool", async () => {
    const [asset] = (await view()).assets;
    expect(asset?.routers.map((r) => `${r.id}:${r.allowed}`)).toEqual(["router:true", "quoter:false", "positions:true"]);
    const second = await view({}, undefined, { ...config, currency0: S.adapters.second.adapter as Address });
    expect(second.assets[0]?.routers.map((r) => `${r.id}:${r.allowed}`)).toEqual(["router:true", "quoter:true", "positions:true"]);
  });

  it("prices the token in the other currency from the pool's own price, in exact integers: one dollar token is 1.000707 USDC (checked in Python)", async () => {
    expect(poolPrice(await view())).toBe("1.000707");
    expect(poolPrice(await view(), 2)).toBe("1.00");
  });

  it("does not guess a price for a pool that does not exist", async () => {
    const v = await view({ slot0: `0x${"0".repeat(64)}` });
    expect(v.pool.state.initialized).toBe(false);
    expect(poolPrice(v)).toBeNull();
  });
});

describe("whether a wallet can trade", () => {
  it("says the issuer's own key may swap and may not provide liquidity (swap does not imply liquidity), and a stranger may do neither: all read from the allowlist", async () => {
    const owner = S.adapters.first.owner as Address;
    const a = (await view({}, owner)).assets[0];
    expect(a?.wallet).toEqual({ address: owner, canSwap: true, canProvide: false });
    const b = (await view({}, DEAD)).assets[0];
    expect(b?.wallet).toEqual({ address: DEAD, canSwap: false, canProvide: false });
    expect((await view()).assets[0]?.wallet).toBeUndefined();
  });

  it("asks the adapter with the question the hook asks (isAllowed, once for swapping and once for liquidity), and nothing is written", async () => {
    const calls: string[] = [];
    await view({ calls }, DEAD);
    expect(calls.filter((c) => c === "isAllowed")).toHaveLength(2);
    expect(new Set(calls)).not.toContain("approve");
  });

  it("is open, in one word and one sentence, when no wallet is asked; approved or not once one is", async () => {
    expect(venueStatus(await view())).toEqual({ status: "open", words: "Open to wallets the issuer has approved. Ask a wallet to find out whether this one is." });
    expect(venueStatus(await view({}, S.adapters.first.owner as Address))).toEqual({ status: "approved", words: "This wallet is approved to swap here, through Uniswap's Universal Router." });
    expect(venueStatus(await view({}, DEAD))).toEqual({ status: "not-approved", words: "This wallet is not approved to swap NDD: the issuer's allowlist does not list it." });
  });

  it("says a wallet that is approved still cannot swap through Uniswap's router when the adapter has not registered it", async () => {
    const v = await view({}, S.adapters.first.owner as Address);
    const noRouter: VenueView = { ...v, assets: v.assets.map((a) => ({ ...a, routers: a.routers.map((r) => (r.id === "router" ? { ...r, allowed: false } : r)) })) };
    expect(venueStatus(noRouter)).toEqual({ status: "not-approved", words: "This wallet is approved, but Uniswap's Universal Router is not registered for NDD, so the Uniswap interface cannot route it." });
  });
});

describe("a halt, and a pool that does not exist yet", () => {
  it("says trading is halted when the adapter's owner has switched swapping off, before anything about the wallet", async () => {
    const v = await view({ swappingEnabled: false }, S.adapters.first.owner as Address);
    expect(venueStatus(v)).toEqual({ status: "halted", words: "Trading is halted: NDD's adapter owner has switched swapping off for everyone." });
    expect(disclosures(v).find((d) => d.id === "halt")?.text).toBe("Swapping is OFF: NDD's adapter owner has halted it for everyone. A halt stops swaps only: the hook has no check on taking liquidity out.");
  });

  it("says a pool that was never created cannot trade", async () => {
    expect(venueStatus(await view({ slot0: `0x${"0".repeat(64)}` }))).toEqual({ status: "not-created", words: "This pool has not been created yet, so nothing can be traded in it." });
  });
});

describe("the four things a venue tells everyone, answered from the chain", () => {
  it("what it charges, who may trade, whether it can be halted, and what its limits are: the exact words", async () => {
    expect(disclosures(await view())).toEqual([
      { id: "fee", label: "What it charges", text: "The pool charges 0.3% of what is swapped, and Uniswap's protocol fee is 0. The hook adds no fee of its own." },
      { id: "access", label: "Who may trade", text: "Only wallets the issuer's allowlist (0x7F81…d225) approves can swap or add liquidity, and one does not imply the other. The key that can change that list, switch swapping off and force liquidity out is 0xB43A…04ac." },
      { id: "halt", label: "Halts", text: "Swapping is on. The adapter's owner (0xB43A…04ac) can switch it off for everyone, which is how a halt is done here. A halt stops swaps only: the hook has no check on taking liquidity out." },
      { id: "limits", label: "Limits", text: "This hook's code has no cap on how much or how often a wallet can trade, and no price rule: it checks the allowlist, the halt switch and the router. Any cap belongs to the venue's operator, outside this pool." },
    ]);
  });

  it("says a protocol fee when there is one, and that a pool not yet created charges nothing yet", async () => {
    const v = await view();
    const withFee: VenueView = { ...v, pool: { ...v.pool, state: { ...v.pool.state, protocolFee: 4 } } };
    expect(disclosures(withFee)[0]?.text).toContain("the protocol takes a further share (4 of 1,000,000 of the fee)");
    const none = await view({ slot0: `0x${"0".repeat(64)}` });
    expect(disclosures(none)[0]?.text).toBe("The pool has not been created, so it charges nothing yet.");
  });

  it("carries a notice that it is what the chain says and not advice, an offer or a statement that any venue follows any rule", () => {
    expect(VENUE_NOTICE).toMatch(/not legal advice, not an offer/);
    expect(VENUE_NOTICE).toMatch(/whoever runs a venue answers for that/);
  });
});

describe("a venue is described whole, or not at all", () => {
  it("refuses a pool on another network than the record's, and a node on another network than the pool's", async () => {
    expect(await refused({}, { ...config, chainId: 1 })).toContain("network 1");
    expect(await refused({ chainId: 1 })).toBe("The read address is on network 1, not Sepolia (11155111).");
  });

  it("describes only the hook it knows: another hook is named and refused", async () => {
    const other = await refused({}, { ...config, hooks: "0x0000000000000000000000000000000000001240" });
    expect(other).toContain("not Uniswap's PermissionedHooks");
    expect(other).toContain(HOOK);
  });

  it("refuses a hook or a factory whose code is not the recorded code, or is not there", async () => {
    expect(await refused({ code: { [lower(HOOK)]: "0x6099" } })).toBe("The hook's code is not the recorded code.");
    expect(await refused({ code: { [lower(FACTORY)]: "0x6099" } })).toBe("The factory's code is not the recorded code.");
    expect(await refused({ code: { [lower(HOOK)]: "0x" } })).toContain("There is no hook at");
    expect(await refused({ code: { [lower(FACTORY)]: undefined } })).toContain("There is no factory at");
  });

  it("refuses a hook that asks another factory, and a hook, factory or adapter that belongs to another PoolManager", async () => {
    expect(await refused({ hookFactory: DEAD })).toBe("The hook does not ask the recorded factory.");
    expect(await refused({ hookManager: DEAD })).toContain("another PoolManager");
    expect(await refused({ adapterManager: DEAD })).toContain("belongs to another PoolManager than the recorded one");
  });

  it("refuses an adapter the factory has not verified for its token, and a pool in which no currency is an adapter", async () => {
    expect(await refused({ verified: null })).toContain("not a permissioned pool");
    expect(await refused({}, { ...config, currency0: ZERO, currency1: USDC })).toContain("not a permissioned pool");
  });

  it("says a node that did not answer did not answer, and never prints the node's address (it may hold a key)", async () => {
    const reason = await refused({ fail: (_a, fn) => (fn === "swappingEnabled" ? "HTTP request failed.\nURL: https://node.example/v2/SECRETKEY" : null) });
    expect(reason).toBe("A read failed: HTTP request failed.");
    expect(reason).not.toContain("SECRETKEY");
    const urlInFirstLine = await refused({ fail: (_a, fn) => (fn === "owner" ? "request to https://node.example/v2/SECRETKEY failed" : null) });
    expect(urlInFirstLine).toBe("A read failed: request to (address hidden) failed");
    expect(await refused({ fail: (_a, fn) => (fn === "swappingEnabled" ? "The request timed out." : null) })).toBe("The node did not answer in time.");
  });

  it("is a record of a network with no permissioned contracts: refused, with the network's name", async () => {
    const bare: UniswapChainRecord = { chainId: 11155111, name: "Sepolia", testnet: true, block: 1, poolManager: rec.poolManager };
    const result = await readVenue(world(), bare, config);
    expect(result).toMatchObject({ ok: false, reason: "The record has no permissioned-pool contracts for Sepolia." });
  });

  it("only reads: no call is a write, and a venue costs a fixed number of reads however many people look", async () => {
    const calls: string[] = [];
    await view({ calls }, DEAD);
    expect(calls.length).toBeLessThanOrEqual(30);
    for (const c of calls) expect(c).toMatch(/^(PERMISSIONS_ADAPTER_FACTORY|poolManager|POOL_MANAGER|verifiedPermissionsAdapterOf|extsload|PERMISSIONED_TOKEN|swappingEnabled|allowListChecker|owner|name|symbol|decimals|allowedWrappers|isAllowed)$/);
  });
});
