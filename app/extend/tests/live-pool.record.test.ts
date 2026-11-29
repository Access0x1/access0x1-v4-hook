// WRITES extend/tests/fixtures/live-pool-1301.json: every read the pool page makes of the record's pool, at the chain's head, as the raw
// bytes the chain returned (chain-replay.ts). Reads the network, so it runs only when asked:
//
//   RECORD_LIVE_POOL=1 npx vitest run extend/tests/live-pool.record.test.ts      (in app/)
//
// Then extend/tests/live-pool.test.ts runs the pages' own compute on it, with no network.

import { writeFileSync, mkdirSync } from "node:fs";
import { join } from "node:path";
import { expect, it } from "vitest";
import { mandate, NETWORK } from "../deployment";
import { head, lensClient } from "../lens";
import { loadPoolView } from "../pool-view";
import { FIXTURE, recordingReader, type ChainFixture } from "./chain-replay";
import { EXTEND } from "./helpers";

it.skipIf(!process.env.RECORD_LIVE_POOL)("records the live pool's reads", { timeout: 60_000 }, async () => {
  const live = lensClient();
  const h = await head(live);
  // loadPoolView reads the head itself: pin it to the block just read so every read is of one block
  const { reader, reads } = recordingReader({ ...live, getBlock: async () => ({ number: h.value.number, timestamp: h.value.timestamp }) } as never);
  const view = await loadPoolView(mandate, 0, reader);
  expect(view.block).toBe(h.value.number);
  const fx: ChainFixture = {
    about: `Every read the pool page makes of ${mandate.pools[0]?.label} (pool ${mandate.pools[0]?.id}, hook ${mandate.hook}) on ${mandate.chainName}, read at block ${h.value.number} through ${process.env.MANDATE_RPC_URL ?? NETWORK.rpcUrls[0]} by extend/tests/live-pool.record.test.ts. Each result is the eth_call's return bytes (viem's decoded value encoded back). Not typed.`,
    chainId: mandate.chainId,
    rpc: process.env.MANDATE_RPC_URL ?? NETWORK.rpcUrls[0] ?? "",
    block: h.value.number.toString(),
    timestamp: h.value.timestamp.toString(),
    reads,
  };
  mkdirSync(join(EXTEND, "tests", "fixtures"), { recursive: true });
  writeFileSync(FIXTURE, JSON.stringify(fx, null, 2) + "\n");
});
