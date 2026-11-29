// WHAT THE CHAIN REALLY RETURNED, PLAYED BACK: a Reader that answers each readContract from the raw bytes a live eth_call returned (a
// fixture), decoded by viem exactly as a live read is (viem's readContract is eth_call plus decodeFunctionResult). The other test Readers hand
// back values typed by hand, so they cannot catch what viem's decoding does: on 2026-11-28 the fixed build's bookOf held four uint40 fields,
// viem returned them as JS numbers, the pages did bigint arithmetic on them, and /hook and /hook/pool crashed while every test passed.
// The fixture is written by extend/tests/live-pool.record.test.ts (RECORD_LIVE_POOL=1), never typed.

import { decodeFunctionResult, encodeFunctionData, encodeFunctionResult, type Abi, type Address, type Hex } from "viem";
import { join } from "node:path";
import type { Reader } from "../lens";
import { EXTEND } from "./helpers";

/** The live pool's fixture (Unichain Sepolia, the record's first pool). */
export const FIXTURE = join(EXTEND, "tests", "fixtures", "live-pool-1301.json");

export type RawRead = { to: Address; data: Hex; result: Hex; fn: string };
export type ChainFixture = { about: string; chainId: number; rpc: string; block: string; timestamp: string; reads: RawRead[] };

type ReadArgs = { address: Address; abi: Abi; functionName: string; args?: readonly unknown[]; blockNumber?: bigint };

/** Plays back a fixture. `edit` may replace a raw result before it is decoded (a case derived from the live read, said where it is used). */
export function replayReader(fx: ChainFixture, edit: (r: RawRead) => Hex = (r) => r.result): Reader {
  const block = BigInt(fx.block);
  const reader = {
    getBlock: async () => ({ number: block, timestamp: BigInt(fx.timestamp) }),
    getBlockNumber: async () => block,
    readContract: async (a: ReadArgs) => {
      if (a.blockNumber !== undefined && a.blockNumber !== block) throw new Error(`read at block ${a.blockNumber}, the fixture is of block ${block}`);
      const data = encodeFunctionData({ abi: a.abi, functionName: a.functionName, args: a.args ?? [] } as never);
      const r = fx.reads.find((x) => x.to.toLowerCase() === a.address.toLowerCase() && x.data === data);
      if (!r) throw new Error(`the fixture holds no ${a.functionName} on ${a.address} with ${data}`);
      return decodeFunctionResult({ abi: a.abi, functionName: a.functionName, data: edit(r) } as never);
    },
    simulateContract: async () => {
      throw new Error("not in the fixture");
    },
    getBalance: async () => {
      throw new Error("not in the fixture");
    },
    getTransactionReceipt: async () => {
      throw new Error("not in the fixture");
    },
  };
  return reader as unknown as Reader;
}

/** Wraps a live Reader and keeps the raw bytes of every readContract it answers: viem's decoded value encoded back (lossless). */
export function recordingReader(live: Reader): { reader: Reader; reads: RawRead[] } {
  const reads: RawRead[] = [];
  const reader = {
    ...live,
    getBlock: live.getBlock,
    readContract: async (a: ReadArgs) => {
      const value = await live.readContract(a as never);
      const data = encodeFunctionData({ abi: a.abi, functionName: a.functionName, args: a.args ?? [] } as never);
      const result = encodeFunctionResult({ abi: a.abi, functionName: a.functionName, result: value } as never);
      if (!reads.some((x) => x.to === a.address && x.data === data)) reads.push({ to: a.address, data, result, fn: a.functionName });
      return value;
    },
  };
  return { reader: reader as unknown as Reader, reads };
}
