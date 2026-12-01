// Mandate sealed swap runner: the CRE entry point. Exports only main() (Javy); the handler and its leak
// boundary are in sealed.ts / sealed.test.ts. Workflow NOT DEPLOYED; PrivateSwap is live on Ethereum (README.md).
import { CronCapability, handlerInTee, Runner } from '@chainlink/cre-sdk';
import { liveDeps, makeOnCron, type SealedConfig } from './sealed';

const initWorkflow = (config: SealedConfig) => [
  handlerInTee(new CronCapability().trigger({ schedule: config.schedule }), makeOnCron(liveDeps), [
    { tee: 'nitro', regions: ['us-west-2'] },
  ]),
];

export async function main() {
  const runner = await Runner.newRunner<SealedConfig>();
  await runner.run(initWorkflow);
}
