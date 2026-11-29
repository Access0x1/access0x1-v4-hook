// Price relay: the CRE entry point. Exports only main() (Javy); the workflow is in relay.ts. NOT DEPLOYED.
import { Runner } from '@chainlink/cre-sdk';
import { type Config, initWorkflow } from './relay';

export async function main() {
  const runner = await Runner.newRunner<Config>();
  await runner.run(initWorkflow);
}
