// The range chooser without the CRE host: the strategy's math, the four steps of its rule (Arrakis Flagship's published
// rules: cooldown, spike guard, sustained width, re-centre), and the leak boundary (the real handler with a
// fake TeeRuntime and a fake node that records every request).
import { describe, expect, test } from 'bun:test';
import { decodeAbiParameters, encodeAbiParameters, type Address, type Hex } from 'viem';
import { TxStatus } from '@chainlink/cre-sdk';
// the generated enum, by path: the SDK's root does not export it, and chooser.ts's two constants are held to it below
import { ReceiverContractExecutionStatus } from './node_modules/@chainlink/cre-sdk/dist/generated/capabilities/blockchain/evm/v1alpha/client_pb.js';
import {
  HISTORY,
  HOLDS,
  READ_GAS,
  RECEIVER_REVERTED,
  RECEIVER_SUCCESS,
  checkWrite,
  makeOnCron,
  moveGap,
  parseStrategy,
  plan,
  poolIdOf,
  poolPriceOff,
  slot0Tick,
  sqrtAtTick,
  stateSlotOf,
  reportPayload,
  sustained,
  tickOf,
  widthFor,
  type ChooserConfig,
  type Deps,
  type Hold,
  type Result,
  type Target,
  type PoolKey,
  type Strategy,
} from './chooser';

const KEY: PoolKey = {
  currency0: '0x0000000000000000000000000000000000000000',
  currency1: '0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913',
  fee: 8_388_608,
  tickSpacing: 10,
  hooks: '0x0e35514B94E46FBd75Db57606173f72B3E0628c8',
};
const DESK = '0x00000000000000000000000000000000000De5c0' as Address;
const AGG = '0x05c84a58FE042275b37db038bAAcD15F410c7bB0' as Address;
const NOW = 1_800_000_000;
const bounds = { widthMin: 600, widthMax: 6000, spacing: 10 };

const target = (desk: string = DESK, name = 'base', chainId = 8453): Target => ({
  name,
  rpcUrl: 'http://127.0.0.1:1',
  chainId,
  chainSelectorName: chainId === 1 ? 'ethereum-mainnet' : 'ethereum-mainnet-base-1',
  feed: '0x50015f8b17fb2C290Dde41fDc246ed0dcEE93a8b',
  hook: KEY.hooks,
  desk,
  key: KEY,
  gasLimit: '600000',
});
const cfg = (mode: ChooserConfig['mode'], desk: string = DESK, targets: Target[] = [target(desk)]): ChooserConfig => ({
  mode,
  schedule: '0 */10 * * * *',
  deadlineSeconds: 600,
  strategySecretId: 'RANGE_STRATEGY',
  targets,
});

// Distinctive secret values, so a leak is findable as text.
const SECRET: Strategy = {
  rounds: 17,
  shortRounds: 6,
  multiplierBps: 31_337,
  minChangeTicks: 777,
  cooldownBlocks: 4_321,
  spikeBps: 1_234,
  recentreBps: 5_555,
};
const OTHER: Strategy = { rounds: 5, shortRounds: 3, multiplierBps: 48_211, minChangeTicks: 3, cooldownBlocks: 0, spikeBps: 0, recentreBps: 10_000 };
/** No guard, no re-centre: only the width step speaks. */
const PLAIN: Strategy = { rounds: 17, shortRounds: 17, multiplierBps: 31_337, minChangeTicks: 777, cooldownBlocks: 0, spikeBps: 0, recentreBps: 10_000 };

const HEAD = 30_000_000n;
const sqrtAt = (tick: number): bigint => BigInt(Math.round(Math.sqrt(1.0001 ** tick) * 2 ** 96));

const words = (vals: bigint[], total: number): Hex =>
  encodeAbiParameters(
    Array.from({ length: total }, () => ({ type: 'int256' })),
    Array.from({ length: total }, (_, i) => vals[i] ?? 0n),
  );

type Fixture = {
  chainId?: number;
  lower: number;
  upper: number;
  movedBlock?: bigint;
  refTick?: number;
  updatedAt?: number;
  curator?: Address;
  answers: bigint[];
  /** the pool's own tick in the PoolManager's slot0 (default: Chainlink's tick) */
  poolTick?: number;
  /** the PoolManager's in-range liquidity for the pool (default 1) */
  liquidity?: bigint;
  /** settings.feeBase in pips (default 500: a 10 tick move gap) */
  feeBase?: number;
  /** the price source's sqrtPriceX96, in place of the one at refTick */
  sqrtRef?: bigint;
  /** reads the node refuses with a JSON-RPC error, by name: chainId, blockNumber, aggregator, bookOf, settingsOf, poolManager,
   *  price, slot0, liquidity, latestRoundData */
  refuse?: string[];
  /** the pool key the node holds state for (default KEY) */
  key?: PoolKey;
  /** the gas the price source needs; the node answers out of gas when the call gives it less (default: any) */
  priceGas?: number;
  /** getRoundData ids the node refuses with an error (a rate limit), as if inside the aggregator's phase */
  refuseRounds?: number[];
  /** the range every bookOf read AFTER the first returns (what the hook holds once a write has landed); default: unchanged */
  after?: { lower: number; upper: number };
  /** the read-back of the book after a write is refused by the node */
  refuseBookAfter?: boolean;
  /** the node answers the batch of older rounds with something that is not a list (a rate limit) */
  throttleRounds?: boolean;
};
/** The gas a node charges an eth_call before the called code runs (21000, 4 per zero byte, 16 per other byte), counted here
 *  on its own so a fault in the workflow's count is caught. */
const callCost = (data: string): number => {
  let g = 21_000;
  for (const b of data.slice(2).match(/../g) ?? []) g += b === '00' ? 4 : 16;
  return g;
};
const MANAGER = '0x000000000004444c5dc75cB358380D2e3dE08A90' as Address;
/** slot0 as the PoolManager packs it: lpFee | protocolFee | tick (24 bits) | sqrtPriceX96 (160 bits). */
const slot0Word = (tick: number): Hex =>
  `0x${((8_388_608n << 208n) | (BigInt.asUintN(24, BigInt(tick)) << 160n) | sqrtAtTick(tick)).toString(16).padStart(64, '0')}`;
/** A fake node: the pool's book and settings, the price source, the feed's aggregator and `answers` (newest first), the
 *  PoolManager's slot0 and liquidity for the pool. Records every request. */
const node = (o: Fixture) => {
  const seen: string[] = [];
  let bookReads = 0;
  const rpc: Deps['rpc'] = (_rt, _t, body) => {
    seen.push(body);
    const calls = JSON.parse(body) as Array<{ id: number; method: string; params: [{ to: string; data: string; gas?: string }, string] }>;
    if (o.throttleRounds && calls.every((c) => c.method === 'eth_call' && c.params[0].data.startsWith('0x9a6fc8f5')))
      return JSON.stringify({ jsonrpc: '2.0', error: { code: -32007, message: 'over rate limit' } });
    const NAMES: Record<string, string> = {
      '0x245a7bfc': 'aggregator',
      '0xc75fefc3': 'bookOf',
      '0x1387b708': 'settingsOf',
      '0x2b00490d': 'price',
      '0xdc4c90d3': 'poolManager',
      '0xfeaf968c': 'latestRoundData',
    };
    const nameOf = (c: (typeof calls)[number]): string => {
      if (c.method !== 'eth_call') return c.method.replace('eth_', '');
      const sel = c.params[0].data.slice(0, 10);
      if (sel === '0x1e2eaeaf') return BigInt(`0x${c.params[0].data.slice(10)}`) === stateSlotOf(poolIdOf(o.key ?? KEY)) ? 'slot0' : 'liquidity';
      return NAMES[sel] ?? sel;
    };
    return JSON.stringify(
      calls.map((c) => {
        if (o.refuse?.includes(nameOf(c))) return { jsonrpc: '2.0', id: c.id, error: { code: 3, message: 'execution reverted' } };
        if (c.method === 'eth_chainId') return { jsonrpc: '2.0', id: c.id, result: `0x${(o.chainId ?? 8453).toString(16)}` };
        if (c.method === 'eth_blockNumber') return { jsonrpc: '2.0', id: c.id, result: `0x${HEAD.toString(16)}` };
        const sel = c.params[0].data.slice(0, 10);
        const curator = BigInt(o.curator ?? DESK);
        if (sel === '0x245a7bfc') return { id: c.id, result: words([BigInt(AGG)], 1) }; // aggregator()
        if (sel === '0xc75fefc3') {
          // bookOf: the first read is the run's own; a later one is the read-back after a write
          bookReads += 1;
          if (bookReads > 1 && o.refuseBookAfter) return { id: c.id, error: { code: -32005, message: 'rate limited' } };
          const b = bookReads > 1 && o.after ? o.after : { lower: o.lower, upper: o.upper };
          return { id: c.id, result: words([BigInt(b.lower), BigInt(b.upper), 0n, o.movedBlock ?? 0n], 19) };
        }
        if (sel === '0x1387b708')
          return { id: c.id, result: words([curator, 0n, 0n, 3600n, BigInt(SOURCE), 600n, 6000n, 0n, 0n, BigInt(o.feeBase ?? 500)], 26) }; // settingsOf
        if (sel === '0x2b00490d') {
          // the source runs with what the call gives it after the node's own charge (no gas field: the node's large default)
          const gas = c.params[0].gas;
          const given = gas === undefined ? Number.MAX_SAFE_INTEGER : Number(BigInt(gas)) - callCost(c.params[0].data);
          if (o.priceGas !== undefined && given < o.priceGas) return { id: c.id, error: { code: -32000, message: 'out of gas' } };
          const mid = o.refTick ?? (o.lower + o.upper) / 2;
          return { id: c.id, result: words([o.sqrtRef ?? sqrtAt(mid + 0.5), BigInt(o.updatedAt ?? NOW - 10)], 2) }; // price(currency0, currency1)
        }
        if (sel === '0xdc4c90d3') return { id: c.id, result: words([BigInt(MANAGER)], 1) }; // poolManager()
        if (sel === '0x1e2eaeaf') {
          // extsload(bytes32): the pool's slot0, or its liquidity (slot0 + 3), and nothing else
          if (c.params[0].to.toLowerCase() !== MANAGER.toLowerCase()) return { id: c.id, error: { message: 'extsload asked of another contract' } };
          const slot = BigInt(`0x${c.params[0].data.slice(10)}`);
          const state = stateSlotOf(poolIdOf(o.key ?? KEY));
          if (slot === state) return { id: c.id, result: slot0Word(o.poolTick ?? Math.floor(o.refTick ?? (o.lower + o.upper) / 2)) };
          if (slot === state + 3n) return { id: c.id, result: words([o.liquidity ?? 1n], 1) };
          return { id: c.id, error: { message: 'extsload of another slot' } };
        }
        if (sel === '0xfeaf968c') return { id: c.id, result: words([100n, o.answers[0]!, 0n, 0n, 100n], 5) }; // latestRoundData
        if (sel === '0x9a6fc8f5') {
          const r = Number(BigInt(`0x${c.params[0].data.slice(10)}`));
          if (o.refuseRounds?.includes(r)) return { id: c.id, error: { code: -32005, message: 'rate limited' } };
          const a = o.answers[100 - r];
          return a === undefined ? { id: c.id, error: { message: 'no data' } } : { id: c.id, result: words([BigInt(r), a, 0n, 0n, BigInt(r)], 5) };
        }
        return { id: c.id, error: { message: `not in the fixture ${sel}` } };
      }),
    );
  };
  return { rpc, seen };
};
const SOURCE = '0x000000000000000000000000000000000050c4ce' as Address;

const runtime = (config: ChooserConfig, strategy: Strategy | string | undefined, logs: string[]) =>
  ({
    config,
    now: () => new Date(NOW * 1000),
    log: (m: string) => logs.push(m),
    getSecrets: () => ({
      result: () =>
        strategy === undefined ? {} : { RANGE_STRATEGY: { value: typeof strategy === 'string' ? strategy : JSON.stringify(strategy) } },
    }),
  }) as never;

const writes: Hex[] = [];
const HASH = '0x1111111111111111111111111111111111111111111111111111111111111111' as Hex;
/** A report whose write lands and says what the desk did: 'took' (the reply's status), 'unknown' (no status in the reply), or
 *  'refused' (checkWrite throws, as it does on REVERTED). */
const reportThat = (desk: 'took' | 'unknown' | 'refused'): Deps['report'] => (_rt, _t, payload) => ({
  bytes: `0xfeed${payload.slice(2)}` as Hex,
  write: () => {
    writes.push(payload);
    if (desk === 'refused') return checkWrite({ txStatus: TxStatus.SUCCESS, receiverContractExecutionStatus: RECEIVER_REVERTED, txHash: new Uint8Array(32).fill(0x11) });
    return { txHash: HASH, desk };
  },
});
const fakeReport: Deps['report'] = reportThat('took');

/** Every text form a secret setting could take in a log, a result or a request: the number, and the number as an ABI word.
 *  A setting left at its off value (0, or 10000 for the re-centre) says nothing and is not searched for. */
const forms = (s: Strategy): string[] =>
  [s.multiplierBps, s.minChangeTicks, s.cooldownBlocks, s.spikeBps, s.recentreBps]
    .filter((n) => n !== 0 && n !== 10_000)
    .flatMap((n) => [String(n), n.toString(16).padStart(64, '0')]);
const leaks = (s: Strategy, haystack: string): string[] => forms(s).filter((f) => haystack.includes(f));

// prices newest first: 16 steps of 360000000 on 300000000000 over the first 17 answers (192 bps), flat after
const answers = Array.from({ length: HISTORY }, (_, i) => (i < 17 ? 300_000_000_000n + BigInt(i) * 360_000_000n : 318_000_000_000n));
const flat = (n: number, v = 300_000_000_000n) => Array.from({ length: n }, () => v);

describe('widthFor', () => {
  test('the travel in basis points times the multiplier, up to the spacing, inside the bounds', () => {
    // 200 bps of travel x 3.0 = 600 -> 600
    expect(widthFor([100_000n, 102_000n], 2, 30_000, bounds)).toBe(600);
    // 200 bps x 3.05 = 610 -> 610; x 3.051 = 610.2 -> 620 (rounded UP to spacing 10)
    expect(widthFor([100_000n, 102_000n], 2, 30_500, bounds)).toBe(610);
    expect(widthFor([100_000n, 102_000n], 2, 30_510, bounds)).toBe(620);
  });
  test('held inside the pool bounds', () => {
    expect(widthFor([100_000n, 100_001n], 2, 10_000, bounds)).toBe(600);
    expect(widthFor([100_000n, 200_000n], 2, 10_000, bounds)).toBe(6000);
  });
  test('uses only the newest `rounds` answers', () => {
    expect(widthFor([100_000n, 100_000n, 150_000n], 2, 10_000, bounds)).toBe(600);
    expect(widthFor([100_000n, 100_000n, 150_000n], 3, 10_000, bounds)).toBe(5000);
  });
  test('refuses to choose from fewer than two rounds', () => {
    expect(() => widthFor([100_000n], 2, 10_000, bounds)).toThrow('not enough rounds');
  });
});

describe('the rule, step by step', () => {
  const range = { lower: -202800, upper: -201600, movedBlock: 0n }; // width 1200, centre -202200
  const m = (a: bigint[], refTick = -202200, head = HEAD) => ({ answers: a, refTick, head });

  test('sustained: wider only when both windows want wider, narrower only when both want narrower', () => {
    expect(sustained(1200, 1800, 1500)).toBe(1500);
    expect(sustained(1200, 900, 700)).toBe(900);
    expect(sustained(1200, 1800, 700)).toBe(1200);
    expect(sustained(1200, 1200, 2000)).toBe(1200);
  });

  test('3 width: a burst in the short window alone, or a calm short window under a moving long one, moves nothing', () => {
    // long window: 6% of travel (x3 = 1800); short window flat (600): they disagree
    const calmNow = [...flat(6), 318_000_000_000n, ...flat(10)];
    const s = { ...PLAIN, rounds: 17, shortRounds: 6, multiplierBps: 30_000, minChangeTicks: 10 };
    expect(plan(m(calmNow), range, s, bounds)).toEqual({ verdict: 'hold', why: 'steady', width: 1200 });
    // both windows travel: short 5% (1500), long 6% (1800): the narrower of the two
    const moving = [300_000_000_000n, ...flat(4), 315_000_000_000n, ...flat(10, 318_000_000_000n), 300_000_000_000n];
    expect(plan(m(moving), range, s, bounds)).toEqual({ verdict: 'move', why: 'width', width: 1500 });
    // below the threshold: no move
    expect(plan(m(moving), range, { ...s, minChangeTicks: 301 }, bounds).verdict).toBe('hold');
  });

  test('1 cooldown: inside it nothing moves, whatever the other steps say; a range never moved is not cooling', () => {
    const moving = [300_000_000_000n, ...flat(4), 315_000_000_000n, ...flat(11, 318_000_000_000n)];
    const s = { ...PLAIN, shortRounds: 6, multiplierBps: 30_000, minChangeTicks: 10, cooldownBlocks: 100 };
    expect(plan(m(moving), { ...range, movedBlock: HEAD - 99n }, s, bounds)).toEqual({ verdict: 'hold', why: 'cooldown', width: 1200 });
    expect(plan(m(moving), { ...range, movedBlock: HEAD - 100n }, s, bounds).verdict).toBe('move');
    expect(plan(m(moving), { ...range, movedBlock: 0n }, s, bounds).verdict).toBe('move');
  });

  test('2 spike: the newest answer far from the window mean holds everything, re-centring included', () => {
    const spike = [330_000_000_000n, ...flat(16)]; // about 9.4% above the mean of 17
    const s = { ...PLAIN, spikeBps: 500, recentreBps: 1 };
    expect(plan(m(spike, -201000), range, s, bounds)).toEqual({ verdict: 'hold', why: 'spike', width: 1200 });
    expect(plan(m(spike, -201000), range, { ...s, spikeBps: 1000 }, bounds).verdict).toBe('move'); // under 10%: not a spike
  });

  test('4 re-centre: the same width once the price is past the threshold, measured in half widths', () => {
    const s = { ...PLAIN, recentreBps: 5_000 };
    // centre -202200, half width 600: 300 ticks off is the threshold
    expect(plan(m(flat(17), -202200 + 299), range, s, bounds)).toEqual({ verdict: 'hold', why: 'steady', width: 1200 });
    expect(plan(m(flat(17), -202200 + 300), range, s, bounds)).toEqual({ verdict: 'move', why: 'recentre', width: 1200 });
    expect(plan(m(flat(17), -202200 - 300), range, s, bounds)).toEqual({ verdict: 'move', why: 'recentre', width: 1200 });
    // 10000: leave it to the hook (it re-centres when the price leaves the range)
    expect(plan(m(flat(17), -202200 + 900), range, { ...s, recentreBps: 10_000 }, bounds).verdict).toBe('hold');
  });

  test("tickOf reads the hook's price source to the tick", () => {
    for (const t of [-202200, -201601, 0, 1, 195000]) expect(tickOf(sqrtAt(t + 0.5))).toBe(t);
  });

  test('a missing or malformed strategy fails closed', () => {
    expect(() => parseStrategy(undefined)).toThrow('vault secret missing');
    expect(() => parseStrategy(JSON.stringify({ ...SECRET, rounds: 1 }))).toThrow('malformed');
    expect(() => parseStrategy(JSON.stringify({ ...SECRET, rounds: HISTORY + 1 }))).toThrow('malformed');
    expect(() => parseStrategy(JSON.stringify({ ...SECRET, shortRounds: SECRET.rounds + 1 }))).toThrow('malformed');
    expect(() => parseStrategy(JSON.stringify({ ...SECRET, recentreBps: 0 }))).toThrow('malformed');
    expect(() => parseStrategy(JSON.stringify({ ...SECRET, spikeBps: 10_001 }))).toThrow('malformed');
    const { cooldownBlocks: _, ...noCooldown } = SECRET;
    expect(() => parseStrategy(JSON.stringify(noCooldown))).toThrow('malformed');
    expect(parseStrategy(JSON.stringify(SECRET))).toEqual(SECRET);
  });
});

describe('the handler', () => {
  test('hold: no width, no payload, and no secret in a log, the result or a request', () => {
    // cooling: moved 10 blocks ago, SECRET waits 4321
    const n = node({ lower: -202500, upper: -199500, movedBlock: HEAD - 10n, answers });
    const logs: string[] = [];
    const out = makeOnCron({ rpc: n.rpc, report: fakeReport })(runtime(cfg('production'), SECRET, logs), {})[0]!;
    expect(out).toMatchObject({ verdict: 'hold', why: 'cooldown', current: 3000, written: false });
    expect(out.width).toBeUndefined();
    expect(out.payload).toBeUndefined();
    const all = `${logs.join('\n')}\n${JSON.stringify(out)}\n${n.seen.join('\n')}`;
    expect(leaks(SECRET, all)).toEqual([]);
  });

  test('the requests are the same bytes whatever the strategy is', () => {
    const a = node({ lower: -202500, upper: -201300, answers });
    const b = node({ lower: -202500, upper: -201300, answers });
    makeOnCron({ rpc: a.rpc, report: fakeReport })(runtime(cfg('local-simulation'), SECRET, []), {});
    makeOnCron({ rpc: b.rpc, report: fakeReport })(runtime(cfg('local-simulation'), OTHER, []), {});
    expect(a.seen.length).toBe(3);
    expect(a.seen).toEqual(b.seen);
    // and the pool asked about is the one in the config, the price the one the hook reads
    expect(a.seen[0]).toContain(poolIdOf(KEY).slice(2));
    expect(a.seen[1]).toContain(SOURCE.slice(2).toLowerCase());
    expect(leaks(SECRET, a.seen.join('\n'))).toEqual([]);
  });

  test('move, production: writes the report the desk decodes, once, and returns its hash', () => {
    writes.length = 0;
    const n = node({ lower: -202500, upper: -201900, answers }); // current 600
    const logs: string[] = [];
    const out = makeOnCron({ rpc: n.rpc, report: fakeReport })(runtime(cfg('production'), PLAIN, logs), {})[0]!;
    // 17 newest answers travel 16 x 360000000 on 300000000000 = 192 bps; x 3.1337 = 601.67 -> 610
    expect(out).toMatchObject({ verdict: 'hold', why: 'steady', current: 600 }); // 610 - 600 < 777
    const s = { ...PLAIN, multiplierBps: 200_000 };
    const moved = makeOnCron({ rpc: n.rpc, report: fakeReport })(runtime(cfg('production'), s, logs), {})[0]!;
    expect(moved).toMatchObject({ verdict: 'move', why: 'width', width: 3840, written: true }); // 192 x 20 = 3840
    expect(moved.txHash).toMatch(/^0x1{64}$/);
    expect(writes.length).toBe(1);
    const [k, w, d] = decodeAbiParameters(
      [
        { type: 'tuple', components: [{ type: 'address' }, { type: 'address' }, { type: 'uint24' }, { type: 'int24' }, { type: 'address' }] },
        { type: 'int24' },
        { type: 'uint256' },
      ],
      writes[0]!,
    );
    expect(Object.values(k)).toEqual([KEY.currency0, KEY.currency1, KEY.fee, KEY.tickSpacing, KEY.hooks]);
    expect(w).toBe(3840);
    expect(d).toBe(BigInt(NOW + 600));
    expect(leaks(s, logs.join('\n'))).toEqual([]);
  });

  test('move, re-centre: the same width, written when the price has drifted', () => {
    writes.length = 0;
    const n = node({ lower: -202500, upper: -201900, refTick: -201950, answers }); // centre -202200, 250 of 300 off
    const out = makeOnCron({ rpc: n.rpc, report: fakeReport })(runtime(cfg('production'), { ...PLAIN, recentreBps: 8_000 }, []), {})[0]!;
    expect(out).toMatchObject({ verdict: 'move', why: 'recentre', width: 600, written: true });
    expect(writes).toEqual([reportPayload(KEY, 600, BigInt(NOW + 600))]);
  });

  test('a write is written only when the desk took it: the reply is checked, never the transaction alone', () => {
    const hash = new Uint8Array(32).fill(0x11);
    // the SDK's own enum values, so the two constants cannot drift from it
    expect([RECEIVER_SUCCESS, RECEIVER_REVERTED]).toEqual([ReceiverContractExecutionStatus.SUCCESS, ReceiverContractExecutionStatus.REVERTED]);
    expect(checkWrite({ txStatus: TxStatus.SUCCESS, receiverContractExecutionStatus: RECEIVER_SUCCESS, txHash: hash })).toEqual({ txHash: HASH, desk: 'took' });
    // the forwarder's transaction succeeded and the desk (or the hook behind it) refused: not written
    expect(() => checkWrite({ txStatus: TxStatus.SUCCESS, receiverContractExecutionStatus: RECEIVER_REVERTED, txHash: hash })).toThrow('the desk refused the write');
    // a reply that does not say: unknown, to be read back from the hook
    expect(checkWrite({ txStatus: TxStatus.SUCCESS, txHash: hash })).toEqual({ txHash: HASH, desk: 'unknown' });
    expect(() => checkWrite({ txStatus: TxStatus.REVERTED, errorMessage: 'boom' })).toThrow('boom');
    expect(() => checkWrite({ txStatus: TxStatus.FATAL })).toThrow('write status');
    expect(() => checkWrite({ txStatus: TxStatus.SUCCESS, receiverContractExecutionStatus: RECEIVER_SUCCESS })).toThrow('without a transaction hash');
  });

  test('a write the desk refuses fails the run naming the network, and is never reported as written', () => {
    writes.length = 0;
    const n = node({ lower: -202500, upper: -201900, answers });
    const s = { ...PLAIN, multiplierBps: 200_000 };
    expect(() => makeOnCron({ rpc: n.rpc, report: reportThat('refused') })(runtime(cfg('production'), s, []), {})).toThrow('base: the desk refused the write');
    expect(writes.length).toBe(1);
  });

  test("a reply without the desk's status is read back: written only when the range has the chosen width", () => {
    const s = { ...PLAIN, multiplierBps: 200_000 }; // chooses 3840, as above
    // the range now has the width: written, after one more read (bookOf) that follows the write
    writes.length = 0;
    const took = node({ lower: -202500, upper: -201900, answers, after: { lower: -204120, upper: -200280 } });
    const out = makeOnCron({ rpc: took.rpc, report: reportThat('unknown') })(runtime(cfg('production'), s, []), {})[0]!;
    expect(out).toMatchObject({ verdict: 'move', width: 3840, written: true, txHash: HASH });
    expect(took.seen.length).toBe(4);
    // the range did not change: the desk did not take it, and the run fails
    const kept = node({ lower: -202500, upper: -201900, answers });
    expect(() => makeOnCron({ rpc: kept.rpc, report: reportThat('unknown') })(runtime(cfg('production'), s, []), {})).toThrow('the desk did not take the write');
    // the read-back itself is refused: the run fails naming the read, never "written"
    const blind = node({ lower: -202500, upper: -201900, answers, refuseBookAfter: true });
    expect(() => makeOnCron({ rpc: blind.rpc, report: reportThat('unknown') })(runtime(cfg('production'), s, []), {})).toThrow('bookOf after the write');
    // a reply that says the desk took it needs no read-back
    const said = node({ lower: -202500, upper: -201900, answers });
    makeOnCron({ rpc: said.rpc, report: reportThat('took') })(runtime(cfg('production'), s, []), {});
    expect(said.seen.length).toBe(3);
  });

  test('a node that refuses the whole batch of older rounds is a hold, not a failed run: the next run asks again', () => {
    writes.length = 0;
    const s = { ...PLAIN, multiplierBps: 200_000 }; // would move to 3840 with the history
    const n = node({ lower: -202500, upper: -201900, answers, throttleRounds: true });
    const logs: string[] = [];
    const out = makeOnCron({ rpc: n.rpc, report: fakeReport })(runtime(cfg('production'), s, logs), {})[0]!;
    expect(out).toMatchObject({ verdict: 'hold', why: 'shortHistory', written: false });
    expect(logs).toEqual(['base: current width 600: hold (shortHistory: the node did not answer the older rounds)']);
    expect(writes.length).toBe(0);
    expect(n.seen.length).toBe(3);
    // the same pool with a node that answers moves
    const well = node({ lower: -202500, upper: -201900, answers });
    expect(makeOnCron({ rpc: well.rpc, report: fakeReport })(runtime(cfg('production'), s, []), {})[0]).toMatchObject({ verdict: 'move', width: 3840 });
  });

  test("a stale price holds: the hook would refuse the move, so nothing is written", () => {
    writes.length = 0;
    const n = node({ lower: -202500, upper: -201900, updatedAt: NOW - 3601, answers });
    const out = makeOnCron({ rpc: n.rpc, report: fakeReport })(runtime(cfg('production'), { ...PLAIN, multiplierBps: 200_000 }, []), {})[0]!;
    expect(out).toMatchObject({ verdict: 'hold', why: 'noPrice', written: false });
    expect(writes.length).toBe(0);
  });

  test('local-simulation builds the report and writes nothing', () => {
    writes.length = 0;
    const n = node({ lower: -202500, upper: -201900, answers });
    const out = makeOnCron({ rpc: n.rpc, report: fakeReport })(runtime(cfg('local-simulation'), { ...PLAIN, multiplierBps: 200_000 }, []), {})[0]!;
    expect(out.verdict).toBe('move');
    expect(out.written).toBe(false);
    expect(out.payload).toBe(reportPayload(KEY, 3840, BigInt(NOW + 600)));
    expect(writes.length).toBe(0);
  });

  test('production fails closed: no desk address, or a pool curated by someone else', () => {
    const n = node({ lower: -202500, upper: -201900, answers });
    expect(() => makeOnCron({ rpc: n.rpc, report: fakeReport })(runtime(cfg('production', 'REPLACE'), SECRET, []), {})).toThrow('desk is not an address');
    const m = node({ lower: -202500, upper: -201900, answers, curator: '0x000000000000000000000000000000000000dEaD' });
    expect(() => makeOnCron({ rpc: m.rpc, report: fakeReport })(runtime(cfg('production'), SECRET, []), {})).toThrow('not curated by this desk');
    expect(() => makeOnCron({ rpc: n.rpc, report: fakeReport })(runtime(cfg('production'), undefined, []), {})).toThrow('vault secret missing');
  });

  test('two networks in one run: each desk gets its own pool\'s width; one failing does not stop the other', () => {
    writes.length = 0;
    const eth = node({ chainId: 1, lower: -202500, upper: -201900, answers });
    const base = node({ lower: -202500, upper: -201900, answers });
    const both = cfg('production', DESK, [target(DESK, 'ethereum', 1), target(DESK, 'base', 8453)]);
    const rpc: Deps['rpc'] = (rt, t, body) => (t.chainId === 1 ? eth : base).rpc(rt, t, body);
    const out = makeOnCron({ rpc, report: fakeReport })(runtime(both, { ...PLAIN, multiplierBps: 200_000 }, []), {});
    expect(out.map((r) => [r.chain, r.verdict, r.width, r.written])).toEqual([
      ['ethereum', 'move', 3840, true],
      ['base', 'move', 3840, true],
    ]);
    expect(writes.length).toBe(2);
    expect(eth.seen.length).toBe(3);
    expect(base.seen.length).toBe(3);
    // Ethereum's node answers for another chain: Base is still chosen and written, then the run fails naming Ethereum
    writes.length = 0;
    const wrong = node({ chainId: 10, lower: -202500, upper: -201900, answers });
    const rpc2: Deps['rpc'] = (rt, t, body) => (t.chainId === 1 ? wrong : base).rpc(rt, t, body);
    const logs: string[] = [];
    expect(() => makeOnCron({ rpc: rpc2, report: fakeReport })(runtime(both, { ...PLAIN, multiplierBps: 200_000 }, logs), {})).toThrow(
      'ethereum: rpc is on another chain',
    );
    expect(writes.length).toBe(1);
    expect(logs.some((l) => l.startsWith('base: current width 600, chosen 3840'))).toBe(true);
    // a desk that is not an address on any network stops the whole run before the secret is read
    expect(() =>
      makeOnCron({ rpc, report: fakeReport })(runtime(cfg('production', DESK, [target(DESK, 'ethereum', 1), target('REPLACE')]), undefined, []), {}),
    ).toThrow('base: desk is not an address');
    expect(() => makeOnCron({ rpc, report: fakeReport })(runtime(cfg('production', DESK, []), SECRET, []), {})).toThrow('no network');
  });

  // 2026-12-01: every report written was refused on chain (PoolPriceOff): the desk pools sat about 107 (Ethereum) and 160
  // (Base) ticks from Chainlink's price, over the hook's 10. The workflow now holds first.
  const MOVER = { ...PLAIN, multiplierBps: 200_000 }; // with the pool near, this strategy moves (3840)
  const runOne = (f: Partial<Fixture>, s: Strategy = MOVER, logs: string[] = []) => {
    writes.length = 0;
    const n = node({ lower: -202500, upper: -201900, answers, ...f }); // Chainlink's tick -202200
    const config = cfg('production', DESK, [{ ...target(), key: f.key ?? KEY }]);
    const out = makeOnCron({ rpc: n.rpc, report: fakeReport })(runtime(config, s, logs), {})[0]!;
    return { out, n, logs, written: writes.length };
  };

  test('pool price off: at the limit it moves, one tick over it holds, in both directions', () => {
    for (const d of [-9, -10, 0, 9, 10]) {
      const { out, written } = runOne({ poolTick: -202200 + d });
      expect([d, out.verdict, out.why, written]).toEqual([d, 'move', 'width', 1]);
    }
    for (const d of [-11, 11, -107, 160]) {
      const { out, written } = runOne({ poolTick: -202200 + d });
      expect([d, out.verdict, out.why, written]).toEqual([d, 'hold', 'poolPriceOff', 0]);
      expect(out.width).toBeUndefined();
      expect(out.payload).toBeUndefined();
    }
  });

  test("pool price off: the limit is the pool's own base fee / 50, read on chain, never a typed 10", () => {
    // feeBase 1000 -> 20 ticks: 20 off moves, 21 holds; feeBase 549 -> 10 (rounded down as Solidity does)
    expect(runOne({ poolTick: -202200 + 20, feeBase: 1000 }).out.verdict).toBe('move');
    expect(runOne({ poolTick: -202200 - 21, feeBase: 1000 }).out.why).toBe('poolPriceOff');
    expect(runOne({ poolTick: -202200 + 11, feeBase: 549 }).out.why).toBe('poolPriceOff');
    expect(runOne({ poolTick: -202200 + 11, feeBase: 550 }).out.verdict).toBe('move');
    expect(moveGap(8_388_608, 500)).toBe(10);
    expect(moveGap(3_000, 500)).toBe(60); // a fixed-fee key: key.fee, not feeBase
  });

  test('pool price off, a fixed-fee key (fee 3000): the limit is key.fee / 50 = 60 ticks, not the base fee', () => {
    const FIXED: PoolKey = { ...KEY, fee: 3_000 };
    for (const d of [-60, 60]) {
      const { out, written } = runOne({ key: FIXED, feeBase: 500, poolTick: -202200 + d });
      expect([d, out.verdict, out.why, written]).toEqual([d, 'move', 'width', 1]);
    }
    for (const d of [-61, 61]) {
      const logs: string[] = [];
      const { out, written } = runOne({ key: FIXED, feeBase: 500, poolTick: -202200 + d }, MOVER, logs);
      expect([d, out.verdict, out.why, written]).toEqual([d, 'hold', 'poolPriceOff', 0]);
      expect(logs).toEqual([`base: current width 600: hold (poolPriceOff: 61 ticks from Chainlink's, the hook allows 60)`]);
    }
  });

  test('pool price off: a pool with no liquidity at its price is set to Chainlink\'s by the hook, so it does not hold', () => {
    expect(runOne({ poolTick: -202200 + 160, liquidity: 0n }).out.verdict).toBe('move');
    expect(poolPriceOff(100, 0, 0n, 10)).toBe(false);
    expect(poolPriceOff(11, 0, 1n, 10)).toBe(true);
    expect(poolPriceOff(-11, 0, 1n, 10)).toBe(true);
    expect(poolPriceOff(10, 0, 1n, 10)).toBe(false);
    expect(poolPriceOff(-10, 0, 1n, 10)).toBe(false);
    expect(poolPriceOff(9, 0, 1n, 10)).toBe(false);
  });

  test('pool price off: decided before the rule, so it holds a cooling pool too, logs its reason and no secret', () => {
    const logs: string[] = [];
    const { out, n } = runOne({ poolTick: -202200 + 11, movedBlock: HEAD - 10n }, SECRET, logs);
    expect(out).toMatchObject({ verdict: 'hold', why: 'poolPriceOff', current: 600, written: false });
    expect(logs).toEqual(["base: current width 600: hold (poolPriceOff: 11 ticks from Chainlink's, the hook allows 10)"]);
    expect(n.seen.length).toBe(2); // the rounds are not asked once the run holds
    expect(leaks(SECRET, `${logs.join('\n')}\n${JSON.stringify(out)}\n${n.seen.join('\n')}`)).toEqual([]);
  });

  test("a price the hook would not take (outside v4's prices) is no price", () => {
    expect(runOne({ sqrtRef: 0n }).out.why).toBe('noPrice');
    expect(runOne({ sqrtRef: 4_295_128_738n }).out.why).toBe('noPrice');
  });

  test("the pool's tick and Chainlink's, exactly as v4 reads them", () => {
    expect(sqrtAtTick(0)).toBe(1n << 96n);
    expect(sqrtAtTick(-887_272)).toBe(4_295_128_739n);
    expect(sqrtAtTick(887_272)).toBe(1_461_446_703_485_210_103_287_273_052_203_988_822_378_723_970_342n);
    for (const t of [-887_272, -202_201, -202_200, -1, 0, 1, 195_000, 887_271]) {
      expect(tickOf(sqrtAtTick(t))).toBe(t);
      if (t > -887_272) expect(tickOf(sqrtAtTick(t) - 1n)).toBe(t - 1);
    }
    for (const t of [-202_200, -1, 0, 1, 887_271]) expect(slot0Tick(BigInt(slot0Word(t)))).toBe(t);
  });

  // 2026-12-01: Chainlink's platform counts a run that throws as a failed execution. A run throws only when the workflow
  // cannot tell what is true; where the hook itself would answer "no move", the run holds and says why.
  test('a price source that refuses the read is no price: a hold that logs its reason, never a failed run', () => {
    const logs: string[] = [];
    const { out, n, written } = runOne({ refuse: ['price'], movedBlock: HEAD - 10n }, SECRET, logs);
    expect(out).toMatchObject({ verdict: 'hold', why: 'noPrice', current: 600, written: false });
    expect(written).toBe(0);
    // the node's error code rides with the hold (a revert is 3; a rate limit or an out of gas has its own)
    expect(logs).toEqual(['base: current width 600: hold (noPrice: no live price, the hook would refuse a move, node error code 3)']);
    expect(n.seen.length).toBe(2);
    expect(leaks(SECRET, `${logs.join('\n')}\n${JSON.stringify(out)}\n${n.seen.join('\n')}`)).toEqual([]);
  });

  test('every other read the node refuses fails the run, naming the network and the read', () => {
    for (const read of ['chainId', 'blockNumber', 'aggregator', 'bookOf', 'settingsOf', 'poolManager', 'slot0', 'liquidity', 'latestRoundData']) {
      expect(() => runOne({ refuse: [read] })).toThrow(`base: rpc refused a read (${read})`);
      expect(writes.length).toBe(0);
    }
  });

  test('a refused read the run does not need is not a failure: a no-price hold stops before the pool and the feed are read', () => {
    for (const read of ['slot0', 'liquidity', 'latestRoundData']) {
      expect(runOne({ refuse: ['price', read] }).out.why).toBe('noPrice');
    }
    // a pool already off Chainlink's price holds before the newest round is read
    expect(runOne({ refuse: ['latestRoundData'], poolTick: -202200 + 11 }).out.why).toBe('poolPriceOff');
  });

  test("the rounds: a refused round ends the history; fewer than two answers holds, whatever the strategy", () => {
    const logs: string[] = [];
    const one = runOne({ answers: [300_000_000_000n] }, SECRET, logs);
    expect(one.out).toMatchObject({ verdict: 'hold', why: 'fewRounds', written: false });
    expect(logs).toEqual(["base: current width 600: hold (fewRounds: fewer than two answers in the feed's aggregator)"]);
    expect(runOne({ answers: [300_000_000_000n] }, OTHER).out.why).toBe('fewRounds');
    // two answers are enough for a strategy whose long window is two: the rule runs on what the aggregator holds
    expect(runOne({ answers: [300_000_000_000n, 310_000_000_000n] }, { ...MOVER, rounds: 2, shortRounds: 2 }).out.verdict).toBe('move');
    // and short of a longer window it holds (shortHistory, below)
    expect(runOne({ answers: [300_000_000_000n, 310_000_000_000n] }).out.why).toBe('shortHistory');
  });

  test('a node that answers the batch with something other than a list fails the run', () => {
    const rpc: Deps['rpc'] = () => JSON.stringify({ jsonrpc: '2.0', id: null, error: { code: -32005, message: 'rate limited' } });
    expect(() => makeOnCron({ rpc, report: fakeReport })(runtime(cfg('production'), MOVER, []), {})).toThrow('base: rpc did not answer every call');
  });

  test("the price is asked with the hook's own gas: a source that needs more than Price.READ_GAS is no price", () => {
    expect(READ_GAS).toBe(150_000);
    // 150000 for the source, on top of what the node charges first: 21000, and this call data is 45 zero bytes at 4 and 23
    // other bytes at 16 (21548): 171548 = 0x29e1c. Only the price read carries a cap.
    const { n } = runOne({});
    const sent = JSON.parse(n.seen[1]!) as Array<{ params: [{ data: string; gas?: string }] }>;
    expect(sent.map((c) => c.params[0].gas)).toEqual([undefined, '0x29e1c', undefined, undefined]);
    expect(callCost(sent[1]!.params[0].data)).toBe(21_548);
    // exactly the hook's gas is enough; one more and the hook sees no price, so the workflow holds
    expect(runOne({ priceGas: 150_000 }).out).toMatchObject({ verdict: 'move', why: 'width' });
    const logs: string[] = [];
    const over = runOne({ priceGas: 150_001 }, MOVER, logs);
    expect(over.out).toMatchObject({ verdict: 'hold', why: 'noPrice', written: false });
    expect(over.written).toBe(0);
    expect(logs).toEqual(['base: current width 600: hold (noPrice: no live price, the hook would refuse a move, node error code -32000)']);
  });

  test('a node error inside the rounds never shortens the history quietly: under the long window it holds shortHistory', () => {
    const logs: string[] = [];
    const cut = runOne({ refuseRounds: [95] }, MOVER, logs); // the newest and rounds 99..96: five answers; the window is 17
    expect(cut.out).toMatchObject({ verdict: 'hold', why: 'shortHistory', written: false });
    expect(cut.written).toBe(0);
    expect(logs).toEqual(['base: current width 600: hold (shortHistory)']);
    expect(cut.n.seen.length).toBe(3);
    // the same cut under a window it still fills: the rule runs on the answers it has
    expect(runOne({ refuseRounds: [95] }, { ...MOVER, rounds: 5, shortRounds: 5 }).out.why).not.toBe('shortHistory');
    // a cut past the window gives the width of the full history
    expect(runOne({ refuseRounds: [83] }).out).toMatchObject({ verdict: 'move', width: 3840 });
    expect(runOne({}).out).toMatchObject({ verdict: 'move', width: 3840 });
  });

  // The owner, 2026-12-01: "well balanced and working fresh for anyone always". What a reader can count on, each shown here.
  const ETH_KEY: PoolKey = { ...KEY, currency1: '0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48' };
  type Net = { name: string; chainId: number; key: PoolKey; f: Partial<Fixture> };
  const ETH: Net = { name: 'ethereum', chainId: 1, key: ETH_KEY, f: {} };
  const BASE: Net = { name: 'base', chainId: 8453, key: KEY, f: {} };
  const runNets = (nets: Net[], s: Strategy = MOVER, trigger: unknown = {}) => {
    writes.length = 0;
    const nodes = new Map(
      nets.map((n) => [n.name, node({ lower: -202500, upper: -201900, answers, chainId: n.chainId, key: n.key, ...n.f })] as const),
    );
    const config = cfg('production', DESK, nets.map((n) => ({ ...target(DESK, n.name, n.chainId), key: n.key })));
    const rpc: Deps['rpc'] = (rt, t, body) => nodes.get(t.name)!.rpc(rt, t, body);
    const logs: string[] = [];
    let out: Result[] | undefined;
    let error: string | undefined;
    try {
      out = makeOnCron({ rpc, report: fakeReport })(runtime(config, s, logs), trigger);
    } catch (e) {
      error = e instanceof Error ? e.message : String(e);
    }
    return { out, error, logs, nodes, written: [...writes] };
  };
  const moveOf = (k: PoolKey) => reportPayload(k, 3840, BigInt(NOW + 600));

  test('(a) the networks are independent: a hold or a failed read on one never stops the other, in either order', () => {
    const cases: Array<[Partial<Fixture>, string]> = [
      [{ poolTick: -202200 + 11 }, 'poolPriceOff'],
      [{ refuse: ['price'] }, 'noPrice'],
      [{ priceGas: 150_001 }, 'noPrice'],
      [{ answers: [300_000_000_000n] }, 'fewRounds'],
      [{ refuseRounds: [95] }, 'shortHistory'],
      [{ refuse: ['bookOf'] }, 'rpc refused a read (bookOf)'],
      [{ refuse: ['slot0'] }, 'rpc refused a read (slot0)'],
      [{ chainId: 10 }, 'rpc is on another chain'],
    ];
    let runs = 0;
    for (const [bad, what] of cases) {
      for (const [sick, well] of [
        [ETH, BASE],
        [BASE, ETH],
      ] as const) {
        for (const order of [
          [sick, well],
          [well, sick],
        ]) {
          const r = runNets(order.map((n) => (n === sick ? { ...n, f: bad } : n)));
          runs += 1;
          // the well network moved and wrote its own pool's width, whatever happened to the other and whichever came first
          expect(r.written).toEqual([moveOf(well.key)]);
          if ((HOLDS as readonly string[]).includes(what)) {
            expect(r.error).toBeUndefined();
            expect(r.out!.find((x) => x.chain === sick.name)).toMatchObject({ verdict: 'hold', why: what, written: false });
            expect(r.out!.find((x) => x.chain === well.name)).toMatchObject({ verdict: 'move', written: true });
          } else {
            expect(r.error).toBe(`${sick.name}: ${what}`);
          }
        }
      }
    }
    expect(runs).toBe(32);
  });

  test('(b) every run reads the chain fresh: nothing is carried from one run to the next', () => {
    writes.length = 0;
    const f: Fixture = { lower: -202500, upper: -201900, refTick: -202200, answers, poolTick: -202200 + 11 };
    const n = node(f);
    const onCron = makeOnCron({ rpc: n.rpc, report: fakeReport }); // one handler, kept by the host from run to run
    const rt = runtime(cfg('production'), MOVER, []);
    const seen: Array<[string, number, number]> = [];
    const step = (poolTick: number, upper = -201900) => {
      f.poolTick = poolTick;
      f.upper = upper;
      const before = n.seen.length;
      const r = onCron(rt, {})[0]!;
      seen.push([r.why, r.current, n.seen.length - before]);
    };
    step(-202200 + 11);
    step(-202200);
    step(-202200 - 11);
    step(-202200, -201800);
    // each run asked the node again (2 requests to a hold on the pool's price, 3 to a move) and decided on what it read
    expect(seen).toEqual([
      ['poolPriceOff', 600, 2],
      ['width', 600, 3],
      ['poolPriceOff', 600, 2],
      ['width', 700, 3],
    ]);
    expect(writes.length).toBe(2);
  });

  test('(c) a hold is never a failed run, and every hold logs one reason from the closed list', () => {
    expect([...HOLDS]).toEqual(['cooldown', 'spike', 'steady', 'noPrice', 'poolPriceOff', 'fewRounds', 'shortHistory']);
    const cases: Array<[Hold, Partial<Fixture>, Strategy]> = [
      ['cooldown', { movedBlock: HEAD - 10n }, SECRET],
      ['spike', { answers: [330_000_000_000n, ...flat(HISTORY - 1)] }, { ...PLAIN, spikeBps: 500 }],
      ['steady', {}, PLAIN],
      ['noPrice', { refuse: ['price'] }, MOVER],
      ['poolPriceOff', { poolTick: -202200 - 11 }, MOVER],
      ['fewRounds', { answers: [300_000_000_000n] }, MOVER],
      ['shortHistory', { refuseRounds: [90] }, MOVER],
    ];
    expect(cases.map((c) => c[0])).toEqual([...HOLDS]); // every reason is shown below
    const line = new RegExp(`^(ethereum|base): current width \\d+: hold \\((${HOLDS.join('|')})(: [^()]+)?\\)$`);
    for (const [why, f, s] of cases) {
      const r = runNets([{ ...ETH, f }, { ...BASE, f }], s);
      expect([why, r.error]).toEqual([why, undefined]); // not a failed run
      expect(r.written).toEqual([]);
      expect(r.out!.map((x) => [x.chain, x.verdict, x.why, x.width])).toEqual([
        ['ethereum', 'hold', why, undefined],
        ['base', 'hold', why, undefined],
      ]);
      expect(r.logs.length).toBe(2); // one line for each network
      for (const l of r.logs) expect([l, l.match(line)?.[2]]).toEqual([l, why]);
      expect(leaks(s, r.logs.join('\n'))).toEqual([]);
    }
  });

  test('(d) nothing in the decision depends on who triggers the run or on which pool comes first', () => {
    const byChain = (r: ReturnType<typeof runNets>) => Object.fromEntries((r.out ?? []).map((x) => [x.chain, x]));
    const asked = (r: ReturnType<typeof runNets>) => Object.fromEntries([...r.nodes].map(([k, n]) => [k, n.seen]));
    const first = runNets([ETH, BASE]);
    expect(first.error).toBeUndefined();
    for (const trigger of [{}, null, undefined, { scheduledExecutionTime: '2026-12-01T17:40:00Z' }, 'by hand']) {
      for (const order of [
        [ETH, BASE],
        [BASE, ETH],
      ]) {
        const r = runNets(order, MOVER, trigger);
        expect(r.error).toBeUndefined();
        expect(byChain(r)).toEqual(byChain(first));
        expect(asked(r)).toEqual(asked(first));
        expect([...r.written].sort()).toEqual([...first.written].sort());
      }
    }
    // each network asks about its own pool and writes its own pool's key, never the first one's
    expect(first.nodes.get('ethereum')!.seen[0]).toContain(poolIdOf(ETH_KEY).slice(2));
    expect(first.nodes.get('base')!.seen[0]).toContain(poolIdOf(KEY).slice(2));
    expect(first.written).toEqual([moveOf(ETH_KEY), moveOf(KEY)]);
  });

  test('(e) the pools come from the config: a third pool is one more entry in `targets`, not a code change', () => {
    const FIXED: PoolKey = { ...KEY, fee: 3_000 };
    const r = runNets([ETH, BASE, { name: 'base-fee-3000', chainId: 8453, key: FIXED, f: {} }]);
    expect(r.error).toBeUndefined();
    expect(r.out!.map((x) => [x.chain, x.verdict, x.written])).toEqual([
      ['ethereum', 'move', true],
      ['base', 'move', true],
      ['base-fee-3000', 'move', true],
    ]);
    expect(r.written).toEqual([ETH_KEY, KEY, FIXED].map(moveOf));
    expect(r.nodes.get('base-fee-3000')!.seen[0]).toContain(poolIdOf(FIXED).slice(2));
  });

  test('control: the leak check does find a planted leak', () => {
    expect(leaks(SECRET, `chosen with multiplier ${SECRET.multiplierBps}`)).not.toEqual([]);
    expect(leaks(SECRET, `0x${SECRET.cooldownBlocks.toString(16).padStart(64, '0')}`)).not.toEqual([]);
  });
});
