// The range chooser without the CRE host: the strategy's math, the four steps of its rule (Arrakis Flagship's published
// rules: cooldown, spike guard, sustained width, re-centre), and the leak boundary (the real handler with a
// fake TeeRuntime and a fake node that records every request).
import { describe, expect, test } from 'bun:test';
import { decodeAbiParameters, encodeAbiParameters, type Address, type Hex } from 'viem';
import {
  HISTORY,
  makeOnCron,
  parseStrategy,
  plan,
  poolIdOf,
  reportPayload,
  sustained,
  tickOf,
  widthFor,
  type ChooserConfig,
  type Deps,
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

type Fixture = { chainId?: number; lower: number; upper: number; movedBlock?: bigint; refTick?: number; updatedAt?: number; curator?: Address; answers: bigint[] };
/** A fake node: the pool's book and settings, the price source, the feed's aggregator and `answers` (newest first). Records
 *  every request. */
const node = (o: Fixture) => {
  const seen: string[] = [];
  const rpc: Deps['rpc'] = (_rt, _t, body) => {
    seen.push(body);
    const calls = JSON.parse(body) as Array<{ id: number; method: string; params: [{ to: string; data: string }, string] }>;
    return JSON.stringify(
      calls.map((c) => {
        if (c.method === 'eth_chainId') return { jsonrpc: '2.0', id: c.id, result: `0x${(o.chainId ?? 8453).toString(16)}` };
        if (c.method === 'eth_blockNumber') return { jsonrpc: '2.0', id: c.id, result: `0x${HEAD.toString(16)}` };
        const sel = c.params[0].data.slice(0, 10);
        const curator = BigInt(o.curator ?? DESK);
        if (sel === '0x245a7bfc') return { id: c.id, result: words([BigInt(AGG)], 1) }; // aggregator()
        if (sel === '0xc75fefc3') return { id: c.id, result: words([BigInt(o.lower), BigInt(o.upper), 0n, o.movedBlock ?? 0n], 19) }; // bookOf
        if (sel === '0x1387b708') return { id: c.id, result: words([curator, 0n, 0n, 3600n, BigInt(SOURCE), 600n, 6000n], 26) }; // settingsOf
        if (sel === '0x2b00490d') {
          const mid = o.refTick ?? (o.lower + o.upper) / 2;
          return { id: c.id, result: words([sqrtAt(mid + 0.5), BigInt(o.updatedAt ?? NOW - 10)], 2) }; // price(currency0, currency1)
        }
        if (sel === '0xfeaf968c') return { id: c.id, result: words([100n, o.answers[0]!, 0n, 0n, 100n], 5) }; // latestRoundData
        if (sel === '0x9a6fc8f5') {
          const r = Number(BigInt(`0x${c.params[0].data.slice(10)}`));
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
const fakeReport: Deps['report'] = (_rt, _t, payload) => ({
  bytes: `0xfeed${payload.slice(2)}` as Hex,
  write: () => {
    writes.push(payload);
    return '0x1111111111111111111111111111111111111111111111111111111111111111';
  },
});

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

  test('control: the leak check does find a planted leak', () => {
    expect(leaks(SECRET, `chosen with multiplier ${SECRET.multiplierBps}`)).not.toEqual([]);
    expect(leaks(SECRET, `0x${SECRET.cooldownBlocks.toString(16).padStart(64, '0')}`)).not.toEqual([]);
  });
});
