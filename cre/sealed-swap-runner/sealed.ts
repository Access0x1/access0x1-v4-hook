// Mandate sealed swap runner (Chainlink CRE, handlerInTee). Workflow NOT DEPLOYED. Ethereum first: PrivateSwap is live on
// Ethereum at 0xbfCf…D433 since 2026-11-30 (README.md).
//
// PrivateSwap (src/helpers/PrivateSwap.sol) lets a World-ID-bound wallet `seal` the hash of a swap order; from
// the NEXT block on, anyone holding the order and its salt may `run` it. Until then nobody can tell the pool,
// the direction, the amount, the limit or the recipient. This workflow is the "anyone holding the order": the
// order and the salt are vault secrets, released only into the enclave. Each cron run it reads, from inside the
// enclave, whether the seal exists and whether the chain is past the seal's block, and only then produces
// run(wallet, order, salt).
//
// Before the run call nothing of the order, the salt or the wallet leaves the enclave: not in a log, not in the
// result, not in an RPC request (the only thing asked of the node is the seal id, which the Sealed event
// already made public). It does NOT pre-check `run` with eth_call: that would hand the whole order to an RPC
// provider before the run. The run call itself reveals ALL of it, by design (PrivateSwap: "Once it runs ALL of
// it is public: this is not a shielded pool"), and so does this workflow's result once it is ready.
//
// What a confidential workflow does not hide: the trigger (a cron, public), chain reads and writes, the
// workflow's result and anything sent out of the enclave, the source and binary.

import { HTTPClient, type TeeRuntime } from '@chainlink/cre-sdk';
import {
  decodeAbiParameters,
  encodeAbiParameters,
  encodeFunctionData,
  getAddress,
  hexToBigInt,
  keccak256,
  parseAbi,
  type Address,
  type Hex,
} from 'viem';

export const SEAL_LIFE = 86_400n; // PrivateSwap.SEAL_LIFE = 1 days

export type SealedConfig = {
  schedule: string;
  rpcUrl: string; // the node the enclave asks; in a simulation, a local fixture on 127.0.0.1
  chainId: number;
  privateSwap: Address;
  orderSecretId: string; // vault id: JSON {wallet, key, zeroForOne, amountIn, minOut, to, deadline}
  saltSecretId: string; // vault id: the 32-byte salt
};

export type PoolKey = { currency0: Address; currency1: Address; fee: number; tickSpacing: number; hooks: Address };
export type SwapOrder = { key: PoolKey; zeroForOne: boolean; amountIn: bigint; minOut: bigint; to: Address; deadline: bigint };

const ORDER_COMPONENTS = [
  {
    name: 'key',
    type: 'tuple',
    components: [
      { name: 'currency0', type: 'address' },
      { name: 'currency1', type: 'address' },
      { name: 'fee', type: 'uint24' },
      { name: 'tickSpacing', type: 'int24' },
      { name: 'hooks', type: 'address' },
    ],
  },
  { name: 'zeroForOne', type: 'bool' },
  { name: 'amountIn', type: 'uint128' },
  { name: 'minOut', type: 'uint128' },
  { name: 'to', type: 'address' },
  { name: 'deadline', type: 'uint64' },
] as const;

export const privateSwapAbi = parseAbi([
  'struct PoolKey { address currency0; address currency1; uint24 fee; int24 tickSpacing; address hooks; }',
  'struct Order { PoolKey key; bool zeroForOne; uint128 amountIn; uint128 minOut; address to; uint64 deadline; }',
  'function run(address wallet, Order order, bytes32 salt) payable returns (uint256 got)',
  'function seals(bytes32 sealId) view returns (uint64 blockNumber, uint64 time)',
]);

/** PrivateSwap.commitmentOf: keccak256(abi.encode(block.chainid, address(this), order, salt)). */
export const commitmentOf = (chainId: number, privateSwap: Address, o: SwapOrder, salt: Hex): Hex =>
  keccak256(
    encodeAbiParameters(
      [{ type: 'uint256' }, { type: 'address' }, { type: 'tuple', components: ORDER_COMPONENTS }, { type: 'bytes32' }],
      [BigInt(chainId), privateSwap, o, salt],
    ),
  );

/** PrivateSwap.sealIdOf: keccak256(abi.encode(wallet, commitment)). */
export const sealIdOf = (wallet: Address, commitment: Hex): Hex =>
  keccak256(encodeAbiParameters([{ type: 'address' }, { type: 'bytes32' }], [wallet, commitment]));

export type Status = 'no-seal' | 'too-soon' | 'seal-expired' | 'past-deadline' | 'ready';

/** `run`'s own checks, in its order, for a run sent in the block after `head`. */
export const decide = (
  seal: { blockNumber: bigint; time: bigint },
  head: { number: bigint; timestamp: bigint },
  deadline: bigint,
): Status => {
  if (seal.blockNumber === 0n) return 'no-seal';
  if (head.number + 1n <= seal.blockNumber) return 'too-soon';
  if (head.timestamp > seal.time + SEAL_LIFE) return 'seal-expired';
  if (head.timestamp > deadline) return 'past-deadline';
  return 'ready';
};

export type Deps = {
  /** One JSON-RPC POST from inside the enclave; returns the response body. */
  rpc: (runtime: TeeRuntime<SealedConfig>, body: string) => string;
};

const b64 = (s: string): string => {
  const bytes = new TextEncoder().encode(s);
  const abc = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  let out = '';
  for (let i = 0; i < bytes.length; i += 3) {
    const n = (bytes[i] << 16) | ((bytes[i + 1] ?? 0) << 8) | (bytes[i + 2] ?? 0);
    out += abc[(n >> 18) & 63] + abc[(n >> 12) & 63];
    out += i + 1 < bytes.length ? abc[(n >> 6) & 63] : '=';
    out += i + 2 < bytes.length ? abc[n & 63] : '=';
  }
  return out;
};

export const liveDeps: Deps = {
  rpc: (runtime, body) =>
    new TextDecoder().decode(
      new HTTPClient()
        .sendRequest(runtime, {
          url: runtime.config.rpcUrl,
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: b64(body),
        })
        .result().body,
    ),
};

export type Result = {
  status: Status;
  call?: { to: Address; data: Hex; value: string; from?: Address };
};

type VaultOrder = { wallet: Address; key: PoolKey; zeroForOne: boolean; amountIn: string; minOut: string; to: Address; deadline: string };

export const makeOnCron =
  (deps: Deps) =>
  (runtime: TeeRuntime<SealedConfig>, _trigger: unknown): Result => {
    const cfg = runtime.config;
    // a config whose PrivateSwap is still a REPLACE note (Ethereum's, until the deploy writes it) fails before the vault and the node
    if (!/^0x[0-9a-fA-F]{40}$/.test(cfg.privateSwap)) throw new Error('privateSwap is not an address');
    // PRIVATE: the order, the wallet and the salt stay in this scope until the run call.
    const s = runtime.getSecrets([{ id: cfg.orderSecretId }, { id: cfg.saltSecretId }]).result();
    const raw = s[cfg.orderSecretId]?.value;
    const salt = s[cfg.saltSecretId]?.value as Hex | undefined;
    if (!raw || !salt || !/^0x[0-9a-fA-F]{64}$/.test(salt)) throw new Error('vault secret missing or malformed');
    const v = JSON.parse(raw) as VaultOrder;
    // addresses in any letter case: checksummed here, so a vault value typed in lower case still encodes
    const addr = (a: string): Address => getAddress(a.toLowerCase());
    const wallet = addr(v.wallet);
    const order: SwapOrder = {
      key: { ...v.key, currency0: addr(v.key.currency0), currency1: addr(v.key.currency1), hooks: addr(v.key.hooks) },
      zeroForOne: v.zeroForOne,
      amountIn: BigInt(v.amountIn),
      minOut: BigInt(v.minOut),
      to: addr(v.to),
      deadline: BigInt(v.deadline),
    };
    const sealId = sealIdOf(wallet, commitmentOf(cfg.chainId, cfg.privateSwap, order, salt));

    // The only question that leaves the enclave before the run: the chain, its head, and the seal by its id.
    const ask = JSON.stringify([
      { jsonrpc: '2.0', id: 0, method: 'eth_chainId', params: [] },
      { jsonrpc: '2.0', id: 1, method: 'eth_getBlockByNumber', params: ['latest', false] },
      {
        jsonrpc: '2.0',
        id: 2,
        method: 'eth_call',
        params: [{ to: cfg.privateSwap, data: encodeFunctionData({ abi: privateSwapAbi, functionName: 'seals', args: [sealId] }) }, 'latest'],
      },
    ]);
    const replies = (JSON.parse(deps.rpc(runtime, ask)) as Array<{ id: number; result?: unknown; error?: unknown }>).sort((a, b) => a.id - b.id);
    if (Number(replies[0]?.result) !== cfg.chainId) throw new Error('rpc is on another chain');
    const blk = replies[1]?.result as { number: Hex; timestamp: Hex } | undefined;
    const sealData = replies[2]?.result as Hex | undefined;
    if (!blk || !sealData || replies[2]?.error) throw new Error('rpc did not answer');
    const [sealBlock, sealTime] = decodeAbiParameters([{ type: 'uint64' }, { type: 'uint64' }], sealData);
    const head = { number: hexToBigInt(blk.number), timestamp: hexToBigInt(blk.timestamp) };

    const status = decide({ blockNumber: sealBlock, time: sealTime }, head, order.deadline);
    runtime.log(`seal status ${status} at head ${head.number}`);
    if (status !== 'ready') return { status };

    // From here the order is public by design: the run call carries it.
    const nativeIn = (order.zeroForOne ? order.key.currency0 : order.key.currency1) === '0x0000000000000000000000000000000000000000';
    const data = encodeFunctionData({ abi: privateSwapAbi, functionName: 'run', args: [wallet, order, salt] });
    runtime.log('run call built (it reveals the order when sent)');
    return {
      status,
      call: {
        to: cfg.privateSwap,
        data,
        value: nativeIn ? order.amountIn.toString() : '0',
        ...(nativeIn ? { from: wallet } : {}),
      },
    };
  };
