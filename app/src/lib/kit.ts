import { defineChain, encodeAbiParameters, keccak256, type Address, type Hex } from "viem";

// The live Unichain Sepolia kit. Every address is copied from ../deployments/1301.json (the deploy record of
// commit b70b453); the deploy blocks were read from each contract's deploy receipt on 2026-11-05
// (`cast receipt <tx> blockNumber`). scripts/check-digest.mjs re-reads the chain against these values.

export const unichainSepolia = defineChain({
  id: 1301,
  name: "Unichain Sepolia",
  nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
  rpcUrls: { default: { http: ["https://sepolia.unichain.org"] } },
  blockExplorers: { default: { name: "Uniscan", url: "https://sepolia.uniscan.xyz" } },
  testnet: true,
});

export const RPC_URL = "https://sepolia.unichain.org";
/** Where reads go, in order. Through Anon-RPC the official RPC (sepolia.unichain.org) timed out at the Tor exit on 6 of 6 tries (2026-11-09), while these two answered in 0.6 to 0.9 seconds, so reads use them. */
export const READ_RPC_URLS = ["https://unichain-sepolia.drpc.org", "https://unichain-sepolia-rpc.publicnode.com"] as const;
export const EXPLORER = "https://sepolia.uniscan.xyz";

export const kit = {
  hook: "0xFD1600C94658C1cBe3DDba293aafbb01b2A8E8C0",
  cowHook: "0x5b6960Fa2DCfAbB8ff0692C02Bc0642e8A0da888",
  lens: "0x82f7126f657A9FF55FE1607D9e2BA0E027470A41",
  price: "0xF6e45bC345E05FEA3D53c1d14Ce4D10785aa7cf8",
  registry: "0xE204E9Efb9745400C7792068381c928077Cc7b66",
  strategy: "0xeB8e14d976daBb6B951B18bA352E5bb49bA32364",
  poolManager: "0x00B036B58a818B1BC34d502D3fE730Db729e62AC",
  swapRouter: "0x9cD2b0a732dd5e023a5539921e0FD1c30E198Dba",
} as const satisfies Record<string, Address>;

/** Blocks the two hooks were deployed in: no PoolOpened log can be older. */
export const deployBlock = { hook: 67078289n, cowHook: 67078292n } as const;

/** The RPC answers eth_getLogs for at most 1,000 blocks per call (its own error, read 2026-11-05). */
export const LOG_RANGE = 1000n;

// The pool of the kit: ../config.toml [1301] (pair ETH/USDC, pool_fee 500, pool_tick_spacing 10), USDC from
// ../feeds/1301.json. Native ETH is the zero address and sorts first, so it is currency0.
export const ETH = "0x0000000000000000000000000000000000000000" as const;
export const USDC = "0x31d0220469e10c4E71834a79b1f276d740d3768F" as const;
export const USDC_DECIMALS = 6;
export const ETH_DECIMALS = 18;

export type PoolKey = {
  currency0: Address;
  currency1: Address;
  fee: number;
  tickSpacing: number;
  hooks: Address;
};

export const liveKey: PoolKey = { currency0: ETH, currency1: USDC, fee: 500, tickSpacing: 10, hooks: kit.hook };

/** PoolId = keccak256(abi.encode(key)), as v4-core's PoolIdLibrary. */
export function poolId(key: PoolKey): Hex {
  return keccak256(
    encodeAbiParameters(
      [{ type: "address" }, { type: "address" }, { type: "uint24" }, { type: "int24" }, { type: "address" }],
      [key.currency0, key.currency1, key.fee, key.tickSpacing, key.hooks],
    ),
  );
}

export const liveId = poolId(liveKey);

/** The same pair on the CoW hook (0x2888): a second pool of the kit, with its own id. */
export const cowKey: PoolKey = { ...liveKey, hooks: kit.cowHook };
export const cowId = poolId(cowKey);

/** The kit's two pools, by hook mode. */
export const pools = {
  routed: { label: "Routed hook (0x28C0)", hook: kit.hook, key: liveKey, id: liveId },
  cow: { label: "CoW hook (0x2888)", hook: kit.cowHook, key: cowKey, id: cowId },
} as const;
export type PoolChoice = keyof typeof pools;

export const txUrl = (hash: string) => `${EXPLORER}/tx/${hash}`;
export const addressUrl = (a: string) => `${EXPLORER}/address/${a}`;
export const blockUrl = (b: bigint | number) => `${EXPLORER}/block/${b.toString()}`;

/** Seams, each off until a commit turns it on. No env files: the app reads nothing from the environment; the kit's
 *  addresses come from the repo's deployment record, keys live in the owner's keystore and Parameter Store. */
export const switches = {
  privyPayouts: false as boolean, // bank payouts through Privy/Bridge: not wired in this build
  graphUrl: null as string | null, // a subgraph URL for the Curators screen; null = read the chain directly
  world: false as boolean, // the World ID check on gated pools: not wired in this build
  offRampUrl: null as string | null, // a hosted off-ramp the "To my bank" panel opens; null = the panel explains
};
