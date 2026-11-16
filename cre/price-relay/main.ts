// Price relay workflow (Chainlink CRE, TypeScript). NOT DEPLOYED, and not simulated yet: see README.md.
//
// A cron reads a Chainlink Data Feed on the chain that has it and writes (price, updatedAt) as a signed
// report to the PriceRelay on the chain that has none. It writes on a heartbeat, or sooner when the feed
// has moved by the deviation threshold. No keeper and no server of ours: the oracle network runs it.
import {
  CronCapability, EVMClient, LAST_FINALIZED_BLOCK_NUMBER, Runner, TxStatus, bytesToHex, encodeCallMsg,
  getNetwork, handler, prepareReportRequest, type Runtime,
} from '@chainlink/cre-sdk'
import {
  decodeFunctionResult, encodeAbiParameters, encodeFunctionData, parseAbi, parseAbiParameters, zeroAddress,
  type Address,
} from 'viem'

type Config = {
  schedule: string // six fields, seconds first
  sourceChainSelectorName: string // the chain with the Data Feed
  feedAddress: string // the feed's proxy, from Chainlink's address page
  targetChainSelectorName: string // the chain with the PriceRelay
  relayAddress: string
  heartbeatSeconds: string // write at least this often
  deviationBps: string // or when the price moved this much
  gasLimit: string
}

const feedAbi = parseAbi([
  'function decimals() view returns (uint8)',
  'function latestRoundData() view returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound)',
])

const clientFor = (name: string): EVMClient => {
  const network = getNetwork({ chainFamily: 'evm', chainSelectorName: name })
  if (!network) throw new Error(`Unknown selector: ${name}`)
  return new EVMClient(network.chainSelector.selector)
}

const read = (runtime: Runtime<Config>, client: EVMClient, to: Address, functionName: 'decimals' | 'latestRoundData') => {
  const reply = client.callContract(runtime, {
    call: encodeCallMsg({ from: zeroAddress, to, data: encodeFunctionData({ abi: feedAbi, functionName }) }),
    blockNumber: LAST_FINALIZED_BLOCK_NUMBER,
  }).result()
  return decodeFunctionResult({ abi: feedAbi, functionName, data: bytesToHex(reply.data) })
}

const onCron = (runtime: Runtime<Config>): string => {
  const cfg = runtime.config
  const source = clientFor(cfg.sourceChainSelectorName)
  const target = clientFor(cfg.targetChainSelectorName)
  const feed = cfg.feedAddress as Address
  const relay = cfg.relayAddress as Address

  const feedDecimals = read(runtime, source, feed, 'decimals') as number
  const relayDecimals = read(runtime, target, relay, 'decimals') as number
  if (BigInt(feedDecimals) !== BigInt(relayDecimals)) throw new Error('feed and relay decimals differ')

  const [roundId, answer, , updatedAt] = read(runtime, source, feed, 'latestRoundData') as readonly [bigint, bigint, bigint, bigint, bigint]
  if (roundId === 0n || answer <= 0n) return 'feed has no answer'
  const [, last, , lastAt] = read(runtime, target, relay, 'latestRoundData') as readonly [bigint, bigint, bigint, bigint, bigint]
  if (updatedAt <= lastAt) return 'relay is up to date'

  const now = BigInt(runtime.now().getTime()) / 1000n
  const due = now - lastAt >= BigInt(cfg.heartbeatSeconds)
  const moved = last === 0n ? true : (answer > last ? answer - last : last - answer) * 10_000n >= last * BigInt(cfg.deviationBps)
  if (!due && !moved) return 'no heartbeat due and no deviation'

  // the relay stores the FEED's own time, never the workflow's
  const encoded = encodeAbiParameters(parseAbiParameters('int256 price, uint256 timestamp'), [answer, updatedAt])
  const report = runtime.report(prepareReportRequest(encoded)).result()
  const result = target.writeReport(runtime, { receiver: relay, report, gasConfig: { gasLimit: cfg.gasLimit } }).result()
  if (result.txStatus !== TxStatus.SUCCESS) throw new Error(result.errorMessage ?? `write status ${result.txStatus}`)
  if (!result.txHash) throw new Error('write succeeded without a transaction hash')
  return bytesToHex(result.txHash)
}

const initWorkflow = (config: Config) => [handler(new CronCapability().trigger({ schedule: config.schedule }), onCron)]

export async function main() {
  const runner = await Runner.newRunner<Config>()
  await runner.run(initWorkflow)
}

main()
