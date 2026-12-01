// Break the rule one step at a time and prove a test goes red for each, then put the file back.
// Run: bun run sabotage   (exit 1 when a mutation is not caught, or when the file does not come back byte for byte)
const FILE = new URL('./chooser.ts', import.meta.url).pathname;
const good = await Bun.file(FILE).text();

const mutations: Array<[string, string, string]> = [
  ['refused-write-called-written', "  if (res.receiverContractExecutionStatus === RECEIVER_REVERTED) throw new Error('the desk refused the write');\n", ''],
  ['unknown-desk-called-written', "    if (wrote.desk === 'unknown') {", '    if (false) {'],
  ['read-back-any-width', "if (int24At(after, 1) - int24At(after, 0) !== width) throw new Error('the desk did not take the write');", ''],
  ['read-back-refusal-ignored', "      mustAnswer(back, ['bookOf after the write']);\n", ''],
  ['throttled-rounds-fail-the-run', "      return hold('shortHistory', 'the node did not answer the older rounds');", "      throw new Error('rpc did not answer every call');"],
  ['one-network-stops-the-rest', 'failed.push(`${t.name}: ${e instanceof Error ? e.message : String(e)}`);', 'throw e;'],
  ['a-failure-goes-unreported', 'if (failed.length) throw new Error(failed.join(\'; \'));', ''],
  ['no-cooldown', 'if (s.cooldownBlocks > 0 && r.movedBlock > 0n &&', 'if (false && s.cooldownBlocks > 0 && r.movedBlock > 0n &&'],
  ['cooldown-off-by-one', 'm.head - r.movedBlock < BigInt(s.cooldownBlocks)', 'm.head - r.movedBlock <= BigInt(s.cooldownBlocks)'],
  ['no-spike', 'if (s.spikeBps > 0) {', 'if (false) {'],
  ['not-sustained', '  if (long > current && short > current) return Math.min(long, short);', '  if (long !== current) return long;'],
  ['no-recentre', 'if (s.recentreBps < 10_000) {', 'if (false) {'],
  ['recentre-off-by-centre', 'const off2 = Math.abs(2 * m.refTick - (r.lower + r.upper));', 'const off2 = Math.abs(m.refTick - r.lower);'],
  ['secret-in-log', "runtime.log(`${t.name}: current width ${current}: hold (${why}${detail ? `: ${detail}` : ''})`);", "runtime.log(`${t.name}: current width ${current}: hold (${why}${detail ? `: ${detail}` : ''}) ${JSON.stringify(s)}`);"],
  ['requests-follow-secret', 'Array.from({ length: HISTORY - 1 }', 'Array.from({ length: s.rounds - 1 }'],
  ['stale-price-moves', 'sqrtRef < MIN_SQRT_PRICE || sqrtRef >= MAX_SQRT_PRICE || updatedAt > nowS || nowS - updatedAt > maxAge', 'sqrtRef < MIN_SQRT_PRICE || sqrtRef >= MAX_SQRT_PRICE'],
  ['price-outside-v4-moves', 'sqrtRef < MIN_SQRT_PRICE || sqrtRef >= MAX_SQRT_PRICE || updatedAt', 'updatedAt'],
  ['pool-price-off-removed', 'if (poolPriceOff(spotTick, refTick, liquidity, gap)) {', 'if (false) {'],
  ['pool-price-off-at-the-limit', '&& Math.abs(spotTick - refTick) > gap;', '&& Math.abs(spotTick - refTick) >= gap;'],
  ['pool-price-off-one-way', '&& Math.abs(spotTick - refTick) > gap;', '&& spotTick - refTick > gap;'],
  ['pool-price-off-typed-10', 'const gap = moveGap(t.key.fee, feeBase);', 'const gap = 10;'],
  ['pool-price-off-wider', 'Math.floor((keyFee === DYNAMIC_FEE_FLAG ? feeBase : keyFee) / 50)', 'Math.floor((keyFee === DYNAMIC_FEE_FLAG ? feeBase : keyFee) / 25)'],
  ['pool-price-off-ignores-reset', 'liquidity !== 0n && Math.abs', 'Math.abs'],
  ['tick-by-float-only', '  while (t < MAX_TICK - 1 && sqrtAtTick(t + 1) <= sqrtPriceX96) t += 1;\n', '\n'],
  ['pool-tick-unsigned', 'return t >= 0x800000 ? t - 0x1000000 : t;', 'return t;'],
  ['pool-price-off-always-base-fee', '(keyFee === DYNAMIC_FEE_FLAG ? feeBase : keyFee)', '(feeBase)'],
  ['refused-price-fails-the-run', "const priceWords = refused(two[1]!) ? '0x' : (two[1]!.result as Hex);", "mustAnswer(two, [null, 'price']);\n    const priceWords = two[1]!.result as Hex;"],
  ['refused-read-holds', "if (name !== null && refused(replies[i]!)) throw new Error(`rpc refused a read (${name})`);", 'void name;'],
  ['few-rounds-hold-removed', "if (answers.filter((a) => a > 0n).length < 2) return hold('fewRounds',", "if (false) return hold('fewRounds',"],
  ['batch-not-a-list-unnamed', "if (!Array.isArray(parsed)) throw new Error('rpc did not answer every call');", ''],
  // 2026-12-01, fix round 3: the price read's gas cap, a cut history, the hold's error code
  ['price-read-uncapped', 'ethCall(source, priceData, READ_GAS + intrinsicGas(priceData))', 'ethCall(source, priceData)'],
  ['price-cap-without-call-cost', 'ethCall(source, priceData, READ_GAS + intrinsicGas(priceData))', 'ethCall(source, priceData, READ_GAS)'],
  ['short-history-runs-the-rule', "if (answers.filter((a) => a > 0n).length < s.rounds) return hold('shortHistory');", ''],
  ['hold-error-code-dropped', '`no live price, the hook would refuse a move${errorCode(two[1]!)}`', '`no live price, the hook would refuse a move`'],
  // the owner's sentence: well balanced, fresh, for anyone, always
  ['a-hold-ends-the-run', 'results.push(chooseOne(deps, runtime, t, s, production));', "const r = chooseOne(deps, runtime, t, s, production);\n        results.push(r);\n        if (r.verdict === 'hold') break;"],
  ['one-run-remembers-the-last', 'results.push(chooseOne(deps, runtime, t, s, production));', 'results.push(((globalThis as any).__seen ??= {})[t.name] ??= chooseOne(deps, runtime, t, s, production));'],
  ['hold-logs-nothing', "      runtime.log(`${t.name}: current width ${current}: hold (${why}${detail ? `: ${detail}` : ''})`);\n", '\n'],
  ['decision-follows-trigger', '(runtime: TeeRuntime<ChooserConfig>, _trigger: unknown): Result[] => {\n', '(runtime: TeeRuntime<ChooserConfig>, _trigger: unknown): Result[] => {\n    if (JSON.stringify(_trigger ?? {}).length > 2) return [];\n'],
  ['first-pool-for-all', 'const id = poolIdOf(t.key);', 'const id = poolIdOf(runtime.config.targets[0]!.key);'],
  ['two-networks-hard-coded', 'for (const t of cfg.targets) {\n      try {', 'for (const t of cfg.targets.slice(0, 2)) {\n      try {'],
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
