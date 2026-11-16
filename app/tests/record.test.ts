import { getAddress, keccak256, type Address, type Hex } from "viem";
import { describe, expect, it } from "vitest";

import { kit, record as realRecord } from "../lib/chain";
import { EIP1967_IMPLEMENTATION_SLOT, chainRecord, checkRecord, uniswapRecord, type ChainRecord, type ReadClient, type UniswapChainRecord } from "../lib/record";

// A record built from made-up bytecode, so the test does not depend on any chain.
const A = (n: number) => getAddress(`0x${n.toString(16).padStart(40, "0")}`) as Address;
const code = { router: "0x6001" as Hex, routerImpl: "0x6002" as Hex, lanes: "0x6003" as Hex, lanesImpl: "0x6004" as Hex, usdc: "0x6005" as Hex };
const rec: ChainRecord = {
  chainId: 84532,
  name: "Test chain",
  testnet: true,
  rpc: "http://127.0.0.1:8545",
  explorer: "http://localhost",
  router: { address: A(1), proxyCodeHash: keccak256(code.router), implementation: A(2), implementationCodeHash: keccak256(code.routerImpl), owner: A(9), ownerIsContract: true },
  lanes: { address: A(3), proxyCodeHash: keccak256(code.lanes), implementation: A(4), implementationCodeHash: keccak256(code.lanesImpl) },
  usdc: { address: A(5), decimals: 6, codeHash: keccak256(code.usdc) },
};

const word = (a: Address) => `0x${a.slice(2).toLowerCase().padStart(64, "0")}` as Hex;
type World = { chainId: number; code: Record<string, Hex | undefined>; storage: Record<string, Hex>; owner: Address; lanes: Address; throws: Set<string> };
const honest = (): World => ({
  chainId: 84532,
  code: { [A(1)]: code.router, [A(2)]: code.routerImpl, [A(3)]: code.lanes, [A(4)]: code.lanesImpl, [A(5)]: code.usdc },
  storage: { [A(1)]: word(A(2)), [A(3)]: word(A(4)) },
  owner: A(9),
  lanes: A(3),
  throws: new Set(),
});
function client(w: World): ReadClient {
  const guard = (what: string) => {
    if (w.throws.has(what)) throw new Error(`${what} unreachable`);
  };
  return {
    getChainId: async () => (guard("chain"), w.chainId),
    getCode: async ({ address }) => (guard(`code:${address}`), w.code[address]),
    getStorageAt: async ({ address, slot }) => (guard(`slot:${address}`), slot === EIP1967_IMPLEMENTATION_SLOT ? w.storage[address] : undefined),
    readContract: async ({ functionName }) => (guard(functionName), functionName === "owner" ? w.owner : w.lanes),
  };
}
const states = async (w: World, opts?: { walletChainId?: number }) => {
  const r = await checkRecord(client(w), rec, opts);
  return { status: r.status, bad: r.checks.filter((c) => c.state !== "ok").map((c) => `${c.id}:${c.state}`) };
};

describe("the record check", () => {
  it("matches when the chain is what the record says", async () => {
    expect(await states(honest())).toEqual({ status: "matches", bad: [] });
  });

  it("names each thing that differs: network, router code, implementation, owner, lanes, USDC", async () => {
    const cases: [string, (w: World) => void][] = [
      ["chain:mismatch", (w) => void (w.chainId = 1)],
      ["router-code:mismatch", (w) => void (w.code[A(1)] = "0x6099")],
      ["router-code:mismatch", (w) => void (w.code[A(1)] = undefined)], // no code at all
      ["router-code:mismatch", (w) => void (w.code[A(1)] = "0x")],
      ["router-impl:mismatch", (w) => void (w.storage[A(1)] = word(A(7)))],
      ["router-impl-code:mismatch", (w) => void (w.code[A(2)] = "0x6099")],
      ["router-owner:mismatch", (w) => void (w.owner = A(8))],
      ["lanes-address:mismatch", (w) => void (w.lanes = A(6))],
      ["lanes-code:mismatch", (w) => void (w.code[A(3)] = "0x6099")],
      ["lanes-impl:mismatch", (w) => void (w.storage[A(3)] = word(A(7)))],
      ["lanes-impl-code:mismatch", (w) => void (w.code[A(4)] = "0x6099")],
      ["usdc-code:mismatch", (w) => void (w.code[A(5)] = "0x6099")],
    ];
    for (const [expected, change] of cases) {
      const w = honest();
      change(w);
      const r = await states(w);
      expect(r.status, expected).toBe("mismatch");
      expect(r.bad, expected).toContain(expected);
    }
  });

  it("says unknown, never matches, when a value cannot be read", async () => {
    const w = honest();
    w.throws.add("owner");
    expect(await states(w)).toEqual({ status: "unknown", bad: ["router-owner:unknown"] });
    const w2 = honest();
    w2.throws.add("chain");
    w2.throws.add(`code:${A(5)}`);
    expect((await states(w2)).status).toBe("unknown");
  });

  it("a difference beats an unreadable value: the answer is mismatch", async () => {
    const w = honest();
    w.throws.add("owner");
    w.code[A(5)] = "0x6099";
    expect((await states(w)).status).toBe("mismatch");
  });

  it("checks the wallet's network when a wallet is connected", async () => {
    expect(await states(honest(), { walletChainId: 84532 })).toEqual({ status: "matches", bad: [] });
    expect(await states(honest(), { walletChainId: 1 })).toEqual({ status: "mismatch", bad: ["wallet-chain:mismatch"] });
  });
});

describe("kit.record.json", () => {
  it("has a record for the chain this template runs on, with every field a check needs", () => {
    const r = chainRecord(kit, 84532);
    expect(r).toBe(realRecord);
    expect(() => chainRecord(kit, 1)).toThrow(/no record for chain 1/);
    for (const hash of [r.router.proxyCodeHash, r.router.implementationCodeHash, r.lanes.proxyCodeHash, r.lanes.implementationCodeHash, r.usdc.codeHash]) expect(hash).toMatch(/^0x[0-9a-f]{64}$/);
    for (const a of [r.router.address, r.router.implementation, r.router.owner, r.lanes.address, r.lanes.implementation, r.usdc.address]) expect(a).toMatch(/^0x[0-9a-fA-F]{40}$/);
    expect(r.testnet).toBe(true); // this release is for a test network only
    expect(kit.readAt.chainId).toBe(84532);
  });
});

describe("the Uniswap contracts the pages read are checked the way the router is", () => {
  const code = { pm: "0x6010" as Hex, quoter: "0x6011" as Hex };
  const uni: UniswapChainRecord = {
    chainId: 84532,
    name: "Test chain",
    testnet: true,
    block: 1,
    poolManager: { address: A(20), codeHash: keccak256(code.pm), owner: A(21) },
    v4Quoter: { address: A(22), codeHash: keccak256(code.quoter) },
  };
  type UniWorld = { code: Record<string, Hex | undefined>; owner: Address; quoterPoolManager: Address; throws: Set<string> };
  const uniHonest = (): UniWorld => ({ code: { [A(20)]: code.pm, [A(22)]: code.quoter }, owner: A(21), quoterPoolManager: A(20), throws: new Set() });
  const uniClient = (u: UniWorld): ReadClient => {
    const base = client(honest());
    return {
      ...base,
      getCode: async ({ address }) => {
        if (u.throws.has(`code:${address}`)) throw new Error("unreachable");
        return address in u.code ? u.code[address] : base.getCode({ address });
      },
      readContract: async (args) => {
        if (args.address === A(20) && args.functionName === "owner") return u.owner;
        if (args.address === A(22) && args.functionName === "poolManager") return u.quoterPoolManager;
        return base.readContract(args);
      },
    };
  };
  const uniStates = async (u: UniWorld) => {
    const r = await checkRecord(uniClient(u), rec, { uniswap: uni });
    return { status: r.status, bad: r.checks.filter((c) => c.state !== "ok").map((c) => `${c.id}:${c.state}`), ids: r.checks.map((c) => c.id).filter((id) => id.startsWith("uniswap")) };
  };

  it("adds four checks when the network has a Uniswap record, and none when it has none (the router's checks are unchanged)", async () => {
    expect(await uniStates(uniHonest())).toEqual({ status: "matches", bad: [], ids: ["uniswap-pm-code", "uniswap-pm-owner", "uniswap-quoter-code", "uniswap-quoter-pm"] });
    const without = await checkRecord(client(honest()), rec);
    expect(without.checks.some((c) => c.id.startsWith("uniswap"))).toBe(false);
    expect(await checkRecord(client(honest()), rec, { uniswap: null })).toEqual(without);
  });

  it("names each thing that differs: the PoolManager's code, its owner, the quoter's code, and where the quoter points", async () => {
    const cases: [string, (u: UniWorld) => void][] = [
      ["uniswap-pm-code:mismatch", (u) => void (u.code[A(20)] = "0x6099")],
      ["uniswap-pm-code:mismatch", (u) => void (u.code[A(20)] = "0x")],
      ["uniswap-pm-owner:mismatch", (u) => void (u.owner = A(8))],
      ["uniswap-quoter-code:mismatch", (u) => void (u.code[A(22)] = "0x6099")],
      ["uniswap-quoter-pm:mismatch", (u) => void (u.quoterPoolManager = A(6))],
    ];
    for (const [expected, change] of cases) {
      const u = uniHonest();
      change(u);
      const r = await uniStates(u);
      expect(r.status, expected).toBe("mismatch");
      expect(r.bad, expected).toContain(expected);
    }
  });

  it("says unknown, never matches, when a Uniswap contract cannot be read", async () => {
    const u = uniHonest();
    u.throws.add(`code:${A(22)}`);
    expect(await uniStates(u)).toMatchObject({ status: "unknown", bad: ["uniswap-quoter-code:unknown"] });
  });
});

describe("the Uniswap record in kit.record.json", () => {
  const chains = Object.values(kit.uniswap?.chains ?? {});
  const contracts = (c: UniswapChainRecord) => Object.entries(c).filter(([, v]) => typeof v === "object" && v !== null && "address" in v) as [string, { address: string; codeHash: string; owner?: string }][];

  it("has a record for the network this template runs on, and for Sepolia where permissioned pools are read, and only for test networks", () => {
    expect(uniswapRecord(kit, 84532)?.name).toBe("Base Sepolia");
    expect(uniswapRecord(kit, 11155111)?.name).toBe("Sepolia");
    expect(uniswapRecord(kit, 1)).toBeNull(); // a mainnet entry waits for a person to read it and a review to sign it, as for the router
    expect(chains.length).toBe(2);
    for (const c of chains) expect(c.testnet, c.name).toBe(true);
  });

  it("names every contract with a checksummed address and the hash of its code, and the owner where there is one", () => {
    for (const c of chains) {
      for (const [name, contract] of contracts(c)) {
        expect(contract.address, `${c.name} ${name}`).toBe(getAddress(contract.address));
        expect(contract.codeHash, `${c.name} ${name}`).toMatch(/^0x[0-9a-f]{64}$/);
        if (contract.owner) expect(contract.owner, `${c.name} ${name} owner`).toBe(getAddress(contract.owner));
      }
      expect(c.block, c.name).toBeGreaterThan(0);
    }
  });

  it("records the quoter and the PoolManager on Base Sepolia, and the whole permissioned set on Sepolia", () => {
    const base = uniswapRecord(kit, 84532) as UniswapChainRecord;
    expect(Object.keys(base).filter((k) => typeof (base as Record<string, unknown>)[k] === "object").sort()).toEqual(["poolManager", "v4Quoter"]);
    const sepolia = uniswapRecord(kit, 11155111) as UniswapChainRecord;
    for (const name of ["poolManager", "stateView", "v4Quoter", "universalRouter", "permissionsAdapterFactory", "permissionedHooks", "permissionedPositionManager"]) expect(sepolia, name).toHaveProperty(name);
  });

  it("keeps the record's source and its date, and no web address of a node (the pages name no host of their own)", () => {
    expect(kit.uniswap?.source).toContain("Uniswap/contracts");
    expect(kit.uniswap?.readAt.date).toBe("2026-11-15");
    expect(JSON.stringify(kit.uniswap)).not.toMatch(/https?:\/\//);
  });
});
