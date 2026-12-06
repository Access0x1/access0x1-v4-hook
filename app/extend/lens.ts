// OUR READ INTERFACE: every number our pages show comes through here, through ONE viem client, and comes back as a Reading: the value,
// its unit, the call it came from and the block it was read at. A page shows all four. There is no lens contract (the hook has none), so this file reads the hook's own views, the PoolManager's storage (extsload, as v4's StateLibrary does)
// and the pool's price source. extend/tests/gates.test.ts fails the build if any other file of ours makes a client or calls the network.
//
// The network: Unichain Sepolia (chain 1301), read through the two public addresses in deployment.ts NETWORK, the second when the first
// fails. MANDATE_RPC_URL (set at build time) replaces both, for a local fork. In a visitor's browser every read goes through Tor (anon.ts):
// the provider sees a Tor exit, not the visitor, and a read that cannot go that way fails rather than going direct. Every read of one page is pinned to one block number, so the numbers on a page belong together.

import {
  AbiDecodingDataSizeTooSmallError,
  AbiDecodingZeroDataError,
  decodeEventLog,
  BaseError,
  ContractFunctionRevertedError,
  ContractFunctionZeroDataError,
  createPublicClient,
  encodeAbiParameters,
  encodePacked,
  fallback,
  getAddress,
  http,
  keccak256,
  parseAbi,
  toEventSelector,
  type Abi,
  type Address,
  type Hex,
} from "viem";
import { base, ink, mainnet, robinhood, robinhoodTestnet, sepolia, unichain, unichainSepolia } from "viem/chains";
import { BOOTSTRAP_RPC, READY_TIMEOUT_MS, REQUEST_TIMEOUT_MS, reads } from "./anon";
import { ERC20_ABI, LENDER_POT_ABI, MANDATE_ABI, PARTR_ABI, STOCK_GATE_ABI, STOCK_LEND_ABI, STOCK_STARTER_ABI } from "./calls";
import type { NetKey } from "./net";
import { DRAW_NETWORK, NET, NETWORK, NETWORKS, PART_R, STOCK_NETWORK, type BorrowMarket, type BorrowRecord, type DrawRecord, type LendRecord, type MandateRecord, type Network, type PartRName, type PoolKey, type StockRecord } from "./deployment";
import type { DrawRead, PartRRead, Permissions } from "./record";
import { permitDomainSeparator, type PermitDomain } from "./sign";

export type Reading<T> = { value: T; unit: string; call: string; block: bigint };

export type Reader = Pick<ReturnType<typeof createPublicClient>, "readContract" | "getBlock" | "getBlockNumber" | "simulateContract" | "getBalance" | "getTransactionReceipt">;
/** A client as clientOf makes it: a Reader that can also send a raw request (only the Tor worker's bootstrap uses that). */
type Client = Reader & Pick<ReturnType<typeof createPublicClient>, "request">;

/** How a client reads. "private": in a visitor's browser, every request goes through anon.ts's Tor worker (fails closed). "plain": while the
 *  pages are built (no visitor) or against a fork's address. "bootstrap": the one plain read of Ethereum the Tor worker itself needs. */
type Mode = "private" | "plain" | "bootstrap";
const modeFor = (fork: string | undefined): Mode => (!fork && typeof window !== "undefined" ? "private" : "plain");

/** One client per network and mode, each made once, on first use, by the one line below that makes a client. */
const clients = new Map<string, Client>();
function clientOf(chain: typeof unichainSepolia | typeof base | typeof ink | typeof unichain | typeof robinhood | typeof mainnet | typeof sepolia | typeof robinhoodTestnet, urls: readonly string[], timeout: number, mode: Mode): Client {
  const key = `${chain.id}:${mode}`;
  let c = clients.get(key);
  if (!c) {
    // A private read waits for Tor to come up and then for its own answer; anon.ts times both out, so viem's own limit sits above them.
    const t = mode === "private" ? READY_TIMEOUT_MS + REQUEST_TIMEOUT_MS + 5_000 : timeout;
    const opts = mode === "private" ? { timeout: t, retryCount: 1, fetchFn: reads.fetch } : { timeout: t, retryCount: 1 };
    c = createPublicClient({ chain, transport: fallback(urls.map((u) => http(u, opts))) }) as unknown as Client;
    clients.set(key, c);
  }
  return c;
}
/** The viem chain of each pick of the network switch (extend/net.ts). */
const CHAIN_OF = { test: unichainSepolia, base, unichain, ethereum: mainnet, ink } as const;
/** The fork address the lens reads for a pick: MANDATE_RPC_URL (a fork of Unichain Sepolia) only when the pick is the test network; under
 *  Base's, Unichain's or Ethereum's name it would read test numbers, so a main pick always reads its own public addresses. */
export const forkFor = (net: NetKey, env: string | undefined): string | undefined => (net === "test" && env ? env : undefined);
/** The one client of the network these pages use on this load: Unichain Sepolia unless the switch picked a main network. */
export function lensClient(): Reader {
  // A fork's address when one applies (forkFor); otherwise both public addresses, the second tried when the first fails or is slow.
  const fork = forkFor(NET, process.env.MANDATE_RPC_URL);
  return clientOf(CHAIN_OF[NET], fork ? [fork] : NETWORK.rpcUrls, 4000, modeFor(fork));
}
/** The one client of Robinhood Chain (Join with a Stock Token): MANDATE_STOCKS_RPC_URL for a fork, else the public address. A route through
 *  Uniswap and a join run as one rehearsal, so it waits longer than the Unichain reads. */
export function stockClient(): Reader {
  const fork = process.env.MANDATE_STOCKS_RPC_URL;
  return clientOf(robinhood, fork ? [fork] : STOCK_NETWORK.rpcUrls, 15000, modeFor(fork));
}
/** The one client of Ethereum (the daily draw, plan 08 R4): MANDATE_DRAW_RPC_URL for a fork, else both public reads in turn. Every read of the
 *  draw page and its human step goes through it, never through Unichain Sepolia's. */
export function drawClient(): Reader {
  const fork = process.env.MANDATE_DRAW_RPC_URL;
  return clientOf(mainnet, fork ? [fork] : DRAW_NETWORK.rpcUrls, 8000, modeFor(fork));
}
/** The one client of Base for the pool page's record of what Chainlink's range chooser wrote there (components/cre-choices.tsx): both
 *  public reads in turn, whatever network the page names. */
export function baseClient(): Reader {
  return clientOf(base, NETWORKS.base.rpcUrls, 8000, modeFor(undefined));
}
/** The Tor worker's one plain read: the anon-rpc specifier contract on Ethereum (anon.ts BOOTSTRAP_RPC says what it reveals). */
export function bootstrapProvider(): { request: (args: { method: string; params?: unknown }) => Promise<unknown> } {
  const c = clientOf(mainnet, [BOOTSTRAP_RPC], 15000, "bootstrap");
  return { request: (args) => c.request(args as never) };
}

const POOL_MANAGER_ABI = parseAbi(["function extsload(bytes32 slot) view returns (bytes32)"]);
const SOURCE_ABI = parseAbi(["function price(address currency0, address currency1) view returns (uint160 sqrtPriceX96, uint256 updatedAt)"]);

export type Settings = {
  curator: Address;
  feeCapBps: number;
  vestPeriod: number;
  maxAge: number;
  source: Address;
  widthMin: number;
  widthMax: number;
  offsetMax: number;
  capacity: bigint;
  feeBase: number;
  feeCap: number;
  gapSlope: number;
  moveSlope: number;
  /** Which swaps pay the gap (FeeCurve): 0 every swap, 1 a swap moving the pool away from Chainlink's price, 2 a swap moving it back. */
  flow: number;
  /** Receipts for swaps (0 off, 1 any swapper, 2 named payees, 3 within a window). */
  receipts: number;
  payeeRegistry: Address;
  windowStart: number;
  windowEnd: number;
  router: Address;
  /** 1: a holder's standing exit order may be filled by anyone (Standing). */
  standing: number;
  /** The part of every swap fee paid to the share list, in basis points (at most 3,000). */
  shareBps: number;
  /** The curator registry; a curator it no longer lists makes the pool close-only. */
  registry: Address;
  plugin: Address;
  gate: number;
  gateRoot: Hex;
  gateVerifier: Address;
};
export type Marks = { hwm: bigint; clawBase: bigint; clawTop: bigint; unvested: bigint; vestLast: bigint; vestEnd: bigint };
export type Book = {
  lower: number;
  upper: number;
  lookedBlock: bigint;
  movedBlock: bigint;
  nonce: bigint;
  lastRefTick: number;
  moveTicks: number;
  moveBlock: bigint;
  idle0: bigint;
  idle1: bigint;
  hold0: bigint;
  hold1: bigint;
  marks: Marks;
};
export type Slot0 = { sqrtPriceX96: bigint; tick: number; protocolFee: number; lpFee: number };
export type RefPrice = { sqrtPriceX96: bigint; updatedAt: bigint };

const at = <T>(value: T, unit: string, call: string, block: bigint): Reading<T> => ({ value, unit, call, block });

/** The block every read of a page is pinned to, and its time. */
export async function head(c: Reader = lensClient()): Promise<Reading<{ number: bigint; timestamp: bigint }>> {
  const b = await c.getBlock({ blockTag: "latest" });
  return at({ number: b.number as bigint, timestamp: b.timestamp }, "block number, unix seconds", "eth_getBlockByNumber(latest)", b.number as bigint);
}

/** PrivateSwap's hook (plan 08 part S): the private page is open only when this is the record's hook. */
export async function deskHookOf(desk: Address, block: bigint, c: Reader = lensClient()): Promise<Reading<Address>> {
  const v = (await c.readContract({ address: desk, abi: parseAbi(["function hook() view returns (address)"]), functionName: "hook", blockNumber: block })) as Address;
  return at(v, "address", "PrivateSwap.hook()", block);
}

export async function settingsOf(hook: Address, poolId: Hex, block: bigint, c: Reader = lensClient()): Promise<Reading<Settings>> {
  const v = (await c.readContract({ address: hook, abi: MANDATE_ABI, functionName: "settingsOf", args: [poolId], blockNumber: block })) as Settings;
  return at(v, "ticks, pips, seconds, basis points", "Mandate.settingsOf(bytes32)", block);
}

/** The book as viem decodes it: a uint of 48 bits or fewer comes back as a JS number, so the fix round's four uint40 fields (lookedBlock,
 *  movedBlock, nonce, moveBlock) arrive as numbers, not bigints. */
type DecodedBook = Omit<Book, "lookedBlock" | "movedBlock" | "nonce" | "moveBlock"> & { lookedBlock: number | bigint; movedBlock: number | bigint; nonce: number | bigint; moveBlock: number | bigint };

/** The book with its block numbers and nonce as bigints, the way every page works with them (fee.ts subtracts them from a block number).
 *  2026-11-28 access0x1.com/hook and /hook/pool crashed on "Cannot mix BigInt and other types": the fixed build's book holds these as uint40,
 *  which viem returns as numbers, and fee.ts moveOf did `block - moveBlock`. BigInt of a uint40 is exact (under 2^40, far below 2^53). */
export const bookFromChain = (v: DecodedBook): Book => ({
  ...v,
  lookedBlock: BigInt(v.lookedBlock),
  movedBlock: BigInt(v.movedBlock),
  nonce: BigInt(v.nonce),
  moveBlock: BigInt(v.moveBlock),
});

export async function bookOf(hook: Address, poolId: Hex, block: bigint, c: Reader = lensClient()): Promise<Reading<Book>> {
  const v = (await c.readContract({ address: hook, abi: MANDATE_ABI, functionName: "bookOf", args: [poolId], blockNumber: block })) as DecodedBook;
  return at(bookFromChain(v), "ticks, blocks, token units", "Mandate.bookOf(bytes32)", block);
}

export async function sharesOf(hook: Address, holder: Address, poolId: Hex, block: bigint, c: Reader = lensClient()): Promise<Reading<bigint>> {
  const v = (await c.readContract({ address: hook, abi: MANDATE_ABI, functionName: "balanceOf", args: [holder, BigInt(poolId)], blockNumber: block })) as bigint;
  return at(v, "shares", "Mandate.balanceOf(address,uint256)", block);
}

export async function supplyOf(hook: Address, poolId: Hex, block: bigint, c: Reader = lensClient()): Promise<Reading<bigint>> {
  const v = (await c.readContract({ address: hook, abi: MANDATE_ABI, functionName: "totalSupply", args: [BigInt(poolId)], blockNumber: block })) as bigint;
  return at(v, "shares", "Mandate.totalSupply(uint256)", block);
}

/** A holder's shares and the pool's total, read at ONE block: a part of the pool is only true of two numbers read together. */
export async function holdingOf(hook: Address, holder: Address, poolId: Hex, block: bigint, c: Reader = lensClient()): Promise<{ shares: Reading<bigint>; supply: Reading<bigint> }> {
  const [shares, supply] = await Promise.all([sharesOf(hook, holder, poolId, block, c), supplyOf(hook, poolId, block, c)]);
  return { shares, supply };
}

export async function permissionsOf(hook: Address, block: bigint, c: Reader = lensClient()): Promise<Reading<Permissions>> {
  const v = (await c.readContract({ address: hook, abi: MANDATE_ABI, functionName: "getHookPermissions", blockNumber: block })) as Permissions;
  return at(v, "14 callback flags", "Mandate.getHookPermissions()", block);
}

/** v4 StateLibrary: pools[poolId] lives at keccak256(poolId, 6); its first word is slot0. */
export const slot0SlotOf = (poolId: Hex): Hex => keccak256(encodeAbiParameters([{ type: "bytes32" }, { type: "uint256" }], [poolId, 6n]));

export function decodeSlot0(word: Hex): Slot0 {
  const d = BigInt(word);
  const tick24 = Number((d >> 160n) & 0xffffffn);
  return {
    sqrtPriceX96: d & ((1n << 160n) - 1n),
    tick: tick24 >= 0x800000 ? tick24 - 0x1000000 : tick24,
    protocolFee: Number((d >> 184n) & 0xffffffn),
    lpFee: Number((d >> 208n) & 0xffffffn),
  };
}

export async function slot0Of(poolManager: Address, poolId: Hex, block: bigint, c: Reader = lensClient()): Promise<Reading<Slot0>> {
  const word = (await c.readContract({ address: poolManager, abi: POOL_MANAGER_ABI, functionName: "extsload", args: [slot0SlotOf(poolId)], blockNumber: block })) as Hex;
  return at(decodeSlot0(word), "Q64.96 square-root price, tick, pips", "PoolManager.extsload(pools[id].slot0)", block);
}

/** The price the hook trusts: the pool's own source (named in its settings), the same call the hook makes. */
export async function referencePrice(source: Address, key: PoolKey, block: bigint, c: Reader = lensClient()): Promise<Reading<RefPrice>> {
  const [sqrtPriceX96, updatedAt] = (await c.readContract({ address: source, abi: SOURCE_ABI, functionName: "price", args: [key.currency0, key.currency1], blockNumber: block })) as [bigint, bigint];
  return at({ sqrtPriceX96, updatedAt }, "Q64.96 square-root price, unix seconds", "source.price(currency0,currency1)", block);
}

/** The chain's own coin is currency address(0) in v4: it has no contract, so its name is not read but fixed: the network's nativeCurrency,
 *  NETWORK's unless the reader's network is given (the draw page gives DRAW_NETWORK's). */
export const NATIVE: Address = "0x0000000000000000000000000000000000000000";
export const isNative = (currency: Address): boolean => currency.toLowerCase() === NATIVE;

export async function tokenOf(
  token: Address,
  block: bigint,
  c: Reader = lensClient(),
  native: Network["nativeCurrency"] = NETWORK.nativeCurrency,
): Promise<Reading<{ symbol: string; decimals: number }>> {
  if (isNative(token)) return at({ symbol: native.symbol, decimals: native.decimals }, "symbol, decimals", "the network's own coin (no contract)", block);
  const [symbol, decimals] = await Promise.all([
    c.readContract({ address: token, abi: ERC20_ABI, functionName: "symbol", blockNumber: block }) as Promise<string>,
    c.readContract({ address: token, abi: ERC20_ABI, functionName: "decimals", blockNumber: block }) as Promise<number>,
  ]);
  return at({ symbol, decimals: Number(decimals) }, "symbol, decimals", "ERC20.symbol(), ERC20.decimals()", block);
}

/** What an account holds of a pool's coin: the chain's own coin by eth_getBalance, a token by its balanceOf. */
export async function balanceOf(currency: Address, owner: Address, block: bigint, c: Reader = lensClient()): Promise<Reading<bigint>> {
  if (isNative(currency)) return at(await c.getBalance({ address: owner, blockNumber: block }), "wei", "eth_getBalance(account)", block);
  const v = (await c.readContract({ address: currency, abi: ERC20_ABI, functionName: "balanceOf", args: [owner], blockNumber: block })) as bigint;
  return at(v, "token units", "ERC20.balanceOf(account)", block);
}

/** The PoolManager's key for a position: keccak256(abi.encodePacked(owner, tickLower, tickUpper, salt)), salt 0 for the hook's range. */
export const positionKeyOf = (owner: Address, lower: number, upper: number): Hex =>
  keccak256(encodePacked(["address", "int24", "int24", "bytes32"], [owner, lower, upper, `0x${"00".repeat(32)}`]));

/** v4 StateLibrary.getPositionLiquidity: positions sit at pools[id] + 6, keyed by the position key; liquidity is the low 128 bits. */
export const positionSlotOf = (poolId: Hex, positionKey: Hex): Hex =>
  keccak256(encodePacked(["bytes32", "uint256"], [positionKey, BigInt(slot0SlotOf(poolId)) + 6n]));

export async function positionLiquidityOf(poolManager: Address, poolId: Hex, owner: Address, lower: number, upper: number, block: bigint, c: Reader = lensClient()): Promise<Reading<bigint>> {
  const word = (await c.readContract({ address: poolManager, abi: POOL_MANAGER_ABI, functionName: "extsload", args: [positionSlotOf(poolId, positionKeyOf(owner, lower, upper))], blockNumber: block })) as Hex;
  return at(BigInt(word) & ((1n << 128n) - 1n), "liquidity", "PoolManager.extsload(pools[id].positions[hook range])", block);
}

export type Split = { to: readonly Address[]; bps: readonly number[] };

/** The two lists fixed at OPEN: who shares the curator's fee (splitOf) and who is paid a part of every swap fee (shareOf). */
export async function listsOf(hook: Address, poolId: Hex, block: bigint, c: Reader = lensClient()): Promise<Reading<{ split: Split; share: Split }>> {
  const [split, share] = await Promise.all([
    c.readContract({ address: hook, abi: MANDATE_ABI, functionName: "splitOf", args: [poolId], blockNumber: block }) as Promise<Split>,
    c.readContract({ address: hook, abi: MANDATE_ABI, functionName: "shareOf", args: [poolId], blockNumber: block }) as Promise<Split>,
  ]);
  return at({ split, share }, "addresses, basis points", "Mandate.splitOf(bytes32), Mandate.shareOf(bytes32)", block);
}

/** What the hook holds for one recipient of the lists, waiting to be claimed. */
export async function owedOf(hook: Address, poolId: Hex, recipient: Address, block: bigint, c: Reader = lensClient()): Promise<Reading<{ amount0: bigint; amount1: bigint }>> {
  const [amount0, amount1] = (await c.readContract({ address: hook, abi: MANDATE_ABI, functionName: "owedOf", args: [poolId, recipient], blockNumber: block })) as [bigint, bigint];
  return at({ amount0, amount1 }, "token units (smallest)", "Mandate.owedOf(bytes32,address)", block);
}

/** A sent transaction's result: null while the network has not included it yet; else its status (1 done, 0 refused) and block. */
export async function receiptOf(hash: Hex, c: Reader = lensClient()): Promise<{ status: "success" | "reverted"; block: bigint } | null> {
  try {
    const r = await c.getTransactionReceipt({ hash });
    return { status: r.status, block: r.blockNumber };
  } catch (e) {
    if ((e as { name?: string })?.name === "TransactionReceiptNotFoundError") return null;
    throw e;
  }
}

export async function allowanceOf(token: Address, owner: Address, spender: Address, block: bigint, c: Reader = lensClient()): Promise<Reading<bigint>> {
  const v = (await c.readContract({ address: token, abi: ERC20_ABI, functionName: "allowance", args: [owner, spender], blockNumber: block })) as bigint;
  return at(v, "token units", "ERC20.allowance(owner,hook)", block);
}

/** The one client's eth_simulateV1 (viem simulateCalls). Kept apart from Reader so the tests' plain readers need not carry it. */
export type Rehearser = Pick<ReturnType<typeof createPublicClient>, "simulateCalls">;
export const rehearser = (): Rehearser => lensClient() as unknown as Rehearser;

/** How a list of calls would end if one account sent them in order now: every call ok, or the first one the chain would refuse, with what
 *  it reverted with. Nothing is sent and nothing is signed (eth_simulateV1 on the chain's head). */
export type Rehearsal = { ok: true; block: bigint | null } | { ok: false; index: number; revert: Hex | null; message: string };

/**
 * The calls a page is about to hand to a wallet, run first on the chain's head from the person's own address, in the same order and with
 * the same values (2026-11-21: a join the hook would refuse reached MetaMask, which then could not work out its fee). A wallet is asked only
 * after this says every call goes through.
 */
export async function rehearseCalls(from: Address, calls: readonly { to: Address; data: Hex; value: bigint }[], c: Rehearser = rehearser()): Promise<Rehearsal> {
  const r = await c.simulateCalls({ account: from, calls: calls.map((x) => ({ to: x.to, data: x.data, value: x.value })) });
  const i = r.results.findIndex((x) => x.status !== "success");
  if (i < 0) return { ok: true, block: r.block?.number ?? null };
  const failed = r.results[i] as { data?: Hex; error?: { message?: string } };
  return { ok: false, index: i, revert: failed.data && failed.data !== "0x" ? failed.data : null, message: failed.error?.message ?? "" };
}

/**
 * What an exit would pay, exactly: the hook's own exit run as a read (eth_call) from the holder's account at this block. It needs no price,
 * like the exit itself. The page uses these two numbers as the minimums of the real exit, so the exit pays them or reverts with Slippage.
 */
export async function previewExit(
  hook: Address,
  key: PoolKey,
  holder: Address,
  shares: bigint,
  deadline: bigint,
  block: bigint,
  c: Reader = lensClient(),
): Promise<Reading<{ out0: bigint; out1: bigint }>> {
  const r = await c.simulateContract({ address: hook, abi: MANDATE_ABI, functionName: "exit", args: [key, shares, 0n, 0n, holder, deadline], account: holder, blockNumber: block });
  const [out0, out1] = r.result as [bigint, bigint];
  return at({ out0, out1 }, "both coins (shown in whole coins)", "Mandate.exit(...) as eth_call from the holder", block);
}

/** The reads part R's record check needs (extend/record.ts checkPartR); getCode is the one read the other pages never make. */
export type PartRReader = Pick<ReturnType<typeof createPublicClient>, "readContract" | "getCode">;

/** A revert or an answer of the wrong shape from a contract that holds code: it is not the contract the record says. Anything else (the
 *  network, a timeout) is thrown, so a failed read shows "not read", never a mismatch. */
const notThatContract = (e: unknown): boolean =>
  e instanceof BaseError &&
  e.walk((x) => x instanceof ContractFunctionRevertedError || x instanceof ContractFunctionZeroDataError || x instanceof AbiDecodingZeroDataError || x instanceof AbiDecodingDataSizeTooSmallError) !== null;

/**
 * Part R as the chain has it, for every contract the record names, at one block: whether it holds code, and the views the record check
 * compares (the pot's and the jar's hook, PoolManager, Safe and human check, the jar's VRF coordinator, the floor sale's hook and
 * PoolManager, the human check's badges). A contract with no code, or whose views revert, is null, and the check fails it.
 */
export async function partROf(rec: MandateRecord, block: bigint, c: PartRReader = lensClient() as unknown as PartRReader): Promise<Reading<PartRRead>> {
  const addressOf = (n: PartRName): Address | null => (n === "tipJar" ? (rec.tipJar?.address ?? null) : rec[n]);
  const named = PART_R.filter((n) => addressOf(n) !== null);
  const code: PartRRead["code"] = Object.fromEntries(
    await Promise.all(named.map(async (n) => [n, ((await c.getCode({ address: addressOf(n) as Address, blockNumber: block })) ?? "0x") !== "0x"] as const)),
  );
  const views = async <T>(n: PartRName, abi: Abi, fns: readonly string[]): Promise<T | null> => {
    const address = addressOf(n);
    if (!address || code[n] !== true) return null;
    try {
      const values = await Promise.all(fns.map((functionName) => c.readContract({ address, abi, functionName, blockNumber: block })));
      return Object.fromEntries(fns.map((f, i) => [f, values[i]])) as T;
    } catch (e) {
      if (notThatContract(e)) return null;
      throw e;
    }
  };
  const [pot, tipJar, floorToDollars, humanCheck] = await Promise.all([
    views<PartRRead["pot"]>("pot", PARTR_ABI.HumanRebate, ["hook", "poolManager", "safe", "human"]),
    views<PartRRead["tipJar"]>("tipJar", PARTR_ABI.TipJar, ["hook", "poolManager", "safe", "human", "coordinator"]),
    views<PartRRead["floorToDollars"]>("floorToDollars", PARTR_ABI.FloorToDollars, ["hook", "poolManager", "flEth"]),
    views<PartRRead["humanCheck"]>("humanCheck", PARTR_ABI.HumanCheck, ["badges"]),
  ]);
  return at(
    { code, pot, tipJar, floorToDollars, humanCheck },
    "code present, addresses",
    "eth_getCode + HumanRebate/TipJar/FloorToDollars hook(), poolManager(); HumanRebate/TipJar safe(), human(); TipJar.coordinator(); HumanCheck.badges()",
    block,
  );
}

// ---- part R on the pages (plan 13 M3): the pot ----

/** The pot's own answer for one account: a verified human by the check the Safe named. False while no check is named. */
export async function potHumanOf(pot: Address, account: Address, block: bigint, c: Reader = lensClient()): Promise<Reading<boolean>> {
  const yes = (await c.readContract({ address: pot, abi: PARTR_ABI.HumanRebate, functionName: "isHuman", args: [account], blockNumber: block })) as boolean;
  return at(yes, "yes or no", "HumanRebate.isHuman(address)", block);
}

export type PotTerms = { rateBps: number; cap0: bigint; cap1: bigint; held0: bigint; held1: bigint; used0: bigint; used1: bigint; lowestFee: number };

/** One pool's rebate terms (the Safe's rate and daily caps), what the pot holds for it, what this account was paid back today (0 with no
 *  account), and the pool's lowest fee, all at one block. */
export async function potTermsOf(pot: Address, key: PoolKey, poolId: Hex, account: Address | null, block: bigint, c: Reader = lensClient()): Promise<Reading<PotTerms>> {
  const read = (functionName: string, args: readonly unknown[]) => c.readContract({ address: pot, abi: PARTR_ABI.HumanRebate, functionName, args, blockNumber: block });
  const [terms, held, used, lowestFee] = await Promise.all([
    read("termsOf", [poolId]) as Promise<[number, bigint, bigint]>,
    read("potOf", [poolId]) as Promise<[bigint, bigint]>,
    account ? (read("usedToday", [account, poolId]) as Promise<[bigint, bigint]>) : Promise.resolve([0n, 0n] as [bigint, bigint]),
    read("lowestFee", [key]) as Promise<number>,
  ]);
  return at(
    { rateBps: Number(terms[0]), cap0: terms[1], cap1: terms[2], held0: held[0], held1: held[1], used0: used[0], used1: used[1], lowestFee: Number(lowestFee) },
    "basis points, pips, token units (smallest)",
    "HumanRebate.termsOf(bytes32), potOf(bytes32), usedToday(address,bytes32), lowestFee(key)",
    block,
  );
}

/** The pot's swap run as a read from the person's account, with no minimum: what the pool pays them and what the pot pays back, at one
 *  block. ETH in is the call's value, exactly, as the pot demands. A token in needs the approval first, or this read reverts. */
export async function previewPotSwap(
  pot: Address,
  key: PoolKey,
  zeroForOne: boolean,
  amountIn: bigint,
  account: Address,
  deadline: bigint,
  block: bigint,
  c: Reader = lensClient(),
): Promise<Reading<{ out: bigint; rebate: bigint }>> {
  const value = isNative(zeroForOne ? key.currency0 : key.currency1) ? amountIn : 0n;
  const r = await c.simulateContract({
    address: pot,
    abi: PARTR_ABI.HumanRebate,
    functionName: "swap",
    args: [key, zeroForOne, amountIn, 0n, deadline],
    account,
    value,
    blockNumber: block,
  } as never);
  const [out, rebate] = (r as { result: [bigint, bigint] }).result;
  return at({ out, rebate }, "token units (smallest)", "HumanRebate.swap(...) as eth_call from your account", block);
}

// ---- part R on the pages (plan 13 M3b): the jar's daily draw ----

/** TipJar.State, in its order: a day takes entries (Open), was closed and asked Chainlink VRF (Asked), has a winner (Won), or ended
 *  with none (Lapsed: no prize when closed, or no answer within ANSWER_WAIT). */
export const DAY_STATES = ["Open", "Asked", "Won", "Lapsed"] as const;
export type DayState = (typeof DAY_STATES)[number];
export type DrawPrize = { coin: Address; amount: bigint; claimed: boolean };
export type DrawDay = { day: bigint; entries: number; state: DayState; askedAt: bigint; winner: Address; requestId: bigint; prizes: DrawPrize[] };
export type DrawView = {
  today: bigint;
  subId: bigint;
  coins: Address[];
  /** what each prize coin holds for the next close, in the order of `coins` */
  open: bigint[];
  next: { any: boolean; day: bigint };
  /** today first, then the days before it */
  days: DrawDay[];
  /** null with no wallet */
  human: boolean | null;
  entered: boolean | null;
};

/** Today and the `back` days before it, newest first, never before day 0. */
export function daysBack(today: bigint, back: number): bigint[] {
  const out: bigint[] = [];
  for (let i = 0n; i <= BigInt(back) && today - i >= 0n; i++) out.push(today - i);
  return out;
}

/** The jar's draw at one block: today's day number and entries, the subscription, the prize coins and what each holds for the next close,
 *  which day closes next, today and the `back` days before it (a prize per coin for a day that was asked or won, and for a won day
 *  whether each was claimed), and with a wallet its answer from the jar and whether it entered today. */
export async function drawOf(jar: Address, account: Address | null, block: bigint, back = 7, c: Reader = lensClient()): Promise<Reading<DrawView>> {
  const read = <T>(functionName: string, args: readonly unknown[] = []) =>
    c.readContract({ address: jar, abi: PARTR_ABI.TipJar, functionName, args, blockNumber: block }) as Promise<T>;
  const [today, subId, coins, next] = await Promise.all([
    read<bigint>("today"),
    read<bigint>("subId"),
    read<readonly Address[]>("coins"),
    read<readonly [boolean, bigint]>("nextToClose"),
  ]);
  const list = coins.map((x) => getAddress(x));
  type RawDay = { entries: number | bigint; state: number | bigint; askedAt: number | bigint; winner: Address; requestId: bigint };
  const [open, human, entered, raw] = await Promise.all([
    Promise.all(list.map((x) => read<bigint>("open", [x]))),
    account ? read<boolean>("isHuman", [account]) : Promise.resolve(null),
    account ? read<boolean>("entered", [today, account]) : Promise.resolve(null),
    Promise.all(daysBack(today, back).map(async (d) => ({ d, r: await read<RawDay>("dayOf", [d]) }))),
  ]);
  const days = await Promise.all(
    raw.map(async ({ d, r }): Promise<DrawDay> => {
      const state = DAY_STATES[Number(r.state)];
      if (!state) throw new Error(`The jar answered a day state this page does not know (${String(r.state)}).`);
      const prizes =
        state === "Asked" || state === "Won"
          ? await Promise.all(
              list.map(async (coin) => {
                const [amount, claimed] = await Promise.all([read<bigint>("prizeOf", [d, coin]), state === "Won" ? read<boolean>("claimed", [d, coin]) : Promise.resolve(false)]);
                return { coin, amount, claimed };
              }),
            )
          : [];
      return { day: d, entries: Number(r.entries), state, askedAt: BigInt(r.askedAt), winner: getAddress(r.winner), requestId: BigInt(r.requestId), prizes };
    }),
  );
  return at(
    { today, subId, coins: list, open, next: { any: next[0], day: next[1] }, days, human, entered },
    "day numbers (UTC days), counts, token units (smallest)",
    "TipJar.today(), subId(), coins(), nextToClose(), open(coin), dayOf(day), prizeOf(day,coin), claimed(day,coin), isHuman(account), entered(day,account)",
    block,
  );
}

/** The draw record's jar as Ethereum has it at one block (record.ts checkDraw): its code, its coordinator, its human check, its VRF
 *  subscription and its Safe, read from the jar itself; with a human check named, its code and the badges it counts. Views that revert are
 *  null (not the contract the record says); a failed network read is thrown, never a mismatch. */
export async function drawCheckOf(rec: DrawRecord, block: bigint, c: PartRReader = drawClient() as unknown as PartRReader): Promise<Reading<DrawRead>> {
  if (!rec.tipJar) throw new Error("The draw record names no tip jar: there is nothing to read.");
  const jar = rec.tipJar.address;
  const hasCode = async (address: Address) => ((await c.getCode({ address, blockNumber: block })) ?? "0x") !== "0x";
  const views = async <T>(address: Address, abi: Abi, fns: readonly string[]): Promise<T | null> => {
    try {
      const values = await Promise.all(fns.map((functionName) => c.readContract({ address, abi, functionName, blockNumber: block })));
      return Object.fromEntries(fns.map((f, i) => [f, values[i]])) as T;
    } catch (e) {
      if (notThatContract(e)) return null;
      throw e;
    }
  };
  const code = await hasCode(jar);
  const check = rec.humanCheck;
  const [j, checkCode] = await Promise.all([
    code ? views<NonNullable<DrawRead["jar"]>>(jar, PARTR_ABI.TipJar, ["coordinator", "human", "subId", "safe"]) : Promise.resolve(null),
    check ? hasCode(check) : Promise.resolve(null),
  ]);
  const counted = check && checkCode ? await views<{ badges: Address }>(check, PARTR_ABI.HumanCheck, ["badges"]) : null;
  return at(
    { code, jar: j ? { coordinator: getAddress(j.coordinator), human: getAddress(j.human), subId: BigInt(j.subId), safe: getAddress(j.safe) } : null, checkCode, badges: counted ? getAddress(counted.badges) : null },
    "code present, addresses, the subscription id",
    "eth_getCode + TipJar.coordinator(), human(), subId(), safe(); HumanCheck.badges()",
    block,
  );
}

// ---- part R on the pages (plan 13 M3c): the floor sale ----

/** What FloorToDollars.sell would pay now for `amountIn` of the floor token, and the ETH between the two pools: its own quote(), which
 *  runs the same two swaps and the unwrap and undoes them, so the number is the execution's. Not a view: it is sent as eth_call. */
export async function floorQuoteOf(
  helper: Address,
  floorPool: PoolKey,
  dollarPool: PoolKey,
  amountIn: bigint,
  block: bigint,
  c: Reader = lensClient(),
): Promise<Reading<{ amountOut: bigint; eth: bigint }>> {
  const r = await c.simulateContract({
    address: helper,
    abi: PARTR_ABI.FloorToDollars,
    functionName: "quote",
    args: [floorPool, dollarPool, amountIn],
    blockNumber: block,
  } as never);
  const [amountOut, eth] = (r as { result: [bigint, bigint] }).result;
  return at({ amountOut, eth }, "token units (smallest)", "FloorToDollars.quote(floorPool, dollarPool, amountIn) as eth_call", block);
}

const TRANSFER_EVENT = parseAbi(["event Transfer(address indexed from, address indexed to, uint256 value)"]);
const TRANSFER_TOPIC = toEventSelector(TRANSFER_EVENT[0]);

/** What one sent transaction moved of a token into an account: the sum of that token's own Transfer logs to the account in the transaction's
 *  receipt, at the receipt's block. The floor sale's Buy step reads the floor token bought this way and puts it in the Sell box. */
export async function receivedIn(hash: Hex, token: Address, to: Address, c: Reader = lensClient()): Promise<Reading<bigint>> {
  const r = await c.getTransactionReceipt({ hash });
  const coin = getAddress(token);
  const who = getAddress(to);
  let sum = 0n;
  for (const log of r.logs) {
    // only the token's own Transfer(from, to, value): an Approval has three topics too, and is not a transfer
    if (getAddress(log.address) !== coin || log.topics.length !== 3 || log.topics[0] !== TRANSFER_TOPIC) continue;
    const e = decodeEventLog({ abi: TRANSFER_EVENT, data: log.data, topics: log.topics });
    if (getAddress(e.args.to) === who) sum += e.args.value;
  }
  return at(sum, "token units", "ERC20 Transfer logs of the token to the account, in the transaction's receipt", r.blockNumber);
}

// ── the site's helper (not a chain read) ─────────────────────────────────────────────────────────────────────────────────────────
// The one other network call our pages make, kept here so the gate above still finds every network call in this one file: a question
// for the Mandate helper, sent to the host site's own POST /api/hook/ask (access0x1.com; same origin, so the content policy's
// connect-src 'self' already allows it). The host answers from these pages' text. A copy served anywhere else has no such route
// and gets a 404, which the panel says plainly.
export const ASK_PATH = "/api/hook/ask";
export type AskTurn = { role: "user" | "assistant"; content: string };
export type Fetcher = (url: string, init: RequestInit) => Promise<Response>;

/** A POST of JSON to one of the host site's own routes: same origin, no cookies, never cached. A body that is not JSON comes back as null. */
async function postSite(path: string, payload: unknown, f: Fetcher): Promise<{ status: number; body: unknown }> {
  const res = await f(path, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(payload),
    credentials: "omit",
    cache: "no-store",
  });
  let body: unknown = null;
  try {
    body = await res.json();
  } catch {
    // not JSON: the panel says the site could not answer
  }
  return { status: res.status, body };
}

const browserFetch: Fetcher = (u, i) => fetch(u, i);

export async function askHelper(question: string, history: readonly AskTurn[], f: Fetcher = browserFetch): Promise<{ status: number; body: unknown }> {
  return postSite(ASK_PATH, { question, history }, f);
}

// World ID for the pot (WORLD-PLAN G-J3), the host site's two routes (access0x1.com lib/hook-human.ts): the request World's widget needs for
// this wallet, then the proof turned into a badge voucher and the claim call. Same origin, so connect-src 'self' allows them; World's own
// bridge is the one other origin the Verify panel reaches (extend/components/site.ts WORLD_BRIDGE).
export const HUMAN_REQUEST_PATH = "/api/hook/human/request";
export const HUMAN_VOUCHER_PATH = "/api/hook/human/voucher";
// A request names its network only for Ethereum's draw (chainId 1); the pot's path on Unichain Sepolia sends none, as before. A voucher asked
// with no proof carries no proof key at all: the site answers a wallet World already counted from its ledger, and "bad-proof" otherwise.
export const humanRequest = (wallet: string, f: Fetcher = browserFetch, chainId?: number) => postSite(HUMAN_REQUEST_PATH, { wallet, ...(chainId === undefined ? {} : { chainId }) }, f);
export const humanVoucher = (wallet: string, proof: unknown, f: Fetcher = browserFetch, chainId?: number) =>
  postSite(HUMAN_VOUCHER_PATH, { wallet, ...(proof === undefined ? {} : { proof }), ...(chainId === undefined ? {} : { chainId }) }, f);

/** CredentialSbt.isNonceUsed(issuer, nonce) (Access0x1 src/CredentialSbt.sol): was this voucher number claimed once already? A used one can
 *  only be refused (CredentialSbt__NonceUsed), so the Verify panel does not send it. */
const NONCE_ABI = parseAbi(["function isNonceUsed(address issuer, uint256 nonce) view returns (bool)"]);
export async function nonceUsedOf(badges: Address, issuer: Address, nonce: bigint, block: bigint, c: Reader = lensClient()): Promise<Reading<boolean>> {
  const used = (await c.readContract({ address: badges, abi: NONCE_ABI, functionName: "isNonceUsed", args: [issuer, nonce], blockNumber: block })) as boolean;
  return at(used, "yes or no", "CredentialSbt.isNonceUsed(issuer, nonce)", block);
}

/** The record's human check, asked directly: does it count this wallet as a verified human? */
export async function checkHumanOf(check: Address, account: Address, block: bigint, c: Reader = lensClient()): Promise<Reading<boolean>> {
  const yes = (await c.readContract({ address: check, abi: PARTR_ABI.HumanCheck, functionName: "isHuman", args: [account], blockNumber: block })) as boolean;
  return at(yes, "yes or no", "HumanCheck.isHuman(address)", block);
}

// ---- Robinhood Chain: Join with a Stock Token ----
// What the money page shows before a person pays in a Stock Token: the coin as the chain names it, the gate's own table for it (listed and
// counting), the Chainlink price the gate reads and how old it is, the pinned route to the coin the pool needs, the least the route may give
// (the gate's own minOut), and the person's balance and approval to the gate. All at ONE block, through the Robinhood Chain client.

const FEED_ABI = parseAbi([
  "function decimals() view returns (uint8)",
  "function latestRoundData() view returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound)",
]);
const NAME_ABI = parseAbi(["function name() view returns (string)"]);

export type StockHop = { currency0: Address; currency1: Address; fee: number; tickSpacing: number; hooks: Address };
export type StockOffer = {
  coin: Address;
  name: string;
  symbol: string;
  decimals: number;
  /** The pool's coin this one becomes: itself when it is one of the pool's two. */
  target: Address;
  /** The target's symbol and decimals, as the chain names it. */
  targetSymbol: string;
  targetDecimals: number;
  payIn0: boolean;
  /** The pinned Uniswap route to the target; [] when the coin is one of the pool's own (no route needed). */
  route: StockHop[];
  /** Why this coin cannot join now, in words; null when it can. */
  blocked: string | null;
  /** Chainlink's price of the coin in dollars (feedDecimals places) and when it was printed; null without a listed feed. */
  price: { answer: bigint; decimals: number; updatedAt: bigint } | null;
  /** The pool's price age limit, which the gate holds the route's minimum to. */
  maxAge: bigint;
  balance: bigint | null;
  allowance: bigint | null;
};

type CoinRow = readonly [Address, number, number, boolean, number, number];

/** One coin offered for one pool, at one block. `now` is that block's time (the gate counts a table entry only after its wait). */
export async function stockOfferOf(rec: StockRecord, key: PoolKey, poolId: Hex, coin: Address, account: Address | null, block: bigint, now: bigint, c: Reader = stockClient()): Promise<Reading<StockOffer>> {
  if (!rec.gate || !rec.hook) throw new Error("The hook is not on Robinhood Chain yet.");
  const gate = rec.gate;
  const read = <T>(address: Address, abi: Abi, functionName: string, args: readonly unknown[] = []) =>
    c.readContract({ address, abi, functionName, args, blockNumber: block } as never) as Promise<T>;
  const c0 = getAddress(key.currency0);
  const c1 = getAddress(key.currency1);
  const me = getAddress(coin);
  // the chain's own ETH has no contract: its name is fixed, its balance is eth_getBalance, and it needs no approval (it is the call's value)
  const eth = isNative(me);
  const [name, symbol, decimals, row, settings, balance, allowance] = await Promise.all([
    eth ? Promise.resolve("Ether") : read<string>(me, NAME_ABI, "name").catch(() => ""),
    eth ? Promise.resolve(STOCK_NETWORK.nativeCurrency.symbol) : read<string>(me, ERC20_ABI, "symbol"),
    eth ? Promise.resolve(18) : read<number>(me, ERC20_ABI, "decimals"),
    read<CoinRow>(gate, STOCK_GATE_ABI, "coins", [me]),
    read<Settings>(rec.hook, MANDATE_ABI, "settingsOf", [poolId]),
    account ? (eth ? c.getBalance({ address: account, blockNumber: block }) : read<bigint>(me, ERC20_ABI, "balanceOf", [account])) : Promise.resolve(null),
    account && !eth ? read<bigint>(me, ERC20_ABI, "allowance", [account, gate]) : Promise.resolve(null),
  ]);
  const counts = (activeAt: bigint | number) => BigInt(activeAt) !== 0n && BigInt(activeAt) <= now;
  let target = me === c0 || me === c1 ? me : null;
  let route: StockHop[] = [];
  let blocked: string | null = null;
  if (!target) {
    for (const t of [c0, c1]) {
      const [activeAt, hops] = await read<readonly [bigint, readonly StockHop[]]>(gate, STOCK_GATE_ABI, "routeOf", [me, t]);
      if (counts(activeAt)) {
        target = t;
        route = hops.map((h) => ({ ...h, fee: Number(h.fee), tickSpacing: Number(h.tickSpacing) }));
        break;
      }
    }
    if (!target) blocked = `The hook has no Uniswap route from ${symbol} to this pool's coins.`;
  }
  const [feed, , , , activeAt] = row;
  let price: StockOffer["price"] = null;
  if (getAddress(feed) === NATIVE || !counts(activeAt)) blocked ??= `${symbol} is not on the hook's list of coins with a Chainlink price yet.`;
  else {
    const [fd, rd] = await Promise.all([read<number>(feed, FEED_ABI, "decimals"), read<readonly [bigint, bigint, bigint, bigint, bigint]>(feed, FEED_ABI, "latestRoundData")]);
    price = { answer: rd[1], decimals: Number(fd), updatedAt: rd[3] };
  }
  const payIn0 = target === c0;
  const to = target ?? c0;
  const [targetSymbol, targetDecimals] = to === me ? [symbol, decimals] : await Promise.all([read<string>(to, ERC20_ABI, "symbol"), read<number>(to, ERC20_ABI, "decimals")]);
  return at(
    { coin: me, name, symbol, decimals: Number(decimals), target: to, targetSymbol, targetDecimals: Number(targetDecimals), payIn0, route, blocked, price, maxAge: BigInt(settings.maxAge), balance, allowance },
    "token units, Chainlink answer, seconds",
    "StockGate.coins, StockGate.routeOf, feed.latestRoundData, Mandate.settingsOf, ERC20.balanceOf/allowance(account, StockGate)",
    block,
  );
}

/** The least the pinned route may deliver for `amountIn`: the gate's own minOut (Chainlink's price less its band). Null with the reason
 *  the gate gives (NoPrice: a price missing, guarded or older than the pool allows). */
export async function stockFloorOf(rec: StockRecord, offer: StockOffer, amountIn: bigint, block: bigint, c: Reader = stockClient()): Promise<Reading<bigint | null>> {
  if (!rec.gate) throw new Error("The hook is not on Robinhood Chain yet.");
  if (offer.route.length === 0) return at(amountIn, "token units", "no route: the coin is one of the pool's own", block);
  try {
    const v = (await c.readContract({ address: rec.gate, abi: STOCK_GATE_ABI, functionName: "minOut", args: [offer.coin, offer.target, amountIn, offer.maxAge], blockNumber: block } as never)) as bigint;
    return at(v, "token units of the pool's coin", "StockGate.minOut(tokenIn,tokenOut,amountIn,maxAge)", block);
  } catch {
    return at(null, "token units of the pool's coin", "StockGate.minOut reverted (NoPrice)", block);
  }
}

/** The calls a Stock Token join would send, run first from the person's own account on the chain's head (eth_simulateV1): how many shares
 *  the join gives (StockGate.enter's return), or the first call the chain would refuse. Nothing is sent and nothing is signed. */
export type StockRehearsal = { ok: true; shares: bigint } | { ok: false; index: number; revert: Hex | null; message: string };
export async function rehearseStockJoin(from: Address, calls: readonly { to: Address; data: Hex; value: bigint }[], c: Rehearser = stockClient() as unknown as Rehearser): Promise<StockRehearsal> {
  const r = await c.simulateCalls({ account: from, calls: calls.map((x) => ({ to: x.to, data: x.data, value: x.value })) });
  const i = r.results.findIndex((x) => x.status !== "success");
  if (i >= 0) {
    const failed = r.results[i] as { data?: Hex; error?: { message?: string } };
    return { ok: false, index: i, revert: failed.data && failed.data !== "0x" ? failed.data : null, message: failed.error?.message ?? "" };
  }
  const last = (r.results.at(-1) as { data?: Hex }).data ?? "0x";
  return { ok: true, shares: last.length >= 66 ? BigInt(last.slice(0, 66)) : 0n };
}

/** The node's gas estimate for one call from `from` (eth_estimateGas through the Robinhood Chain client). */
type GasReader = { estimateGas: (a: { account: Address; to: Address; data: Hex; value: bigint }) => Promise<bigint> };
export const stockGasOf = (from: Address, call: { to: Address; data: Hex; value: bigint }, c: GasReader = stockClient() as unknown as GasReader) =>
  c.estimateGas({ account: from, to: call.to, data: call.data, value: call.value });
/** The same estimate on the network of this load (eth_estimateGas through lensClient): the floor sale's panel sends its calls with it plus
 *  room (stocks.ts gasWithRoom). */
export const gasOf = (from: Address, call: { to: Address; data: Hex; value: bigint }, c: GasReader = lensClient() as unknown as GasReader) =>
  c.estimateGas({ account: from, to: call.to, data: call.data, value: call.value });

/** How a sent Stock Token call ended, read through the Robinhood Chain client; null while not included. */
export const stockReceiptOf = (hash: Hex, c: Reader = stockClient()) => receiptOf(hash, c);
export const stockHead = (c: Reader = stockClient()) => head(c);
export const stockSharesOf = (rec: StockRecord, holder: Address, poolId: Hex, block: bigint, c: Reader = stockClient()) => {
  if (!rec.hook) throw new Error("The hook is not on Robinhood Chain yet.");
  return holdingOf(rec.hook, holder, poolId, block, c);
};

const PERMIT_ABI = parseAbi([
  "function eip712Domain() view returns (bytes1 fields, string name, string version, uint256 chainId, address verifyingContract, bytes32 salt, uint256[] extensions)",
  "function DOMAIN_SEPARATOR() view returns (bytes32)",
  "function nonces(address owner) view returns (uint256)",
]);

/** A token's EIP-2612 permit as the page may use it: its EIP-712 domain (EIP-5267 eip712Domain) and the owner's next nonce. Null unless the
 *  domain names exactly a name, a version, a chain id and a contract (fields 0x0f, no salt, no extensions), is this token on this chain, and
 *  hashes to the token's own DOMAIN_SEPARATOR(): a permit signed against any other domain would only fail in the join. */
export async function permitDomainOf(token: Address, owner: Address, chainId: number, block: bigint, c: Reader = stockClient()): Promise<Reading<{ domain: PermitDomain; nonce: bigint } | null>> {
  const read = <T>(functionName: string, args: readonly unknown[] = []) =>
    c.readContract({ address: token, abi: PERMIT_ABI, functionName, args, blockNumber: block } as never) as Promise<T>;
  try {
    const [d, separator, nonce] = await Promise.all([
      read<readonly [Hex, string, string, bigint, Address, Hex, readonly bigint[]]>("eip712Domain"),
      read<Hex>("DOMAIN_SEPARATOR"),
      read<bigint>("nonces", [owner]),
    ]);
    const [fields, name, version, chain, verifyingContract, , extensions] = d;
    const domain: PermitDomain = { name, version, chainId: Number(chain), verifyingContract: getAddress(verifyingContract) };
    const ok = fields.toLowerCase() === "0x0f" && extensions.length === 0 && domain.chainId === chainId && domain.verifyingContract === getAddress(token) && permitDomainSeparator(domain) === separator;
    return at(ok ? { domain, nonce } : null, "EIP-712 domain, nonce", "token.eip712Domain(), DOMAIN_SEPARATOR(), nonces(owner)", block);
  } catch {
    return at(null, "EIP-712 domain, nonce", "the token answers no EIP-2612 permit", block);
  }
}

// ---- Robinhood Chain: borrow dollars against a stock (Morpho Blue) ----
// Every number the Borrow page shows, read at one block through the Robinhood Chain client: the market's totals (Morpho.market), Morpho's
// own price for the stock (the market's oracle, USDG raw per stock raw scaled by 1e36, the same price Morpho checks on every borrow), the
// rate the market's interest model gives now (borrowRateView), and with a wallet the person's position, balances and approvals to Morpho.

const MORPHO_READ_ABI = parseAbi([
  "struct MarketParams { address loanToken; address collateralToken; address oracle; address irm; uint256 lltv; }",
  "struct Market { uint128 totalSupplyAssets; uint128 totalSupplyShares; uint128 totalBorrowAssets; uint128 totalBorrowShares; uint128 lastUpdate; uint128 fee; }",
  "function market(bytes32 id) view returns (uint128, uint128, uint128, uint128, uint128, uint128)",
  "function position(bytes32 id, address user) view returns (uint256 supplyShares, uint128 borrowShares, uint128 collateral)",
  "function price() view returns (uint256)",
  "function borrowRateView(MarketParams marketParams, Market market) view returns (uint256)",
]);

export type BorrowRead = {
  totalSupplyAssets: bigint;
  totalBorrowAssets: bigint;
  totalBorrowShares: bigint;
  /** The loan coin's decimals (ERC20.decimals). */
  loanDecimals: number;
  /** Morpho's price: loan coin raw per stock raw, scaled by 1e36. */
  price: bigint;
  /** The borrow rate now, per second, scaled by 1e18; null when the interest model gives no view. */
  ratePerSecond: bigint | null;
  mine: { borrowShares: bigint; collateral: bigint; stock: bigint; dollars: bigint; stockAllowance: bigint; dollarAllowance: bigint } | null;
};

export async function borrowReadOf(rec: BorrowRecord, m: BorrowMarket, account: Address | null, block: bigint, c: Reader = stockClient()): Promise<Reading<BorrowRead>> {
  if (!rec.morpho) throw new Error("No Morpho market is listed for Robinhood Chain.");
  const morpho = rec.morpho;
  const t = (await c.readContract({ address: morpho, abi: MORPHO_READ_ABI, functionName: "market", args: [m.id], blockNumber: block })) as readonly bigint[];
  const [totalSupplyAssets, totalSupplyShares, totalBorrowAssets, totalBorrowShares, lastUpdate, fee] = t as [bigint, bigint, bigint, bigint, bigint, bigint];
  const price = (await c.readContract({ address: m.oracle, abi: MORPHO_READ_ABI, functionName: "price", blockNumber: block })) as bigint;
  const loanDecimals = Number(await c.readContract({ address: m.loanToken, abi: ERC20_ABI, functionName: "decimals", blockNumber: block }));
  let ratePerSecond: bigint | null = null;
  try {
    ratePerSecond = (await c.readContract({
      address: m.irm,
      abi: MORPHO_READ_ABI,
      functionName: "borrowRateView",
      args: [
        { loanToken: m.loanToken, collateralToken: m.collateralToken, oracle: m.oracle, irm: m.irm, lltv: m.lltv },
        { totalSupplyAssets, totalSupplyShares, totalBorrowAssets, totalBorrowShares, lastUpdate, fee },
      ],
      blockNumber: block,
    })) as bigint;
  } catch {
    ratePerSecond = null; // the page says the rate is not known, never a guess
  }
  let mine: BorrowRead["mine"] = null;
  if (account) {
    const read = <T>(address: Address, abi: Abi, functionName: string, args: readonly unknown[]) =>
      c.readContract({ address, abi, functionName, args, blockNumber: block } as never) as Promise<T>;
    const [pos, stock, dollars, stockAllowance, dollarAllowance] = await Promise.all([
      read<readonly [bigint, bigint, bigint]>(morpho, MORPHO_READ_ABI, "position", [m.id, account]),
      read<bigint>(m.collateralToken, ERC20_ABI, "balanceOf", [account]),
      read<bigint>(m.loanToken, ERC20_ABI, "balanceOf", [account]),
      read<bigint>(m.collateralToken, ERC20_ABI, "allowance", [account, morpho]),
      read<bigint>(m.loanToken, ERC20_ABI, "allowance", [account, morpho]),
    ]);
    mine = { borrowShares: pos[1], collateral: pos[2], stock, dollars, stockAllowance, dollarAllowance };
  }
  return at(
    { totalSupplyAssets, totalBorrowAssets, totalBorrowShares, loanDecimals, price, ratePerSecond, mine },
    "token units (smallest); price scaled by 1e36; rate per second scaled by 1e18",
    "Morpho.market, Morpho.position, oracle.price, irm.borrowRateView, ERC20.balanceOf/allowance(account, Morpho)",
    block,
  );
}

/** The Borrow page's calls, run first from the person's own account on Robinhood Chain's head (eth_simulateV1). Nothing is sent. */
export const rehearseBorrow = (from: Address, calls: readonly { to: Address; data: Hex; value: bigint }[], c: Rehearser = stockClient() as unknown as Rehearser) =>
  rehearseCalls(from, calls, c);

// ---- The testnets: StockLend (the Lend page) ----
// Each testnet has its own client, made by clientOf like every other: Sepolia or Robinhood Chain testnet, read through the record's public
// address (over Tor in a visitor's browser). A read of one network never goes through the other's client.

/** The one client of a lend network: MANDATE_LEND_RPC_URL for a fork, else the record's public addresses. */
export function lendClient(rec: LendRecord): Reader {
  const fork = process.env.MANDATE_LEND_RPC_URL;
  const chain = rec.chainId === sepolia.id ? sepolia : rec.chainId === robinhoodTestnet.id ? robinhoodTestnet : rec.chainId === robinhood.id ? robinhood : null;
  if (!chain) throw new Error(`The Lend page has no client for chain ${rec.chainId}.`);
  return clientOf(chain, fork ? [fork] : rec.rpcUrls, 15000, modeFor(fork));
}

export type LendPosition = { id: bigint; shares: bigint; key: PoolKey; debt: bigint; value: bigint | null };
export type LendHolding = { coin: Address; balance: bigint; allowance: bigint };
export type LendRead = {
  totalAssets: bigint;
  totalSupply: bigint;
  cash: bigint;
  rateBps: bigint;
  nextId: bigint;
  /** For each of the record's pools, in order: whether the hook holds its settings (it has been opened), read at the same block. */
  open: boolean[];
  /** Who earns what, read from the contracts themselves: StockLend's interest fee, the LenderPot's owners and stream, and (where a
   *  StockStarter is deployed) the swap-fee share every stock pool it opens carries and who receives it. */
  earnings: {
    feeBps: bigint;
    owners: { to: Address; bps: number }[];
    unsplit: bigint;
    potHeld: bigint;
    totalStaked: bigint;
    streamEnd: bigint;
    poolShareBps: number | null;
    poolShareTo: { to: Address; bps: number }[];
  };
  mine: { staked: bigint; earned: bigint; human: boolean | null; potAllowance: bigint; lendShares: bigint; usdg: LendHolding; coins: LendHolding[]; pools: LendHolding[]; positions: LendPosition[] } | null;
};
/** The most positions the page looks through for one account, newest first; the page says so when there are more. */
export const LEND_POSITIONS_SCANNED = 50n;

export async function lendReadOf(rec: LendRecord, account: Address | null, block: bigint, c: Reader = lendClient(rec)): Promise<Reading<LendRead>> {
  const read = <T>(address: Address, abi: Abi, functionName: string, args: readonly unknown[] = []) =>
    c.readContract({ address, abi, functionName, args, blockNumber: block } as never) as Promise<T>;
  const L = rec.stockLend;
  const [totalAssets, totalSupply, cash, rateBps, nextId] = await Promise.all([
    read<bigint>(L, STOCK_LEND_ABI, "totalAssets"),
    read<bigint>(L, STOCK_LEND_ABI, "totalSupply"),
    read<bigint>(L, STOCK_LEND_ABI, "cash"),
    read<bigint>(L, STOCK_LEND_ABI, "rateBps"),
    read<bigint>(L, STOCK_LEND_ABI, "nextId"),
  ]);
  const open = await Promise.all(
    rec.pools.map((p) => read<{ curator: Address }>(rec.hook, MANDATE_ABI as Abi, "settingsOf", [p.id]).then((x) => BigInt(x.curator) !== 0n)),
  );
  const P = rec.lenderPot;
  const [feeBps, ownersRaw, unsplit, potHeld, totalStaked, streamEnd, humanAt, starterTerms] = await Promise.all([
    read<bigint>(L, STOCK_LEND_ABI, "feeBps"),
    read<readonly [readonly Address[], readonly number[]]>(P, LENDER_POT_ABI, "owners"),
    read<bigint>(P, LENDER_POT_ABI, "unsplit"),
    read<bigint>(P, LENDER_POT_ABI, "potHeld"),
    read<bigint>(P, LENDER_POT_ABI, "totalStaked"),
    read<bigint>(P, LENDER_POT_ABI, "streamEnd"),
    read<Address>(P, LENDER_POT_ABI, "human"),
    rec.starter
      ? Promise.all([
          read<number>(rec.starter, STOCK_STARTER_ABI, "shareBps"),
          read<readonly [readonly Address[], readonly number[]]>(rec.starter, STOCK_STARTER_ABI, "lists"),
        ])
      : Promise.resolve(null),
  ]);
  const earnings: LendRead["earnings"] = {
    feeBps,
    owners: ownersRaw[0].map((to, i) => ({ to, bps: Number(ownersRaw[1][i]) })),
    unsplit,
    potHeld,
    totalStaked,
    streamEnd,
    poolShareBps: starterTerms ? Number(starterTerms[0]) : null,
    poolShareTo: starterTerms ? starterTerms[1][0].map((to, i) => ({ to, bps: Number(starterTerms[1][1][i]) })) : [],
  };
  let mine: LendRead["mine"] = null;
  if (account) {
    const holding = async (coin: Address): Promise<LendHolding> => {
      if (isNative(coin)) return { coin, balance: await c.getBalance({ address: account, blockNumber: block }), allowance: 0n };
      const [balance, allowance] = await Promise.all([read<bigint>(coin, ERC20_ABI, "balanceOf", [account]), read<bigint>(coin, ERC20_ABI, "allowance", [account, L])]);
      return { coin, balance, allowance };
    };
    const first = nextId > LEND_POSITIONS_SCANNED ? nextId - LEND_POSITIONS_SCANNED : 1n;
    const ids: bigint[] = [];
    for (let id = nextId - 1n; id >= first; id--) ids.push(id);
    const [lendShares, usdg, coins, pools, found] = await Promise.all([
      read<bigint>(L, STOCK_LEND_ABI, "balanceOf", [account]),
      holding(rec.usdg.address),
      Promise.all(rec.coins.map((k) => holding(k.address))),
      Promise.all(rec.pools.map((p) => holding(p.stock.address))),
      Promise.all(ids.map((id) => read<{ holder: Address; shares: bigint; key: PoolKey }>(L, STOCK_LEND_ABI, "positionOf", [id]).then((p) => ({ id, p })))),
    ]);
    const positions: LendPosition[] = [];
    for (const { id, p } of found) {
      if (getAddress(p.holder) !== getAddress(account)) continue;
      const debt = await read<bigint>(L, STOCK_LEND_ABI, "debtOf", [id]);
      let value: bigint | null = null;
      try {
        value = await read<bigint>(L, STOCK_LEND_ABI, "valueOf", [id]);
      } catch {
        value = null; // no live price (NoPrice): the page says the value is not known, never a guess
      }
      positions.push({ id, shares: p.shares, key: p.key, debt, value });
    }
    const [staked, earned, potAllowance, human] = await Promise.all([
      read<bigint>(P, LENDER_POT_ABI, "stakeOf", [account]),
      read<bigint>(P, LENDER_POT_ABI, "earned", [account]),
      read<bigint>(L, ERC20_ABI, "allowance", [account, P]),
      read<boolean>(humanAt, parseAbi(["function isHuman(address) view returns (bool)"]) as Abi, "isHuman", [account]).catch(() => null),
    ]);
    mine = { staked, earned, human, potAllowance, lendShares, usdg, coins, pools, positions };
  }
  return at(
    { totalAssets, totalSupply, cash, rateBps, nextId, open, earnings, mine },
    "token units (smallest); rate in basis points a year",
    "StockLend.totalAssets/totalSupply/cash/rateBps/nextId/balanceOf/positionOf/debtOf/valueOf, Mandate.settingsOf(pool), ERC20.balanceOf/allowance(account, StockLend)",
    block,
  );
}

/** What a list of Lend calls would do, run first on the network's head from the person's account: refused (with why), or what StockLend
 *  said it did (its LentWith and Brought events), so the real call can carry those numbers as its minimums. Nothing is sent. */
export type LendPreview =
  | { ok: true; usdgIn: bigint | null; brought: { stockIn: bigint; borrowed: bigint; shares: bigint } | null; started: bigint | null }
  | Extract<Rehearsal, { ok: false }>;
export async function previewLend(rec: LendRecord, from: Address, calls: readonly { to: Address; data: Hex; value: bigint }[], c: Rehearser = lendClient(rec) as unknown as Rehearser): Promise<LendPreview> {
  const r = await c.simulateCalls({ account: from, calls: calls.map((x) => ({ to: x.to, data: x.data, value: x.value })) });
  const i = r.results.findIndex((x) => x.status !== "success");
  if (i >= 0) {
    const failed = r.results[i] as { data?: Hex; error?: { message?: string } };
    return { ok: false, index: i, revert: failed.data && failed.data !== "0x" ? failed.data : null, message: failed.error?.message ?? "" };
  }
  let usdgIn: bigint | null = null;
  let brought: { stockIn: bigint; borrowed: bigint; shares: bigint } | null = null;
  let started: bigint | null = null;
  for (const res of r.results as readonly { logs?: readonly { address: Address; topics: readonly Hex[]; data: Hex }[] }[]) {
    for (const log of res.logs ?? []) {
      if (rec.starter && getAddress(log.address) === rec.starter) {
        try {
          const e = decodeEventLog({ abi: STOCK_STARTER_ABI, topics: log.topics as [Hex, ...Hex[]], data: log.data });
          if (e.eventName === "Started") started = e.args.shares;
        } catch {
          // another event of StockStarter's
        }
        continue;
      }
      if (getAddress(log.address) !== rec.stockLend) continue;
      try {
        const e = decodeEventLog({ abi: STOCK_LEND_ABI, topics: log.topics as [Hex, ...Hex[]], data: log.data });
        if (e.eventName === "LentWith") usdgIn = e.args.usdgIn;
        if (e.eventName === "Brought") brought = { stockIn: e.args.stockIn, borrowed: e.args.borrowed, shares: e.args.shares };
      } catch {
        // an event of StockLend's the page does not read (Lent, Fee, Transfer): skipped
      }
    }
  }
  return { ok: true, usdgIn, brought, started };
}

/** The Lend page's rehearsal of the exact calls it is about to send, on that network. */
export const rehearseLend = (rec: LendRecord, from: Address, calls: readonly { to: Address; data: Hex; value: bigint }[], c: Rehearser = lendClient(rec) as unknown as Rehearser) =>
  rehearseCalls(from, calls, c);
export const lendHead = (rec: LendRecord, c: Reader = lendClient(rec)) => head(c);
export const lendReceiptOf = (rec: LendRecord, hash: Hex, c: Reader = lendClient(rec)) => receiptOf(hash, c);
/** What EXIT would take out of the pool for a position: the hook's own exit run as a read from StockLend's account (it holds the shares). */
export const previewLendExit = (rec: LendRecord, key: PoolKey, shares: bigint, deadline: bigint, block: bigint, c: Reader = lendClient(rec)) =>
  previewExit(rec.hook, key, rec.stockLend, shares, deadline, block, c);
