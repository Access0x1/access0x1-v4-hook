import { describe, expect, it } from "vitest";
import { encodeAbiParameters, toFunctionSelector } from "viem";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { HUMAN, readBack, SUB_ID } from "../draw-readback.mjs";
import { drawCanRun } from "../draw-runs.mjs";
import { EXTEND } from "./helpers";

// TWENTY-SIXTH REVIEW (words-tests): draw.jarSetAt turns the draw on only once the chain says the jar was set at that block: its human()
// is the record's humanCheck and its subId() is not 0. readBack holds the record to it; script/build-site.sh runs it before next build.
const JAR = "0xb2467e28ca57987cc4d58fd4690a09b2c0000001";
const CHECK = "0x00000000000000000000000000000000000000b2";
const RUN = { chainId: 1, tipJar: { address: JAR, draw: true }, badges: "0x00000000000000000000000000000000000000b1", humanCheck: CHECK, jarSetAt: 26_487_200 };
const addr = (a: string) => encodeAbiParameters([{ type: "address" }], [a as `0x${string}`]);
const uint = (n: bigint) => encodeAbiParameters([{ type: "uint256" }], [n]);

/** a node that answers human() and subId() with the given words at the given block, and records what it was asked */
const node = (human: string, sub: string, o: { id?: number; at?: number; fail?: boolean } = {}) => {
  const asked: [string, string, string][] = [];
  return {
    asked,
    call: async (to: string, data: string, block: string) => {
      asked.push([to, data, block]);
      if (o.fail) throw new Error("node down");
      if (block !== `0x${(o.at ?? RUN.jarSetAt).toString(16)}`) return uint(0n);
      return data === HUMAN ? human : data === SUB_ID ? sub : "0x";
    },
    chainId: async () => `0x${(o.id ?? 1).toString(16)}`,
  };
};

describe("the draw record's jarSetAt is read back from the chain at that block", () => {
  it("the selectors are the jar's getters", () => {
    expect(HUMAN).toBe(toFunctionSelector("function human() view returns (address)"));
    expect(SUB_ID).toBe(toFunctionSelector("function subId() view returns (uint256)"));
  });

  it("the jar set at that block (human() = humanCheck, subId() not 0): passes, read at jarSetAt on the jar", async () => {
    const n = node(addr(CHECK), uint(42n));
    const r = await readBack(RUN, n);
    expect(r.ok, r.says).toBe(true);
    expect(n.asked.map(([to, , b]) => [to, b])).toEqual([
      [JAR, `0x${RUN.jarSetAt.toString(16)}`],
      [JAR, `0x${RUN.jarSetAt.toString(16)}`],
    ]);
  });

  it("a hand-written jarSetAt with the jar not set (human() = 0, subId() = 0, today's chain): STOPS", async () => {
    const r = await readBack(RUN, node(addr("0x0000000000000000000000000000000000000000"), uint(0n)));
    expect(r.ok).toBe(false);
    expect(r.says).toContain("is 0x0000000000000000000000000000000000000000, not the record's humanCheck");
  });

  it.each([
    ["human() names another check", node(addr("0x00000000000000000000000000000000000000c3"), uint(1n)), "not the record's humanCheck"],
    ["subId() is 0", node(addr(CHECK), uint(0n)), "subId() is 0"],
    ["the jar was set only at a later block", node(addr(CHECK), uint(1n), { at: RUN.jarSetAt + 1 }), "not the record's humanCheck"],
    ["the node is another chain", node(addr(CHECK), uint(1n), { id: 1301 }), "the node is chain 1301"],
    ["the node cannot be read", node(addr(CHECK), uint(1n), { fail: true }), "could not be read"],
    ["the answer is no word", node("0x", "0x"), "answered no word"],
  ])("%s: STOPS", async (_name, n, says) => {
    const r = await readBack(RUN, n);
    expect(r.ok).toBe(false);
    expect(r.says).toContain(says);
  });

  it("while the draw cannot run, nothing is read and it passes; today's record cannot run", async () => {
    const n = node("0x", "0x", { fail: true });
    const { jarSetAt: _gone, ...unset } = RUN;
    expect((await readBack(unset, n)).ok).toBe(true);
    expect((await readBack(null, n)).ok).toBe(true);
    expect(n.asked).toEqual([]);
    const record = JSON.parse(readFileSync(join(EXTEND, "..", "deployment.json"), "utf8"));
    expect(drawCanRun(record.draw)).toBe(false);
  });

  it("the site build runs it before next build, and stops when it fails", () => {
    const sh = readFileSync(join(EXTEND, "..", "..", "script", "build-site.sh"), "utf8");
    const read = sh.indexOf("node extend/draw-readback.mjs");
    expect(read).toBeGreaterThan(0);
    expect(read).toBeLessThan(sh.indexOf("npx next build extend"));
    expect(sh.slice(read, sh.indexOf("\n", read))).toMatch(/\|\| \{ echo "STOP/);
  });
});
