// Break the rule one step at a time and prove a test goes red for each, then put the file back.
// Run: bun run sabotage   (exit 1 when a mutation is not caught, or when the file does not come back byte for byte)
const FILE = new URL('./chooser.ts', import.meta.url).pathname;
const good = await Bun.file(FILE).text();

const mutations: Array<[string, string, string]> = [
  ['one-network-stops-the-rest', 'failed.push(`${t.name}: ${e instanceof Error ? e.message : String(e)}`);', 'throw e;'],
  ['a-failure-goes-unreported', 'if (failed.length) throw new Error(failed.join(\'; \'));', ''],
  ['no-cooldown', 'if (s.cooldownBlocks > 0 && r.movedBlock > 0n &&', 'if (false && s.cooldownBlocks > 0 && r.movedBlock > 0n &&'],
  ['cooldown-off-by-one', 'm.head - r.movedBlock < BigInt(s.cooldownBlocks)', 'm.head - r.movedBlock <= BigInt(s.cooldownBlocks)'],
  ['no-spike', 'if (s.spikeBps > 0) {', 'if (false) {'],
  ['not-sustained', '  if (long > current && short > current) return Math.min(long, short);', '  if (long !== current) return long;'],
  ['no-recentre', 'if (s.recentreBps < 10_000) {', 'if (false) {'],
  ['recentre-off-by-centre', 'const off2 = Math.abs(2 * m.refTick - (r.lower + r.upper));', 'const off2 = Math.abs(m.refTick - r.lower);'],
  ['secret-in-log', 'runtime.log(`${t.name}: current width ${current}: hold (${p.why})`);', 'runtime.log(`${t.name}: current width ${current}: hold (${p.why}) ${JSON.stringify(s)}`);'],
  ['requests-follow-secret', 'Array.from({ length: HISTORY - 1 }', 'Array.from({ length: s.rounds - 1 }'],
  ['stale-price-moves', 'if (updatedAt > nowS || nowS - updatedAt > maxAge) {', 'if (false) {'],
];

let missed = 0;
try {
  for (const [name, from, to] of mutations) {
    if (good.split(from).length !== 2) throw new Error(`${name}: the line to break is not in chooser.ts exactly once`);
    await Bun.write(FILE, good.replace(from, to));
    const run = Bun.spawnSync(['bun', 'test', 'chooser.test.ts'], { cwd: new URL('.', import.meta.url).pathname });
    const red = run.exitCode !== 0;
    if (!red) missed += 1;
    console.log(`${red ? 'red        ' : 'NOT CAUGHT '} ${name}`);
  }
} finally {
  await Bun.write(FILE, good);
}
if ((await Bun.file(FILE).text()) !== good) throw new Error('chooser.ts did not come back');
console.log(`sabotage: ${mutations.length - missed} red, ${missed} not caught`);
process.exit(missed === 0 ? 0 : 1);
