import {
  type Abi,
  createPublicClient,
  createWalletClient,
  custom,
  getAbiItem,
  fallback,
  http,
  type Address,
  type EIP1193Provider,
  type Hex,
  type Log,
  type PublicClient,
} from "viem";
import hookAbiJson from "@/abi/Access0x1V4Hook.json";
import lensAbiJson from "@/abi/Access0x1V4Lens.json";
import priceAbiJson from "@/abi/ChainlinkReferencePrice.json";
import { deployBlock, ETH, kit, LOG_RANGE, READ_RPC_URLS, unichainSepolia, USDC } from "@/lib/kit";
import { reads, READY_TIMEOUT_MS } from "@/lib/anon";
import { tickAtSqrtPrice } from "@/lib/ticks";

// The ABIs are `forge inspect <Name> abi --json` of the hook repo. The lens file leaves out record, cost and
// sharesFor: they are in the source after the kit's commit, and their selectors are not in the deployed
// lens's bytecode (checked 2026-11-05 with `cast code`), so a call would revert.
export const hookAbi = hookAbiJson as Abi;
export const lensAbi = lensAbiJson as Abi;
export const priceAbi = priceAbiJson as Abi;

export const erc20Abi = [
  {
    type: "function",
    name: "allowance",
    stateMutability: "view",
    inputs: [{ type: "address" }, { type: "address" }],
    outputs: [{ type: "uint256" }],
  },
  {
    type: "function",
    name: "balanceOf",
    stateMutability: "view",
    inputs: [{ type: "address" }],
    outputs: [{ type: "uint256" }],
  },
  {
    type: "function",
    name: "approve",
    stateMutability: "nonpayable",
    inputs: [{ type: "address" }, { type: "uint256" }],
    outputs: [{ type: "bool" }],
  },
] as const;

// Every read goes through Anon-RPC (lib/anon.ts): the RPC provider sees a Tor exit, not the visitor, and a failure is a failed read, never a direct one.
export const client = createPublicClient({ chain: unichainSepolia, transport: fallback(
    READ_RPC_URLS.map((url) => http(url, { fetchFn: reads.fetch, timeout: READY_TIMEOUT_MS, retryCount: 2 })),
  ),
});

export type KitFacts = {
  block: bigint;
  /** The price source's answer for ETH/USDC, before any pool's age rule. */
  sqrtP: bigint;
  updatedAt: bigint;
  tick: number | null;
  hookHasCode: boolean;
  lensHasCode: boolean;
};

/** What can be read before any pool opens: the block, the code at the hook and lens, Chainlink's ETH/USDC answer. */
export async function readKitFacts(): Promise<KitFacts> {
  const block = await client.getBlockNumber();
  const [answer, hookCode, lensCode] = await Promise.all([
    client.readContract({
      address: kit.price,
      abi: priceAbi,
      functionName: "referencePrice",
      args: [ETH, USDC],
      blockNumber: block,
    }),
    client.getCode({ address: kit.hook, blockNumber: block }),
    client.getCode({ address: kit.lens, blockNumber: block }),
  ]);
  const [sqrtP, updatedAt] = answer as readonly [bigint, bigint];
  return {
    block,
    sqrtP,
    updatedAt,
    tick: sqrtP > 0n ? tickAtSqrtPrice(sqrtP) : null,
    hookHasCode: !!hookCode && hookCode !== "0x",
    lensHasCode: !!lensCode && lensCode !== "0x",
  };
}

export type Rules = {
  curator: Address;
  credential: Address;
  credentialId: Hex;
  minMove: number;
  feeBps: number;
  vestPeriod: number;
  capStart: bigint;
  capMax: bigint;
  plugin: Address;
};

export type State = {
  lower: number;
  upper: number;
  lastObserved: bigint;
  lastMoved: bigint;
  moves: number;
  intentMoves: number;
  idle0: bigint;
  idle1: bigint;
  hold0: bigint;
  hold1: bigint;
  hwm: bigint;
  unvested: bigint;
  clawBase: bigint;
  clawLevel: bigint;
  vestFrom: bigint;
  vestUntil: bigint;
  fees0: bigint;
  fees1: bigint;
  feesValue: bigint;
};

export type Bounds = { strategy: Address; registry: Address; wMin: number; wMax: number; oMax: number; maxAge: number };

export type PoolRead = {
  block: bigint;
  hook: Address;
  id: Hex;
  open: boolean;
  rules: Rules;
  state: State;
  bounds: Bounds;
  price: { live: boolean; sqrtP: bigint; tick: number };
  lastCentreTick: number;
  nonce: bigint;
  closeOnly: boolean;
  liquidity: bigint;
  holdings: [bigint, bigint];
  /** value/hold, 1e18 = holding. null when the lens refuses (NoPrice) or nothing is in the pool. */
  ratio: bigint | null;
  ratioError: string | null;
  valueAndCap: [bigint, bigint] | null;
};

function why(e: unknown): string {
  const m = e instanceof Error ? e.message : String(e);
  const name = /reverted[^:]*: ([A-Za-z]+)/.exec(m)?.[1] ?? /error ([A-Z][A-Za-z]+)/.exec(m)?.[1];
  return name ?? "the call reverted";
}

/** Every lens read for one pool, all at one block, so the numbers agree with each other. */
export async function readPool(hook: Address, id: Hex, at?: bigint, c: PublicClient = client): Promise<PoolRead> {
  const block = at ?? (await c.getBlockNumber());
  const read = <T,>(functionName: string) =>
    c.readContract({ address: kit.lens, abi: lensAbi, functionName, args: [hook, id], blockNumber: block } as never) as Promise<T>;
  const [rules, state, bounds, price, lastCentreTick, nonce, closeOnly, liquidity, holdings] = await Promise.all([
    read<Rules>("rules"),
    read<State>("state"),
    read<Bounds>("bounds"),
    read<readonly [boolean, bigint, number]>("price"),
    read<number>("priceTick"),
    read<bigint>("nonce"),
    read<boolean>("closeOnly"),
    read<bigint>("liquidity"),
    read<readonly [bigint, bigint]>("holdings"),
  ]);
  let ratio: bigint | null = null;
  let ratioError: string | null = null;
  let valueAndCap: [bigint, bigint] | null = null;
  try {
    const r = await read<bigint>("ratio");
    ratio = r === 0n ? null : r;
    if (r === 0n) ratioError = "nothing held yet";
  } catch (e) {
    ratioError = why(e);
  }
  try {
    const v = await read<readonly [bigint, bigint]>("valueAndCap");
    valueAndCap = [v[0], v[1]];
  } catch {
    valueAndCap = null;
  }
  return {
    block,
    hook,
    id,
    open: rules.curator !== ETH,
    rules,
    state,
    bounds,
    price: { live: price[0], sqrtP: price[1], tick: Number(price[2]) },
    lastCentreTick: Number(lastCentreTick),
    nonce,
    closeOnly,
    liquidity,
    holdings: [holdings[0], holdings[1]],
    ratio,
    ratioError,
    valueAndCap,
  };
}

export const poolOpenedEvent = getAbiItem({ abi: hookAbi, name: "PoolOpened" }) as never;
const movedEvent = getAbiItem({ abi: hookAbi, name: "Moved" }) as never;

export type Opened = { hook: Address; id: Hex; curator: Address; strategy: Address; block: bigint; tx: Hex };
export type Moved = { id: Hex; lower: number; upper: number; byIntent: boolean; block: bigint; tx: Hex };

/** eth_getLogs in 1,000-block windows (the RPC's limit), four at a time. */
export async function scan(address: Address, event: never, from: bigint, to: bigint, args?: Record<string, unknown>, c: PublicClient = client) {
  const windows: [bigint, bigint][] = [];
  for (let s = from; s <= to; s += LOG_RANGE) windows.push([s, s + LOG_RANGE - 1n > to ? to : s + LOG_RANGE - 1n]);
  const out: Log[] = [];
  for (let i = 0; i < windows.length; i += 4) {
    const batch = await Promise.all(
      windows.slice(i, i + 4).map(([fromBlock, toBlock]) =>
        c.getLogs({ address, event, args, fromBlock, toBlock } as never),
      ),
    );
    for (const logs of batch) out.push(...(logs as Log[]));
  }
  return out;
}

/** Every PoolOpened log of both hooks, from their deploy blocks to `to`. */
export async function scanOpened(to: bigint): Promise<Opened[]> {
  const [a, b] = await Promise.all([
    scan(kit.hook, poolOpenedEvent, deployBlock.hook, to),
    scan(kit.cowHook, poolOpenedEvent, deployBlock.cowHook, to),
  ]);
  return [...a, ...b].map((l) => {
    const x = l as unknown as { address: Address; args: { id: Hex; curator: Address; strategy: Address }; blockNumber: bigint; transactionHash: Hex };
    return { hook: x.address, id: x.args.id, curator: x.args.curator, strategy: x.args.strategy, block: x.blockNumber, tx: x.transactionHash };
  });
}

/** The pool's Moved logs: the ranges it has held, block by block. */
export async function scanMoved(hook: Address, id: Hex, to: bigint): Promise<Moved[]> {
  const from = hook.toLowerCase() === kit.cowHook.toLowerCase() ? deployBlock.cowHook : deployBlock.hook;
  const logs = await scan(hook, movedEvent, from, to, { id });
  return logs.map((l) => {
    const x = l as unknown as { args: { id: Hex; lower: number; upper: number; byIntent: boolean }; blockNumber: bigint; transactionHash: Hex };
    return { id: x.args.id, lower: Number(x.args.lower), upper: Number(x.args.upper), byIntent: x.args.byIntent, block: x.blockNumber, tx: x.transactionHash };
  });
}

// ── the wallet: the injected provider (MetaMask) through viem's custom transport, nothing else ──

declare global {
  interface Window {
    ethereum?: EIP1193Provider;
  }
}

export function injected(): EIP1193Provider | null {
  return typeof window !== "undefined" && window.ethereum ? window.ethereum : null;
}

export async function connectWallet(): Promise<Address> {
  const provider = injected();
  if (!provider) throw new Error("No browser wallet found. Install MetaMask, then reload this page.");
  const wallet = createWalletClient({ chain: unichainSepolia, transport: custom(provider) });
  const [account] = await wallet.requestAddresses();
  if (!account) throw new Error("The wallet shared no account.");
  return account;
}

/** A wallet client on chain 1301; asks the wallet to switch (or add the chain) first. */
export async function walletOn1301(account: Address) {
  const provider = injected();
  if (!provider) throw new Error("No browser wallet found. Install MetaMask, then reload this page.");
  const wallet = createWalletClient({ account, chain: unichainSepolia, transport: custom(provider) });
  if ((await wallet.getChainId()) !== unichainSepolia.id) {
    try {
      await wallet.switchChain({ id: unichainSepolia.id });
    } catch {
      await wallet.addChain({ chain: unichainSepolia });
    }
  }
  return wallet;
}

export function shortError(e: unknown): string {
  const m = e instanceof Error ? (e as { shortMessage?: string }).shortMessage ?? e.message : String(e);
  return m.split("\n")[0];
}
