// THE DRAW RECORD'S jarSetAt, READ BACK FROM THE CHAIN (twenty-sixth review of G-D4, 2026-11-26). draw-runs.mjs turns the draw page, the
// menu's Daily draw, the footer's "sends real ETH" and the agent file's draw rules on once draw.jarSetAt is a positive block number. The
// record says the lead writes jarSetAt only after the owner's Safe batch was read back at that block. This file holds the record to that:
// at block jarSetAt on the draw's chain, the jar's human() must be draw.humanCheck and its subId() must not be 0. Any other value, a read
// that fails, or a chain that is not the record's, STOPS the site build (script/build-site.sh runs it before next build), so a hand-edited
// jarSetAt never turns the draw on. While the draw cannot run (draw-runs.mjs) there is nothing to read: it says so and passes.
//
//   node extend/draw-readback.mjs              the record in app/deployment.json, read through RPC_URL (default: a public Ethereum node)

import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { toFunctionSelector } from "viem";
import { drawCanRun } from "./draw-runs.mjs";

// the jar's two getters (src/helpers/TipJar.sol: IHuman public human; uint256 public subId), by their signatures, never typed
export const HUMAN = toFunctionSelector("human()");
export const SUB_ID = toFunctionSelector("subId()");

const word = (hex) => (typeof hex === "string" && /^0x[0-9a-fA-F]{64}$/.test(hex) ? hex.toLowerCase() : null);

/** `call(to, data, blockHex)` answers eth_call's hex (one 32-byte word); `chainId()` the node's chain id. Returns { ok, says }. */
export async function readBack(draw, { call, chainId }) {
  if (!drawCanRun(draw)) return { ok: true, says: "the draw cannot run (draw-runs.mjs): nothing to read back" };
  const at = `0x${draw.jarSetAt.toString(16)}`;
  let id;
  try {
    id = Number(await chainId());
  } catch (e) {
    return { ok: false, says: `the node's chain id could not be read: ${e?.message ?? e}` };
  }
  if (id !== draw.chainId) return { ok: false, says: `the node is chain ${id}, the draw record is chain ${draw.chainId}` };
  const jar = draw.tipJar.address;
  let human, sub;
  try {
    [human, sub] = await Promise.all([call(jar, HUMAN, at), call(jar, SUB_ID, at)]);
  } catch (e) {
    return { ok: false, says: `the jar ${jar} could not be read at block ${draw.jarSetAt}: ${e?.message ?? e}` };
  }
  const h = word(human), s = word(sub);
  if (h === null || s === null) return { ok: false, says: `the jar ${jar} answered no word at block ${draw.jarSetAt} (human ${human}, subId ${sub})` };
  const gotHuman = `0x${h.slice(26)}`;
  if (gotHuman !== String(draw.humanCheck).toLowerCase())
    return { ok: false, says: `at block ${draw.jarSetAt} the jar's human() is ${gotHuman}, not the record's humanCheck ${draw.humanCheck}` };
  if (BigInt(s) === 0n) return { ok: false, says: `at block ${draw.jarSetAt} the jar's subId() is 0: the jar was not set` };
  return { ok: true, says: `at block ${draw.jarSetAt} the jar's human() is the record's humanCheck and its subId() is ${BigInt(s)}` };
}

/** A JSON-RPC reader over fetch. */
export function rpc(url) {
  let n = 0;
  const ask = async (method, params) => {
    const r = await fetch(url, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ jsonrpc: "2.0", id: ++n, method, params }) });
    const j = await r.json();
    if (j.error) throw new Error(j.error.message ?? JSON.stringify(j.error));
    return j.result;
  };
  return { call: (to, data, block) => ask("eth_call", [{ to, data }, block]), chainId: () => ask("eth_chainId", []) };
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const here = dirname(fileURLToPath(import.meta.url));
  const record = JSON.parse(readFileSync(join(here, "..", "deployment.json"), "utf8"));
  const r = await readBack(record.draw ?? null, rpc(process.env.RPC_URL || "https://ethereum-rpc.publicnode.com"));
  console.log(`${r.ok ? "draw read-back PASS" : "STOP"}: ${r.says}`);
  process.exit(r.ok ? 0 : 1);
}
