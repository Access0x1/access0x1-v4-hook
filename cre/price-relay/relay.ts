// Price relay workflow (Chainlink CRE, TypeScript). NOT DEPLOYED. Simulated 2026-11-29 (README.md).
//
// A cron reads a Chainlink Data Feed on the chain that has it and writes (price, updatedAt) as a signed
// report to the PriceRelay (src/price/PriceRelay.sol) on the chain that has none. It writes on a heartbeat,
// or sooner when the feed has moved by the deviation threshold. No keeper and no server of ours.
//
// mode "local-simulation": the feed read is real; the relay's last value comes from config
// (samplePreviousPrice / samplePreviousAt) because no PriceRelay is deployed; the report is built and
// printed and nothing is written. mode "production": reads the relay and writes through the forwarder.
import {
  CronCapability,
  EVMClient,
  LAST_FINALIZED_BLOCK_NUMBER,
  TxStatus,
  bytesToHex,
  encodeCallMsg,
  getNetwork,
  handler,
  prepareReportRequest,
  type Runtime,
} from '@chainlink/cre-sdk';
import {
  decodeFunctionResult,
  encodeAbiParameters,
  encodeFunctionData,
  parseAbi,
  parseAbiParameters,
  zeroAddress,
  type Address,
  type Hex,
} from 'viem';

export type Config = {
  mode: 'local-simulation' | 'production';
  schedule: string; // six fields, seconds first
  sourceChainSelectorName: string; // the chain with the Data Feed
  feedAddress: string; // the feed's proxy, from Chainlink's address page
  targetChainSelectorName: string; // the chain with the PriceRelay (production)
  relayAddress?: string; // production only
  heartbeatSeconds: string; // write at least this often
  deviationBps: string; // or when the price moved this much
  gasLimit: string;
  samplePreviousPrice?: string; // local-simulation only: the relay's last price (feed decimals)
  samplePreviousAt?: string; // local-simulation only: the relay's last timestamp (unix seconds)
};

export const feedAbi = parseAbi([
  'function decimals() view returns (uint8)',
  'function description() view returns (string)',
  'function latestRoundData() view returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound)',
]);

export type Round = { roundId: bigint; answer: bigint; updatedAt: bigint };
export type Last = { price: bigint; at: bigint };
export type Verdict = 'feed has no answer' | 'relay is up to date' | 'no heartbeat due and no deviation' | 'write';

/** The whole decision, pure: the same rules PriceRelay's own checks expect (newer, positive). */
export const decide = (r: Round, last: Last, now: bigint, heartbeat: bigint, deviationBps: bigint): Verdict => {
  if (r.roundId === 0n || r.answer <= 0n) return 'feed has no answer';
  if (r.updatedAt <= last.at) return 'relay is up to date';
  const due = now - last.at >= heartbeat;
  const diff = r.answer > last.price ? r.answer - last.price : last.price - r.answer;
  const moved = last.price === 0n ? true : diff * 10_000n >= last.price * deviationBps;
  return due || moved ? 'write' : 'no heartbeat due and no deviation';
};

/** The report PriceRelay.onReport decodes: abi.encode(int256 price, uint256 timestamp), the FEED's time. */
export const reportPayload = (price: bigint, updatedAt: bigint): Hex =>
  encodeAbiParameters(parseAbiParameters('int256 price, uint256 timestamp'), [price, updatedAt]);

const clientFor = (name: string): EVMClient => {
  const network = getNetwork({ chainFamily: 'evm', chainSelectorName: name });
  if (!network) throw new Error(`Unknown selector: ${name}`);
  return new EVMClient(network.chainSelector.selector);
};

const call = (runtime: Runtime<Config>, client: EVMClient, to: Address, functionName: 'decimals' | 'description' | 'latestRoundData') => {
  const reply = client
    .callContract(runtime, {
      call: encodeCallMsg({ from: zeroAddress, to, data: encodeFunctionData({ abi: feedAbi, functionName }) }),
      blockNumber: LAST_FINALIZED_BLOCK_NUMBER,
    })
    .result();
  return decodeFunctionResult({ abi: feedAbi, functionName, data: bytesToHex(reply.data) });
};

const readRound = (runtime: Runtime<Config>, client: EVMClient, to: Address): Round => {
  const [roundId, answer, , updatedAt] = call(runtime, client, to, 'latestRoundData') as readonly [bigint, bigint, bigint, bigint, bigint];
  return { roundId, answer, updatedAt };
};

export const onCron = (runtime: Runtime<Config>): string => {
  const cfg = runtime.config;
  const source = clientFor(cfg.sourceChainSelectorName);
  const feed = cfg.feedAddress as Address;

  const feedDecimals = call(runtime, source, feed, 'decimals') as number;
  const description = call(runtime, source, feed, 'description') as string;
  const round = readRound(runtime, source, feed);
  runtime.log(`feed ${description} at ${feed}: roundId=${round.roundId} answer=${round.answer} decimals=${feedDecimals} updatedAt=${round.updatedAt}`);

  let last: Last;
  let target: EVMClient | undefined;
  if (cfg.mode === 'production') {
    if (!cfg.relayAddress) throw new Error('production needs relayAddress');
    target = clientFor(cfg.targetChainSelectorName);
    const relayDecimals = call(runtime, target, cfg.relayAddress as Address, 'decimals') as number;
    if (BigInt(feedDecimals) !== BigInt(relayDecimals)) throw new Error('feed and relay decimals differ');
    const r = readRound(runtime, target, cfg.relayAddress as Address);
    last = { price: r.answer, at: r.updatedAt };
  } else {
    if (cfg.samplePreviousPrice === undefined || cfg.samplePreviousAt === undefined) {
      throw new Error('local-simulation needs samplePreviousPrice and samplePreviousAt');
    }
    last = { price: BigInt(cfg.samplePreviousPrice), at: BigInt(cfg.samplePreviousAt) };
  }

  const now = BigInt(runtime.now().getTime()) / 1000n;
  const verdict = decide(round, last, now, BigInt(cfg.heartbeatSeconds), BigInt(cfg.deviationBps));
  runtime.log(`decision: ${verdict} (last price ${last.price} at ${last.at}, now ${now})`);
  if (verdict !== 'write') return JSON.stringify({ mode: cfg.mode, verdict, price: round.answer.toString(), updatedAt: round.updatedAt.toString() });

  // the relay stores the FEED's own time, never the workflow's
  const payload = reportPayload(round.answer, round.updatedAt);
  const report = runtime.report(prepareReportRequest(payload)).result();
  const reportBytes = bytesToHex(report.rawReport());
  runtime.log(`report payload ${payload}`);
  runtime.log(`report bytes ${reportBytes}`);

  if (cfg.mode !== 'production' || !target || !cfg.relayAddress) {
    runtime.log('local-simulation: report built, not written (no PriceRelay is deployed)');
    return JSON.stringify({ mode: cfg.mode, verdict, price: round.answer.toString(), updatedAt: round.updatedAt.toString(), payload, reportBytes, written: false });
  }
  const result = target.writeReport(runtime, { receiver: cfg.relayAddress, report, gasConfig: { gasLimit: cfg.gasLimit } }).result();
  if (result.txStatus !== TxStatus.SUCCESS) throw new Error(result.errorMessage ?? `write status ${result.txStatus}`);
  if (!result.txHash) throw new Error('write succeeded without a transaction hash');
  return bytesToHex(result.txHash);
};

export const initWorkflow = (config: Config) => [handler(new CronCapability().trigger({ schedule: config.schedule }), onCron)];
