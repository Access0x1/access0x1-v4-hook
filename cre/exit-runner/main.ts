// Mandate exit runner: the CRE entry point. Exports only main() (Javy); the workflow is runner.ts, the
// decision orders.ts. NOT DEPLOYED. It writes nothing and holds no key.
import { Runner } from '@chainlink/cre-sdk';
import { type Config, initWorkflow } from './runner';

export async function main() {
  const runner = await Runner.newRunner<Config>();
  await runner.run(initWorkflow);
}
