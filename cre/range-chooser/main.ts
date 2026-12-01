// Mandate range chooser: the CRE entry point. Exports only main() (Javy); the handler (every network in the config) and its leak boundary are in
// chooser.ts / chooser.test.ts. Which build is deployed and its state: README.md, which marks what was read from the platform.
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
