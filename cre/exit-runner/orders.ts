// Mandate exit runner: the pure part. A holder's signed standing exit (Standing.Order, src/libraries/Standing.sol)
// may be run by anyone through Mandate.runOrder once Chainlink's price is across its trigger. This file decides,
// for one order and what was read from the chain, whether it is due, in the SAME order of checks as
// Standing.check, and builds the call. No CRE import: the tests run it directly.

import {
  decodeErrorResult,
  encodeAbiParameters,
  encodeFunctionData,
  hashTypedData,
  keccak256,
  parseAbi,
  recoverTypedDataAddress,
  toFunctionSelector,
  type Address,
  type Hex,
} from 'viem';

export const EXIT_BELOW = 1;
export const EXIT_ABOVE = 2;
export const MAX_TIP_BPS = 20;
// TickMath's bounds, as Price.read uses them: MIN <= price < MAX.
export const MIN_SQRT_PRICE = 4295128739n;
export const MAX_SQRT_PRICE = 1461446703485210103287273052203988822378723970342n;

export type PoolKey = { currency0: Address; currency1: Address; fee: number; tickSpacing: number; hooks: Address };
export type Order = {
  key: PoolKey;
  owner: Address;
  kind: number;
  trigger: bigint;
  shares: bigint;
  min0: bigint;
  min1: bigint;
  tipBps: number;
  epoch: bigint;
  deadline: bigint;
};
export type SignedOrder = Order & { signature: Hex };
export type Chain = { chainId: number; hook: Address };

const POOL_KEY_COMPONENTS = [
  { name: 'currency0', type: 'address' },
  { name: 'currency1', type: 'address' },
  { name: 'fee', type: 'uint24' },
  { name: 'tickSpacing', type: 'int24' },
  { name: 'hooks', type: 'address' },
] as const;

export const mandateAbi = parseAbi([
  'struct PoolKey { address currency0; address currency1; uint24 fee; int24 tickSpacing; address hooks; }',
  'struct Order { PoolKey key; address owner; uint8 kind; uint160 trigger; uint256 shares; uint256 min0; uint256 min1; uint16 tipBps; uint64 epoch; uint256 deadline; }',
  'struct Settings { address curator; uint16 feeCapBps; uint32 vestPeriod; uint32 maxAge; address source; int24 widthMin; int24 widthMax; int24 offsetMax; uint128 capacity; uint24 feeBase; uint24 feeCap; uint24 gapSlope; uint24 moveSlope; uint8 flow; uint8 receipts; address payeeRegistry; uint40 windowStart; uint40 windowEnd; address router; uint8 standing; uint16 shareBps; address registry; address plugin; uint8 gate; bytes32 gateRoot; address gateVerifier; }',
  'function runOrder(Order order, bytes signature) returns (uint256 out0, uint256 out1)',
  'function orderEpochOf(address owner) view returns (uint64)',
  'function orderDigest(Order order) view returns (bytes32)',
  'function settingsOf(bytes32 id) view returns (Settings)',
  'function price(address currency0, address currency1) view returns (uint160 sqrtPriceX96, uint256 updatedAt)',
  'error InsufficientBalance()', 'error InsufficientAllowance()', 'error Locked()', 'error UnknownPool()', 'error Expired()',
  'error Slippage()', 'error BadSignature()', 'error StandingOff()', 'error StaleOrder()', 'error TipTooHigh()',
  'error NotTriggered()', 'error NoPrice()', 'error BadAction()', 'error PoolPriceOff()', 'error NotAllowed()',
  'error Error(string)', 'error Panic(uint256)',
]);

/** PoolId = keccak256(abi.encode(PoolKey)). */
export const poolIdOf = (key: PoolKey): Hex =>
  keccak256(encodeAbiParameters([{ type: 'tuple', components: POOL_KEY_COMPONENTS }], [key]));

/** The EIP-712 message the holder signs: Standing.digest's domain and body. */
export const orderTypedData = (chain: Chain, o: Order) =>
  ({
    domain: { name: 'Mandate', version: '1', chainId: chain.chainId, verifyingContract: chain.hook },
    types: {
      StandingOrder: [
        { name: 'pool', type: 'bytes32' },
        { name: 'owner', type: 'address' },
        { name: 'kind', type: 'uint8' },
        { name: 'trigger', type: 'uint160' },
        { name: 'shares', type: 'uint256' },
        { name: 'min0', type: 'uint256' },
        { name: 'min1', type: 'uint256' },
        { name: 'tipBps', type: 'uint16' },
        { name: 'epoch', type: 'uint64' },
        { name: 'deadline', type: 'uint256' },
      ],
    },
    primaryType: 'StandingOrder',
    message: {
      pool: poolIdOf(o.key),
      owner: o.owner,
      kind: o.kind,
      trigger: o.trigger,
      shares: o.shares,
      min0: o.min0,
      min1: o.min1,
      tipBps: o.tipBps,
      epoch: o.epoch,
      deadline: o.deadline,
    },
  }) as const;

export const orderDigest = (chain: Chain, o: Order): Hex => hashTypedData(orderTypedData(chain, o));

/** Offline signature check for an EOA holder. A holder with code signs by ERC-1271: left to the eth_call. */
export const verifySigner = async (chain: Chain, o: SignedOrder, ownerHasCode: boolean): Promise<boolean | 'left-to-eth-call'> => {
  if (ownerHasCode) return 'left-to-eth-call';
  try {
    const signer = await recoverTypedDataAddress({ ...orderTypedData(chain, o), signature: o.signature });
    return signer.toLowerCase() === o.owner.toLowerCase();
  } catch {
    return false;
  }
};

/** Synchronous variant for the WASM host (no promises needed: viem's recovery is synchronous underneath). */
export type PriceRead = { ok: boolean; size: number; sqrtPriceX96: bigint; updatedAt: bigint };
export type SettingsRead = { curator: Address | string; standing: number; maxAge: bigint; source: Address | string };
export type ChainView = {
  now: bigint; // the block's timestamp
  settings: SettingsRead;
  epochOnChain: bigint;
  signerOk: boolean | 'left-to-eth-call';
  price: PriceRead;
};
export type Status =
  | 'wrong-hook'
  | 'unknown-pool'
  | 'standing-off'
  | 'expired'
  | 'tip-too-high'
  | 'stale-epoch'
  | 'wrong-signer'
  | 'no-price'
  | 'not-due'
  | 'due';

const ZERO = '0x0000000000000000000000000000000000000000';

/** Price.read's rule: a 64-byte answer, in TickMath's range, not from the future, not older than maxAge. */
export const priceLive = (p: PriceRead, now: bigint, maxAge: bigint): boolean =>
  p.ok &&
  p.size === 64 &&
  p.sqrtPriceX96 >= MIN_SQRT_PRICE &&
  p.sqrtPriceX96 < MAX_SQRT_PRICE &&
  p.updatedAt <= now &&
  now - p.updatedAt <= maxAge;

/** Standing.check, check for check. The used-order flag is not readable here: the eth_call answers it. */
export const decide = (o: SignedOrder, v: ChainView, hook?: Address): { status: Status } => {
  const s = (status: Status) => ({ status });
  if (hook && o.key.hooks.toLowerCase() !== hook.toLowerCase()) return s('wrong-hook');
  if (v.settings.curator.toLowerCase() === ZERO) return s('unknown-pool');
  if (v.settings.standing === 0) return s('standing-off');
  if (v.now > o.deadline) return s('expired');
  if (o.tipBps > MAX_TIP_BPS) return s('tip-too-high');
  if (o.epoch !== v.epochOnChain) return s('stale-epoch');
  if (v.signerOk === false) return s('wrong-signer');
  if (!priceLive(v.price, v.now, v.settings.maxAge)) return s('no-price');
  const ref = v.price.sqrtPriceX96;
  const hit = o.kind === EXIT_BELOW ? ref <= o.trigger : o.kind === EXIT_ABOVE && ref >= o.trigger;
  return s(hit ? 'due' : 'not-due');
};

const orderArg = (o: Order) => ({
  key: o.key,
  owner: o.owner,
  kind: o.kind,
  trigger: o.trigger,
  shares: o.shares,
  min0: o.min0,
  min1: o.min1,
  tipBps: o.tipBps,
  epoch: o.epoch,
  deadline: o.deadline,
});

/** The ready-to-send call: Mandate.runOrder(order, signature) on the hook. */
export const runOrderCall = (chain: Chain, o: SignedOrder) => {
  const data = encodeFunctionData({ abi: mandateAbi, functionName: 'runOrder', args: [orderArg(o), o.signature] });
  return { to: chain.hook, data, selector: toFunctionSelector('runOrder(((address,address,uint24,int24,address),address,uint8,uint160,uint256,uint256,uint256,uint16,uint64,uint256),bytes)') };
};

export const orderDigestCall = (o: Order): Hex =>
  encodeFunctionData({ abi: mandateAbi, functionName: 'orderDigest', args: [orderArg(o)] });

/** An eth_call's revert data as an IMandate error name. */
export const decodeRevert = (data: Hex): string => {
  try {
    const e = decodeErrorResult({ abi: mandateAbi, data });
    return `${e.errorName}(${(e.args ?? []).map(String).join(',')})`;
  } catch {
    return `unknown revert ${data}`;
  }
};

/** Orders as they sit in config (JSON: big numbers as decimal strings). */
export type OrderJson = {
  key: PoolKey;
  owner: Address;
  kind: number;
  trigger: string;
  shares: string;
  min0: string;
  min1: string;
  tipBps: number;
  epoch: string;
  deadline: string;
  signature: Hex;
};
export const fromJson = (j: OrderJson): SignedOrder => ({
  key: j.key,
  owner: j.owner,
  kind: j.kind,
  trigger: BigInt(j.trigger),
  shares: BigInt(j.shares),
  min0: BigInt(j.min0),
  min1: BigInt(j.min1),
  tipBps: j.tipBps,
  epoch: BigInt(j.epoch),
  deadline: BigInt(j.deadline),
  signature: j.signature,
});
