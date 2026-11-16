// A VENUE, AS ITS CONTRACTS DESCRIBE IT. Uniswap's permissioned pools (the contracts behind what Uniswap Labs calls a Tokenized Securities Venue) are v4 pools where a
// token that only approved wallets may hold is wrapped in an adapter, and a shared hook asks that adapter's allowlist before it lets a swap or a deposit happen. Anyone
// can read all of it, and an app that offers such a pool should show what it says before it offers a swap, not after the swap is refused.
//
// This file READS and describes. It sends nothing and holds no key. It describes only the one hook it understands (the PermissionedHooks Uniswap records for the network,
// its code checked against the record), and it says plainly what that hook does and does not do, from its source at the pinned commit:
//
//   - at creation: at least one currency must be an adapter the factory has verified;
//   - before a swap: the sender (as the router reports it) must be on the issuer's allowlist for swapping, swapping must be switched on for the adapter, and the router must be
//     one the adapter registered;
//   - before liquidity is added: the same, for the liquidity flag;
//   - after a swap: an event, so a person can follow the pool.
//   It has NO cap on how much or how often a wallet may trade, and NO price rule of its own. Any such limit would belong to the venue's operator, outside this pool's code.
//
// WHAT THIS IS NOT. It is not legal advice, not an offer, and not a statement that any venue meets any rule: the operator of a venue answers for that. It shows what is on the chain.

import { getAddress, isAddress, keccak256, parseAbi, type Address, type Hex } from "viem";
import { formatUnits } from "./money";
import type { UniswapChainRecord } from "./record";
import { NATIVE, feeText, poolId, readPoolState, type PoolKey, type PoolState, type UniReader } from "./uniswap";

/** The reads a venue needs: the calls, the network the node is on, and the code at an address. A viem public client satisfies this (cast at the call site). */
export type VenueReader = UniReader & { getChainId(): Promise<number>; getCode(args: { address: Address }): Promise<Hex | undefined> };

// ---- the pools a page is asked to describe

export type VenueConfig = { chainId: number; currency0: Address; currency1: Address; fee: number; tickSpacing: number; hooks: Address; label?: string };
/** The most venues one page describes: a page lists a few, not a market (Miller). */
export const MAX_VENUES = 5;

/**
 * The pools an app lists, checked one by one. A pool that is not shaped like a pool is named and left out: a half-understood pool is never described. The two currencies must be
 * in v4's order (the lower address first), because a key in any other order is the key of a pool that cannot exist.
 */
export function parseVenues(raw: unknown): { venues: VenueConfig[]; problems: string[] } {
  if (raw === undefined || raw === null) return { venues: [], problems: [] };
  if (!Array.isArray(raw)) return { venues: [], problems: ["The list of venues is not a list."] };
  const venues: VenueConfig[] = [];
  const problems: string[] = [];
  raw.forEach((item: unknown, index) => {
    const at = `Venue ${index + 1}`;
    if (typeof item !== "object" || item === null) return void problems.push(`${at} is not an object.`);
    const v = item as Record<string, unknown>;
    const bad = (why: string) => problems.push(`${at}: ${why}`);
    if (!Number.isInteger(v.chainId) || (v.chainId as number) <= 0) return bad("chainId must be a whole number above zero.");
    for (const key of ["currency0", "currency1", "hooks"] as const) if (typeof v[key] !== "string" || !isAddress(v[key] as string, { strict: false })) return bad(`${key} must be an address.`);
    if (!Number.isInteger(v.fee) || (v.fee as number) < 0 || (v.fee as number) > 1_000_000) return bad("fee must be a whole number from 0 to 1,000,000 (hundredths of a basis point).");
    if (!Number.isInteger(v.tickSpacing) || (v.tickSpacing as number) < 1 || (v.tickSpacing as number) > 32_767) return bad("tickSpacing must be a whole number from 1 to 32,767.");
    if (v.label !== undefined && (typeof v.label !== "string" || v.label.length > 40)) return bad("label must be text of at most 40 characters.");
    const c0 = getAddress(v.currency0 as string);
    const c1 = getAddress(v.currency1 as string);
    if (BigInt(c0) >= BigInt(c1)) return bad("currency0 must be the lower address and currency1 the higher (v4 sorts a pair).");
    if (venues.length >= MAX_VENUES) return bad(`only the first ${MAX_VENUES} venues are read.`);
    venues.push({ chainId: v.chainId as number, currency0: c0, currency1: c1, fee: v.fee as number, tickSpacing: v.tickSpacing as number, hooks: getAddress(v.hooks as string), ...(typeof v.label === "string" ? { label: v.label } : {}) });
  });
  return { venues, problems };
}

// ---- what the contracts are asked

const ADAPTER_ABI = parseAbi([
  "function name() view returns (string)",
  "function symbol() view returns (string)",
  "function decimals() view returns (uint8)",
  "function PERMISSIONED_TOKEN() view returns (address)",
  "function POOL_MANAGER() view returns (address)",
  "function swappingEnabled() view returns (bool)",
  "function allowListChecker() view returns (address)",
  "function owner() view returns (address)",
  "function allowedWrappers(address wrapper) view returns (bool)",
  "function isAllowed(address account, bytes2 permission) view returns (bool)",
]);
const FACTORY_ABI = parseAbi(["function POOL_MANAGER() view returns (address)", "function verifiedPermissionsAdapterOf(address permissionsAdapter) view returns (address)"]);
const HOOK_ABI = parseAbi(["function PERMISSIONS_ADAPTER_FACTORY() view returns (address)", "function poolManager() view returns (address)"]);
const ERC20_ABI = parseAbi(["function name() view returns (string)", "function symbol() view returns (string)", "function decimals() view returns (uint8)"]);

/** The two permissions an allowlist grants (v4-periphery `PermissionFlags`): `SWAP_ALLOWED` is 0x0001 and `LIQUIDITY_ALLOWED` is 0x0002. One does not imply the other. */
const SWAP_ALLOWED = "0x0001" as const;
const LIQUIDITY_ALLOWED = "0x0002" as const;

/** The 14 permission bits of a v4 hook live in the low bits of its address (v4-core `Hooks`); this names the ones that are set. */
const HOOK_BITS: readonly (readonly [number, string])[] = [
  [13, "beforeInitialize"],
  [12, "afterInitialize"],
  [11, "beforeAddLiquidity"],
  [10, "afterAddLiquidity"],
  [9, "beforeRemoveLiquidity"],
  [8, "afterRemoveLiquidity"],
  [7, "beforeSwap"],
  [6, "afterSwap"],
  [5, "beforeDonate"],
  [4, "afterDonate"],
  [3, "beforeSwapReturnsDelta"],
  [2, "afterSwapReturnsDelta"],
  [1, "afterAddLiquidityReturnsDelta"],
  [0, "afterRemoveLiquidityReturnsDelta"],
];
export const hookFlags = (hooks: Address): string[] => HOOK_BITS.filter(([bit]) => ((BigInt(hooks) >> BigInt(bit)) & 1n) === 1n).map(([, name]) => name);

// ---- what a venue is

/** A contract of Uniswap's that the adapter must have registered before it will take part: the router that swaps, the quoter that prices, the position manager that deposits. */
export type RouterRow = { id: "router" | "quoter" | "positions"; name: string; address: Address; allowed: boolean };
export type AssetView = {
  /** The wrapper the pool holds in place of the token: the pool's currency. */
  adapter: Address;
  /** The token itself, the one a wallet holds. */
  token: Address;
  /** What a person knows the token by. */
  name: string;
  symbol: string;
  decimals: number;
  /** What the pool calls the wrapper: always "Uniswap v4 <name>" and "v4<symbol>". */
  adapterName: string;
  adapterSymbol: string;
  swapping: "on" | "off";
  /** The contract that says which wallets are approved, and the key that can change it, switch swapping off, and force liquidity out. */
  checker: Address;
  owner: Address;
  routers: RouterRow[];
  wallet?: { address: Address; canSwap: boolean; canProvide: boolean };
};
export type Paired = { address: Address; symbol: string; decimals: number };
export type VenueView = {
  network: string;
  chainId: number;
  label?: string;
  pool: { id: Hex; key: PoolKey; state: PoolState };
  hook: { address: Address; flags: string[] };
  assets: AssetView[];
  /** The other currency of the pool (the one that is not an adapter), or null when both are. */
  paired: Paired | null;
};
export type VenueResult = { ok: true; view: VenueView } | { ok: false; reason: string; config: VenueConfig };

const firstLine = (error: unknown, fallback: string): string => (error instanceof Error ? (error.message.split("\n")[0] ?? fallback).replace(/https?:\/\/\S+/g, "(address hidden)") : fallback);
const same = (a: string, b: string): boolean => a.toLowerCase() === b.toLowerCase();

const failure = (error: unknown): string =>
  // The message of a failed request can carry the node's address, and so its key: say what kind of failure it was, never what it said.
  /timeout|timed out|abort/i.test(String(error)) ? "The node did not answer in time." : `A read failed: ${firstLine(error, "no reason given")}`;

/**
 * Are Uniswap's hook and factory on this network the recorded ones? The network the node is on, the code of each (its hash against the record), and the pointers between the
 * hook, the factory and the PoolManager. A venue is read only after this passes, and the Services page runs it alone to say whether the contracts are what the record says.
 */
export async function checkContracts(reader: VenueReader, rec: UniswapChainRecord): Promise<{ ok: true } | { ok: false; reason: string }> {
  const hookRec = rec.permissionedHooks;
  const factoryRec = rec.permissionsAdapterFactory;
  if (!hookRec || !factoryRec) return { ok: false, reason: `The record has no permissioned-pool contracts for ${rec.name}.` };
  try {
    const chainId = await reader.getChainId();
    if (chainId !== rec.chainId) return { ok: false, reason: `The read address is on network ${chainId}, not ${rec.name} (${rec.chainId}).` };
    // The hook and the factory are the recorded ones, byte for byte, or nothing is believed of any pool behind them.
    for (const [what, contract] of [["hook", hookRec], ["factory", factoryRec]] as const) {
      const code = await reader.getCode({ address: contract.address });
      if (!code || code === "0x") return { ok: false, reason: `There is no ${what} at ${contract.address}.` };
      if (keccak256(code) !== contract.codeHash.toLowerCase()) return { ok: false, reason: `The ${what}'s code is not the recorded code.` };
    }
    const [hookFactory, hookManager, factoryManager] = (await Promise.all([
      reader.readContract({ address: hookRec.address, abi: HOOK_ABI, functionName: "PERMISSIONS_ADAPTER_FACTORY" }),
      reader.readContract({ address: hookRec.address, abi: HOOK_ABI, functionName: "poolManager" }),
      reader.readContract({ address: factoryRec.address, abi: FACTORY_ABI, functionName: "POOL_MANAGER" }),
    ])) as [Address, Address, Address];
    if (!same(hookFactory, factoryRec.address)) return { ok: false, reason: "The hook does not ask the recorded factory." };
    if (!same(hookManager, rec.poolManager.address) || !same(factoryManager, rec.poolManager.address)) return { ok: false, reason: "The hook or the factory belongs to another PoolManager than the recorded one." };
    return { ok: true };
  } catch (error) {
    return { ok: false, reason: failure(error) };
  }
}

/** Reads one venue. Anything that is not what the record says, or cannot be read, gives `ok: false` with the reason: a venue is described whole or not at all. */
export async function readVenue(reader: VenueReader, rec: UniswapChainRecord, config: VenueConfig, wallet?: Address): Promise<VenueResult> {
  const fail = (reason: string): VenueResult => ({ ok: false, reason, config });
  const hookRec = rec.permissionedHooks;
  const routerRec = rec.universalRouter;
  const managerRec = rec.permissionedPositionManager;
  if (config.chainId !== rec.chainId) return fail(`This pool is on network ${config.chainId}; the node is read for ${rec.name} (${rec.chainId}).`);
  if (!hookRec || !rec.permissionsAdapterFactory || !routerRec || !managerRec) return fail(`The record has no permissioned-pool contracts for ${rec.name}.`);
  if (!same(config.hooks, hookRec.address)) return fail(`This pool's hook is not Uniswap's PermissionedHooks (${hookRec.address} on ${rec.name}), the only hook this reader describes.`);

  const contracts = await checkContracts(reader, rec);
  if (!contracts.ok) return fail(contracts.reason);
  const factoryAddress = rec.permissionsAdapterFactory.address;

  try {
    const key: PoolKey = { currency0: config.currency0, currency1: config.currency1, fee: config.fee, tickSpacing: config.tickSpacing, hooks: config.hooks };
    const id = poolId(key);
    const state = await readPoolState(reader, rec.poolManager.address, id);

    const sides = await Promise.all(
      ([config.currency0, config.currency1] as const).map(async (currency) => {
        if (same(currency, NATIVE)) return { currency, token: null as Address | null };
        const token = (await reader.readContract({ address: factoryAddress, abi: FACTORY_ABI, functionName: "verifiedPermissionsAdapterOf", args: [currency] })) as Address;
        return { currency, token: BigInt(token) === 0n ? null : token };
      }),
    );
    const adapters = sides.filter((s) => s.token !== null) as { currency: Address; token: Address }[];
    if (adapters.length === 0) return fail("Neither currency of this pool is an adapter the factory has verified: it is not a permissioned pool.");

    const assets = await Promise.all(adapters.map((a) => readAsset(reader, rec, a.currency, a.token, wallet)));
    for (const asset of assets) if (typeof asset === "string") return fail(asset);

    const other = sides.find((s) => s.token === null);
    const paired = other ? await readPaired(reader, other.currency) : null;
    return { ok: true, view: { network: rec.name, chainId: rec.chainId, ...(config.label ? { label: config.label } : {}), pool: { id, key, state }, hook: { address: hookRec.address, flags: hookFlags(hookRec.address) }, assets: assets as AssetView[], paired } };
  } catch (error) {
    return fail(failure(error));
  }
}

/** One adapter, whole, or the reason it is not believed (a string). */
async function readAsset(reader: VenueReader, rec: UniswapChainRecord, adapter: Address, verifiedToken: Address, wallet?: Address): Promise<AssetView | string> {
  const ask = (functionName: string, args?: readonly unknown[]) => reader.readContract({ address: adapter, abi: ADAPTER_ABI, functionName, ...(args ? { args } : {}) });
  const [token, manager, swapping, checker, owner, adapterName, adapterSymbol, adapterDecimals] = (await Promise.all([ask("PERMISSIONED_TOKEN"), ask("POOL_MANAGER"), ask("swappingEnabled"), ask("allowListChecker"), ask("owner"), ask("name"), ask("symbol"), ask("decimals")])) as [Address, Address, boolean, Address, Address, string, string, number];
  if (!same(token, verifiedToken)) return `The adapter at ${adapter} is not the one the factory verified for that token.`;
  if (!same(manager, rec.poolManager.address)) return `The adapter at ${adapter} belongs to another PoolManager than the recorded one.`;
  const routers = await Promise.all(
    ([["router", "Uniswap's Universal Router", rec.universalRouter], ["quoter", "Uniswap's quoter", rec.v4Quoter], ["positions", "Uniswap's position manager", rec.permissionedPositionManager]] as const)
      .flatMap(([id, name, contract]) => (contract ? [{ id, name, address: contract.address }] : []))
      .map(async (r): Promise<RouterRow> => ({ ...r, allowed: (await ask("allowedWrappers", [r.address])) as boolean })),
  );
  const [tokenName, tokenSymbol, tokenDecimals] = await Promise.all(
    (["name", "symbol", "decimals"] as const).map((fn) => reader.readContract({ address: token, abi: ERC20_ABI, functionName: fn }).catch(() => null)),
  );
  const walletView = wallet
    ? await Promise.all([ask("isAllowed", [wallet, SWAP_ALLOWED]), ask("isAllowed", [wallet, LIQUIDITY_ALLOWED])]).then(([canSwap, canProvide]) => ({ address: wallet, canSwap: canSwap as boolean, canProvide: canProvide as boolean }))
    : undefined;
  return {
    adapter,
    token,
    name: typeof tokenName === "string" && tokenName ? tokenName : adapterName,
    symbol: typeof tokenSymbol === "string" && tokenSymbol ? tokenSymbol : adapterSymbol,
    decimals: typeof tokenDecimals === "number" ? tokenDecimals : Number(adapterDecimals),
    adapterName,
    adapterSymbol,
    swapping: swapping ? "on" : "off",
    checker,
    owner,
    routers,
    ...(walletView ? { wallet: walletView } : {}),
  };
}

async function readPaired(reader: VenueReader, currency: Address): Promise<Paired> {
  if (same(currency, NATIVE)) return { address: currency, symbol: "ETH", decimals: 18 };
  const [symbol, decimals] = await Promise.all([reader.readContract({ address: currency, abi: ERC20_ABI, functionName: "symbol" }).catch(() => null), reader.readContract({ address: currency, abi: ERC20_ABI, functionName: "decimals" }).catch(() => null)]);
  return { address: currency, symbol: typeof symbol === "string" && symbol ? symbol : "tokens", decimals: typeof decimals === "number" ? decimals : 18 };
}

// ---- what a person is told

export type VenueStatus = "not-created" | "halted" | "open" | "approved" | "not-approved";

/** The one thing a person most needs: can they trade here now? Said in a word and a sentence, with the reason when the answer is no. */
export function venueStatus(view: VenueView): { status: VenueStatus; words: string } {
  if (!view.pool.state.initialized) return { status: "not-created", words: "This pool has not been created yet, so nothing can be traded in it." };
  const halted = view.assets.filter((a) => a.swapping === "off");
  if (halted.length > 0) return { status: "halted", words: `Trading is halted: ${halted.map((a) => a.symbol).join(" and ")}'s adapter owner has switched swapping off for everyone.` };
  const asked = view.assets.filter((a) => a.wallet);
  if (asked.length === 0) return { status: "open", words: "Open to wallets the issuer has approved. Ask a wallet to find out whether this one is." };
  const notOnList = asked.filter((a) => !a.wallet?.canSwap);
  if (notOnList.length > 0) return { status: "not-approved", words: `This wallet is not approved to swap ${notOnList.map((a) => a.symbol).join(" and ")}: the issuer's allowlist does not list it.` };
  const noRouter = asked.filter((a) => !a.routers.find((r) => r.id === "router")?.allowed);
  if (noRouter.length > 0) return { status: "not-approved", words: `This wallet is approved, but Uniswap's Universal Router is not registered for ${noRouter.map((a) => a.symbol).join(" and ")}, so the Uniswap interface cannot route it.` };
  return { status: "approved", words: "This wallet is approved to swap here, through Uniswap's Universal Router." };
}

const short = (address: string): string => `${address.slice(0, 6)}…${address.slice(-4)}`;

/** The price of one whole `base` in the pool's other currency, from the pool's own price, in exact integer arithmetic (`digits` places, rounded down). */
export function poolPrice(view: VenueView, digits = 6): string | null {
  const { state, key } = view.pool;
  if (!state.initialized || !view.paired) return null;
  const asset = view.assets.find((a) => same(a.adapter, key.currency0)) ?? view.assets.find((a) => same(a.adapter, key.currency1));
  if (!asset || view.assets.length !== 1) return null;
  const sq = state.sqrtPriceX96 * state.sqrtPriceX96;
  const baseIs0 = same(asset.adapter, key.currency0);
  const d0 = baseIs0 ? asset.decimals : view.paired.decimals;
  const d1 = baseIs0 ? view.paired.decimals : asset.decimals;
  // price of token1 in token0, in raw units: sq / 2^192. One whole base, in whole paired units, scaled by 10^digits.
  const numerator = baseIs0 ? sq * 10n ** BigInt(d0 + digits) : (1n << 192n) * 10n ** BigInt(d1 + digits);
  const denominator = baseIs0 ? (1n << 192n) * 10n ** BigInt(d1) : sq * 10n ** BigInt(d0);
  return formatUnits(numerator / denominator, digits, digits);
}

export type Disclosure = { id: "fee" | "access" | "halt" | "limits"; label: string; text: string };

/**
 * The four things the order Uniswap Labs wrote about asks a venue to tell everyone (what it charges, who may trade, whether it can be halted, and what its limits are), each
 * answered from the chain and from what the hook's code does. A line that cannot be answered says so; none is left out.
 */
export function disclosures(view: VenueView): Disclosure[] {
  const state = view.pool.state;
  const fee = !state.initialized ? "The pool has not been created, so it charges nothing yet." : `The pool charges ${feeText(state.lpFee)} of what is swapped${state.protocolFee > 0 ? `, and the protocol takes a further share (${state.protocolFee} of 1,000,000 of the fee)` : ", and Uniswap's protocol fee is 0"}. The hook adds no fee of its own.`;
  const first = view.assets[0] as AssetView;
  const checkers = [...new Set(view.assets.map((a) => a.checker.toLowerCase()))];
  const owners = [...new Set(view.assets.map((a) => a.owner.toLowerCase()))];
  const access = `Only wallets the issuer's allowlist (${checkers.map((c) => short(getAddress(c))).join(", ")}) approves can swap or add liquidity, and one does not imply the other. The key that can change that list, switch swapping off and force liquidity out is ${owners.map((o) => short(getAddress(o))).join(", ")}.`;
  const halted = view.assets.some((a) => a.swapping === "off");
  const halt = halted
    ? `Swapping is OFF: ${view.assets.filter((a) => a.swapping === "off").map((a) => a.symbol).join(" and ")}'s adapter owner has halted it for everyone. A halt stops swaps only: the hook has no check on taking liquidity out.`
    : `Swapping is on. The adapter's owner (${short(first.owner)}) can switch it off for everyone, which is how a halt is done here. A halt stops swaps only: the hook has no check on taking liquidity out.`;
  const limits = "This hook's code has no cap on how much or how often a wallet can trade, and no price rule: it checks the allowlist, the halt switch and the router. Any cap belongs to the venue's operator, outside this pool.";
  return [
    { id: "fee", label: "What it charges", text: fee },
    { id: "access", label: "Who may trade", text: access },
    { id: "halt", label: "Halts", text: halt },
    { id: "limits", label: "Limits", text: limits },
  ];
}

/** A sentence that stands under every venue: what this is, and what it is not. */
export const VENUE_NOTICE = "This is what the pool's contracts say, read from the chain. It is not legal advice, not an offer to buy or sell anything, and not a statement that any venue follows any rule: whoever runs a venue answers for that.";
