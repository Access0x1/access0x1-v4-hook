// Mandate exit runner: the CRE workflow. A cron that, for the signed standing exits in config, reads what
// Standing.check reads (the pool's settings, the holder's epoch, the price from the pool's own source with
// Price.read's rules) at one block, decides each order (orders.ts), and for each due order builds
// Mandate.runOrder(order, signature) and checks it with eth_call from the keeper's address.
//
// It writes nothing and holds no key. CRE cannot write to Robinhood Chain mainnet (it is not in
// `cre workflow supported-chains`), and runOrder is not a report receiver, so the output is the ready-to-send
// call plus its eth_call result; whoever runs the keeper sends it (README.md).
//
// Reads go over JSON-RPC through the HTTP capability, batched: at most four requests per run (the limit is
// five), whatever the number of orders. Each response is agreed with consensusIdenticalAggregation, so every node
// must read the same block: the block is fixed by the first request and named in the others.
import {
  consensusIdenticalAggregation,
  cre,
  type HTTPSendRequester,
  type Runtime,
} from '@chainlink/cre-sdk';
import { decodeFunctionResult, encodeFunctionData, hexToBigInt, type Address, type Hex } from 'viem';
import {
  type Chain,
  type OrderJson,
  type PriceRead,
  type SignedOrder,
  decide,
  decodeRevert,
  fromJson,
  mandateAbi,
  orderDigest,
  orderDigestCall,
  poolIdOf,
  runOrderCall,
  verifySigner,
} from './orders';

export type Config = {
  schedule: string;
  rpcUrl: string; // a public node
  chainId: number;
  hook: Address;
  keeper: Address; // the address the eth_call is made from (an address, never a key)
  orders: OrderJson[];
};

type RpcCall = { method: string; params: unknown[] };
type RpcReply = { id: number; result?: Hex | { number: Hex; timestamp: Hex }; error?: { message: string; data?: Hex } };

const PRICE_READ_GAS = '0x249f0'; // Price.READ_GAS = 150,000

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

/** One batched JSON-RPC request, agreed across nodes; replies come back sorted by id. */
const batch = (runtime: Runtime<Config>, calls: RpcCall[]): RpcReply[] => {
  if (calls.length === 0) return [];
  const body = JSON.stringify(calls.map((c, id) => ({ jsonrpc: '2.0', id, method: c.method, params: c.params })));
  const http = new cre.capabilities.HTTPClient();
  const fetch = (send: HTTPSendRequester): string =>
    new TextDecoder().decode(
      send
        .sendRequest({
          url: runtime.config.rpcUrl,
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: b64(body),
        })
        .result().body,
    );
  const text = http.sendRequest(runtime, fetch, consensusIdenticalAggregation<string>())().result();
  const replies = JSON.parse(text) as RpcReply[];
  if (!Array.isArray(replies)) throw new Error(`rpc did not answer a batch: ${text.slice(0, 200)}`);
  return replies.sort((a, b) => a.id - b.id);
};

const ethCall = (to: Address, data: Hex, block: Hex, from?: Address, gas?: string): RpcCall => ({
  method: 'eth_call',
  params: [{ to, data, ...(from ? { from } : {}), ...(gas ? { gas } : {}) }, block],
});

export type OrderOut = {
  owner: Address;
  pool: Hex;
  digest: Hex;
  status: string;
  priceSqrtX96?: string;
  priceUpdatedAt?: string;
  trigger: string;
  kind: number;
  call?: { to: Address; data: Hex };
  ethCall?: { ok: boolean; result?: Hex; revert?: string };
};

export const onCron = async (runtime: Runtime<Config>): Promise<string> => {
  const cfg = runtime.config;
  const chain: Chain = { chainId: cfg.chainId, hook: cfg.hook };
  const orders: SignedOrder[] = cfg.orders.map(fromJson);

  // 1: the chain and the block every later read is pinned to
  const [idReply, blockReply] = batch(runtime, [
    { method: 'eth_chainId', params: [] },
    { method: 'eth_getBlockByNumber', params: ['latest', false] },
  ]);
  if (Number(idReply.result) !== cfg.chainId) throw new Error(`rpc is chain ${Number(idReply.result)}, config says ${cfg.chainId}`);
  const blk = blockReply.result as { number: Hex; timestamp: Hex };
  const block = blk.number;
  const now = hexToBigInt(blk.timestamp);
  runtime.log(`chain ${cfg.chainId} block ${hexToBigInt(block)} timestamp ${now}, ${orders.length} order(s)`);
  if (orders.length === 0) return JSON.stringify({ chainId: cfg.chainId, block: hexToBigInt(block).toString(), orders: [] });

  // 2: settings per pool, epoch and code per holder, the contract's own digest per order
  const pools = [...new Set(orders.map((o) => poolIdOf(o.key)))];
  const calls2: RpcCall[] = [
    ...pools.map((id) => ethCall(cfg.hook, encodeFunctionData({ abi: mandateAbi, functionName: 'settingsOf', args: [id] }), block)),
    ...orders.map((o) => ethCall(cfg.hook, encodeFunctionData({ abi: mandateAbi, functionName: 'orderEpochOf', args: [o.owner] }), block)),
    ...orders.map((o) => ({ method: 'eth_getCode', params: [o.owner, block] })),
    ...orders.map((o) => ethCall(cfg.hook, orderDigestCall(o), block)),
  ];
  const r2 = batch(runtime, calls2);
  const settings = new Map(
    pools.map((id, i) => {
      const res = r2[i].result as Hex | undefined;
      if (!res || res === '0x') return [id, { curator: '0x0000000000000000000000000000000000000000', standing: 0, maxAge: 0n, source: '0x0000000000000000000000000000000000000000' }];
      const s = decodeFunctionResult({ abi: mandateAbi, functionName: 'settingsOf', data: res });
      return [id, { curator: s.curator, standing: s.standing, maxAge: BigInt(s.maxAge), source: s.source }];
    }),
  );
  const epochAt = (i: number) => hexToBigInt((r2[pools.length + i].result as Hex) || '0x0');
  const hasCode = (i: number) => ((r2[pools.length + orders.length + i].result as Hex) ?? '0x') !== '0x';
  const chainDigest = (i: number) => r2[pools.length + 2 * orders.length + i].result as Hex | undefined;

  // 3: the price each live pool's source answers, Price.read's way (gas capped), at the same block
  const priced = pools.filter((id) => settings.get(id)!.curator !== '0x0000000000000000000000000000000000000000');
  const keyOf = new Map(orders.map((o) => [poolIdOf(o.key), o.key]));
  const priceCalls = priced.map((id) => {
    const k = keyOf.get(id)!;
    const data = encodeFunctionData({ abi: mandateAbi, functionName: 'price', args: [k.currency0, k.currency1] });
    return ethCall(settings.get(id)!.source as Address, data, block, undefined, PRICE_READ_GAS);
  });

  // decide each order with what it needs; the runOrder eth_calls ride in the same third request
  const out: OrderOut[] = [];
  const prices = new Map<Hex, PriceRead>();
  const r3a = batch(runtime, priceCalls);
  priced.forEach((id, i) => {
    const res = r3a[i]?.result as Hex | undefined;
    const ok = !!res && !r3a[i].error;
    const size = ok ? (res!.length - 2) / 2 : 0;
    let sqrt = 0n;
    let at = 0n;
    if (ok && size === 64) {
      sqrt = hexToBigInt(`0x${res!.slice(2, 66)}`);
      at = hexToBigInt(`0x${res!.slice(66, 130)}`);
    }
    prices.set(id, { ok, size, sqrtPriceX96: sqrt, updatedAt: at });
  });
  const dueCalls: Array<{ i: number; call: RpcCall }> = [];
  for (let i = 0; i < orders.length; i++) {
    const o = orders[i];
    const pool = poolIdOf(o.key);
    const digest = orderDigest(chain, o);
    const signerOk = await verifySigner(chain, o, hasCode(i));
    const price = prices.get(pool) ?? { ok: false, size: 0, sqrtPriceX96: 0n, updatedAt: 0n };
    const cd = chainDigest(i);
    let { status } = decide(o, { now, settings: settings.get(pool)!, epochOnChain: epochAt(i), signerOk, price }, cfg.hook);
    if (cd && cd !== '0x' && cd.toLowerCase() !== digest.toLowerCase()) status = 'wrong-signer'; // the hook's digest disagrees
    const row: OrderOut = { owner: o.owner, pool, digest, status, trigger: o.trigger.toString(), kind: o.kind };
    if (price.ok) {
      row.priceSqrtX96 = price.sqrtPriceX96.toString();
      row.priceUpdatedAt = price.updatedAt.toString();
    }
    if (status === 'due') {
      const c = runOrderCall(chain, o);
      row.call = { to: c.to, data: c.data };
      dueCalls.push({ i: out.length, call: ethCall(c.to, c.data, block, cfg.keeper) });
    }
    out.push(row);
  }
  const r3b = batch(runtime, dueCalls.map((d) => d.call));
  dueCalls.forEach((d, k) => {
    const rep = r3b[k];
    out[d.i].ethCall = rep.error
      ? { ok: false, revert: rep.error.data ? decodeRevert(rep.error.data) : rep.error.message }
      : { ok: true, result: rep.result as Hex };
  });

  for (const row of out) {
    runtime.log(
      `order owner=${row.owner} pool=${row.pool} digest=${row.digest} kind=${row.kind} trigger=${row.trigger} price=${row.priceSqrtX96 ?? 'none'} updatedAt=${row.priceUpdatedAt ?? '-'} -> ${row.status}` +
        (row.ethCall ? ` eth_call ${row.ethCall.ok ? `ok ${row.ethCall.result}` : `reverts ${row.ethCall.revert}`}` : ''),
    );
  }
  return JSON.stringify({ chainId: cfg.chainId, block: hexToBigInt(block).toString(), timestamp: now.toString(), orders: out });
};

export const initWorkflow = (config: Config) => [
  cre.handler(new cre.capabilities.CronCapability().trigger({ schedule: config.schedule }), onCron),
];
