// THE SIGNED RANGE MIRRORS THE CONTRACT: both type strings are read from src/libraries/Intents.sol, the page's types must spell the same
// type, and the page's digest must equal the digest computed the way Intents.digest computes it (keccak of the encoded struct under the
// domain), for fixed and random messages.

import { readFileSync } from "node:fs";
import { join } from "node:path";
import { concat, encodeAbiParameters, keccak256, toBytes, type Hex } from "viem";
import { describe, expect, it } from "vitest";
import { RANGE_TYPES, rangeDigest, typedDataJson, type RangeMessage } from "../sign";

const ANYONE = "0x0000000000000000000000000000000000000000" as Hex;
const intents = readFileSync(join(process.cwd(), "../src/libraries/Intents.sol"), "utf8");
const typeString = (name: string): string => {
  const m = new RegExp(`keccak256\\("(${name}\\([^"]*\\))"\\)`).exec(intents);
  if (!m) throw new Error(`${name} type string not found in Intents.sol`);
  return m[1] as string;
};

/** Intents.digest, transcribed. */
function contractDigest(chainId: number, hook: Hex, m: RangeMessage): Hex {
  const DOMAIN = keccak256(toBytes(typeString("EIP712Domain")));
  const RANGE = keccak256(toBytes(typeString("Range")));
  const domain = keccak256(
    encodeAbiParameters(
      [{ type: "bytes32" }, { type: "bytes32" }, { type: "bytes32" }, { type: "uint256" }, { type: "address" }],
      [DOMAIN, keccak256(toBytes("Mandate")), keccak256(toBytes("1")), BigInt(chainId), hook],
    ),
  );
  const range = keccak256(
    encodeAbiParameters(
      [{ type: "bytes32" }, { type: "bytes32" }, { type: "int24" }, { type: "int24" }, { type: "address" }, { type: "uint256" }, { type: "uint256" }],
      [RANGE, m.pool, m.lower, m.upper, m.sender, m.nonce, m.deadline],
    ),
  );
  return keccak256(concat(["0x1901", domain, range]));
}

describe("the typed data is the contract's", () => {
  it("the type strings in Intents.sol are the ones the page signs", () => {
    expect(typeString("Range")).toBe(`Range(${RANGE_TYPES.Range.map((f) => `${f.type} ${f.name}`).join(",")})`);
    expect(typeString("EIP712Domain")).toBe("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    expect(intents).toContain('keccak256("Mandate"), keccak256("1"), block.chainid, hook');
  });

  it("the page's digest equals the contract's way of computing it", () => {
    const hook = "0x00000000000000000000000000000000000028c8" as Hex;
    const fixed: RangeMessage = { pool: ("0x" + "5a".repeat(32)) as Hex, lower: -540, upper: 660, sender: ANYONE, nonce: 3n, deadline: 1_763_301_800n };
    expect(rangeDigest(1301, hook, fixed)).toBe(contractDigest(1301, hook, fixed));
    let s = 7;
    const r = (n: number) => ((s = (s * 1103515245 + 12345) % 2147483648), s % n);
    for (let i = 0; i < 200; i++) {
      const m: RangeMessage = { pool: keccak256(toBytes(String(i))), lower: r(1_700_000) - 850_000, upper: r(1_700_000) - 850_000, sender: i % 2 ? ANYONE : (keccak256(toBytes(`s${i}`)).slice(0, 42) as Hex), nonce: BigInt(r(1000)), deadline: BigInt(r(2_000_000_000)) };
      expect(rangeDigest(1301, hook, m)).toBe(contractDigest(1301, hook, m));
    }
  });

  it("another chain, hook, nonce or sender gives another digest (a signature cannot be reused)", () => {
    const hook = "0x00000000000000000000000000000000000028c8" as Hex;
    const m: RangeMessage = { pool: ("0x" + "5a".repeat(32)) as Hex, lower: -540, upper: 660, sender: ANYONE, nonce: 3n, deadline: 9n };
    const d = rangeDigest(1301, hook, m);
    expect(rangeDigest(130, hook, m)).not.toBe(d);
    expect(rangeDigest(1301, "0x00000000000000000000000000000000000068c8", m)).not.toBe(d);
    expect(rangeDigest(1301, hook, { ...m, nonce: 4n })).not.toBe(d);
    expect(rangeDigest(1301, hook, { ...m, sender: "0x00000000000000000000000000000000000000b0" })).not.toBe(d); // naming a sender is signed
  });

  it("the JSON shown is what is sent: numbers as decimal text, the domain and the Range type", () => {
    const json = JSON.parse(typedDataJson(1301, "0x00000000000000000000000000000000000028c8", { pool: ("0x" + "5a".repeat(32)) as Hex, lower: -540, upper: 660, sender: ANYONE, nonce: 3n, deadline: 9n }));
    expect(json.primaryType).toBe("Range");
    expect(json.domain).toEqual({ name: "Mandate", version: "1", chainId: 1301, verifyingContract: "0x00000000000000000000000000000000000028c8" });
    expect(json.message).toEqual({ pool: "0x" + "5a".repeat(32), lower: -540, upper: 660, sender: ANYONE, nonce: "3", deadline: "9" });
    expect(json.types.Range).toEqual(RANGE_TYPES.Range);
  });
});
