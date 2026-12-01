// Mandate range chooser: the CRE entry point. Exports only main() (Javy); the handler and its leak boundary are in
// chooser.ts / chooser.test.ts. NOT DEPLOYED; no RangeDesk is deployed yet.
import { CronCapability, handlerInTee, Runner } from '@chainlink/cre-sdk';
import { liveDeps, makeOnCron, type ChooserConfig } from './chooser';

const initWorkflow = (config: ChooserConfig) => [
  handlerInTee(new CronCapability().trigger({ schedule: config.schedule }), makeOnCron(liveDeps), [
    { tee: 'nitro', regions: ['us-west-2'] },
  ]),
];

export async function main() {
  const runner = await Runner.newRunner<ChooserConfig>();
  await runner.run(initWorkflow);
}
