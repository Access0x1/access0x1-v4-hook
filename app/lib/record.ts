// THE RECORD CHECK: does the chain still look like the one this release was built against?
//
// kit.record.json holds what a person read from the chain when the release was made: the router's and the lanes
// contract's code hashes and implementations, who owns the router, and the USDC contract. The pages call
// `checkRecord` with a read client and show the answer, so a wrong chain, a swapped contract, an upgraded
// implementation or a changed owner is a visible notice, never a silent difference. A check that cannot read the chain
// says "unknown": it never says "matches" because nothing disagreed.

import { getAddress, keccak256, parseAbi, type Address, type Hex } from "viem";

export type CodeRecord = { address: Address; proxyCodeHash: Hex; implementation?: Address; implementationCodeHash?: Hex };
export type ChainRecord = {
  chainId: number;
  name: string;
  testnet: boolean;
  rpc: string;
  explorer: string;
  router: CodeRecord & { owner: Address; ownerIsContract: boolean };
  lanes: CodeRecord;
  usdc: { address: Address; decimals: number; codeHash: Hex };
};
/** A contract of someone else's that a page reads: where it is, and the hash of the code that was there when the record was made. */
export type RecordedContract = { address: Address; codeHash: Hex };
/** What the kit records of Uniswap on one network. The contracts it only reads: it sends nothing to any of them. */
export type UniswapChainRecord = {
  chainId: number;
  name: string;
  testnet: boolean;
  /** The block the contracts were read at. */
  block: number;
  poolManager: RecordedContract & { owner?: Address };
  v4Quoter?: RecordedContract;
  stateView?: RecordedContract;
  universalRouter?: RecordedContract;
  permissionsAdapterFactory?: RecordedContract;
  permissionedHooks?: RecordedContract;
  permissionedPositionManager?: RecordedContract;
};
export type UniswapRecord = { comment?: string; source: string; readAt: { date: string }; chains: Record<string, UniswapChainRecord> };
export type KitRecord = { version: 1; comment?: string; readAt: { date: string; block: number; chainId: number }; chains: Record<string, ChainRecord>; uniswap?: UniswapRecord };

/** The few reads a check needs. A viem public client satisfies this (cast at the call site). */
export type ReadClient = {
  getChainId(): Promise<number>;
  getCode(args: { address: Address }): Promise<Hex | undefined>;
  getStorageAt(args: { address: Address; slot: Hex }): Promise<Hex | undefined>;
  readContract(args: { address: Address; abi: readonly unknown[]; functionName: string; args?: readonly unknown[] }): Promise<unknown>;
};

export type CheckState = "ok" | "mismatch" | "unknown";
export type Check = { id: string; label: string; state: CheckState; expected: string; actual: string };
export type RecordResult = { status: "matches" | "mismatch" | "unknown"; checks: Check[] };

/** EIP-1967: the storage slot that holds a proxy's implementation address. */
export const EIP1967_IMPLEMENTATION_SLOT = "0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc" as const;
const OWNER_ABI = parseAbi(["function owner() view returns (address)"]);
const LANES_ABI = parseAbi(["function paymentLanes() view returns (address)"]);

export function chainRecord(kit: KitRecord, chainId: number): ChainRecord {
  const rec = kit.chains[String(chainId)];
  if (!rec) throw new Error(`kit.record.json has no record for chain ${chainId}`);
  return rec;
}

/** What the record says of Uniswap on a network, or null when it says nothing (a network the kit has no record for is not guessed at). */
export const uniswapRecord = (kit: KitRecord, chainId: number): UniswapChainRecord | null => kit.uniswap?.chains[String(chainId)] ?? null;

const same = (a: string, b: string) => a.toLowerCase() === b.toLowerCase();

async function attempt(id: string, label: string, expected: string, read: () => Promise<string>): Promise<Check> {
  try {
    const actual = await read();
    return { id, label, state: same(actual, expected) ? "ok" : "mismatch", expected, actual };
  } catch (e) {
    return { id, label, state: "unknown", expected, actual: e instanceof Error ? e.message.slice(0, 140) : "unreadable" };
  }
}

async function codeHash(client: ReadClient, address: Address): Promise<string> {
  const code = await client.getCode({ address });
  if (!code || code === "0x") return "no code at that address";
  return keccak256(code);
}

async function implementationOf(client: ReadClient, address: Address): Promise<string> {
  const word = await client.getStorageAt({ address, slot: EIP1967_IMPLEMENTATION_SLOT });
  if (!word) throw new Error("the implementation slot could not be read");
  return getAddress(`0x${word.slice(-40)}`);
}

const POOL_MANAGER_ABI = parseAbi(["function poolManager() view returns (address)"]);

/** The checks of the Uniswap contracts the pages read on this network: the PoolManager's code and owner, the quoter's code, and that the quoter asks the recorded PoolManager. */
function uniswapChecks(client: ReadClient, uni: UniswapChainRecord): Promise<Check>[] {
  const checks = [
    attempt("uniswap-pm-code", "Uniswap v4 PoolManager code matches", uni.poolManager.codeHash, () => codeHash(client, uni.poolManager.address)),
  ];
  if (uni.poolManager.owner) {
    const owner = uni.poolManager.owner;
    checks.push(attempt("uniswap-pm-owner", "Uniswap's PoolManager has the recorded owner", owner, async () => getAddress((await client.readContract({ address: uni.poolManager.address, abi: OWNER_ABI, functionName: "owner" })) as string)));
  }
  if (uni.v4Quoter) {
    const quoter = uni.v4Quoter;
    checks.push(attempt("uniswap-quoter-code", "Uniswap v4 Quoter code matches", quoter.codeHash, () => codeHash(client, quoter.address)));
    checks.push(attempt("uniswap-quoter-pm", "The quoter asks the recorded PoolManager", uni.poolManager.address, async () => getAddress((await client.readContract({ address: quoter.address, abi: POOL_MANAGER_ABI, functionName: "poolManager" })) as string)));
  }
  return checks;
}

/**
 * Compares the chain with the record. `walletChainId` is the chain the person's wallet is on, when one is connected.
 * Any mismatch makes the whole result "mismatch"; otherwise any unreadable value makes it "unknown".
 */
export async function checkRecord(client: ReadClient, rec: ChainRecord, opts: { walletChainId?: number; uniswap?: UniswapChainRecord | null } = {}): Promise<RecordResult> {
  const checks: Check[] = await Promise.all([
    attempt("chain", "The network the pages read is the recorded one", String(rec.chainId), async () => String(await client.getChainId())),
    ...(opts.walletChainId === undefined
      ? []
      : [attempt("wallet-chain", "The wallet is on the recorded network", String(rec.chainId), async () => String(opts.walletChainId))]),
    attempt("router-code", "Router contract code matches", rec.router.proxyCodeHash, () => codeHash(client, rec.router.address)),
    ...(rec.router.implementation
      ? [attempt("router-impl", "Router implementation address matches", rec.router.implementation, () => implementationOf(client, rec.router.address))]
      : []),
    ...(rec.router.implementation && rec.router.implementationCodeHash
      ? [attempt("router-impl-code", "Router implementation code matches", rec.router.implementationCodeHash, () => codeHash(client, rec.router.implementation as Address))]
      : []),
    attempt("router-owner", "The router's owner is the recorded address", rec.router.owner, async () =>
      getAddress((await client.readContract({ address: rec.router.address, abi: OWNER_ABI, functionName: "owner" })) as string),
    ),
    attempt("lanes-address", "The router points to the recorded lanes contract", rec.lanes.address, async () =>
      getAddress((await client.readContract({ address: rec.router.address, abi: LANES_ABI, functionName: "paymentLanes" })) as string),
    ),
    attempt("lanes-code", "Lanes contract code matches", rec.lanes.proxyCodeHash, () => codeHash(client, rec.lanes.address)),
    ...(rec.lanes.implementation
      ? [attempt("lanes-impl", "Lanes implementation address matches", rec.lanes.implementation, () => implementationOf(client, rec.lanes.address))]
      : []),
    ...(rec.lanes.implementation && rec.lanes.implementationCodeHash
      ? [attempt("lanes-impl-code", "Lanes implementation code matches", rec.lanes.implementationCodeHash, () => codeHash(client, rec.lanes.implementation as Address))]
      : []),
    attempt("usdc-code", "USDC contract code matches", rec.usdc.codeHash, () => codeHash(client, rec.usdc.address)),
    ...(opts.uniswap ? uniswapChecks(client, opts.uniswap) : []),
  ]);
  const status = checks.some((c) => c.state === "mismatch") ? "mismatch" : checks.some((c) => c.state === "unknown") ? "unknown" : "matches";
  return { status, checks };
}
