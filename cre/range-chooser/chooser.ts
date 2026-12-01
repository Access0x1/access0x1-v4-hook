// Mandate range chooser (Chainlink CRE, handlerInTee). README.md says which build is deployed, its hashes and whether it is
// active, and marks what was read from the platform. The first build (2026-12-01) had none of the holds below.
//
// A RangeDesk (src/helpers/RangeDesk.sol) is a Mandate pool's curator that takes a width from one CRE workflow, through the
// chain's forwarder. This is that workflow, ONE workflow for every network that has a desk (each desk pins this workflow's
// owner and name, and the private registry holds three workflows per organisation). On a cron, inside a confidential
// enclave, it decides for each desk's pool in turn whether the range should change and writes
// abi.encode(PoolKey key, int24 width, uint256 deadline) as a DON-signed report to that network's desk. One network failing
// does not stop the others; the run then fails naming it.
//
// It follows the rules Arrakis publishes for its Flagship strategy (docs.arrakis.finance, saved in the toolkit's
// knowledge/arrakis/docs/flagship.md) and the limits its contracts enforce on every rebalance (ArrakisStandardManager:
// cooldownPeriod, maxDeviation against an oracle). Arrakis's own numbers and code are private; these are not them. The
// rule, step by step, each step's settings in the vault secret:
//   1 COOLDOWN  no move while fewer than `cooldownBlocks` blocks have passed since the range last moved (Arrakis: cooldownPeriod)
//   2 SPIKE     no move while Chainlink's newest answer sits more than `spikeBps` from the mean of the last `rounds` answers
//               (Arrakis: every rebalance is checked against a TWAP, so a short-lived spike moves nothing)
//   3 WIDTH     wider as the price travels more, narrower as it calms, measured over a long window (`rounds`) and a short one
//               (`shortRounds`); the width changes only when BOTH windows agree on the direction (Arrakis: it responds to
//               shifts that hold up over time, not to every burst), and only by `minChangeTicks` or more
//   4 RE-CENTRE the same width, placed again around Chainlink's price, once that price has left the range's centre by
//               `recentreBps` of the half width (Arrakis: it rebalances when the price moves beyond a threshold). Mandate
//               itself re-centres when the price leaves the range; this moves it earlier.
// Arrakis's third trigger, inventory drifting from a target ratio, has no step: Mandate places the range by what the pool holds
// (one coin goes to its own side), so the hook answers inventory itself. Arrakis's several ranges per vault have no step
// either: a Mandate pool has one range.
//
// The hook still decides the rest: the width must sit inside the pool's bounds, the range is placed around Chainlink's
// price, one move per block, the pool's price must sit near Chainlink's before it moves (Mandate's maxDeviation). Two of
// those the workflow reads before writing and holds on, before the rule runs (2026-12-01): no live price (`noPrice`, which a
// price source that reverts also is, as in Price.read) and the pool's price too far from Chainlink's (`poolPriceOff`,
// Curation._near and _moveGap). The price is asked with the gas the hook gives its source (Price.READ_GAS), so a source
// that needs more is no price to the workflow too. A feed with fewer than two answers in its aggregator holds (`fewRounds`),
// and so does a history shorter than the strategy's long window (`shortHistory`: a node error inside the rounds cuts it).
// Every hold logs one reason from HOLDS and is a successful run. Any other read the node refuses fails the run naming the
// read: the workflow cannot tell what is true (README.md, "When a read fails"). Nothing is kept from one run to the next:
// every run reads the chain again, and each network in `targets` is decided on its own.
//
// What stays private: the strategy's settings. They never appear in a log, in the result or in a request to a node, and the
// node requests are the same bytes whatever the strategy is (it always asks for HISTORY rounds and uses some of them inside
// the enclave). What does NOT stay private: the width it writes and when (public on chain once written, so a strategy can in
// principle be inferred from enough of its moves), the cron trigger, the chain reads, the source and the binary.

import { EVMClient, HTTPClient, TxStatus, bytesToHex, getNetwork, prepareReportRequest, type TeeRuntime } from '@chainlink/cre-sdk';
import { decodeAbiParameters, encodeAbiParameters, encodeFunctionData, keccak256, parseAbi, type Address, type Hex } from 'viem';

/** Rounds read every run, whatever the strategy uses: the request never depends on a secret. */
export const HISTORY = 24;

export type PoolKey = { currency0: Address; currency1: Address; fee: number; tickSpacing: number; hooks: Address };

/** One network's desk and the pool it curates. */
export type Target = {
  name: string; // the network, for logs and results
  rpcUrl: string; // public node the enclave asks (reads only)
  chainId: number;
  chainSelectorName: string; // where the desk is, for the write (production)
  feed: Address; // the Chainlink ETH / USD proxy the pool is priced by; its aggregator holds the rounds
  hook: Address;
  desk: string; // the RangeDesk; "REPLACE..." until it is deployed (a production run then fails closed)
  key: PoolKey;
  gasLimit: string;
};

export type ChooserConfig = {
  mode: 'local-simulation' | 'production';
  schedule: string;
  deadlineSeconds: number;
  strategySecretId: string; // vault id: JSON Strategy (below); one strategy for every network
  targets: Target[];
};

export type Strategy = {
  rounds: number; // the long window, 2..HISTORY answers
  shortRounds: number; // the short window, 2..rounds answers
  multiplierBps: number; // width in ticks per basis point the price travelled, x 10000
  minChangeTicks: number; // the smallest width change worth a move
  cooldownBlocks: number; // blocks after a move before the next (0: none)
  spikeBps: number; // hold while the newest answer is this far from the window's mean (0: no guard)
  recentreBps: number; // re-centre once the price is this far from the centre, in basis points of the half width (10000 or more: leave it to the hook)
};
export type Bounds = { widthMin: number; widthMax: number; spacing: number };

const KEY_COMPONENTS = [
  { name: 'currency0', type: 'address' },
  { name: 'currency1', type: 'address' },
  { name: 'fee', type: 'uint24' },
  { name: 'tickSpacing', type: 'int24' },
  { name: 'hooks', type: 'address' },
] as const;

export const abi = parseAbi([
  'function aggregator() view returns (address)',
  'function latestRoundData() view returns (uint80, int256, uint256, uint256, uint80)',
  'function getRoundData(uint80) view returns (uint80, int256, uint256, uint256, uint80)',
  'function bookOf(bytes32) view returns (int24 lower, int24 upper, uint40 lookedBlock, uint40 movedBlock)',
  'function price(address, address) view returns (uint160 sqrtPriceX96, uint256 updatedAt)',
  'function settingsOf(bytes32) view returns (address curator, uint16 feeCapBps, uint32 vestPeriod, uint32 maxAge, address source, int24 widthMin, int24 widthMax)',
  'function poolManager() view returns (address)',
  'function extsload(bytes32) view returns (bytes32)',
]);

/** v4-core StateLibrary: `pools` sits at slot 6; a pool's state slot is keccak256(abi.encodePacked(poolId, 6)); slot0 is that
 *  slot, the in-range liquidity is that slot + 3. */
export const stateSlotOf = (id: Hex): bigint =>
  BigInt(keccak256(encodeAbiParameters([{ type: 'bytes32' }, { type: 'uint256' }], [id, 6n])));
const slotHex = (n: bigint): Hex => `0x${n.toString(16).padStart(64, '0')}`;

/** StateLibrary.getSlot0's tick: bits 160..183 of slot0, sign-extended. */
export const slot0Tick = (slot0: bigint): number => {
  const t = Number((slot0 >> 160n) & 0xffffffn);
  return t >= 0x800000 ? t - 0x1000000 : t;
};

/** LPFeeLibrary.DYNAMIC_FEE_FLAG; a key whose fee is exactly this has a fee curve (settings.feeBase). */
export const DYNAMIC_FEE_FLAG = 0x800000;
/** Curation._moveGap: how far, in ticks, the pool's own price may be from Chainlink's for a move: the base fee in pips / 50
 *  (settings.feeBase for a fee-curve pool, key.fee otherwise), rounded down as Solidity does. */
export const moveGap = (keyFee: number, feeBase: number): number => Math.floor((keyFee === DYNAMIC_FEE_FLAG ? feeBase : keyFee) / 50);

/** Curation._near as a signed move meets it: once the hook has taken its range out, a pool that still has liquidity at its
 *  price keeps that price (no reset), and the move reverts PoolPriceOff when that price is more than `gap` ticks from
 *  Chainlink's. A pool with no liquidity at its price is first set to Chainlink's price (Curation._reset), so the check then
 *  passes. In-range liquidity counts the hook's own range: a pool in its range always has some. (The hook skips the check
 *  for a pool holding one coin; this does not, so it may hold a move the hook would take: a hold is safe, a refused write
 *  is not.) */
export const poolPriceOff = (spotTick: number, refTick: number, liquidity: bigint, gap: number): boolean =>
  liquidity !== 0n && Math.abs(spotTick - refTick) > gap;

/** PoolIdLibrary.toId: keccak256(abi.encode(key)). */
export const poolIdOf = (k: PoolKey): Hex =>
  keccak256(encodeAbiParameters([{ type: 'tuple', components: KEY_COMPONENTS }], [k]));

/** RangeDesk.onReport decodes abi.encode(PoolKey key, int24 width, uint256 deadline). */
export const reportPayload = (k: PoolKey, width: number, deadline: bigint): Hex =>
  encodeAbiParameters(
    [{ type: 'tuple', components: KEY_COMPONENTS }, { type: 'int24' }, { type: 'uint256' }],
    [k, width, deadline],
  );

/** How far the price travelled over the newest `rounds` answers, in basis points (one tick is about one basis point), times
 *  the multiplier, rounded UP to the pool's spacing and held inside the pool's bounds. */
export const widthFor = (answers: readonly bigint[], rounds: number, multiplierBps: number, b: Bounds): number => {
  const use = answers.filter((a) => a > 0n).slice(0, rounds);
  if (use.length < 2) throw new Error('not enough rounds');
  let lo = use[0]!;
  let hi = use[0]!;
  for (const a of use) {
    if (a < lo) lo = a;
    if (a > hi) hi = a;
  }
  const moveBps = ((hi - lo) * 10_000n) / lo;
  const raw = (moveBps * BigInt(multiplierBps) + 9_999n) / 10_000n; // rounded up: a range errs wide
  const sp = BigInt(b.spacing);
  let w = ((raw + sp - 1n) / sp) * sp;
  const min = BigInt(Math.ceil(b.widthMin / b.spacing) * b.spacing);
  const max = BigInt(Math.floor(b.widthMax / b.spacing) * b.spacing);
  if (w < min) w = min;
  if (w > max) w = max;
  return Number(w);
};

/** The width both windows agree on: wider only when both want wider (the narrower of the two), narrower only when both
 *  want narrower (the wider of the two), otherwise the current one. */
export const sustained = (current: number, long: number, short: number): number => {
  if (long > current && short > current) return Math.min(long, short);
  if (long < current && short < current) return Math.max(long, short);
  return current;
};

export const MIN_SQRT_PRICE = 4295128739n;
export const MAX_SQRT_PRICE = 1461446703485210103287273052203988822378723970342n;
const MAX_TICK = 887272;
const RATIOS: Array<[number, bigint]> = [
  [0x2, 0xfff97272373d413259a46990580e213an],
  [0x4, 0xfff2e50f5f656932ef12357cf3c7fdccn],
  [0x8, 0xffe5caca7e10e4e61c3624eaa0941cd0n],
  [0x10, 0xffcb9843d60f6159c9db58835c926644n],
  [0x20, 0xff973b41fa98c081472e6896dfb254c0n],
  [0x40, 0xff2ea16466c96a3843ec78b326b52861n],
  [0x80, 0xfe5dee046a99a2a811c461f1969c3053n],
  [0x100, 0xfcbe86c7900a88aedcffc83b479aa3a4n],
  [0x200, 0xf987a7253ac413176f2b074cf7815e54n],
  [0x400, 0xf3392b0822b70005940c7a398e4b70f3n],
  [0x800, 0xe7159475a2c29b7443b29c7fa6e889d9n],
  [0x1000, 0xd097f3bdfd2022b8845ad8f792aa5825n],
  [0x2000, 0xa9f746462d870fdf8a65dc1f90e061e5n],
  [0x4000, 0x70d869a156d2a1b890bb3df62baf32f7n],
  [0x8000, 0x31be135f97d08fd981231505542fcfa6n],
  [0x10000, 0x9aa508b5b7a84e1c677de54f3e99bc9n],
  [0x20000, 0x5d6af8dedb81196699c329225ee604n],
  [0x40000, 0x2216e584f5fa1ea926041bedfe98n],
  [0x80000, 0x48a170391f7dc42444e8fa2n],
];
/** v4-core TickMath.getSqrtPriceAtTick, bit for bit. */
export const sqrtAtTick = (tick: number): bigint => {
  const abs = Math.abs(tick);
  if (abs > MAX_TICK) throw new Error('tick out of range');
  let price = abs & 1 ? 0xfffcb933bd6fad37aa2d162d1a594001n : 1n << 128n;
  for (const [bit, r] of RATIOS) if (abs & bit) price = (price * r) >> 128n;
  if (tick > 0) price = ((1n << 256n) - 1n) / price;
  return (price + (1n << 32n) - 1n) >> 32n;
};
/** Chainlink's tick from the hook's price source (sqrtPriceX96 of currency1 per currency0) exactly as the hook turns it into
 *  one: TickMath.getTickAtSqrtPrice, the greatest tick whose sqrt price is at or under it. */
export const tickOf = (sqrtPriceX96: bigint): number => {
  if (sqrtPriceX96 < MIN_SQRT_PRICE || sqrtPriceX96 >= MAX_SQRT_PRICE) throw new Error('price out of range');
  let t = Math.floor((2 * Math.log(Number(sqrtPriceX96) / 2 ** 96)) / Math.log(1.0001));
  t = Math.max(-MAX_TICK, Math.min(MAX_TICK - 1, t));
  while (t < MAX_TICK - 1 && sqrtAtTick(t + 1) <= sqrtPriceX96) t += 1;
  while (sqrtAtTick(t) > sqrtPriceX96) t -= 1;
  return t;
};

export type Market = { answers: readonly bigint[]; refTick: number; head: bigint };
export type Range = { lower: number; upper: number; movedBlock: bigint };
/** Every reason a network holds, and no other: each hold logs exactly one of these and is a successful run. */
export const HOLDS = ['cooldown', 'spike', 'steady', 'noPrice', 'poolPriceOff', 'fewRounds', 'shortHistory'] as const;
export type Hold = (typeof HOLDS)[number];
export type Why = Hold | 'width' | 'recentre';
export type Plan = { verdict: 'hold'; why: Hold; width: number } | { verdict: 'move'; why: 'width' | 'recentre'; width: number };
export type Verdict = 'hold' | 'move';

/** The rule, pure: the four steps of the header, in order. */
export const plan = (m: Market, r: Range, s: Strategy, b: Bounds): Plan => {
  const current = r.upper - r.lower;
  const hold = (why: Hold): Plan => ({ verdict: 'hold', why, width: current });
  // 1 cooldown (movedBlock 0: the range has never been moved by a signed width or the rule)
  if (s.cooldownBlocks > 0 && r.movedBlock > 0n && m.head - r.movedBlock < BigInt(s.cooldownBlocks)) return hold('cooldown');
  // 2 spike: the newest answer against the mean of the long window
  if (s.spikeBps > 0) {
    const use = m.answers.filter((a) => a > 0n).slice(0, s.rounds);
    if (use.length < 2) throw new Error('not enough rounds');
    const mean = use.reduce((x, y) => x + y, 0n) / BigInt(use.length);
    const off = use[0]! > mean ? use[0]! - mean : mean - use[0]!;
    if (off * 10_000n > BigInt(s.spikeBps) * mean) return hold('spike');
  }
  // 3 width, when both windows agree
  const next = sustained(
    current,
    widthFor(m.answers, s.rounds, s.multiplierBps, b),
    widthFor(m.answers, s.shortRounds, s.multiplierBps, b),
  );
  if (Math.abs(next - current) >= Math.max(1, s.minChangeTicks)) return { verdict: 'move', why: 'width', width: next };
  // 4 re-centre at the same width (twice the distance against the full width: no rounding of the centre)
  if (s.recentreBps < 10_000) {
    const off2 = Math.abs(2 * m.refTick - (r.lower + r.upper));
    if (off2 * 10_000 >= s.recentreBps * current) return { verdict: 'move', why: 'recentre', width: current };
  }
  return hold('steady');
};

export const parseStrategy = (raw: string | undefined): Strategy => {
  if (!raw) throw new Error('vault secret missing');
  const v = JSON.parse(raw) as Partial<Strategy>;
  const ok = (n: unknown, lo: number, hi: number) => Number.isInteger(n) && (n as number) >= lo && (n as number) <= hi;
  if (
    !ok(v.rounds, 2, HISTORY) ||
    !ok(v.shortRounds, 2, v.rounds as number) ||
    !ok(v.multiplierBps, 1, 1_000_000) ||
    !ok(v.minChangeTicks, 0, 887_272) ||
    !ok(v.cooldownBlocks, 0, 10_000_000) ||
    !ok(v.spikeBps, 0, 10_000) ||
    !ok(v.recentreBps, 1, 10_000)
  ) {
    throw new Error('vault secret malformed');
  }
  return v as Strategy;
};

export type Deps = {
  /** One JSON-RPC POST from inside the enclave; returns the response body. */
  rpc: (runtime: TeeRuntime<ChooserConfig>, t: Target, body: string) => string;
  /** The DON-signed report over `payload` (it leaves the enclave: the width is public from here). */
  report: (runtime: TeeRuntime<ChooserConfig>, t: Target, payload: Hex) => { bytes: Hex; write: () => Written };
};

/** What a write's reply says. `desk` is 'took' when the reply says the desk's onReport ran, 'unknown' when the reply does not
 *  carry the desk's status (the range is then read back before the run calls it written). */
export type Written = { txHash: Hex; desk: 'took' | 'unknown' };
/** capabilities.blockchain.evm.v1alpha.ReceiverContractExecutionStatus as @chainlink/cre-sdk generates it (client_pb: SUCCESS = 0,
 *  REVERTED = 1). The SDK's root does not export the enum, so its two values are named here; chooser.test.ts holds them to the
 *  SDK's own. */
export const RECEIVER_SUCCESS = 0;
export const RECEIVER_REVERTED = 1;
/** The part of the SDK's WriteReportReply this reads. */
export type WriteReply = { txStatus: TxStatus; receiverContractExecutionStatus?: number; txHash?: Uint8Array; errorMessage?: string };
/** A write is written only when the desk took it. Chainlink's forwarder catches a revert inside the receiver, so the forwarder's
 *  own transaction SUCCEEDS when the desk or the hook refuses the width (the pool's price moved between the read and the write,
 *  AlreadyMoved, the gas limit): on 2026-12-01 a Base write the hook refused came back with a successful transaction. Only the
 *  receiver's status tells the two apart. REVERTED fails the run, naming it; a reply without the status is 'unknown'. */
export const checkWrite = (res: WriteReply): Written => {
  if (res.txStatus !== TxStatus.SUCCESS) throw new Error(res.errorMessage ?? `write status ${res.txStatus}`);
  if (res.receiverContractExecutionStatus === RECEIVER_REVERTED) throw new Error('the desk refused the write');
  if (!res.txHash) throw new Error('write succeeded without a transaction hash');
  return { txHash: bytesToHex(res.txHash), desk: res.receiverContractExecutionStatus === RECEIVER_SUCCESS ? 'took' : 'unknown' };
};

const b64 = (s: string): string => {
  const bytes = new TextEncoder().encode(s);
  const abc = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  let out = '';
  for (let i = 0; i < bytes.length; i += 3) {
    const n = (bytes[i]! << 16) | ((bytes[i + 1] ?? 0) << 8) | (bytes[i + 2] ?? 0);
    out += abc[(n >> 18) & 63]! + abc[(n >> 12) & 63]!;
    out += i + 1 < bytes.length ? abc[(n >> 6) & 63]! : '=';
    out += i + 2 < bytes.length ? abc[n & 63]! : '=';
  }
  return out;
};

export const liveDeps: Deps = {
  rpc: (runtime, t, body) =>
    new TextDecoder().decode(
      new HTTPClient()
        .sendRequest(runtime, { url: t.rpcUrl, method: 'POST', headers: { 'content-type': 'application/json' }, body: b64(body) })
        .result().body,
    ),
  report: (runtime, t, payload) => {
    const report = runtime.reportFromDon(prepareReportRequest(payload)).result();
    return {
      bytes: bytesToHex(report.rawReport()),
      write: () => {
        const network = getNetwork({ chainFamily: 'evm', chainSelectorName: t.chainSelectorName });
        if (!network) throw new Error(`unknown chain ${t.chainSelectorName}`);
        const res = new EVMClient(network.chainSelector.selector)
          .writeReport(runtime.usingTheDons(), { receiver: t.desk, report, gasConfig: { gasLimit: t.gasLimit } })
          .result();
        return checkWrite(res);
      },
    };
  },
};

type Reply = { id: number; result?: unknown; error?: unknown };
const ask = (deps: Deps, runtime: TeeRuntime<ChooserConfig>, t: Target, calls: Array<{ method: string; params: unknown[] }>): Reply[] => {
  const body = JSON.stringify(calls.map((c, id) => ({ jsonrpc: '2.0', id, ...c })));
  const parsed = JSON.parse(deps.rpc(runtime, t, body)) as unknown;
  if (!Array.isArray(parsed)) throw new Error('rpc did not answer every call');
  const replies = (parsed as Reply[]).sort((a, b) => a.id - b.id);
  if (replies.length !== calls.length) throw new Error('rpc did not answer every call');
  return replies;
};
/** A reply that carries no answer: an error, or no hex result. */
const refused = (r: Reply): boolean => Boolean(r.error) || typeof r.result !== 'string';
/** Fails the run naming the first of `names` whose reply carries no answer (the workflow cannot tell what is true). */
const mustAnswer = (replies: Reply[], names: Array<string | null>): void => {
  names.forEach((name, i) => {
    if (name !== null && refused(replies[i]!)) throw new Error(`rpc refused a read (${name})`);
  });
};
const ethCall = (to: Address, data: Hex, gas?: number) => ({
  method: 'eth_call',
  params: [gas === undefined ? { to, data } : { to, data, gas: `0x${gas.toString(16)}` }, 'latest'],
});
/** Price.READ_GAS (src/libraries/Price.sol): the gas the hook gives its price source; a source that needs more is no price. */
export const READ_GAS = 150_000;
/** What a node charges an eth_call before the called code runs: 21000, then 4 per zero byte and 16 per other byte of the
 *  call data. The price is asked with READ_GAS on top, so the source runs with exactly the gas the hook gives it. */
export const intrinsicGas = (data: Hex): number => {
  let g = 21_000;
  for (let i = 2; i < data.length; i += 2) g += data.slice(i, i + 2) === '00' ? 4 : 16;
  return g;
};
/** The JSON-RPC error code of a refused reply, for a hold's log (public, the same whatever the strategy is). */
const errorCode = (r: Reply): string => {
  const e = r.error as { code?: unknown } | undefined;
  if (typeof e?.code === 'number') return `, node error code ${e.code}`;
  return r.error ? ', node error' : '';
};
const word = (data: Hex, i: number): Hex => `0x${data.slice(2 + 64 * i, 2 + 64 * (i + 1))}`;
const int24At = (data: Hex, i: number): number => Number(decodeAbiParameters([{ type: 'int24' }], word(data, i))[0]);

export type Result = { chain: string; verdict: Verdict; why: Why; current: number; width?: number; payload?: Hex; reportBytes?: Hex; txHash?: Hex; written: boolean };

export const makeOnCron =
  (deps: Deps) =>
  (runtime: TeeRuntime<ChooserConfig>, _trigger: unknown): Result[] => {
    const cfg = runtime.config;
    const production = cfg.mode === 'production';
    if (!Array.isArray(cfg.targets) || cfg.targets.length === 0) throw new Error('no network to choose for');
    // every desk is checked before the secret is read: a production run with any desk not an address does nothing
    for (const t of cfg.targets) if (production && !/^0x[0-9a-fA-F]{40}$/.test(t.desk)) throw new Error(`${t.name}: desk is not an address`);
    // PRIVATE from here: the strategy stays in this scope.
    const s = parseStrategy(runtime.getSecrets([{ id: cfg.strategySecretId }]).result()[cfg.strategySecretId]?.value);
    const results: Result[] = [];
    const failed: string[] = [];
    for (const t of cfg.targets) {
      try {
        results.push(chooseOne(deps, runtime, t, s, production));
      } catch (e) {
        failed.push(`${t.name}: ${e instanceof Error ? e.message : String(e)}`);
      }
    }
    if (failed.length) throw new Error(failed.join('; '));
    return results;
  };

const chooseOne = (deps: Deps, runtime: TeeRuntime<ChooserConfig>, t: Target, s: Strategy, production: boolean): Result => {
    const cfg = runtime.config;
    // 1. the chain, the feed's aggregator, the pool's book and bounds (all public; nothing of the strategy in them)
    const id = poolIdOf(t.key);
    const one = ask(deps, runtime, t, [
      { method: 'eth_chainId', params: [] },
      { method: 'eth_blockNumber', params: [] },
      ethCall(t.feed, encodeFunctionData({ abi, functionName: 'aggregator' })),
      ethCall(t.hook, encodeFunctionData({ abi, functionName: 'bookOf', args: [id] })),
      ethCall(t.hook, encodeFunctionData({ abi, functionName: 'settingsOf', args: [id] })),
      ethCall(t.hook, encodeFunctionData({ abi, functionName: 'poolManager' })),
    ]);
    // every read in this batch is needed to build the next one: a refusal fails the run, naming the read
    mustAnswer(one, ['chainId', 'blockNumber', 'aggregator', 'bookOf', 'settingsOf', 'poolManager']);
    if (Number(one[0]!.result) !== t.chainId) throw new Error('rpc is on another chain');
    const head = BigInt(one[1]!.result as string);
    const agg = `0x${(one[2]!.result as Hex).slice(26)}` as Address;
    const book = one[3]!.result as Hex;
    const settings = one[4]!.result as Hex;
    const curator = `0x${word(settings, 0).slice(26)}`.toLowerCase();
    if (production && curator !== t.desk.toLowerCase()) throw new Error('the pool is not curated by this desk');
    const bounds: Bounds = { widthMin: int24At(settings, 5), widthMax: int24At(settings, 6), spacing: t.key.tickSpacing };
    if (bounds.widthMin <= 0 || bounds.widthMax < bounds.widthMin) throw new Error('the pool is not open');
    const range: Range = { lower: int24At(book, 0), upper: int24At(book, 1), movedBlock: BigInt(word(book, 3)) };
    const current = range.upper - range.lower;
    // every hold: one log line with one reason from HOLDS, nothing the strategy computed, nothing written, not a failure
    const hold = (why: Hold, detail?: string): Result => {
      runtime.log(`${t.name}: current width ${current}: hold (${why}${detail ? `: ${detail}` : ''})`);
      return { chain: t.name, verdict: 'hold', why, current, written: false };
    };
    const maxAge = BigInt(word(settings, 3));
    const source = `0x${word(settings, 4).slice(26)}` as Address;
    const feeBase = Number(BigInt(word(settings, 9))); // Store.Settings: word 9 is feeBase (uint24)
    const manager = `0x${(one[5]!.result as Hex).slice(26)}` as Address;
    const state = stateSlotOf(id);

    // 2. the aggregator's newest round, the price the hook centres at, and the pool's own slot0 and in-range liquidity from
    //    the PoolManager (as StateLibrary reads them); then the HISTORY - 1 rounds before it: the same requests for every
    //    strategy
    const priceData = encodeFunctionData({ abi, functionName: 'price', args: [t.key.currency0, t.key.currency1] });
    const two = ask(deps, runtime, t, [
      ethCall(agg, encodeFunctionData({ abi, functionName: 'latestRoundData' })),
      ethCall(source, priceData, READ_GAS + intrinsicGas(priceData)),
      ethCall(manager, encodeFunctionData({ abi, functionName: 'extsload', args: [slotHex(state)] })),
      ethCall(manager, encodeFunctionData({ abi, functionName: 'extsload', args: [slotHex(state + 3n)] })),
    ]);
    const nowS = BigInt(Math.floor(runtime.now().getTime() / 1000));
    // Price.read: a source that reverts, an answer that is not two words, outside v4's prices, from the future or older than
    // maxAge is no price, and so is a source that runs out of the READ_GAS it is given. The hook never reverts on its source,
    // so a refused price read is a hold, never a failed run; its log carries the node's error code (a revert, an out of gas
    // and a node's own fault such as a rate limit all arrive as errors, and the code narrows which it was).
    const priceWords = refused(two[1]!) ? '0x' : (two[1]!.result as Hex);
    const [sqrtRef, updatedAt] =
      priceWords.length === 2 + 128 ? decodeAbiParameters([{ type: 'uint256' }, { type: 'uint256' }], priceWords) : [0n, 0n];
    if (sqrtRef < MIN_SQRT_PRICE || sqrtRef >= MAX_SQRT_PRICE || updatedAt > nowS || nowS - updatedAt > maxAge) {
      return hold('noPrice', `no live price, the hook would refuse a move${errorCode(two[1]!)}`);
    }
    // Curation._near: the pool's own price within moveGap ticks of Chainlink's, or the move reverts PoolPriceOff. Decided
    // before the rule runs, so the hold says nothing about what the strategy wanted. The PoolManager's extsload never
    // reverts: a refusal is the node's, and the workflow cannot tell where the pool's price is.
    mustAnswer(two, [null, null, 'slot0', 'liquidity']);
    const spotTick = slot0Tick(BigInt(two[2]!.result as Hex));
    const liquidity = BigInt(two[3]!.result as Hex) & ((1n << 128n) - 1n);
    const refTick = tickOf(sqrtRef);
    const gap = moveGap(t.key.fee, feeBase);
    if (poolPriceOff(spotTick, refTick, liquidity, gap)) {
      return hold('poolPriceOff', `${Math.abs(spotTick - refTick)} ticks from Chainlink's, the hook allows ${gap}`);
    }
    // the newest round: the feed is the config's own; a refusal leaves the rule nothing to measure, and nothing says why
    mustAnswer(two, ['latestRoundData']);
    const [latestId, latestAnswer] = decodeAbiParameters(
      [{ type: 'uint80' }, { type: 'int256' }, { type: 'uint256' }, { type: 'uint256' }, { type: 'uint80' }],
      two[0]!.result as Hex,
    );
    const ids = Array.from({ length: HISTORY - 1 }, (_, i) => latestId - BigInt(i + 1)).filter((r) => r > 0n);
    // the older rounds are the largest batch, and the one a public node throttles first: a node that refuses the whole batch
    // (a rate limit, an answer that is not a list) leaves the history unread, so hold until it can be read; the next run asks again
    let three: Reply[];
    try {
      three = ask(deps, runtime, t, ids.map((r) => ethCall(agg, encodeFunctionData({ abi, functionName: 'getRoundData', args: [r] }))));
    } catch {
      return hold('shortHistory', 'the node did not answer the older rounds');
    }
    const answers: bigint[] = [latestAnswer];
    for (const r of three) {
      // an older phase, or a node error: stop at the first round with no answer (a cut history holds, below)
      if (r.error || !r.result || r.result === '0x') break;
      answers.push(decodeAbiParameters([{ type: 'uint80' }, { type: 'int256' }], (r.result as Hex).slice(0, 130) as Hex)[1]);
    }
    // a new aggregator (a feed upgrade starts a new phase) can hold a single answer: nothing to measure yet, whatever the
    // strategy is (every strategy needs two), so hold and say so
    if (answers.filter((a) => a > 0n).length < 2) return hold('fewRounds', "fewer than two answers in the feed's aggregator");
    // a node error inside the rounds ends the history early, as an older phase does: a width from a cut history is not the
    // strategy's, so hold until the history is as long as the strategy's long window (the log says only the reason)
    if (answers.filter((a) => a > 0n).length < s.rounds) return hold('shortHistory');

    const p = plan({ answers, refTick, head }, range, s, bounds);
    // a hold logs nothing the strategy computed: no width it would have chosen
    if (p.verdict === 'hold') return hold(p.why);
    const width = p.width;
    runtime.log(`${t.name}: current width ${current}, chosen ${width}: move (${p.why})`);
    const verdict: Verdict = 'move';
    const why = p.why;

    // From here the width is public by design: the report carries it.
    const payload = reportPayload(t.key, width, nowS + BigInt(cfg.deadlineSeconds));
    const rep = deps.report(runtime, t, payload);
    if (!production) {
      runtime.log(`${t.name}: local-simulation: report built, not written`);
      return { chain: t.name, verdict, why, current, width, payload, reportBytes: rep.bytes, written: false };
    }
    const wrote = rep.write();
    if (wrote.desk === 'unknown') {
      // the reply did not say whether the desk took the report: read the range back, and call it written only if it has the width
      const back = ask(deps, runtime, t, [ethCall(t.hook, encodeFunctionData({ abi, functionName: 'bookOf', args: [id] }))]);
      mustAnswer(back, ['bookOf after the write']);
      const after = back[0]!.result as Hex;
      if (int24At(after, 1) - int24At(after, 0) !== width) throw new Error('the desk did not take the write');
    }
    return { chain: t.name, verdict, why, current, width, payload, txHash: wrote.txHash, written: true };
};
