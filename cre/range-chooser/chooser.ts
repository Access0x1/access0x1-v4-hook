// Mandate range chooser (Chainlink CRE, handlerInTee). DEPLOYED 2026-12-01 (README.md); desks live on Ethereum and Base.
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
// price, one move per block, the pool's price is brought near Chainlink's before it moves (Mandate's maxDeviation).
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
]);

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

/** Chainlink's tick from the hook's price source (sqrtPriceX96 of currency1 per currency0), rounded down. */
export const tickOf = (sqrtPriceX96: bigint): number => Math.floor((2 * Math.log(Number(sqrtPriceX96) / 2 ** 96)) / Math.log(1.0001));

export type Market = { answers: readonly bigint[]; refTick: number; head: bigint };
export type Range = { lower: number; upper: number; movedBlock: bigint };
export type Why = 'cooldown' | 'spike' | 'width' | 'recentre' | 'steady' | 'noPrice';
export type Plan = { verdict: Verdict; why: Why; width: number };
export type Verdict = 'hold' | 'move';

/** The rule, pure: the four steps of the header, in order. */
export const plan = (m: Market, r: Range, s: Strategy, b: Bounds): Plan => {
  const current = r.upper - r.lower;
  const hold = (why: Why): Plan => ({ verdict: 'hold', why, width: current });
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
  report: (runtime: TeeRuntime<ChooserConfig>, t: Target, payload: Hex) => { bytes: Hex; write: () => Hex };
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
        if (res.txStatus !== TxStatus.SUCCESS) throw new Error(res.errorMessage ?? `write status ${res.txStatus}`);
        if (!res.txHash) throw new Error('write succeeded without a transaction hash');
        return bytesToHex(res.txHash);
      },
    };
  },
};

type Reply = { id: number; result?: unknown; error?: unknown };
const ask = (deps: Deps, runtime: TeeRuntime<ChooserConfig>, t: Target, calls: Array<{ method: string; params: unknown[] }>): Reply[] => {
  const body = JSON.stringify(calls.map((c, id) => ({ jsonrpc: '2.0', id, ...c })));
  const replies = (JSON.parse(deps.rpc(runtime, t, body)) as Reply[]).sort((a, b) => a.id - b.id);
  if (replies.length !== calls.length) throw new Error('rpc did not answer every call');
  return replies;
};
const ethCall = (to: Address, data: Hex) => ({ method: 'eth_call', params: [{ to, data }, 'latest'] });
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
    ]);
    if (one.some((r) => r.error)) throw new Error('rpc refused a read');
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
    const maxAge = BigInt(word(settings, 3));
    const source = `0x${word(settings, 4).slice(26)}` as Address;

    // 2. the aggregator's newest round and the price the hook centres at, then the HISTORY - 1 rounds before it: the same
    //    requests for every strategy
    const two = ask(deps, runtime, t, [
      ethCall(agg, encodeFunctionData({ abi, functionName: 'latestRoundData' })),
      ethCall(source, encodeFunctionData({ abi, functionName: 'price', args: [t.key.currency0, t.key.currency1] })),
    ]);
    if (two.some((r) => r.error)) throw new Error('rpc refused a read');
    const [sqrtRef, updatedAt] = decodeAbiParameters([{ type: 'uint160' }, { type: 'uint256' }], two[1]!.result as Hex);
    const nowS = BigInt(Math.floor(runtime.now().getTime() / 1000));
    if (updatedAt > nowS || nowS - updatedAt > maxAge) {
      runtime.log(`${t.name}: current width ${current}: hold (no live price; the hook would refuse a move)`);
      return { chain: t.name, verdict: 'hold', why: 'noPrice', current, written: false };
    }
    const [latestId, latestAnswer] = decodeAbiParameters(
      [{ type: 'uint80' }, { type: 'int256' }, { type: 'uint256' }, { type: 'uint256' }, { type: 'uint80' }],
      two[0]!.result as Hex,
    );
    const ids = Array.from({ length: HISTORY - 1 }, (_, i) => latestId - BigInt(i + 1)).filter((r) => r > 0n);
    const three = ask(deps, runtime, t, ids.map((r) => ethCall(agg, encodeFunctionData({ abi, functionName: 'getRoundData', args: [r] }))));
    const answers: bigint[] = [latestAnswer];
    for (const r of three) {
      if (r.error || !r.result || r.result === '0x') break; // an older phase: stop at the first round the aggregator does not hold
      answers.push(decodeAbiParameters([{ type: 'uint80' }, { type: 'int256' }], (r.result as Hex).slice(0, 130) as Hex)[1]);
    }

    const p = plan({ answers, refTick: tickOf(sqrtRef), head }, range, s, bounds);
    // a hold logs nothing the strategy computed: no width it would have chosen
    if (p.verdict === 'hold') {
      runtime.log(`${t.name}: current width ${current}: hold (${p.why})`);
      return { chain: t.name, verdict: 'hold', why: p.why, current, written: false };
    }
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
    return { chain: t.name, verdict, why, current, width, payload, txHash: rep.write(), written: true };
};
